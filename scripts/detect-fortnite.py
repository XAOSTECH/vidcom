#!/usr/bin/env python3
"""
detect-fortnite.py - OCR-based Fortnite elimination detector (the "teacher").

Fortnite has no persistent icon kill-feed like Valorant/CS. Eliminations show
up as transient on-screen text ("Knocked down ...", "You eliminated ...").
This detector samples frames via GPU ffmpeg (NVDEC), crops the elimination
banner region, runs Tesseract OCR, and matches kill keywords.

It does two jobs in a single pass:
  1. DETECT  -> writes output/highlights.json (schema consumed by process-batch.sh)
  2. HARVEST -> saves auto-labelled crops to dataset/fortnite/{kill,nokill}/
               so a fast Crispy-style model can later be trained on real data.

Only ffmpeg + tesseract + numpy/PIL are required (all from build-deps.sh).
"""

import argparse
import io
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageEnhance, ImageFilter


PROJECT_DIR = Path(__file__).resolve().parent.parent


def load_dotenv(path):
    if not path.is_file():
        return
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip().strip("\"").strip("'")
        if key and key not in os.environ:
            os.environ[key] = value


load_dotenv(PROJECT_DIR / ".env")

# Keywords that indicate a Fortnite elimination / knock event.
KILL_KEYWORDS = [
    "ELIMINATED", "KNOCKED", "KNOCKED DOWN", "FINISHED",
    "YOU ELIMINATED", "YOU KNOCKED", "HEADSHOT", "ELIMINATION",
]

# Verbs that separate the eliminator (left) from the victim (right) in the feed.
ELIM_VERBS = ["ELIMINATED", "KNOCKED OUT", "KNOCKED DOWN", "KNOCKED", "FINISHED"]

# Phrases Fortnite shows in the top-middle when the local player gets the kill.
SELF_PHRASES = ["YOU ELIMINATED", "YOU KNOCKED", "YOU FINISHED", "YOU HEADSHOT"]


def normalize_name(name):
    """Lowercase and strip non-alphanumerics for fuzzy player-name matching."""
    return re.sub(r"[^a-z0-9]", "", name.lower())


def is_player_kill(text, player):
    """Return True if the OCR text represents an elimination *by* `player`.

    Handles two cases:
      1. Top-middle self notification: "YOU ELIMINATED ...".
      2. Kill feed line where `player` is the eliminator (left of the verb).
    If `player` is None, any elimination counts.
    """
    if not player:
        return True
    # Case 1: the game's own "you" notification always means the local player.
    if any(p in text for p in SELF_PHRASES):
        return True
    target = normalize_name(player)
    if not target:
        return True
    # Case 2: parse "<eliminator> <verb> <victim>" and match the eliminator side.
    for line in text.splitlines():
        upper = line.upper()
        for verb in ELIM_VERBS:
            idx = upper.find(verb)
            if idx > 0:
                eliminator = normalize_name(line[:idx])
                if target and target in eliminator:
                    return True
    return False


def build_ffmpeg_cmd(video, fps, crop, use_gpu):
    """Build an ffmpeg command that streams cropped grayscale frames as rawvideo."""
    cx, cy, cw, ch = crop
    vf = f"fps={fps},crop={cw}:{ch}:{cx}:{cy},format=gray"
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error"]
    if use_gpu:
        cmd += ["-hwaccel", "cuda"]
    cmd += [
        "-i", video,
        "-vf", vf,
        "-f", "rawvideo",
        "-pix_fmt", "gray",
        "-",
    ]
    return cmd, cw, ch


def probe_dimensions(video):
    """Return (width, height) of the video via ffprobe."""
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0",
         "-show_entries", "stream=width,height", "-of", "csv=p=0:s=x", video],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    w, h = out.split("x")
    return int(w), int(h)


def ocr_image(gray_arr, psm):
    """Run tesseract on a grayscale numpy array, return uppercased recognised text."""
    img = Image.fromarray(gray_arr, mode="L")
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    buf.seek(0)
    proc = subprocess.run(
        ["tesseract", "stdin", "stdout", "--psm", str(psm)],
        input=buf.read(), capture_output=True,
    )
    return proc.stdout.decode("utf-8", "ignore").upper()


def match_keywords(text):
    """Return the matched keyword (highlight subtype) or None."""
    for kw in KILL_KEYWORDS:
        if kw in text:
            return kw
    return None


def match_event_type(text):
    upper = text.upper()
    if "HEADSHOT" in upper:
        return "HEADSHOT"
    if "KNOCK" in upper or "DOWN" in upper:
        return "KNOCKDOWN"
    if "ELIMINATED" in upper or "FINISHED" in upper or "ELIMINATION" in upper:
        return "ELIMINATION"
    return match_keywords(upper)


