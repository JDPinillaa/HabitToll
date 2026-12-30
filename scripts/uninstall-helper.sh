#!/usr/bin/env bash
set -euo pipefail

LABEL="com.habittoll.helper"
HELPER_DEST="/Library/PrivilegedHelperTools/${LABEL}"
PLIST_DEST="/Library/LaunchDaemons/${LABEL}.plist"
SOCKET_PATH="/var/run/habittoll-helper.sock"

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Error: run this script with sudo (e.g. sudo ./scripts/uninstall-helper.sh)" >&2
    exit 1
fi

launchctl bootout "system/${LABEL}" 2>/dev/null || true
rm -f "$PLIST_DEST" "$HELPER_DEST"
if [[ ! -L "$SOCKET_PATH" && -S "$SOCKET_PATH" ]]; then
    rm -f "$SOCKET_PATH"
fi

echo "Uninstalled ${LABEL}."
echo "If /etc/hosts still contains a HabitToll block, run: sudo ./scripts/restore-hosts.sh"
