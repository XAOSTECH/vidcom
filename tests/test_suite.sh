#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

PASSED=0
FAILED=0

pass() { echo "[PASS] $1"; PASSED=$((PASSED + 1)); }
fail() { echo "[FAIL] $1" >&2; FAILED=$((FAILED + 1)); }

run_check() {
    local name="$1"
    shift
    if "$@"; then
        pass "$name"
    else
        fail "$name"
    fi
}

echo "VIDCOM quick test suite"

for script in "$PROJECT_DIR"/scripts/*.sh; do
    run_check "bash syntax: $(basename "$script")" bash -n "$script"
done

    run_check "no stale vidcom workspace paths" bash -c '! grep -R -n --include="*.sh" --include="*.py" "/workspaces/vidcom" "$1/scripts" >/dev/null' _ "$PROJECT_DIR"
    run_check "build-deps restores CUDA path under sudo-style PATH" bash -c 'grep -q "/usr/local/cuda/bin" "$1/scripts/build-deps.sh"' _ "$PROJECT_DIR"
    run_check "build-deps uses resumable training downloads" bash -c 'grep -q -- "--resume-retries 100" "$1/scripts/build-deps.sh"' _ "$PROJECT_DIR"
    OCR_PY=$("$PROJECT_DIR/scripts/python-env.sh" ocr)
    ULTRALYTICS_PY=$("$PROJECT_DIR/scripts/python-env.sh" ultralytics)
    run_check "Python environment resolver finds OCR dependencies" test -n "$OCR_PY"
    run_check "Python environment resolver finds Ultralytics" test -n "$ULTRALYTICS_PY"
    run_check "Fortnite detector argument parser is reachable" bash -c '"$1" "$2" --help >/dev/null' _ "$OCR_PY" "$PROJECT_DIR/scripts/detect-fortnite.py"
    run_check "Fortnite detector uses slow full-VOD scan default" bash -c '"$1" "$2" --help 2>&1 | grep -q "default 0.1"' _ "$OCR_PY" "$PROJECT_DIR/scripts/detect-fortnite.py"
    run_check "Fortnite dataset exporter exposes dry-run mode" bash -c '"$1" "$2" --help 2>&1 | grep -q -- "--dry-run"' _ "$OCR_PY" "$PROJECT_DIR/scripts/prepare-fortnite-dataset.py"
    run_check "community Fortnite weight downloader exists" test -x "$PROJECT_DIR/scripts/download-community-model.sh"
    run_check "community weight downloader exposes search command" bash -c '"$1" --help 2>&1 | grep -q "search"' _ "$PROJECT_DIR/scripts/download-community-model.sh"
    run_check "community weight downloader exposes browser login bootstrap" bash -c '"$1" --help 2>&1 | grep -q -- "--login-browser"' _ "$PROJECT_DIR/scripts/download-community-model.sh"
    run_check "Hugging Face public search works" bash -c '"$1" search valorant --limit 1 | grep -q "/"' _ "$PROJECT_DIR/scripts/download-community-model.sh"
    printf 'not-json\n' > "$TMP_DIR/invalid.jsonl"
    run_check "manifest parser rejects invalid JSON" bash -c '! "$1" "$2" --dry-run --output "$3" >/dev/null 2>&1' _ "$PROJECT_DIR/scripts/process-batch.sh" "$TMP_DIR/invalid.jsonl" "$TMP_DIR/output"

run_check "encoder exposes format options" bash -c 'grep -q -- "--format" "$1"' _ "$PROJECT_DIR/scripts/encode-short.sh"
run_check "fetch refuses implicit yt-dlp" bash -c '! "$1" download test-id >/dev/null 2>&1' _ "$PROJECT_DIR/scripts/yt-fetch.sh"
run_check "model registry resolves Fortnite" bash -c '"$1" resolve fortnite | grep -q .onnx' _ "$PROJECT_DIR/scripts/model-registry.sh"

run_check "playlist discovery accepts a mock Data API" python3 - "$PROJECT_DIR" <<'PY'
import json
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({
            "items": [{
                "snippet": {"title": "Test VOD"},
                "contentDetails": {"videoId": "test-video"}
            }]
        }).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *_):
        pass

server = HTTPServer(("127.0.0.1", 18765), Handler)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
env = os.environ.copy()
env["YOUTUBE_API_KEY"] = "test-key"
env["YOUTUBE_API_BASE"] = "http://127.0.0.1:18765"
result = subprocess.run(
    [sys.argv[1] + "/scripts/yt-fetch.sh", "list-playlist", "test-playlist"],
    env=env,
    capture_output=True,
    text=True,
)
server.shutdown()
assert result.returncode == 0, result.stderr
assert "test-video" in result.stdout
PY

export VIDCOM_REVIEW_DB="$TMP_DIR/reviews.db"
export VIDCOM_REVIEW_DATASET="$TMP_DIR/review-dataset"
run_check "review database initialises" "$PROJECT_DIR/scripts/review-clips.sh" init
CLIP_ID=$("$PROJECT_DIR/scripts/review-clips.sh" add \
    --source "/tmp/source.mp4" \
    --clip "$TMP_DIR/clip.mp4" \
    --game fortnite \
    --category "Fortnite KILL" \
    --confidence 0.91 \
    --source-start 125.5 \
    --source-end 130.5 \
    --event KNOCKDOWN)
run_check "review clip is added" test "$CLIP_ID" -ge 1
run_check "review clip can be confirmed" "$PROJECT_DIR/scripts/review-clips.sh" confirm "$CLIP_ID" "correct highlight"
run_check "confirmed review exports JSONL" bash -c '"$1" export confirmed | grep -q review-confirmed.jsonl' _ "$PROJECT_DIR/scripts/review-clips.sh"
run_check "Fortnite dataset dry run accepts review database" bash -c '"$1" "$2" --db "$3" --status confirmed --dry-run >/dev/null' _ "$OCR_PY" "$PROJECT_DIR/scripts/prepare-fortnite-dataset.py" "$VIDCOM_REVIEW_DB"

if [[ -f "$PROJECT_DIR/build/vidcom" ]]; then
    run_check "C binary responds to help" "$PROJECT_DIR/build/vidcom" help

    LIVE_VOD="$PROJECT_DIR/output/source/Mxpp6tzJfbk.mp4"
    if [[ -f "$LIVE_VOD" ]]; then
        LIVE_OUTPUT="$TMP_DIR/live"
        mkdir -p "$LIVE_OUTPUT"
        run_check "live VOD encodes vertical and horizontal" bash -c \
            '"$1" "$2" "$3/live.mp4" 00:00:05 2 --format both --cpu >/dev/null' \
            _ "$PROJECT_DIR/scripts/encode-short.sh" "$LIVE_VOD" "$LIVE_OUTPUT"
        run_check "live vertical output has 1080x1920 dimensions" bash -c \
            'ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$1/live-vertical.mp4" | grep -qx "1080x1920"' \
            _ "$LIVE_OUTPUT"
        run_check "live horizontal output has 1920x1080 dimensions" bash -c \
            'ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$1/live-horizontal.mp4" | grep -qx "1920x1080"' \
            _ "$LIVE_OUTPUT"
    else
        echo "[SKIP] Live VOD test source not present"
    fi
else
    echo "[SKIP] C binary not built"
fi

echo
echo "Passed: $PASSED"
echo "Failed: $FAILED"
(( FAILED == 0 ))