def main():
    ap = argparse.ArgumentParser(description="Fortnite OCR elimination detector")
    ap.add_argument("video")
    ap.add_argument("--fps", type=float, default=0.1,
        help="Frames per second to sample (default 0.1, i.e., every 10 seconds)")
    ap.add_argument("--output", default="output/highlights.json",
        help="Path to highlights JSON")
    ap.add_argument("--dataset", default="dataset/fortnite",
        help="Directory to harvest labelled crops into")
    ap.add_argument("--no-harvest", action="store_true",
        help="Disable saving training crops")
    ap.add_argument("--cooldown", type=float, default=6.0,
        help="Seconds to merge consecutive hits into one event")
    ap.add_argument("--psm", type=int, default=11,
        help="Tesseract page segmentation mode (11=sparse text)")
    ap.add_argument("--bright-thresh", type=int, default=200,
        help="Pixel value considered 'text' for the pre-filter")
    ap.add_argument("--bright-min", type=int, default=40,
        help="Min bright pixels in crop before OCR is attempted")
    ap.add_argument("--nokill-sample", type=int, default=200,
        help="Harvest 1 in N non-kill frames as negatives")
    ap.add_argument("--train-size", type=int, default=100,
        help="Square size of harvested crops (NxN grayscale)")
    ap.add_argument("--no-gpu", action="store_true", help="Disable NVDEC")
    # Restrict highlights to a specific player's own eliminations.
    # --player and --username are interchangeable aliases.
    ap.add_argument("--player", "--username", dest="player",
        default=os.environ.get("PLAYER_CHARACTER_NAME"),
        help="Only keep eliminations performed by this player "
             "(matches the kill-feed eliminator or the "
             "top-middle 'YOU ELIMINATED' notification)")
    # Elimination banner region as fractions of frame (x, y, w, h).
    ap.add_argument("--region",
        default=os.environ.get("FORTNITE_BANNER_REGION", "0.25,0.40,0.50,0.22"),
        help="Crop region x,y,w,h as frame fractions")
    ap.add_argument("--continue", dest="resume", action="store_true",
        help="Resume from last saved progress if available")
    ap.add_argument("--progress-every", type=int, default=500,
        help="Print progress every N sampled frames")
    ap.add_argument("--stable-samples", type=int, default=2,
        help="Require this many stable increments before a candidate is emitted")
    ap.add_argument("--validate-window", type=float, default=12.0,
        help="Seconds around a candidate to OCR the elimination banner")
    args = ap.parse_args()

    progress_file = args.output + '.progress'
    start_frame = 0
    if args.resume and os.path.exists(progress_file):
        with open(progress_file) as pf:
            try:
                start_frame = int(pf.read().strip())
            except Exception:
                start_frame = 0
    elif not args.resume and os.path.exists(progress_file):
        os.remove(progress_file)

    region_conf = os.path.join(os.path.dirname(__file__), '../config/killcounter_region.conf')
    kill_crop = None
    if os.path.exists(region_conf):
        with open(region_conf) as f:
            lines = f.readlines()
        vals = {}
        for line in lines:
            if '=' in line:
                k, v = line.strip().split('=')
                vals[k.strip()] = int(v.strip())
        kill_crop = (vals['CROP_X'], vals['CROP_Y'], vals['CROP_WIDTH'], vals['CROP_HEIGHT'])

    def ocr_killcounter(frame):
        nonlocal ocr_calls
        if int(np.count_nonzero(frame >= args.bright_thresh)) < args.bright_min:
            return None
        ocr_calls += 1
        pil = Image.fromarray(frame, mode="L").resize((80,80), Image.LANCZOS).filter(ImageFilter.SHARPEN)
        pil = ImageEnhance.Contrast(pil).enhance(2.0)
        buf = io.BytesIO()
        pil.save(buf, format="PNG")
        buf.seek(0)
        proc = subprocess.run([
            "tesseract", "stdin", "stdout", "--psm", "6", "-c", "tessedit_char_whitelist=0123456789"
        ], input=buf.read(), capture_output=True, timeout=5)
        out = proc.stdout.decode("utf-8", "ignore").strip()
        return int(out) if out.isdigit() else None

    def banner_has_elimination(video, timestamp, region):
        fx, fy, fw, fh = (float(v) for v in region.split(","))
        cx, cy = int(fx * vw) & ~1, int(fy * vh) & ~1
        cw, ch = int(fw * vw) & ~1, int(fh * vh) & ~1
        start = max(0.0, timestamp - args.validate_window)
        duration = args.validate_window * 2
        cmd = [
            "ffmpeg", "-hide_banner", "-loglevel", "error",
            "-ss", f"{start:.3f}", "-t", f"{duration:.3f}",
        ]
        if not args.no_gpu:
            cmd += ["-hwaccel", "cuda"]
        cmd += [
            "-i", video,
            "-vf", f"fps=2,crop={cw}:{ch}:{cx}:{cy},format=gray",
            "-f", "rawvideo", "-pix_fmt", "gray", "-",
        ]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
        frame_bytes = cw * ch
        matches = 0
        while True:
            raw = proc.stdout.read(frame_bytes)
            if len(raw) < frame_bytes:
                break
            gray = np.frombuffer(raw, dtype=np.uint8).reshape(ch, cw)
            if int(np.count_nonzero(gray >= args.bright_thresh)) < args.bright_min:
                continue
            text = ocr_image(gray, args.psm)
            if match_keywords(text):
                matches += 1
                if matches >= 2:
                    proc.terminate()
                    break
        proc.wait()
        return matches >= 2

    vw, vh = probe_dimensions(args.video)
    if kill_crop is not None:
        base_w, base_h = 1280, 720
        kx, ky, kw, kh = kill_crop
        kx = int(kx * vw / base_w) & ~1
        ky = int(ky * vh / base_h) & ~1
        kw = max(20, int(kw * vw / base_w) & ~1)
        kh = max(20, int(kh * vh / base_h) & ~1)
        kx = min(kx, max(0, vw - kw))
        ky = min(ky, max(0, vh - kh))
        crop = (kx, ky, kw, kh)
    else:
        fx, fy, fw, fh = (float(v) for v in args.region.split(","))
        cx, cy = int(fx * vw) & ~1, int(fy * vh) & ~1
        cw, ch = int(fw * vw) & ~1, int(fh * vh) & ~1
        crop = (cx, cy, cw, ch)

    fx, fy, fw, fh = (float(v) for v in args.region.split(","))
    banner_x = int(fx * vw) & ~1
    banner_y = int(fy * vh) & ~1
    banner_w = int(fw * vw) & ~1
    banner_h = int(fh * vh) & ~1
    banner_x = min(banner_x, max(0, vw - banner_w))
    banner_y = min(banner_y, max(0, vh - banner_h))
    banner_crop = (banner_x, banner_y, banner_w, banner_h)

    print(f"[fortnite] Video {vw}x{vh}, killcounter/scan crop "
          f"{crop[2]}x{crop[3]}+{crop[0]}+{crop[1]} @ {args.fps}fps")
    if args.player:
        print(f"[fortnite] Filtering to eliminations by player: {args.player}")

    if not args.no_harvest:
        os.makedirs(os.path.join(args.dataset, "kill"), exist_ok=True)
        os.makedirs(os.path.join(args.dataset, "nokill"), exist_ok=True)
        for event_name in ("knockdown", "headshot", "elimination"):
            os.makedirs(os.path.join(args.dataset, event_name), exist_ok=True)

    cmd, cw, ch = build_ffmpeg_cmd(args.video, args.fps, crop, not args.no_gpu)
    frame_bytes = cw * ch
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)

    banner_cmd, banner_cw, banner_ch = build_ffmpeg_cmd(
        args.video,
        args.fps,
        banner_crop,
        not args.no_gpu,
    )
    banner_proc = subprocess.Popen(banner_cmd, stdout=subprocess.PIPE)
    banner_frame_bytes = banner_cw * banner_ch

    events = []           # list of (timestamp, keyword) raw hits
    pending = None
    stable_samples = 0
    last_timestamp = None
    frame_idx = 0
    ocr_calls = 0
    prev_killcount = None
    harvested_kill = 0
    harvested_nokill = 0
    banner_pending = None
    banner_stable = 0
    t0 = time.time()

    while True:
        raw = proc.stdout.read(frame_bytes)
        if len(raw) < frame_bytes:
            break
        banner_raw = banner_proc.stdout.read(banner_frame_bytes)
        banner_gray = None
        if len(banner_raw) >= banner_frame_bytes:
            banner_gray = np.frombuffer(
                banner_raw,
                dtype=np.uint8,
            ).reshape(banner_ch, banner_cw)
        ts = frame_idx / args.fps
        # Skip frames before start_frame (for resume)
        if frame_idx < start_frame:
            frame_idx += 1
            continue
        frame_idx += 1
        gray = np.frombuffer(raw, dtype=np.uint8).reshape(ch, cw)

        # OCR kill counter
        killcount = None
        if kill_crop is not None:
            try:
                killcount = ocr_killcounter(gray)
            except Exception:
                killcount = None

        if killcount is not None and prev_killcount is not None and 0 < killcount <= 99:
            if killcount > prev_killcount:
                if pending == killcount:
                    stable_samples += 1
                else:
                    pending = killcount
                    stable_samples = 1
                last_timestamp = ts

                if stable_samples >= args.stable_samples:
                    # Banner evidence rejects repeated/compression OCR false positives.
                    if banner_has_elimination(args.video, ts, args.region):
                        events.append((ts, f"KILLCOUNT_{killcount}"))
                    pending = None
                    stable_samples = 0
            elif pending is not None and killcount == pending:
                stable_samples += 1
                last_timestamp = ts
                if stable_samples >= args.stable_samples:
                    if banner_has_elimination(args.video, ts, args.region):
                        events.append((ts, f"KILLCOUNT_{killcount}"))
                    pending = None
                    stable_samples = 0
            elif killcount <= prev_killcount:
                pending = None
                stable_samples = 0
        prev_killcount = killcount if killcount is not None else prev_killcount

        banner_match = None
        if banner_gray is not None:
            bright_pixels = int(np.count_nonzero(banner_gray >= args.bright_thresh))
            if bright_pixels >= args.bright_min:
                ocr_calls += 1
                banner_text = ocr_image(banner_gray, args.psm)
                matched_event = match_event_type(banner_text)
                if matched_event and (not args.player or is_player_kill(banner_text, args.player)):
                    banner_match = matched_event
                    if banner_pending == banner_match:
                        banner_stable += 1
                    else:
                        banner_pending = banner_match
                        banner_stable = 1
                    if banner_stable >= args.stable_samples:
                        events.append((ts, banner_match))
                        banner_pending = None
                        banner_stable = 0

                    if not args.no_harvest:
                        event_dir = banner_match.lower().replace(" ", "_")
                        image = Image.fromarray(banner_gray, mode="L").resize(
                            (args.train_size, args.train_size),
                            Image.LANCZOS,
                        )
                        image.save(os.path.join(
                            args.dataset,
                            event_dir,
                            f"banner_{frame_idx:09d}.png",
                        ))
                        image.save(os.path.join(
                            args.dataset,
                            "kill",
                            f"banner_{frame_idx:09d}.png",
                        ))
                        harvested_kill += 1
                else:
                    banner_pending = None
                    banner_stable = 0
                    if not args.no_harvest and frame_idx % args.nokill_sample == 0:
                        image = Image.fromarray(banner_gray, mode="L").resize(
                            (args.train_size, args.train_size),
                            Image.LANCZOS,
                        )
                        image.save(os.path.join(
                            args.dataset,
                            "nokill",
                            f"banner_{frame_idx:09d}.png",
                        ))
                        harvested_nokill += 1

        # Save progress every 500 frames
        if frame_idx % args.progress_every == 0:
            with open(progress_file, 'w') as pf:
                pf.write(str(frame_idx))
            elapsed = time.time() - t0
            print(f"\r[fortnite] {frame_idx} frames "
                  f"({ts:.0f}s video), {len(events)} hits, "
                  f"{ocr_calls} OCR calls, {elapsed:.0f}s elapsed",
                  end="", flush=True)

    # Remove progress file on completion
    if os.path.exists(progress_file):
        os.remove(progress_file)

    proc.wait()
    banner_proc.wait()
    print()

    # Merge raw hits within cooldown into segments.
    events.sort(key=lambda e: e[0])
    segments = []
    for ts, kw in events:
        if segments and ts - segments[-1]["_last"] <= args.cooldown:
            seg = segments[-1]
            seg["end"] = ts
            seg["_last"] = ts
            seg["detections"] += 1
        else:
            segments.append({
                "type": kw.replace(" ", "_"),
                "start": ts,
                "end": ts,
                "confidence": 0.95,
                "detections": 1,
                "_last": ts,
            })
    for seg in segments:
        seg.pop("_last", None)

    os.makedirs(os.path.dirname(args.output) or ".", exist_ok=True)
    with open(args.output, "w") as f:
        json.dump({
            "video": args.video,
            "game": "fortnite",
            "method": "ocr",
            "segments": segments,
        }, f, indent=2)

    print(f"[fortnite] Done: {len(segments)} elimination events "
          f"from {frame_idx} frames ({ocr_calls} OCR calls)")
    print(f"[fortnite] Harvested {harvested_kill} kill / "
          f"{harvested_nokill} nokill crops -> {args.dataset}")
    print(f"[fortnite] Wrote {args.output}")


if __name__ == "__main__":
    main()
