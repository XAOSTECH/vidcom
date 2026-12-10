#!/bin/bash
# encode-short.sh - Encode a segment as vertical and/or horizontal short-form video

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: encode-short.sh <input> <output_base> <start> <duration> [options]

Options:
  --format vertical|horizontal|both  Output format (default: vertical)
  --quality N                        NVENC CQ / x264 CRF (default: 20)
  --preset P                         NVENC preset p1-p7 (default: p4)
  --focus centre|top|bottom|left|right
  --no-audio
  --cpu
EOF
}

[[ $# -ge 4 ]] || {
    usage; exit 1
}

INPUT="$1"
OUTPUT="$2"
START="$3"
DURATION="$4"
shift 4

FORMAT="vertical"
CQ=20
PRESET="p4"
FOCUS="centre"
NO_AUDIO=false
USE_CPU=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --format)
            FORMAT="$2"; shift 2
            ;;
        --quality)
            CQ="$2"; shift 2
            ;;
        --preset)
            PRESET="$2"; shift 2
            ;;
        --focus)
            FOCUS="$2"; shift 2
            ;;
        --no-audio)
            NO_AUDIO=true; shift
            ;;
        --cpu)
            USE_CPU=true; shift
            ;;
        --help | -h)
            usage; exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2; exit 1
            ;;
    esac
done

[[ -f "$INPUT" ]] || {
    echo "Input file not found: $INPUT" >&2; exit 1
}
case "$FORMAT" in vertical | horizontal | both) ;; *)
    echo "Invalid format: $FORMAT" >&2; exit 1
    ;;
esac
case "$FOCUS" in centre | top | bottom | left | right) ;; *)
    echo "Invalid focus: $FOCUS" >&2; exit 1
    ;;
esac

if [[ "$DURATION" =~ ^[0-9]+([.][0-9]+)?$ ]] \
    && awk -v duration="$DURATION" 'BEGIN { exit !(duration > 60) }'; then
    echo "[WARN] Truncating Shorts segment to 60 seconds" >&2
    DURATION=60
fi

PROBE=$(ffprobe -v error -select_streams v:0 \
    -show_entries stream=width,height -of json "$INPUT")
IN_W=$(jq -r '.streams[0].width' <<<"$PROBE")
IN_H=$(jq -r '.streams[0].height' <<<"$PROBE")

NVENC_AVAILABLE=false
if [[ "$USE_CPU" != true ]] && ffmpeg -hide_banner -encoders 2>/dev/null | grep -q h264_nvenc; then
    NVENC_AVAILABLE=true
fi

encode_one() {
    local format="$1"
    local output="$2"
    local target_w target_h target_ratio crop_w crop_h crop_x crop_y
    if [[ "$format" == "vertical" ]]; then
        target_w=1080
        target_h=1920
        target_ratio=0.5625
    else
        target_w=1920
        target_h=1080
        target_ratio=1.777778
    fi

    local input_ratio
    input_ratio=$(awk -v w="$IN_W" -v h="$IN_H" 'BEGIN { printf "%.6f", w/h }')

    if awk -v i="$input_ratio" -v t="$target_ratio" 'BEGIN { exit !(i > t) }'; then
        crop_h=$IN_H
        crop_w=$(awk -v h="$IN_H" -v t="$target_ratio" 'BEGIN { printf "%.0f", h*t }')
        crop_w=$((crop_w / 2 * 2))
        case "$FOCUS" in
            left) crop_x=0 ;;
            right) crop_x=$((IN_W - crop_w)) ;;
            *) crop_x=$(((IN_W - crop_w) / 2)) ;;
        esac
        crop_y=0
    else
        crop_w=$IN_W
        crop_h=$(awk -v w="$IN_W" -v t="$target_ratio" 'BEGIN { printf "%.0f", w/t }')
        crop_h=$((crop_h / 2 * 2))
        case "$FOCUS" in
            top) crop_y=0 ;;
            bottom) crop_y=$((IN_H - crop_h)) ;;
            *) crop_y=$(((IN_H - crop_h) / 2)) ;;
        esac
        crop_x=0
    fi

    crop_x=$((crop_x / 2 * 2))
    crop_y=$((crop_y / 2 * 2))
    local vf="crop=${crop_w}:${crop_h}:${crop_x}:${crop_y},scale=${target_w}:${target_h}:flags=lanczos"
    local args=(-hide_banner -loglevel warning -stats -ss "$START" -t "$DURATION" -i "$INPUT" -vf "$vf")

    if [[ "$NVENC_AVAILABLE" == true ]]; then
        args+=(-c:v h264_nvenc -preset "$PRESET" -cq "$CQ" -maxrate 12M -bufsize 24M -profile:v high -level:v 4.1 -rc vbr -rc-lookahead 32 -spatial-aq 1 -temporal-aq 1)
    else
        args+=(-c:v libx264 -preset medium -crf "$CQ" -profile:v high -level:v 4.1)
    fi

    if [[ "$NO_AUDIO" == true ]]; then
        args+=(-an)
    else
        args+=(-c:a aac -b:a 128k -ar 44100 -ac 2)
    fi

    args+=(-movflags +faststart -pix_fmt yuv420p -y "$output")
    echo "[encode] $format ${target_w}x${target_h}: $output"
    ffmpeg "${args[@]}"

    if [[ ! -f "$output" ]]; then
        echo "Encoding failed: $output was not created" >&2
        return 1
    fi
}

base="${OUTPUT%.mp4}"
outputs=()
if [[ "$FORMAT" == "both" ]]; then
    encode_one vertical "${base}-vertical.mp4"
    encode_one horizontal "${base}-horizontal.mp4"
    outputs+=("${base}-vertical.mp4" "${base}-horizontal.mp4")
else
    encode_one "$FORMAT" "$OUTPUT"
    outputs+=("$OUTPUT")
fi

for output in "${outputs[@]}"; do
    local_dims=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$output")
    local_size=$(stat -c%s "$output")
    echo "[done] $output (${local_dims}, $(numfmt --to=iec "$local_size"))"
done
