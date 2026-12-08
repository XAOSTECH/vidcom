#!/bin/bash
# Download an explicitly licensed community Fortnite detection weight.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
MODEL_DIR="$PROJECT_DIR/models/community"
dotenv_file="$PROJECT_DIR/.env"
if [[ -f "$dotenv_file" ]]; then
    while IFS='=' read -r key value || [[ -n "${key:-}${value:-}" ]]; do
        key="${key//[[:space:]]/}"
        [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        [[ -n "$value" ]] || continue
        [[ "$key" == \#* ]] && continue
        value="${value%$'\r'}"
        value="${value%\"}"
        value="${value#\"}"
        value="${value%\'}"
        value="${value#\'}"
        printf -v "$key" '%s' "$value"
        export "$key"
    done < "$dotenv_file"
fi

usage() {
    cat <<'EOF'
Usage: download-community-model.sh [--game fortnite] [--export-onnx]
  download-community-model.sh --diagnose

Environment:
  HF_REPO_ACCESS_TOKEN  Hugging Face access token for a gated model
  HF_TOKEN              Alternative Hugging Face access token

The Fortnite YOLO11m player/head model is gated. Accept the model licence in
Hugging Face first, create an access token, then set HF_REPO_ACCESS_TOKEN.

This weight detects players and heads. It does not detect eliminations by itself.
VIDCOM combines it with killcounter and banner evidence before creating cuts.
EOF
}

GAME="fortnite"
EXPORT_ONNX=false
DIAGNOSE=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --game) GAME="$2"; shift 2 ;;
        --export-onnx) EXPORT_ONNX=true; shift ;;
        --diagnose) DIAGNOSE=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[[ "$GAME" == "fortnite" ]] || { echo "No community weight is currently registered for: $GAME" >&2; exit 1; }
HF_REPO_ACCESS_TOKEN="${HF_REPO_ACCESS_TOKEN:-${HF_TOKEN:-}}"
[[ -n "${HF_REPO_ACCESS_TOKEN:-}" ]] || {
    echo "HF_REPO_ACCESS_TOKEN is required. Accept the model licence at:" >&2
    echo "https://huggingface.co/jparedesDS/fortnite-yolo11m" >&2
    exit 1
}

if [[ "$DIAGNOSE" == true ]]; then
    whoami=$(curl -fsS -H "Authorization: Bearer $HF_REPO_ACCESS_TOKEN" \
        "https://huggingface.co/api/whoami-v2" || true)
    if [[ -n "$whoami" ]] && command -v jq >/dev/null; then
        echo "Authenticated user: $(jq -r '.name // .email // "unknown"' <<<"$whoami")"
    else
        echo "Token authentication failed"
        exit 1
    fi

    status=$(curl -sS -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $HF_REPO_ACCESS_TOKEN" \
        "https://huggingface.co/jparedesDS/fortnite-yolo11m/resolve/main/fortnite-yolo11m.pt")
    echo "Model file HTTP status: $status"
    case "$status" in
        200) echo "Gated model access is granted" ;;
        401) echo "Token is invalid or expired" ;;
        403)
            echo "Access denied: accept the model terms using this account,"
            echo "then scope a fine-grained read token to jparedesDS/fortnite-yolo11m."
            ;;
        404) echo "The checkpoint file was not found" ;;
        *) echo "Unexpected Hugging Face response" ;;
    esac
    exit 0
fi

mkdir -p "$MODEL_DIR"
pt_file="$MODEL_DIR/fortnite-yolo11m.pt"
url="https://huggingface.co/jparedesDS/fortnite-yolo11m/resolve/main/fortnite-yolo11m.pt"

tmp_file="${pt_file}.part"
if ! curl -fL --retry 5 --retry-delay 10 \
    -H "Authorization: Bearer $HF_REPO_ACCESS_TOKEN" \
    "$url" -o "$tmp_file"; then
    rm -f "$tmp_file"
    echo "Hugging Face download denied (HTTP 403)." >&2
    echo "Open $url or the model page, accept the gated terms as the account" >&2
    echo "that owns this token. For fine-grained tokens, scope read access to" >&2
    echo "jparedesDS/fortnite-yolo11m and include gated-repository access." >&2
    exit 1
fi
mv "$tmp_file" "$pt_file"

echo "$pt_file"

if [[ "$EXPORT_ONNX" == true ]]; then
    python="${PROJECT_DIR}/.venv/bin/python"
    [[ -x "$python" ]] || python="python3"
    "$python" - <<PY
from ultralytics import YOLO
model = YOLO("$pt_file")
model.export(format="onnx", imgsz=640, opset=17, simplify=True)
PY
    onnx_file="${pt_file%.pt}.onnx"
    if [[ -f "$onnx_file" ]]; then
        cp "$onnx_file" "$PROJECT_DIR/models/community-fortnite-yolo11m.onnx"
        "$SCRIPT_DIR/model-registry.sh" register community-fortnite-yolo11m \
            --path "models/community-fortnite-yolo11m.onnx" \
            --base fortnite-yolo11m \
            --game fortnite
        echo "$PROJECT_DIR/models/community-fortnite-yolo11m.onnx"
    fi
fi
