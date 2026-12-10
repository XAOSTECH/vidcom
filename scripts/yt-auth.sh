#!/bin/bash
# yt-auth.sh - Named YouTube OAuth profile management

set -euo pipefail

CONFIG_ROOT="${XDG_CONFIG_HOME:-$HOME/.config}/vidcom"
PROFILE="default"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $*" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

usage() {
    cat >&2 <<'EOF'
Usage: yt-auth.sh [--profile NAME] [--setup|--status|--refresh|--revoke]

OAuth profiles are stored separately under:
  $XDG_CONFIG_HOME/vidcom/profiles/<name>/

Each profile needs its own downloaded desktop OAuth client JSON.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile)
            PROFILE="$2"
            shift 2
            ;;
        --setup | --status | --refresh | --revoke)
            ACTION="$1"
            shift
            ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

if [[ ! "$PROFILE" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    log_error "Profile names may contain only letters, numbers, underscores and hyphens"
    exit 1
fi

PROFILE_DIR="$CONFIG_ROOT/profiles/$PROFILE"
TOKEN_FILE="$PROFILE_DIR/token.json"
CREDENTIALS_FILE="$PROFILE_DIR/client_secrets.json"
ACTION="${ACTION:-get}"

mkdir -p "$PROFILE_DIR"
chmod 700 "$PROFILE_DIR"

setup_oauth() {
    if [[ ! -f "$CREDENTIALS_FILE" ]]; then
        log_error "Client secrets not found: $CREDENTIALS_FILE"
        echo >&2
        echo "1. Create a Google Cloud project and enable YouTube Data API v3." >&2
        echo "2. Configure the OAuth consent screen for External or Internal use." >&2
        echo "3. Create a Desktop OAuth client." >&2
        echo "4. Download it and save it as:" >&2
        echo "   $CREDENTIALS_FILE" >&2
        exit 1
    fi

    local client_id client_secret
    client_id=$(jq -er '.installed.client_id // .web.client_id' "$CREDENTIALS_FILE")
    client_secret=$(jq -er '.installed.client_secret // .web.client_secret' "$CREDENTIALS_FILE")

    local port=8764
    local redirect_uri="http://127.0.0.1:${port}/"
    local scope="https://www.googleapis.com/auth/youtube.upload https://www.googleapis.com/auth/youtube"
    local encoded_scope
    encoded_scope=$(jq -rn --arg s "$scope" '$s|@uri')
    local auth_url="https://accounts.google.com/o/oauth2/v2/auth?client_id=${client_id}&redirect_uri=${redirect_uri}&response_type=code&access_type=offline&prompt=consent&scope=${encoded_scope}"

    log_info "Opening authorisation page for profile '$PROFILE'"
    log_info "Choose the Google account or brand account that owns the target channel"

    local chromium_script="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}/setup-chromium.sh"
    if [[ -x "$chromium_script" ]]; then
        "$chromium_script" oauth "--url=$auth_url" "--profile=$PROFILE" >/dev/null 2>&1 || true
    elif command -v xdg-open >/dev/null; then
        xdg-open "$auth_url" >/dev/null 2>&1 || true
    fi

    if [[ -z "${DISPLAY:-}" ]]; then
        echo "$auth_url" >&2
    fi

    log_info "Waiting for the browser callback on $redirect_uri"
    local response
    response=$(python3 - "$port" <<'PY'
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

port = int(sys.argv[1])

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        params = parse_qs(urlparse(self.path).query)
        if "code" in params:
            self.server.code = params["code"][0]
            self.server.error = ""
            body = b"<html><body><h2>VIDCOM authorization complete</h2><p>You can close this tab.</p></body></html>"
        else:
            self.server.code = ""
            self.server.error = params.get("error", ["unknown"])[0]
            body = b"<html><body><h2>VIDCOM authorization failed</h2></body></html>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass

server = HTTPServer(("127.0.0.1", port), Handler)
server.handle_request()
if getattr(server, "error", ""):
    print("ERROR:" + server.error)
elif getattr(server, "code", ""):
    print(server.code)
else:
    print("ERROR:no_authorisation_code")
PY
    )

    if [[ "$response" == ERROR:* ]]; then
        log_error "OAuth authorisation failed: ${response#ERROR:}"
        exit 1
    fi

    local exchange
    exchange=$(curl -fsS -X POST "https://oauth2.googleapis.com/token" \
        --data-urlencode "client_id=$client_id" \
        --data-urlencode "client_secret=$client_secret" \
        --data-urlencode "code=$response" \
        --data-urlencode "redirect_uri=$redirect_uri" \
        --data-urlencode "grant_type=authorization_code")

    local access_token refresh_token expires_in
    access_token=$(jq -er '.access_token' <<<"$exchange")
    refresh_token=$(jq -er '.refresh_token // empty' <<<"$exchange")
    expires_in=$(jq -er '.expires_in' <<<"$exchange")
    if [[ -z "$refresh_token" ]]; then
        log_error "No refresh token returned; revoke existing application access and retry"
        exit 1
    fi

    jq -n \
        --arg access "$access_token" \
        --arg refresh "$refresh_token" \
        --argjson expires "$(($(date +%s) + expires_in))" \
        '{access_token:$access,refresh_token:$refresh,expires_at:$expires,created_at:now|floor}' \
        >"$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
    log_info "OAuth profile saved: $PROFILE"
}

refresh_token() {
    [[ -f "$TOKEN_FILE" ]] || {
        log_error "No token found for '$PROFILE'. Run --setup"; exit 1
    }
    [[ -f "$CREDENTIALS_FILE" ]] || {
        log_error "Client secrets not found"; exit 1
    }

    local client_id client_secret refresh
    client_id=$(jq -er '.installed.client_id // .web.client_id' "$CREDENTIALS_FILE")
    client_secret=$(jq -er '.installed.client_secret // .web.client_secret' "$CREDENTIALS_FILE")
    refresh=$(jq -er '.refresh_token' "$TOKEN_FILE")

    local exchange
    exchange=$(curl -fsS -X POST "https://oauth2.googleapis.com/token" \
        --data-urlencode "client_id=$client_id" \
        --data-urlencode "client_secret=$client_secret" \
        --data-urlencode "refresh_token=$refresh" \
        --data-urlencode "grant_type=refresh_token")

    local access expires_in
    access=$(jq -er '.access_token' <<<"$exchange")
    expires_in=$(jq -er '.expires_in' <<<"$exchange")
    jq --arg access "$access" --argjson expires "$(($(date +%s) + expires_in))" \
        '.access_token=$access | .expires_at=$expires' "$TOKEN_FILE" >"${TOKEN_FILE}.tmp"
    mv "${TOKEN_FILE}.tmp" "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
    echo "$access"
}

get_token() {
    [[ -f "$TOKEN_FILE" ]] || {
        log_error "No token found for '$PROFILE'. Run --setup"; exit 1
    }
    local expires
    expires=$(jq -er '.expires_at // 0' "$TOKEN_FILE")
    if (($(date +%s) > expires - 300)); then
        refresh_token
    else
        jq -er '.access_token' "$TOKEN_FILE"
    fi
}

show_status() {
    echo "YouTube OAuth profile: $PROFILE"
    echo "Config: $PROFILE_DIR"
    if [[ -f "$CREDENTIALS_FILE" ]]; then
        echo "Credentials: configured"
    else
        echo "Credentials: missing"
    fi
    if [[ -f "$TOKEN_FILE" ]]; then
        local expires remaining
        expires=$(jq -r '.expires_at // 0' "$TOKEN_FILE")
        remaining=$((expires - $(date +%s)))
        echo "Token: $([[ $remaining -gt 0 ]] && echo "valid for $((remaining / 60)) minutes" || echo "expired")"
    else
        echo "Token: not configured"
    fi
}

revoke_profile() {
    if [[ -f "$TOKEN_FILE" ]]; then
        local token
        token=$(jq -r '.refresh_token // .access_token' "$TOKEN_FILE")
        curl -fsS -X POST "https://oauth2.googleapis.com/revoke" --data-urlencode "token=$token" >/dev/null || true
        rm -f "$TOKEN_FILE"
    fi
    log_info "Local OAuth profile '$PROFILE' revoked"
}

case "$ACTION" in
    setup) setup_oauth ;;
    status) show_status ;;
    refresh) refresh_token ;;
    revoke) revoke_profile ;;
    get) get_token ;;
esac
