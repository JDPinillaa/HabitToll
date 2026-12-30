#!/usr/bin/env bash
set -euo pipefail

HOSTS_FILE="/etc/hosts"
BACKUP_DIR=""
FROM_BACKUP=""
FLUSH_DNS=1

usage() {
    cat <<'EOF'
Usage: restore-hosts.sh [options]

Restores a hosts file by removing only the HabitToll managed block
(# HABIT-TOLL START ... # HABIT-TOLL END) or restoring from a backup file.
Always creates a backup before editing.

Options:
  --hosts-file <path>   Target hosts file (default: /etc/hosts)
  --backup-dir <path>   Directory for pre-restore backup (default: $TMPDIR/habittoll-restore-backups)
  --from-backup <path>  Restore target hosts file from a specific backup file
  --no-flush            Skip macOS DNS cache flush (for testing against temp files)
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --hosts-file)
            [[ $# -ge 2 ]] || { echo "Error: --hosts-file requires a value" >&2; exit 1; }
            HOSTS_FILE="$2"
            shift 2
            ;;
        --backup-dir)
            [[ $# -ge 2 ]] || { echo "Error: --backup-dir requires a value" >&2; exit 1; }
            BACKUP_DIR="$2"
            shift 2
            ;;
        --from-backup)
            [[ $# -ge 2 ]] || { echo "Error: --from-backup requires a value" >&2; exit 1; }
            FROM_BACKUP="$2"
            shift 2
            ;;
        --no-flush)
            FLUSH_DNS=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ ! -f "$HOSTS_FILE" ]]; then
    echo "Error: hosts file not found: $HOSTS_FILE" >&2
    exit 1
fi

if [[ -n "$FROM_BACKUP" && ! -f "$FROM_BACKUP" ]]; then
    echo "Error: backup file not found: $FROM_BACKUP" >&2
    exit 1
fi

if [[ -z "$BACKUP_DIR" ]]; then
    if [[ "$(id -u)" -eq 0 ]]; then
        BACKUP_DIR="/var/backups/habittoll"
    else
        BACKUP_DIR="${TMPDIR:-/tmp}/habittoll-restore-backups"
    fi
fi

mkdir -p "$BACKUP_DIR"
if [[ "$(id -u)" -eq 0 ]]; then
    chmod 700 "$BACKUP_DIR"
fi
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
PRE_RESTORE_BACKUP="${BACKUP_DIR}/hosts-pre-restore-${TIMESTAMP}-$$.bak"
cp "$HOSTS_FILE" "$PRE_RESTORE_BACKUP"
echo "Backup created: $PRE_RESTORE_BACKUP"

ORIG_MODE="$(stat -f '%Lp' "$HOSTS_FILE")"
TMP_CONTENT=""
TMP_OUT=""
trap 'rm -f "${TMP_CONTENT:-}" "${TMP_OUT:-}"' EXIT

if [[ -n "$FROM_BACKUP" ]]; then
    TMP_OUT="$(mktemp "${HOSTS_FILE}.habittoll.XXXXXX")"
    cp -p "$HOSTS_FILE" "$TMP_OUT"
    chmod u+w "$TMP_OUT"
    cat "$FROM_BACKUP" > "$TMP_OUT"
    chmod "$ORIG_MODE" "$TMP_OUT"
    mv -f "$TMP_OUT" "$HOSTS_FILE"
    TMP_OUT=""
    trap - EXIT
    echo "Restored $HOSTS_FILE from $FROM_BACKUP"
else
    TMP_CONTENT="$(mktemp "${HOSTS_FILE}.habittoll-content.XXXXXX")"
    TMP_OUT="$(mktemp "${HOSTS_FILE}.habittoll.XXXXXX")"

    awk '
    BEGIN {
        start_count = 0
        end_count = 0
        in_block = 0
    }
    {
        line = $0
        sub(/\r$/, "", line)
        trimmed = line
        gsub(/^[ \t]+|[ \t]+$/, "", trimmed)
        if (trimmed == "# HABIT-TOLL START") {
            start_count++
            if (start_count > 1 || in_block) {
                exit 2
            }
            in_block = 1
            next
        }
        if (trimmed == "# HABIT-TOLL END") {
            end_count++
            if (!in_block || end_count > 1) {
                exit 2
            }
            in_block = 0
            next
        }
        if (!in_block) {
            print $0
        }
    }
    END {
        if (in_block || start_count != end_count) {
            exit 2
        }
    }
    ' "$HOSTS_FILE" > "$TMP_CONTENT" || {
        status=$?
        if [[ $status -eq 2 ]]; then
            echo "Error: malformed HabitToll markers in $HOSTS_FILE; refusing to modify." >&2
        fi
        exit "$status"
    }

    cp -p "$HOSTS_FILE" "$TMP_OUT"
    chmod u+w "$TMP_OUT"
    cat "$TMP_CONTENT" > "$TMP_OUT"
    chmod "$ORIG_MODE" "$TMP_OUT"
    mv -f "$TMP_OUT" "$HOSTS_FILE"
    rm -f "$TMP_CONTENT"
    TMP_CONTENT=""
    TMP_OUT=""
    trap - EXIT
    echo "Removed HabitToll block from $HOSTS_FILE"
fi

if [[ "$FLUSH_DNS" -eq 1 ]]; then
    /usr/bin/dscacheutil -flushcache
    /usr/bin/killall -HUP mDNSResponder || true
    echo "DNS cache flushed."
fi
