#!/bin/bash
# Download community model weights from Hugging Face.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
MODEL_DIR="$PROJECT_DIR/models/community"
ENDPOINT="${HF_ENDPOINT:-https://huggingface.co}"
dotenv_file="$PROJECT_DIR/.env"

if [[ -f "$dotenv_file" ]]; then
    while IFS='=' read -r key value || [[ -n "${key:-}${value:-}" ]]; do
        key="${key//[[:space:]]/}"
        [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        [[ -n "$value" ]] || continue
        value="${value%$'\r'}"
        value="${value%\"}"
        value="${value#\"}"
        value="${value%\'}"
        value="${value#\'}"
        printf -v "$key" '%s' "$value"
        export "$key"
    done <"$dotenv_file"
fi

usage() {
    cat <<'EOF'
Usage: download-community-model.sh <command> [options]

Commands:
  search [query]                    Search Hugging Face model repositories
  list [author]                     List repositories, optionally by author
  info <repo_id>                    Show model metadata and gated status
  files <repo_id> [revision]        List files in a repository
  download <repo_id> <file>         Download one repository file
  diagnose [repo_id] [file]         Diagnose authentication and repository access
  fortnite [--export-onnx]          Download the registered Fortnite community weight
  --login-browser                   Open the persistent Hugging Face browser profile

Global search options:
  --author NAME                     Filter repositories by author
  --tag NAME                        Filter repositories by tag
  --filter NAME                     Filter repositories by task/library/other tag
  --limit N                         Maximum rows (default: 20)
  --sort FIELD                      downloads, lastModified or trendingScore
  --json                            Emit raw JSON

Download options:
  --revision NAME                   Repository revision (default: main)
  --output PATH                     Destination file
  --export-onnx                     Export a downloaded .pt checkpoint to ONNX

Environment:
  HF_USER_ACCESS_TOKEN              Full user token for API identity and gated access
  HF_REPO_ACCESS_TOKEN              Fine-grained repository read token
  HF_TOKEN                          Alternative access token
  HF_ENDPOINT                       Hub endpoint (default: https://huggingface.co)
EOF
}

HF_USER_ACCESS_TOKEN="${HF_USER_ACCESS_TOKEN:-}"
HF_REPO_ACCESS_TOKEN="${HF_REPO_ACCESS_TOKEN:-${HF_TOKEN:-}}"
HF_AUTH_TOKEN="${HF_USER_ACCESS_TOKEN:-$HF_REPO_ACCESS_TOKEN}"
auth_header=(-H "Authorization: Bearer $HF_AUTH_TOKEN")
if [[ -z "${HF_AUTH_TOKEN:-}" ]]; then
    auth_header=()
fi

api_get() {
    curl -fsS "${auth_header[@]}" "$@"
}

model_search() {
    local query="${1:-}"
    shift || true
    local author="" tag="" filter="" limit=20 sort="downloads" json=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --author)
                author="$2"; shift 2
                ;;
            --tag)
                tag="$2"; shift 2
                ;;
            --filter)
                filter="$2"; shift 2
                ;;
            --limit)
                limit="$2"; shift 2
                ;;
            --sort)
                sort="$2"; shift 2
                ;;
            --json)
                json=true; shift
                ;;
            *)
                echo "Unknown search option: $1" >&2; return 1
                ;;
        esac
    done

    local args=(--get "$ENDPOINT/api/models")
    [[ -n "$query" ]] && args+=(--data-urlencode "search=$query")
    [[ -n "$author" ]] && args+=(--data-urlencode "author=$author")
    [[ -n "$tag" ]] && args+=(--data-urlencode "tag=$tag")
    [[ -n "$filter" ]] && args+=(--data-urlencode "filter=$filter")
    args+=(--data-urlencode "limit=$limit" --data-urlencode "sort=$sort" --data-urlencode "direction=-1")

    local response
    response=$(curl -fsS "${auth_header[@]}" "${args[@]}")
    if [[ "$json" == true ]]; then
        jq '.' <<<"$response"
    else
        jq -r '
            .[] |
            [
                (.id // ""),
                (.downloads // 0),
                ((.pipeline_tag // "-")),
                ((.gated // false)|tostring),
                ((.tags // [])|join(","))
            ] | @tsv
        ' <<<"$response"
    fi
}

model_list() {
    model_search "" --author "${1:-}" --limit "${2:-20}" "${@:3}"
}

model_info() {
    local repo="$1"
    api_get "$ENDPOINT/api/models/$repo" \
        | jq '{
            id,
            author,
            gated,
            private,
            pipeline_tag,
            library_name,
            downloads,
            likes,
            sha,
            lastModified,
            tags,
            siblings
        }'
}

model_files() {
    local repo="$1" revision="${2:-main}"
    local response=""
    response=$(curl -fsS "${auth_header[@]}" \
        "$ENDPOINT/api/models/$repo/tree/$revision?recursive=true&expand=false" 2>/dev/null || true)
    if [[ -n "$response" ]] && jq -e 'type == "array"' <<<"$response" >/dev/null 2>&1; then
        jq -r '.[] | [(.path // ""),(.size // ""),(.type // ""),(.oid // "")] | @tsv' <<<"$response"
        return 0
    fi

    api_get "$ENDPOINT/api/models/$repo" \
        | jq -r '.siblings[]? | [.rfilename,"","",""] | @tsv'
}

model_diagnose() {
    local repo="${1:-jparedesDS/fortnite-yolo11m}"
    local file="${2:-fortnite-yolo11m.pt}"
    local whoami
    whoami=$(curl -fsS "${auth_header[@]}" "$ENDPOINT/api/whoami-v2" || true)
    if [[ -n "$whoami" ]]; then
        echo "Authenticated user: $(jq -r '.name // .email // "unknown"' <<<"$whoami")"
    else
        echo "Token authentication failed"
        return 1
    fi

    local status
    status=$(curl -sS -o /dev/null -w '%{http_code}' "${auth_header[@]}" \
        "$ENDPOINT/$repo/resolve/main/$file")
    echo "Repository: $repo"
    echo "File: $file"
    echo "HTTP status: $status"
    case "$status" in
        200) echo "Access granted" ;;
        401) echo "Token invalid or expired" ;;
        403) echo "Access denied: gated terms or repository permissions may be pending" ;;
        404) echo "Repository or file not found" ;;
        *) echo "Unexpected response" ;;
    esac
}

model_download() {
    local repo="$1" file="$2" revision="${REVISION:-main}" output="${OUTPUT:-}"
    [[ -n "$output" ]] || output="$MODEL_DIR/$(basename "$file")"
    mkdir -p "$(dirname "$output")"

    local tmp="${output}.part"
    if ! curl -fL --retry 5 --retry-delay 10 "${auth_header[@]}" \
        "$ENDPOINT/$repo/resolve/$revision/$file" -o "$tmp"; then
        rm -f "$tmp"
        echo "Download denied or failed for $repo/$file" >&2
        echo "Run: $0 diagnose '$repo' '$file'" >&2
        return 1
    fi
    mv "$tmp" "$output"
    echo "$output"

    if [[ "$EXPORT_ONNX" == true ]]; then
        [[ "$output" == *.pt ]] || {
            echo "ONNX export requires a .pt file" >&2; return 1
        }
        python="${PROJECT_DIR}/.venv/bin/python"
        [[ -x "$python" ]] || python="python3"
        "$python" - <<PY
from ultralytics import YOLO
model = YOLO("$output")
model.export(format="onnx", imgsz=640, opset=17, simplify=True)
PY
        local onnx="${output%.pt}.onnx"
        if [[ -f "$onnx" ]]; then
            echo "$onnx"
        else
            echo "ONNX export did not create $onnx" >&2
            return 1
        fi
    fi
}

fortnite_download() {
    local export="$EXPORT_ONNX"
    local repo="jparedesDS/fortnite-yolo11m"
    local file="fortnite-yolo11m.pt"
    local output="$MODEL_DIR/$file"
    EXPORT_ONNX="$export" model_download "$repo" "$file"
}

login_browser() {
    local model_page="$ENDPOINT/jparedesDS/fortnite-yolo11m"
    "$SCRIPT_DIR/setup-chromium.sh" launch \
        "--profile=hf-gated" \
        "--url=$model_page" \
        "--force"
}

if [[ "${1:-}" == "--game" || "${1:-}" == "--export-onnx" ]]; then
    COMMAND="fortnite"
else
    COMMAND="${1:-help}"
    shift || true
fi
REVISION=""
OUTPUT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --revision)
            REVISION="$2"; shift 2
            ;;
        --output)
            OUTPUT="$2"; shift 2
            ;;
        --export-onnx)
            EXPORT_ONNX=true; shift
            ;;
        --game)
            GAME="$2"; shift 2
            ;;
        --wait-seconds)
            WAIT_SECONDS="$2"; shift 2
            ;;
        --wait-for-access) shift ;;
        --request-access) shift ;;
        --json) shift ;;
        *) break ;;
    esac
