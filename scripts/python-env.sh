#!/bin/bash
# Resolve a Python interpreter that already contains the requested modules.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

usage() {
    cat <<'EOF'
Usage: python-env.sh <ocr|ultralytics|resolve>

Print the path to a usable container or project Python interpreter.
The resolved environment is never modified or reinstalled.
EOF
}

resolve_python() {
    local modules="$1"
    local candidates=()

    [[ -n "${VIDCOM_PYTHON:-}" ]] && candidates+=("$VIDCOM_PYTHON")
    candidates+=(
        "$PROJECT_DIR/.venv/bin/python"
        "/opt/venvs/ultralytics/bin/python"
        "python3"
    )

    local candidate python_path
    for candidate in "${candidates[@]}"; do
        if [[ "$candidate" == /* ]]; then
            [[ -x "$candidate" ]] || continue
            python_path="$candidate"
        elif command -v "$candidate" >/dev/null 2>&1; then
            python_path=$(command -v "$candidate")
        else
            continue
        fi

        if "$python_path" - "$modules" <<'PY' >/dev/null 2>&1
import importlib
import sys

for name in sys.argv[1].split(","):
    importlib.import_module(name.strip())
PY
        then
            printf '%s\n' "$python_path"
            return 0
        fi
    done

    echo "No Python environment provides: $modules" >&2
    return 1
}

case "${1:-}" in
    ocr)
        resolve_python "numpy,PIL"
        ;;
    ultralytics)
        resolve_python "ultralytics,torch"
        ;;
    resolve)
        [[ -n "${2:-}" ]] || {
            usage >&2; exit 1
        }
        resolve_python "$2"
        ;;
    "" | -h | --help)
        usage
        ;;
    *)
        echo "Unknown environment: $1" >&2
        usage >&2
        exit 1
        ;;
esac
