#!/bin/bash
# schedule-batch.sh - Schedule repeatable unattended VIDCOM batch runs

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<'EOF'
Usage: schedule-batch.sh <install|list|remove> [arguments]

Install:
  schedule-batch.sh install "<cron_expression>" -- "<process-batch arguments>"

Example:
  schedule-batch.sh install "0 3 * * *" -- <project>/output/source/vod.mp4 --auto --game fortnite --format both --require-confirmation

The scheduled entry always requires explicit confirmation when --require-confirmation is present.
EOF
}

COMMAND="${1:-}"
shift || true

case "$COMMAND" in
    list)
        crontab -l 2>/dev/null | grep 'VIDCOM_SCHEDULED=' || true
        ;;
    remove)
        crontab -l 2>/dev/null \
            | grep -v 'VIDCOM_SCHEDULED=' \
            | crontab -
        ;;
    install)
        [[ $# -ge 3 ]] || {
            usage >&2; exit 1
        }
        CRON="$1"
        shift
        [[ "$1" == "--" ]] || {
            usage >&2; exit 1
        }
        shift
        if [[ " $* " != *" --require-confirmation "* ]]; then
            echo "Scheduled runs must include --require-confirmation" >&2
            exit 1
        fi
        PROJECT_ARGS="$*"
        ENTRY="${CRON} VIDCOM_SCHEDULED=1 ${SCRIPT_DIR}/process-batch.sh ${PROJECT_ARGS}"
        EXISTING=$(crontab -l 2>/dev/null || true)
        printf '%s\n%s\n' "$EXISTING" "$ENTRY" | sed '/^$/d' | sort -u | crontab -
        echo "Scheduled VIDCOM batch:"
        echo "$ENTRY"
        ;;
    "" | --help | -h)
        usage
        ;;
    *)
        echo "Unknown command: $COMMAND" >&2
        usage
        exit 1
        ;;
esac