done

case "$COMMAND" in
    search)
        search_args=()
        query_words=()
        while [[ $# -gt 0 ]]; do
            if [[ "$1" == --* ]]; then
                search_args+=("$1")
                if [[ "$1" != "--json" && $# -ge 2 ]]; then
                    search_args+=("$2")
                    shift 2
                else
                    shift
                fi
            else
                query_words+=("$1")
                shift
            fi
        done
        model_search "$(
            IFS=' '
            echo "${query_words[*]}"
        )" "${search_args[@]}"
        ;;
    list)
        model_list "${1:-}" "${2:-20}" "${@:3}"
        ;;
    info)
        [[ -n "${1:-}" ]] || {
            usage >&2; exit 1
        }
        model_info "$1"
        ;;
    files)
        [[ -n "${1:-}" ]] || {
            usage >&2; exit 1
        }
        model_files "$1" "${2:-main}"
        ;;
    download)
        [[ $# -ge 2 ]] || {
            usage >&2; exit 1
        }
        model_download "$1" "$2"
        ;;
    diagnose)
        model_diagnose "${1:-}" "${2:-}"
        ;;
    fortnite)
        fortnite_download
        ;;
    --login-browser)
        login_browser
        ;;
    --diagnose)
        model_diagnose "${1:-}" "${2:-}"
        ;;
    help | -h | --help | "")
        usage
        ;;
    *)
        echo "Unknown command: $COMMAND" >&2
        usage >&2
        exit 1
        ;;
esac
