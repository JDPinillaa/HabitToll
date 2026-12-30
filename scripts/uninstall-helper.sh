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

if launchctl print "system/${LABEL}" >/dev/null 2>&1; then
    launchctl bootout "system/${LABEL}"
    for _ in $(seq 1 50); do
        if ! launchctl print "system/${LABEL}" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
    if launchctl print "system/${LABEL}" >/dev/null 2>&1; then
        echo "Error: failed to stop ${LABEL} daemon; refusing to remove files while running." >&2
        exit 1
    fi
fi

rm -f "$PLIST_DEST" "$HELPER_DEST"
if [[ ! -L "$SOCKET_PATH" && -S "$SOCKET_PATH" ]]; then
    rm -f "$SOCKET_PATH"
fi

echo "Uninstalled ${LABEL}."
echo "If /etc/hosts still contains a HabitToll block, run: sudo ./scripts/restore-hosts.sh"
