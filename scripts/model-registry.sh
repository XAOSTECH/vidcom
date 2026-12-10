#!/bin/bash
# model-registry.sh - Select and register YOLO model weights

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
REGISTRY="${VIDCOM_MODEL_REGISTRY:-$PROJECT_DIR/models/registry.json}"

usage() {
    cat <<'EOF'
Usage: model-registry.sh <command> [options]

Commands:
  list
  resolve <game>
  get <name>
  set-default <name>
  set-game-default <game> <name>
  register <name> --path PATH --base NAME --game NAME [--game NAME...]
EOF
}

jq -e '.' "$REGISTRY" >/dev/null

COMMAND="${1:-}"
shift || true

case "$COMMAND" in
    list)
        jq -r '.models | to_entries[] | [.key,.value.path,(.value.games|join(","))] | @tsv' "$REGISTRY"
        ;;
    resolve)
        GAME="${1:-}"
        [[ -n "$GAME" ]] || {
            usage >&2; exit 1
        }
        MATCH=$(jq -r --arg game "$GAME" '.game_defaults[$game] // ""' "$REGISTRY")
        if [[ -n "$MATCH" ]]; then
            GAME_MATCH=$(jq -r --arg name "$MATCH" --arg game "$GAME" \
                '.models[$name].games // [] | index($game) // ""' "$REGISTRY")
            [[ -n "$GAME_MATCH" ]] || MATCH=""
        fi
        if [[ -z "$MATCH" ]]; then
            MATCH=$(jq -r --arg game "$GAME" '.models | to_entries[] | select(.value.games | index($game)) | .key' "$REGISTRY" | head -1)
        fi
        if [[ -n "$MATCH" ]]; then
            jq -r --arg name "$MATCH" '.models[$name].path' "$REGISTRY"
        else
            jq -r '.models[.default].path' "$REGISTRY"
        fi
        ;;
    get)
        NAME="${1:-}"
        jq -e --arg name "$NAME" '.models[$name] // empty' "$REGISTRY" \
            | jq -r '.path // empty'
        ;;
    set-default)
        NAME="${1:-}"
        jq -e --arg name "$NAME" '.models[$name] // empty' "$REGISTRY" >/dev/null \
            || {
                echo "Unknown model: $NAME" >&2; exit 1
            }
        tmp=$(mktemp)
        jq --arg name "$NAME" '.default=$name' "$REGISTRY" >"$tmp"
        mv "$tmp" "$REGISTRY"
        ;;
    set-game-default)
        GAME="${1:-}"
        NAME="${2:-}"
        [[ -n "$GAME" && -n "$NAME" ]] || {
            echo "set-game-default requires a game and model name" >&2; exit 1
        }
        jq -e --arg name "$NAME" '.models[$name] // empty' "$REGISTRY" >/dev/null \
            || {
                echo "Unknown model: $NAME" >&2; exit 1
            }
        jq -e --arg game "$GAME" --arg name "$NAME" \
            '.models[$name].games | index($game)' "$REGISTRY" >/dev/null \
            || {
                echo "Model '$NAME' is not registered for '$GAME'" >&2; exit 1
            }
        tmp=$(mktemp)
        jq --arg game "$GAME" --arg name "$NAME" \
            '.game_defaults[$game]=$name' "$REGISTRY" >"$tmp"
        mv "$tmp" "$REGISTRY"
        ;;
    register)
        NAME="${1:-}"
        shift || true
        PATH=""
        BASE="yolo26n"
        GAMES=()
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --path)
                    PATH="$2"; shift 2
                    ;;
                --base)
                    BASE="$2"; shift 2
                    ;;
                --game)
                    GAMES+=("$2"); shift 2
                    ;;
                *)
                    echo "Unknown option: $1" >&2; exit 1
                    ;;
            esac
        done
        [[ -n "$NAME" && -n "$PATH" ]] || {
            echo "register requires a name and --path" >&2; exit 1
        }
        tmp=$(mktemp)
        jq --arg name "$NAME" --arg path "$PATH" --arg base "$BASE" \
            --argjson games "$(jq -cn '$ARGS.positional' --args "${GAMES[@]}")" \
            '.models[$name]={kind:"onnx",path:$path,base:$base,games:$games}' "$REGISTRY" >"$tmp"
        mv "$tmp" "$REGISTRY"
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
