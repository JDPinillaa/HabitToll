#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

VERSION="1.0.0"
BUILD_NUMBER="1"
OUTPUT_DIR="${REPO_ROOT}/dist"
SIGN_IDENTITY="-"
SKIP_BUILD=0

usage() {
    cat <<'EOF'
Usage: ./scripts/build-dmg.sh [options]

Builds a read-only compressed macOS .dmg installer (Apple Silicon arm64)
containing HabitToll.app, an Applications symlink, and setup instructions,
plus a matching .sha256 checksum file.

Options:
  --version <x.y.z>      Release version string (default: 1.0.0)
  --build <num>          CFBundleVersion (default: 1)
  --output <dir>         Output directory for the .dmg and .sha256 (default: ./dist)
  --sign-identity <id>   codesign identity (default: '-' for ad-hoc local signing)
  --skip-build           Skip swift build and reuse existing .build/release binaries
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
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
        --output)
            [[ $# -ge 2 ]] || { echo "Error: --output requires a directory" >&2; exit 2; }
            OUTPUT_DIR="$2"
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
    echo "Error: run build-dmg.sh as your normal user, not with sudo." >&2
    exit 1
fi

ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" ]]; then
    echo "Error: build-dmg.sh targets Apple Silicon (arm64); detected ${ARCH}." >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

DMG_NAME="HabitToll-${VERSION}-${ARCH}.dmg"
DEST_DMG="${OUTPUT_DIR}/${DMG_NAME}"
DEST_SHA="${DEST_DMG}.sha256"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/habittoll-dmg.XXXXXX")"
DMG_ROOT="${WORK_DIR}/dmg-root"
APP_OUT_DIR="${WORK_DIR}/app"
TMP_DMG="${OUTPUT_DIR}/.HabitToll-${VERSION}-${ARCH}.staging.$$.dmg"
TMP_SHA="${OUTPUT_DIR}/.HabitToll-${VERSION}-${ARCH}.staging.$$.sha256"
trap 'rm -rf "$WORK_DIR" "$TMP_DMG" "$TMP_SHA"' EXIT

mkdir -p "$DMG_ROOT" "$APP_OUT_DIR"

BUILD_APP_ARGS=(
    --version "$VERSION"
    --build "$BUILD_NUMBER"
    --output "$APP_OUT_DIR"
    --sign-identity "$SIGN_IDENTITY"
)
if [[ "$SKIP_BUILD" -eq 1 ]]; then
    BUILD_APP_ARGS+=(--skip-build)
fi

"${SCRIPT_DIR}/build-app.sh" "${BUILD_APP_ARGS[@]}"

BUILT_APP="${APP_OUT_DIR}/HabitToll.app"
codesign --verify --deep --strict "$BUILT_APP"

ditto "$BUILT_APP" "${DMG_ROOT}/HabitToll.app"
ln -s /Applications "${DMG_ROOT}/Applications"

cat > "${DMG_ROOT}/Instalar-HabitToll.txt" <<'EOF'
HabitToll para macOS (Apple Silicon)
====================================

1. Arrastra HabitToll.app a la carpeta Applications.

2. Si macOS muestra una advertencia al abrirla por primera vez
   (descarga sin notarizar por Apple), autorizala en:
   Ajustes del Sistema -> Privacidad y seguridad -> Abrir igualmente
   O ejecuta en Terminal:
   xattr -dr com.apple.quarantine /Applications/HabitToll.app

3. Instala o actualiza el helper privilegiado (una sola vez por version):
   sudo '/Applications/HabitToll.app/Contents/Resources/scripts/install-helper.sh'

4. Abre HabitToll desde Spotlight o /Applications/HabitToll.app.

Para restaurar /etc/hosts en cualquier momento:
   sudo '/Applications/HabitToll.app/Contents/Resources/scripts/restore-hosts.sh'

Para desinstalar el helper:
   sudo '/Applications/HabitToll.app/Contents/Resources/scripts/uninstall-helper.sh'
EOF

VOLUME_NAME="HabitToll ${VERSION}"
echo "Creating compressed DMG (${VOLUME_NAME})..."
hdiutil create \
    -volname "$VOLUME_NAME" \
    -srcfolder "$DMG_ROOT" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$TMP_DMG" >/dev/null

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    echo "Signing DMG with identity '${SIGN_IDENTITY}'..."
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$TMP_DMG"
    codesign --verify --strict "$TMP_DMG"
fi

echo "Verifying DMG integrity..."
hdiutil verify "$TMP_DMG" >/dev/null

DMG_HASH="$(shasum -a 256 "$TMP_DMG" | awk '{print $1}')"
printf '%s  %s\n' "$DMG_HASH" "$DMG_NAME" > "$TMP_SHA"

mv -f "$TMP_DMG" "$DEST_DMG"
mv -f "$TMP_SHA" "$DEST_SHA"
rm -rf "$WORK_DIR"
trap - EXIT

echo "Built macOS DMG installer: ${DEST_DMG}"
echo "SHA-256 checksum:          ${DEST_SHA}"
cat "$DEST_SHA"
