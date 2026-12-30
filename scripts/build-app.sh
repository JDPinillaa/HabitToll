#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

VERSION="1.0.0"
BUILD_NUMBER="1"
OUTPUT_DIR="${REPO_ROOT}/dist"
SIGN_IDENTITY="-"
INSTALL_TO_APPLICATIONS=0
SKIP_BUILD=0

usage() {
    cat <<'EOF'
Usage: ./scripts/build-app.sh [options]

Builds a standalone macOS HabitToll.app bundle (ad-hoc signed by default)
embedding HabitTollHelper and its helper management scripts.

Options:
  --install              Copy the built HabitToll.app to /Applications/HabitToll.app
  --output <dir>         Output directory for HabitToll.app (default: ./dist)
  --version <x.y.z>      CFBundleShortVersionString (default: 1.0.0)
  --build <num>          CFBundleVersion (default: 1)
  --sign-identity <id>   codesign identity (default: '-' for ad-hoc local signing)
  --skip-build           Skip swift build and reuse existing .build/release binaries
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install)
            INSTALL_TO_APPLICATIONS=1
            shift
            ;;
        --output)
            [[ $# -ge 2 ]] || { echo "Error: --output requires a directory" >&2; exit 2; }
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "Error: --version requires a value" >&2; exit 2; }
            VERSION="$2"
            shift 2
            ;;
        --build)
            [[ $# -ge 2 ]] || { echo "Error: --build requires a value" >&2; exit 2; }
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --sign-identity)
            [[ $# -ge 2 ]] || { echo "Error: --sign-identity requires a value" >&2; exit 2; }
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "$(id -u)" -eq 0 ]]; then
    echo "Error: run build-app.sh as your normal user, not with sudo." >&2
    exit 1
fi

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    echo "Building HabitTollApp and HabitTollHelper (release)..."
    (cd "$REPO_ROOT" && swift build -c release --product HabitTollApp && swift build -c release --product HabitTollHelper)
fi

APP_BIN="${REPO_ROOT}/.build/release/HabitTollApp"
HELPER_BIN="${REPO_ROOT}/.build/release/HabitTollHelper"
PLIST_TEMPLATE="${SCRIPT_DIR}/Info.plist.template"
ICON_GENERATOR="${SCRIPT_DIR}/generate-icon.swift"

for required in "$APP_BIN" "$HELPER_BIN" "$PLIST_TEMPLATE" "$ICON_GENERATOR"; do
    if [[ ! -f "$required" ]]; then
        echo "Error: required file missing: $required" >&2
        exit 1
    fi
done

mkdir -p "$OUTPUT_DIR"
CANON_OUT_DIR="$(cd "$OUTPUT_DIR" && pwd -P)"
CANON_REPO_ROOT="$(cd "$REPO_ROOT" && pwd -P)"
if [[ "$CANON_OUT_DIR" == "$CANON_REPO_ROOT" || "$CANON_OUT_DIR" == "${CANON_REPO_ROOT}/"* ]]; then
    touch "${OUTPUT_DIR}/.metadata_never_index"
fi
APP_BUNDLE="${OUTPUT_DIR}/HabitToll.app"
STAGING_BUNDLE="${OUTPUT_DIR}/.HabitToll.app.staging.$$"
trap 'rm -rf "$STAGING_BUNDLE"' EXIT

mkdir -p \
    "${STAGING_BUNDLE}/Contents/MacOS" \
    "${STAGING_BUNDLE}/Contents/Resources/scripts"

printf 'APPL????' > "${STAGING_BUNDLE}/Contents/PkgInfo"

python3 - "$PLIST_TEMPLATE" "${STAGING_BUNDLE}/Contents/Info.plist" "$VERSION" "$BUILD_NUMBER" <<'PY'
import sys
from xml.sax.saxutils import escape

template_path, output_path, version, build_num = sys.argv[1:5]
with open(template_path, "r", encoding="utf-8") as src:
    content = src.read()

content = (
    content
    .replace("__VERSION__", escape(version))
    .replace("__BUILD__", escape(build_num))
)

with open(output_path, "w", encoding="utf-8") as dst:
    dst.write(content)
PY

plutil -lint "${STAGING_BUNDLE}/Contents/Info.plist" >/dev/null

echo "Generating AppIcon.icns..."
swift "$ICON_GENERATOR" "${STAGING_BUNDLE}/Contents/Resources/AppIcon.icns"

install -m 755 "$APP_BIN" "${STAGING_BUNDLE}/Contents/MacOS/HabitTollApp"
install -m 755 "$HELPER_BIN" "${STAGING_BUNDLE}/Contents/Resources/HabitTollHelper"
install -m 755 "${SCRIPT_DIR}/install-helper.sh" "${STAGING_BUNDLE}/Contents/Resources/scripts/install-helper.sh"
install -m 755 "${SCRIPT_DIR}/restore-hosts.sh" "${STAGING_BUNDLE}/Contents/Resources/scripts/restore-hosts.sh"
install -m 755 "${SCRIPT_DIR}/uninstall-helper.sh" "${STAGING_BUNDLE}/Contents/Resources/scripts/uninstall-helper.sh"
install -m 644 "${SCRIPT_DIR}/com.habittoll.helper.plist.template" "${STAGING_BUNDLE}/Contents/Resources/scripts/com.habittoll.helper.plist.template"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Applying ad-hoc signature..."
    codesign --force --deep --sign - "$STAGING_BUNDLE"
else
    echo "Signing with identity '${SIGN_IDENTITY}'..."
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$STAGING_BUNDLE"
fi
codesign --verify --deep --strict "$STAGING_BUNDLE"

rm -rf "$APP_BUNDLE"
mv "$STAGING_BUNDLE" "$APP_BUNDLE"
trap - EXIT

echo "Built macOS app bundle: ${APP_BUNDLE}"

if [[ "$INSTALL_TO_APPLICATIONS" -eq 1 ]]; then
    DEST_DIR="/Applications"
    DEST_APP="${DEST_DIR}/HabitToll.app"
    CANON_OUT_DIR="$(cd "$OUTPUT_DIR" && pwd -P)"
    CANON_DEST_DIR="$(cd "$DEST_DIR" && pwd -P)"

    if [[ "$CANON_OUT_DIR" == "$CANON_DEST_DIR" ]]; then
        echo "Already built directly at ${DEST_APP}."
    else
        echo "Installing to ${DEST_APP}..."
        INSTALL_STAGING="${DEST_DIR}/.HabitToll.app.staging.$$"
        INSTALL_BACKUP="${DEST_DIR}/.HabitToll.app.backup.$$"
        cleanup_install() {
            rm -rf "$INSTALL_STAGING"
            if [[ -d "$INSTALL_BACKUP" && ! -d "$DEST_APP" ]]; then
                mv "$INSTALL_BACKUP" "$DEST_APP" || true
            fi
        }
        trap cleanup_install EXIT

        ditto "$APP_BUNDLE" "$INSTALL_STAGING"
        codesign --verify --deep --strict "$INSTALL_STAGING"

        if [[ -e "$DEST_APP" ]]; then
            mv "$DEST_APP" "$INSTALL_BACKUP"
        fi
        mv "$INSTALL_STAGING" "$DEST_APP"
        rm -rf "$INSTALL_BACKUP"
        trap - EXIT
        echo "Installed ${DEST_APP}."
    fi

    echo ""
    echo "Next steps:"
    echo "  1. Install/update the privileged helper (once per update):"
    echo "     sudo '${DEST_APP}/Contents/Resources/scripts/install-helper.sh'"
    echo "  2. Launch HabitToll from Spotlight, /Applications, or:"
    echo "     open '${DEST_APP}'"
fi
