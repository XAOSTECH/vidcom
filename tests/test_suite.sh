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
run_check "review database initialises" "$PROJECT_DIR/scripts/review-clips.sh" init
CLIP_ID=$("$PROJECT_DIR/scripts/review-clips.sh" add \
    --source "/tmp/source.mp4" \
    --clip "$TMP_DIR/clip.mp4" \
    --game fortnite \
    --category "Fortnite KILL" \
    --confidence 0.91)
run_check "review clip is added" test "$CLIP_ID" -ge 1
run_check "review clip can be confirmed" "$PROJECT_DIR/scripts/review-clips.sh" confirm "$CLIP_ID" "correct highlight"
run_check "confirmed review exports JSONL" bash -c '"$1" export confirmed | grep -q review-confirmed.jsonl' _ "$PROJECT_DIR/scripts/review-clips.sh"

if [[ -f "$PROJECT_DIR/build/vidcom" ]]; then
    if ldd "$PROJECT_DIR/build/vidcom" 2>/dev/null | grep -q "not found"; then
        echo "[SKIP] C binary cannot load; shared libraries are incomplete"
    else
        run_check "C binary responds to help" "$PROJECT_DIR/build/vidcom" help
    fi
else
    echo "[SKIP] C binary not built"
fi

echo
echo "Passed: $PASSED"
echo "Failed: $FAILED"
(( FAILED == 0 ))
