#!/bin/bash
# Train a local Fortnite event model on confirmed review data.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

DATA_YAML=""
EPOCHS=100
BATCH_SIZE=16
IMAGE_SIZE=640
DEVICE=0
RESUME=false
EXPORT_ENGINE=false

if [[ -f /opt/models/yolo26n.pt ]]; then
    BASE_MODEL="/opt/models/yolo26n.pt"
else
    BASE_MODEL="yolo26n.pt"
fi
PROJECT_DIR_NAME="$PROJECT_DIR/models/training"
RUN_NAME="fortnite-events"

usage() {
    cat <<EOF
Usage: train-fortnite-events.sh --data <data.yaml> [options]

Options:
  --data PATH             YOLO data YAML (required)
  --model PATH            Base checkpoint (default: container YOLO26n)
  --epochs N              Training epochs (default: 100)
  --batch N               Batch size (default: 16)
  --imgsz N               Training image size (default: 640)
  --device ID             CUDA device ID (default: 0)
  --resume                Resume from the previous run's last.pt
  --export-engine         Also export TensorRT engine
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --data)
            DATA_YAML="$2"; shift 2
            ;;
        --model)
            BASE_MODEL="$2"; shift 2
            ;;
        --epochs)
            EPOCHS="$2"; shift 2
            ;;
        --batch)
            BATCH_SIZE="$2"; shift 2
            ;;
        --imgsz)
            IMAGE_SIZE="$2"; shift 2
            ;;
        --device)
            DEVICE="$2"; shift 2
            ;;
        --resume)
            RESUME=true; shift
            ;;
        --export-engine)
            EXPORT_ENGINE=true; shift
            ;;
        -h | --help)
            usage; exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2; exit 1
            ;;
    esac
done

[[ -n "$DATA_YAML" && -f "$DATA_YAML" ]] || {
    echo "Missing --data <data.yaml>" >&2
    usage >&2; exit 1
}

PYTHON_BIN=$("$SCRIPT_DIR/python-env.sh" ultralytics)
export ULTRALYTICS_HOME="${ULTRALYTICS_HOME:-/opt/ultralytics}"

RUN_DIR="$PROJECT_DIR_NAME/$RUN_NAME"
if [[ "$RESUME" == true ]]; then
    if [[ -f "$RUN_DIR/weights/last.pt" ]]; then
        BASE_MODEL="$RUN_DIR/weights/last.pt"
    else
        echo "No resumable checkpoint at $RUN_DIR/weights/last.pt" >&2
        exit 1
    fi
fi

echo "[fortnite-events] Python: $PYTHON_BIN"
echo "[fortnite-events] Base model: $BASE_MODEL"
echo "[fortnite-events] Dataset: $DATA_YAML"
echo "[fortnite-events] Output: $RUN_DIR"

"$PYTHON_BIN" - "$BASE_MODEL" "$DATA_YAML" "$PROJECT_DIR_NAME" "$RUN_NAME" "$EPOCHS" "$BATCH_SIZE" "$IMAGE_SIZE" "$DEVICE" "$RESUME" <<'PY'
from ultralytics import YOLO
import sys

base, data, project, name, epochs, batch, imgsz, device, resume = sys.argv[1:]
model = YOLO(base)
model.train(
    data=data,
    epochs=int(epochs),
    batch=int(batch),
    imgsz=int(imgsz),
    device=int(device),
    project=project,
    name=name,
    exist_ok=True,
    patience=20,
    save_period=10,
    cache="ram",
    workers=4,
    verbose=True,
    resume=(resume.lower() == "true"),
)
PY

BEST_PT="$RUN_DIR/weights/best.pt"
LAST_PT="$RUN_DIR/weights/last.pt"
if [[ ! -f "$BEST_PT" && -f "$LAST_PT" ]]; then
    BEST_PT="$LAST_PT"
fi
[[ -f "$BEST_PT" ]] || {
    echo "Training did not produce a checkpoint" >&2; exit 1
}

FINAL_ONNX="$PROJECT_DIR/models/fortnite-events.onnx"
"$PYTHON_BIN" - "$BEST_PT" "$IMAGE_SIZE" "$FINAL_ONNX" "$EXPORT_ENGINE" <<'PY'
from ultralytics import YOLO
import sys
from pathlib import Path

checkpoint, imgsz, final_onnx, export_engine = sys.argv[1:]
model = YOLO(checkpoint)
model.export(
    format="onnx",
    imgsz=int(imgsz),
    opset=17,
    simplify=True,
    dynamic=False,
)
exported = str(Path(checkpoint).with_suffix(".onnx"))
if not Path(exported).is_file():
    raise SystemExit(f"ONNX export not found: {exported}")
Path(final_onnx).parent.mkdir(parents=True, exist_ok=True)
Path(exported).replace(final_onnx)

if export_engine.lower() == "true":
    model.export(
        format="engine",
        imgsz=int(imgsz),
        device=0,
        half=False,
        simplify=True,
    )
PY

"$SCRIPT_DIR/model-registry.sh" register fortnite-events \
    --path "models/fortnite-events.onnx" \
    --base "yolo26n" \
    --game fortnite
"$SCRIPT_DIR/model-registry.sh" set-game-default fortnite fortnite-events

echo "[fortnite-events] ONNX: $FINAL_ONNX"
echo "[fortnite-events] Registry: fortnite-events"
