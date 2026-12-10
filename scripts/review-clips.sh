#!/bin/bash
# review-clips.sh - Manage clip confirmation and model-training feedback

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
DB="${VIDCOM_REVIEW_DB:-$PROJECT_DIR/models/reviews.db}"
DATASET="${VIDCOM_REVIEW_DATASET:-$PROJECT_DIR/datasets/review}"

usage() {
    cat <<'EOF'
Usage: review-clips.sh <command> [options]

Commands:
  init
  add --source FILE --clip FILE --game NAME --category NAME --confidence N [--model PATH] [--source-start SECONDS] [--source-end SECONDS] [--event NAME]
  list [pending|confirmed|rejected]
  confirm <id> [notes]
  reject <id> [notes]
  export [confirmed|pending|rejected|all]
  status
EOF
}

command -v sqlite3 >/dev/null || {
    echo "sqlite3 is required" >&2; exit 1
}
mkdir -p "$(dirname "$DB")"

init_db() {
    sqlite3 "$DB" <<'SQL'
CREATE TABLE IF NOT EXISTS clips (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    source_file TEXT NOT NULL,
    clip_file TEXT NOT NULL,
    game TEXT NOT NULL,
    category TEXT NOT NULL,
    confidence REAL NOT NULL,
    model_path TEXT NOT NULL DEFAULT '',
    source_start REAL,
    source_end REAL,
    event_type TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK(status IN ('pending','confirmed','rejected')),
    notes TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS clips_status ON clips(status);
SQL
}

init_db

migrate_db() {
    local column
    for column in \
        "source_start REAL" \
        "source_end REAL" \
        "event_type TEXT NOT NULL DEFAULT ''"
    do
        local name="${column%% *}"
        if ! sqlite3 "$DB" "PRAGMA table_info(clips);" | awk -F'|' -v name="$name" '$2 == name { found=1 } END { exit !found }'; then
            sqlite3 "$DB" "ALTER TABLE clips ADD COLUMN $column;"
        fi
    done
}

migrate_db

sql_quote() {
    printf "'%s'" "${1//\'/\'\'}"
}

COMMAND="${1:-}"
shift || true

case "$COMMAND" in
    init)
        echo "Review database: $DB"
        ;;
    add)
        SOURCE=""
        CLIP=""
        GAME=""
        CATEGORY=""
        CONFIDENCE=""
        MODEL=""
        SOURCE_START=""
        SOURCE_END=""
        EVENT_TYPE=""
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --source)
                    SOURCE="$2"; shift 2
                    ;;
                --clip)
                    CLIP="$2"; shift 2
                    ;;
                --game)
                    GAME="$2"; shift 2
                    ;;
                --category)
                    CATEGORY="$2"; shift 2
                    ;;
                --confidence)
                    CONFIDENCE="$2"; shift 2
                    ;;
                --model)
                    MODEL="$2"; shift 2
                    ;;
                --source-start)
                    SOURCE_START="$2"; shift 2
                    ;;
                --source-end)
                    SOURCE_END="$2"; shift 2
                    ;;
                --event)
                    EVENT_TYPE="$2"; shift 2
                    ;;
                *)
                    echo "Unknown option: $1" >&2; exit 1
                    ;;
            esac
        done
        [[ -n "$SOURCE" && -n "$CLIP" && -n "$GAME" && -n "$CATEGORY" && -n "$CONFIDENCE" ]] || {
            echo "add requires --source, --clip, --game, --category and --confidence" >&2
            exit 1
        }
        SOURCE_SQL=$(sql_quote "$SOURCE")
        CLIP_SQL=$(sql_quote "$CLIP")
        GAME_SQL=$(sql_quote "$GAME")
        CATEGORY_SQL=$(sql_quote "$CATEGORY")
        MODEL_SQL=$(sql_quote "$MODEL")
        EVENT_TYPE_SQL=$(sql_quote "$EVENT_TYPE")
        SOURCE_START_SQL="${SOURCE_START:-NULL}"
        SOURCE_END_SQL="${SOURCE_END:-NULL}"
        sqlite3 "$DB" "INSERT INTO clips(source_file,clip_file,game,category,confidence,model_path,source_start,source_end,event_type) VALUES ($SOURCE_SQL,$CLIP_SQL,$GAME_SQL,$CATEGORY_SQL,$CONFIDENCE,$MODEL_SQL,$SOURCE_START_SQL,$SOURCE_END_SQL,$EVENT_TYPE_SQL);"
        sqlite3 "$DB" "SELECT id FROM clips ORDER BY id DESC LIMIT 1;"
        ;;
    list)
        STATUS="${1:-all}"
        if [[ "$STATUS" == "all" ]]; then
            sqlite3 -header -column "$DB" "SELECT id,game,category,event_type,source_start,source_end,confidence,status,clip_file,notes FROM clips ORDER BY id;"
        else
            sqlite3 -header -column "$DB" "SELECT id,game,category,event_type,source_start,source_end,confidence,status,clip_file,notes FROM clips WHERE status='$STATUS' ORDER BY id;"
        fi
        ;;
    confirm | reject)
        ID="${1:-}"
        shift || true
        NOTES="${*:-}"
        [[ "$ID" =~ ^[0-9]+$ ]] || {
            echo "A numeric clip ID is required" >&2; exit 1
        }
        STATUS="confirmed"
        [[ "$COMMAND" == "reject" ]] && STATUS="rejected"
        NOTES_SQL=$(sql_quote "$NOTES")
        sqlite3 "$DB" "UPDATE clips SET status='$STATUS',notes=$NOTES_SQL,updated_at=CURRENT_TIMESTAMP WHERE id=$ID;"
        sqlite3 -header -column "$DB" "SELECT * FROM clips WHERE id=$ID;"
        ;;
    export)
        STATUS="${1:-confirmed}"
        mkdir -p "$DATASET"
        local_json="$DATASET/review-${STATUS}.jsonl"
        WHERE=""
        [[ "$STATUS" == "all" ]] || WHERE="WHERE status='$STATUS'"
        sqlite3 -separator '|' "$DB" "SELECT id,source_file,clip_file,game,category,confidence,model_path,COALESCE(source_start,''),COALESCE(source_end,''),event_type,status,notes FROM clips $WHERE ORDER BY id;" \
            | while IFS='|' read -r id source clip game category confidence model source_start source_end event status notes; do
                jq -nc \
                    --argjson id "$id" \
                    --arg source "$source" \
                    --arg clip "$clip" \
                    --arg game "$game" \
                    --arg category "$category" \
                    --argjson confidence "$confidence" \
                    --arg model "$model" \
                    --arg source_start "$source_start" \
                    --arg source_end "$source_end" \
                    --arg event "$event" \
                    --arg status "$status" \
                    --arg notes "$notes" \
                    '{id:$id,source_file:$source,clip_file:$clip,game:$game,category:$category,confidence:$confidence,model_path:$model,source_start:(if $source_start == "" then null else ($source_start|tonumber) end),source_end:(if $source_end == "" then null else ($source_end|tonumber) end),event_type:$event,status:$status,notes:$notes}'
            done >"$local_json"
        echo "$local_json"
        ;;
    status)
        sqlite3 -header -column "$DB" \
            "SELECT status,count(*) AS count FROM clips GROUP BY status ORDER BY status;"
        ;;
    "" | --help | -h | help)
        usage
        ;;
    *)
        echo "Unknown command: $COMMAND" >&2
        usage
        exit 1
        ;;
esac
