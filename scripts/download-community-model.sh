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
  download-community-model.sh --request-access [--wait-for-access]
  download-community-model.sh --login-browser

Environment:
  HF_USER_ACCESS_TOKEN  Full Hugging Face user access token (used for API identity/polling)
  HF_REPO_ACCESS_TOKEN  Fine-grained Hugging Face read token for the gated model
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
REQUEST_ACCESS=false
WAIT_FOR_ACCESS=false
LOGIN_BROWSER=false
WAIT_SECONDS=900

while [[ $# -gt 0 ]]; do
    case "$1" in
        --game) GAME="$2"; shift 2 ;;
        --export-onnx) EXPORT_ONNX=true; shift ;;
        --diagnose) DIAGNOSE=true; shift ;;
        --request-access) REQUEST_ACCESS=true; shift ;;
        --wait-for-access) WAIT_FOR_ACCESS=true; shift ;;
        --login-browser) LOGIN_BROWSER=true; shift ;;
        --wait-seconds) WAIT_SECONDS="$2"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[[ "$GAME" == "fortnite" ]] || { echo "No community weight is currently registered for: $GAME" >&2; exit 1; }
HF_USER_ACCESS_TOKEN="${HF_USER_ACCESS_TOKEN:-}"
HF_REPO_ACCESS_TOKEN="${HF_REPO_ACCESS_TOKEN:-${HF_TOKEN:-}}"
HF_AUTH_TOKEN="${HF_USER_ACCESS_TOKEN:-$HF_REPO_ACCESS_TOKEN}"
[[ -n "${HF_AUTH_TOKEN:-}" ]] || {
    echo "HF_USER_ACCESS_TOKEN or HF_REPO_ACCESS_TOKEN is required." >&2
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

open_gate_request() {
    local model_page="https://huggingface.co/jparedesDS/fortnite-yolo11m"
    if [[ "$LOGIN_BROWSER" == true ]]; then
        "$SCRIPT_DIR/setup-chromium.sh" launch \
            "--profile=hf-gated" \
            "--url=$model_page" \
            "--force"
        echo "Complete Hugging Face login in the browser, then rerun:"
        echo "  ./scripts/download-community-model.sh --request-access --wait-for-access"
        return 0
    fi
    echo "Opening the gated repository terms in headless Chromium."
    node "$SCRIPT_DIR/hf-gated-access.mjs" \
        "--url=$model_page" \
        "--token=${HF_AUTH_TOKEN:-}"
}

if [[ "$LOGIN_BROWSER" == true ]]; then
    open_gate_request
    exit 0
fi

check_model_access() {
    curl -sS -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer $HF_REPO_ACCESS_TOKEN" \
        "$url"
}

if [[ "$REQUEST_ACCESS" == true ]]; then
    open_gate_request
fi

if [[ "$WAIT_FOR_ACCESS" == true ]]; then
    echo "Waiting up to $WAIT_SECONDS seconds for gated repository approval."
    elapsed=0
    while (( elapsed < WAIT_SECONDS )); do
        status=$(check_model_access)
        if [[ "$status" == "200" ]]; then
            echo "Gated repository access granted."
            break
        fi
        sleep 10
        elapsed=$((elapsed + 10))
    done
    [[ "$status" == "200" ]] || {
        echo "Timed out waiting for gated repository approval." >&2
        exit 1
    }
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
    open_gate_request
    if [[ "$WAIT_FOR_ACCESS" == true ]]; then
        echo "Waiting up to $WAIT_SECONDS seconds for gated repository approval."
        elapsed=0
        status="403"
        while (( elapsed < WAIT_SECONDS )); do
            status=$(check_model_access)
            if [[ "$status" == "200" ]]; then
                break
            fi
            sleep 10
            elapsed=$((elapsed + 10))
        done
        if [[ "$status" == "200" ]]; then
            if curl -fL --retry 5 --retry-delay 10 \
                -H "Authorization: Bearer $HF_REPO_ACCESS_TOKEN" \
                "$url" -o "$tmp_file"; then
                mv "$tmp_file" "$pt_file"
            else
                rm -f "$tmp_file"
                echo "Download still denied after approval." >&2
                exit 1
            fi
        else
            echo "Access request remains pending or was not granted." >&2
            exit 1
        fi
    else
        echo "Rerun this command after the access request is approved." >&2
        exit 1
    fi
fi
[[ -f "$pt_file" ]] || mv "$tmp_file" "$pt_file"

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
