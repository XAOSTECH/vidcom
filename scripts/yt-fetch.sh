#!/bin/bash
# yt-fetch.sh - Discover YouTube content and import owned source media

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
OUTPUT_DIR="${PROJECT_DIR}/output/source"
PROCESSED_DB="${PROJECT_DIR}/models/processed.db"
YOUTUBE_API_BASE="${YOUTUBE_API_BASE:-https://www.googleapis.com}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $*" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

usage() {
    cat <<'EOF'
Usage: yt-fetch.sh [--api-key-file PATH] [--oauth-profile NAME] <command>

Commands:
  list-playlist <playlist_id> [limit]
  find-playlist <name> [limit]
  channel-videos <channel_id> [limit]
  category-videos <category_id|category_name> [limit]
  video-info <video_id>
  import-local <file_or_directory> [output_directory]
  download <video_id> [output_directory] --method yt-dlp
  studio <channel_id> [profile_name]
  status
  reset <video_id>

Discovery requires YOUTUBE_API_KEY or --api-key-file.
Third-party downloading requires the explicit --method yt-dlp opt-in.
Studio mode opens YouTube Studio in the isolated browser profile.
EOF
}

API_KEY="${YOUTUBE_API_KEY:-}"
OAUTH_PROFILE=""
METHOD=""
POSITIONAL=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --api-key-file)
            API_KEY="$(tr -d '[:space:]' <"$2")"
            shift 2
            ;;
        --oauth-profile)
            OAUTH_PROFILE="$2"
            shift 2
            ;;
        --method)
            METHOD="$2"
            shift 2
            ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            POSITIONAL+=("$1")
            shift
            ;;
    esac
done

init_db() {
    mkdir -p "$(dirname "$PROCESSED_DB")"
    if [[ ! -f "$PROCESSED_DB" ]]; then
        printf 'VIDEO_ID|STATUS|PROCESSED_AT|OUTPUT_FILE|UPLOAD_ID\n' >"$PROCESSED_DB"
    fi
}

mark() {
    init_db
    local video_id="$1" status="$2" output_file="${3:-}" upload_id="${4:-}"
    sed -i "/^${video_id}|/d" "$PROCESSED_DB"
    printf '%s|%s|%s|%s|%s\n' "$video_id" "$status" "$(date -Iseconds)" "$output_file" "$upload_id" >>"$PROCESSED_DB"
}

api_key_required() {
    if [[ -z "$API_KEY" ]]; then
        log_error "YOUTUBE_API_KEY or --api-key-file is required for Data API discovery"
        log_info "Create one key in Google Cloud Console for API discovery"
        exit 1
    fi
}

api_get() {
    local url="$1"
    local response
    response=$(curl -fsS --get "$url" --data-urlencode "key=$API_KEY")
    jq -e '.' <<<"$response" >/dev/null
    echo "$response"
}

category_id() {
    case "${1,,}" in
        gaming | games) echo 20 ;;
        entertainment) echo 24 ;;
        people | people-and-blogs) echo 22 ;;
        science | technology) echo 28 ;;
        *) echo "$1" ;;
    esac
}

list_playlist() {
    api_key_required
    local playlist_id="$1" limit="${2:-50}" page_token=""
    local total=0
    while ((total < limit)); do
        local page_size=$((limit - total < 50 ? limit - total : 50))
        local url="${YOUTUBE_API_BASE}/youtube/v3/playlistItems"
        local response
        response=$(curl -fsS --get "$url" \
            --data-urlencode "key=$API_KEY" \
            --data-urlencode "part=snippet,contentDetails" \
            --data-urlencode "playlistId=$playlist_id" \
            --data-urlencode "maxResults=$page_size" \
            ${page_token:+--data-urlencode "pageToken=$page_token"})
        jq -c '.items[] | {videoId:.contentDetails.videoId,title:.snippet.title,publishedAt:.snippet.publishedAt,channelTitle:.snippet.channelTitle}' <<<"$response"
        total=$((total + $(jq '.items | length' <<<"$response")))
        page_token=$(jq -r '.nextPageToken // empty' <<<"$response")
        [[ -n "$page_token" ]] || break
    done
}

find_playlist() {
    api_key_required
    local name="$1" limit="${2:-10}"
    curl -fsS --get "${YOUTUBE_API_BASE}/youtube/v3/search" \
        --data-urlencode "key=$API_KEY" \
        --data-urlencode "part=snippet" \
        --data-urlencode "type=playlist" \
        --data-urlencode "q=$name" \
        --data-urlencode "maxResults=$limit" \
        | jq -c '.items[] | {playlistId:.id.playlistId,title:.snippet.title,channelTitle:.snippet.channelTitle,description:.snippet.description}'
}

