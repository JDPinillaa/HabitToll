#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LABEL="com.habittoll.helper"
HELPER_DEST="/Library/PrivilegedHelperTools/${LABEL}"
PLIST_DEST="/Library/LaunchDaemons/${LABEL}.plist"
PLIST_TEMPLATE="${SCRIPT_DIR}/${LABEL}.plist.template"
BACKUP_DIR="/var/backups/habittoll"

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Error: run this script with sudo (e.g. sudo ./scripts/install-helper.sh)" >&2
    exit 1
fi

TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
    echo "Error: invoke via sudo from your normal macOS user account so SUDO_USER is set." >&2
    exit 1
fi

ALLOWED_UID="$(id -u "$TARGET_USER")"
ALLOWED_GID="$(id -g "$TARGET_USER")"
USER_HOME="$(dscl . -read "/Users/${TARGET_USER}" NFSHomeDirectory | sed -n 's/^NFSHomeDirectory: //p')"
if [[ -z "$USER_HOME" || ! -d "$USER_HOME" ]]; then
    echo "Error: could not resolve home directory for user ${TARGET_USER}" >&2
    exit 1
fi
STATE_FILE="${USER_HOME}/Library/Application Support/HabitToll/state.json"

BUNDLED_BINARY="${SCRIPT_DIR}/../HabitTollHelper"
if [[ -n "${1:-}" ]]; then
    BINARY_PATH="$1"
elif [[ -f "$BUNDLED_BINARY" && -x "$BUNDLED_BINARY" ]]; then
    BINARY_PATH="$BUNDLED_BINARY"
else
    BINARY_PATH="${REPO_ROOT}/.build/release/HabitTollHelper"
fi

if [[ ! -f "$BINARY_PATH" || ! -x "$BINARY_PATH" ]]; then
    echo "Error: HabitTollHelper executable not found at $BINARY_PATH" >&2
    echo "Build it first as your normal user: swift build -c release --product HabitTollHelper" >&2
    exit 1
fi

if [[ ! -f "$PLIST_TEMPLATE" ]]; then
    echo "Error: plist template not found at $PLIST_TEMPLATE" >&2
    exit 1
fi

TMP_PLIST="$(mktemp /tmp/com.habittoll.helper.plist.XXXXXX)"
trap 'rm -f "$TMP_PLIST"' EXIT

python3 - "$PLIST_TEMPLATE" "$TMP_PLIST" "$ALLOWED_UID" "$ALLOWED_GID" "$STATE_FILE" <<'PY'
import sys
from xml.sax.saxutils import escape

template_path, output_path, uid, gid, state_file = sys.argv[1:6]
with open(template_path, "r", encoding="utf-8") as src:
    content = src.read()

content = (
    content
    .replace("__ALLOWED_UID__", escape(uid))
    .replace("__ALLOWED_GID__", escape(gid))
    .replace("__STATE_FILE__", escape(state_file))
)

with open(output_path, "w", encoding="utf-8") as dst:
    dst.write(content)
PY

plutil -lint "$TMP_PLIST"

SOCKET_PATH="/var/run/habittoll-helper.sock"

mkdir -p /Library/PrivilegedHelperTools "$BACKUP_DIR"
chown root:wheel "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

if launchctl print "system/${LABEL}" >/dev/null 2>&1; then
    launchctl bootout "system/${LABEL}"
    for _ in $(seq 1 50); do
        if ! launchctl print "system/${LABEL}" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
    if launchctl print "system/${LABEL}" >/dev/null 2>&1; then
        echo "Error: existing ${LABEL} daemon did not stop cleanly." >&2
        exit 1
    fi
fi

if [[ ! -L "$SOCKET_PATH" && -S "$SOCKET_PATH" ]]; then
    rm -f "$SOCKET_PATH"
fi

install -o root -g wheel -m 755 "$BINARY_PATH" "$HELPER_DEST"
install -o root -g wheel -m 644 "$TMP_PLIST" "$PLIST_DEST"
rm -f "$TMP_PLIST"
trap - EXIT

launchctl bootstrap system "$PLIST_DEST"

STARTED=0
for _ in $(seq 1 50); do
    if launchctl print "system/${LABEL}" >/dev/null 2>&1 && [[ ! -L "$SOCKET_PATH" && -S "$SOCKET_PATH" ]]; then
        STARTED=1
        break
    fi
    sleep 0.1
done

if [[ "$STARTED" -ne 1 ]]; then
    echo "Error: ${LABEL} failed to start or create ${SOCKET_PATH}. Check /var/log/habittoll-helper.err.log." >&2
    exit 1
fi

echo "Installed and started ${LABEL} for user ${TARGET_USER} (UID=${ALLOWED_UID}, GID=${ALLOWED_GID})."
