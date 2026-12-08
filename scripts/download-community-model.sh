#!/bin/bash
# Download an explicitly licensed community Fortnite detection weight.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
MODEL_DIR="$PROJECT_DIR/models/community"
dotenv_file="$PROJECT_DIR/.env"
if [[ -f "$dotenv_file" ]]; then
    export $(grep -v '^#' "$dotenv_file" | xargs)
fi

usage() {
    cat <<'EOF'
Usage: download-community-model.sh [--game fortnite] [--export-onnx]

Environment:
  HF_REPO_ACCESS_TOKEN  Hugging Face access token for a gated model

The Fortnite YOLO11m player/head model is gated. Accept the model licence in
Hugging Face first, create an access token, then set HF_REPO_ACCESS_TOKEN.

This weight detects players and heads. It does not detect eliminations by itself.
VIDCOM combines it with killcounter and banner evidence before creating cuts.
EOF
}

GAME="fortnite"
EXPORT_ONNX=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --game) GAME="$2"; shift 2 ;;
        --export-onnx) EXPORT_ONNX=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[[ "$GAME" == "fortnite" ]] || { echo "No community weight is currently registered for: $GAME" >&2; exit 1; }
[[ -n "${HF_REPO_ACCESS_TOKEN:-}" ]] || {
    echo "HF_REPO_ACCESS_TOKEN is required. Accept the model licence at:" >&2
    echo "https://huggingface.co/jparedesDS/fortnite-yolo11m" >&2
    exit 1
}

mkdir -p "$MODEL_DIR"
pt_file="$MODEL_DIR/fortnite-yolo11m.pt"
url="https://huggingface.co/jparedesDS/fortnite-yolo11m/resolve/main/fortnite-yolo11m.pt"

curl -fL --retry 5 --retry-delay 10 \
    -H "Authorization: Bearer $HF_REPO_ACCESS_TOKEN" \
    "$url" -o "$pt_file"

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