channel_videos() {
    api_key_required
    local channel_id="$1" limit="${2:-50}"
    curl -fsS --get "${YOUTUBE_API_BASE}/youtube/v3/search" \
        --data-urlencode "key=$API_KEY" \
        --data-urlencode "part=snippet" \
        --data-urlencode "channelId=$channel_id" \
        --data-urlencode "type=video" \
        --data-urlencode "eventType=completed" \
        --data-urlencode "order=date" \
        --data-urlencode "maxResults=$limit" \
        | jq -c '.items[] | {videoId:.id.videoId,title:.snippet.title,publishedAt:.snippet.publishedAt}'
}

category_videos() {
    api_key_required
    local category="$1" limit="${2:-50}" category_id_value
    category_id_value=$(category_id "$category")
    curl -fsS --get "${YOUTUBE_API_BASE}/youtube/v3/search" \
        --data-urlencode "key=$API_KEY" \
        --data-urlencode "part=snippet" \
        --data-urlencode "type=video" \
        --data-urlencode "videoCategoryId=$category_id_value" \
        --data-urlencode "eventType=completed" \
        --data-urlencode "order=date" \
        --data-urlencode "maxResults=$limit" \
        | jq -c '.items[] | {videoId:.id.videoId,title:.snippet.title,publishedAt:.snippet.publishedAt}'
}

video_info() {
    api_key_required
    curl -fsS --get "${YOUTUBE_API_BASE}/youtube/v3/videos" \
        --data-urlencode "key=$API_KEY" \
        --data-urlencode "part=snippet,contentDetails,status,statistics" \
        --data-urlencode "id=$1" \
        | jq -e '.items[0]'
}

import_local() {
    local input="$1" output_dir="${2:-$OUTPUT_DIR}"
    mkdir -p "$output_dir"
    if [[ -f "$input" ]]; then
        local base="${input##*/}"
        cp -n "$input" "$output_dir/$base"
        mark "${base%.*}" "downloaded" "$output_dir/$base"
        echo "$output_dir/$base"
    elif [[ -d "$input" ]]; then
        local count=0
        while IFS= read -r -d '' file; do
            import_local "$file" "$output_dir"
            ((count++))
        done < <(find "$input" -type f \( -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.mov' -o -iname '*.webm' -o -iname '*.avi' \) -print0 | sort -z)
        log_info "Imported $count local source video(s)"
    else
        log_error "Local source not found: $input"
        return 1
    fi
}

download_video() {
    [[ "${METHOD:-}" == "yt-dlp" ]] || {
        log_error "Refusing implicit third-party download"
        log_error "Use: --method yt-dlp only for your own explicitly authorised videos"
        return 2
    }
    command -v yt-dlp >/dev/null || {
        log_error "yt-dlp is not installed"; return 1
    }
    local video_id="$1" output_dir="${2:-$OUTPUT_DIR}"
    mkdir -p "$output_dir"
    local output_file="$output_dir/$video_id.mp4"
    yt-dlp \
        --format "bv*[height<=1080]+ba/b" \
        --merge-output-format mp4 \
        --no-playlist \
        --output "$output_file" \
        "https://www.youtube.com/watch?v=$video_id"
    if [[ -f "$output_file" ]]; then
        mark "$video_id" "downloaded" "$output_file"
        echo "$output_file"
    else
        mark "$video_id" "error"
        return 1
    fi
}

open_studio() {
    local channel_id="$1" profile="${2:-studio}"
    local url="https://studio.youtube.com"
    [[ -n "$channel_id" && "$channel_id" != "-" ]] && url="https://studio.youtube.com/channel/$channel_id/videos"
    mkdir -p "$PROJECT_DIR/.browser-data-$profile"
    "$SCRIPT_DIR/setup-chromium.sh" oauth "--url=$url" --profile="$profile" 2>/dev/null \
        || log_error "Unable to launch Chromium; run setup-chromium.sh install"
}

show_status() {
    init_db
    echo "Processed video records:"
    cat "$PROCESSED_DB"
}

COMMAND="${POSITIONAL[0]:-}"
set -- "${POSITIONAL[@]:1}"

case "$COMMAND" in
    list-playlist)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        list_playlist "$1" "${2:-50}"
        ;;
    find-playlist)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        find_playlist "$1" "${2:-10}"
        ;;
    channel-videos)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        channel_videos "$1" "${2:-50}"
        ;;
    category-videos)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        category_videos "$1" "${2:-50}"
        ;;
    video-info)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        video_info "$1"
        ;;
    import-local)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        import_local "$1" "${2:-$OUTPUT_DIR}"
        ;;
    download)
        [[ $# -ge 1 ]] || {
            usage; exit 1
        }
        download_video "$1" "${2:-$OUTPUT_DIR}"
        ;;
    studio) open_studio "${1:-}" "${2:-studio}" ;;
    status) show_status ;;
    reset)
        init_db
        sed -i "/^${1:-}/d" "$PROCESSED_DB"
        ;;
    "" | --help | -h) usage ;;
    *)
        log_error "Unknown command: $COMMAND"
        usage; exit 1
        ;;
esac
