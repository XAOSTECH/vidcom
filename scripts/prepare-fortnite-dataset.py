#!/usr/bin/env python3

import argparse
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import tempfile
from pathlib import Path


PROJECT_DIR = Path(__file__).resolve().parent.parent
CLASS_NAMES = ["knockdown", "headshot", "elimination"]


def parse_roi(value):
    parts = [float(part.strip()) for part in value.split(",")]
    if len(parts) != 4 or any(part < 0 or part > 1 for part in parts):
        raise argparse.ArgumentTypeError("ROI must be x,y,w,h with values from 0 to 1")
    x, y, w, h = parts
    if w <= 0 or h <= 0 or x + w > 1 or y + h > 1:
        raise argparse.ArgumentTypeError("ROI must fit inside the source frame")
    return parts


def event_class(event_type, category):
    text = f"{event_type or ''} {category or ''}".lower()
    if "headshot" in text or "head shot" in text:
        return "headshot"
    if any(word in text for word in ("knock", "down", "doubledown")):
        return "knockdown"
    return "elimination"


def probe_duration(video):
    result = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            str(video),
        ],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        return None
    try:
        return float(result.stdout.strip())
    except ValueError:
        return None


def extract_frames(video, start, end, fps, temp_dir):
    pattern = str(temp_dir / "frame_%06d.jpg")
    duration = max(0.05, end - start)
    command = [
        "ffmpeg",
        "-y",
        "-hide_banner",
        "-loglevel",
        "error",
        "-ss",
        f"{start:.3f}",
        "-i",
        str(video),
        "-t",
        f"{duration:.3f}",
        "-vf",
        f"fps={fps}",
        "-q:v",
        "2",
        pattern,
    ]
    result = subprocess.run(command)
    if result.returncode != 0:
        return []
    return sorted(temp_dir.glob("frame_*.jpg"))


def extract_audio(video, start, end, output_path):
    duration = max(0.05, end - start)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-hide_banner",
            "-loglevel",
            "error",
            "-ss",
            f"{start:.3f}",
            "-i",
            str(video),
            "-t",
            f"{duration:.3f}",
            "-vn",
            "-ac",
            "1",
            "-ar",
            "16000",
            "-c:a",
            "pcm_s16le",
            str(output_path),
        ]
    )
    return result.returncode == 0


def record_window(record):
    source_file = record["source_file"]
    clip_file = record["clip_file"]
    source_start = record["source_start"]
    source_end = record["source_end"]

    if source_file and Path(source_file).is_file():
        video = Path(source_file)
        if source_start is not None and source_end is not None:
            return video, float(source_start), float(source_end)

    if clip_file and Path(clip_file).is_file():
        clip_duration = probe_duration(Path(clip_file))
        if clip_duration is not None:
            return Path(clip_file), 0.0, clip_duration

    if source_file and Path(source_file).is_file():
        duration = probe_duration(Path(source_file))
        if duration is not None:
            return Path(source_file), 0.0, min(duration, 55.0)

    return None


def split_name(record_id, frame_number, train_fraction, seed):
    key = f"{seed}:{record_id}:{frame_number}"
    value = int(hashlib.sha1(key.encode("utf-8")).hexdigest()[:8], 16)
    return "train" if (value % 10000) / 10000.0 < train_fraction else "val"


def main():
    parser = argparse.ArgumentParser(
        description="Prepare a local Fortnite YOLO event dataset from review decisions"
    )
    parser.add_argument("--db", default=str(PROJECT_DIR / "models/reviews.db"))
    parser.add_argument("--dataset", default=str(PROJECT_DIR / "datasets/fortnite-events"))
    parser.add_argument("--status", choices=("confirmed", "rejected", "all"), default="confirmed")
    parser.add_argument("--fps", type=float, default=2.0)
    parser.add_argument("--padding", type=float, default=2.0)
    parser.add_argument("--roi", default=os.environ.get("FORTNITE_EVENT_ROI", "0.25,0.40,0.50,0.22"))
    parser.add_argument("--full-frame", action="store_true")
    parser.add_argument("--no-audio", action="store_true")
    parser.add_argument("--train-split", type=float, default=0.8)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--max-frames-per-record", type=int, default=100)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if args.fps <= 0:
        parser.error("--fps must be greater than zero")
    if not 0.0 < args.train_split < 1.0:
        parser.error("--train-split must be between zero and one")

    roi = parse_roi(args.roi)
    db_path = Path(args.db)
    dataset = Path(args.dataset)

    if not db_path.is_file():
        parser.error(f"Review database not found: {db_path}")

    connection = sqlite3.connect(db_path)
    connection.row_factory = sqlite3.Row
    columns = {row["name"] for row in connection.execute("PRAGMA table_info(clips)").fetchall()}
    select_columns = [
        "id",
        "source_file",
        "clip_file",
        "game",
        "category",
        "confidence",
        "model_path",
        "status",
        "notes",
    ]
    if "source_start" in columns:
        select_columns.append("source_start")
    else:
        select_columns.append("NULL AS source_start")
    if "source_end" in columns:
        select_columns.append("source_end")
    else:
        select_columns.append("NULL AS source_end")
    if "event_type" in columns:
        select_columns.append("event_type")
    else:
        select_columns.append("'' AS event_type")

    where = ""
    parameters = ()
    if args.status != "all":
        where = " WHERE status = ?"
        parameters = (args.status,)
    query = f"SELECT {', '.join(select_columns)} FROM clips{where} ORDER BY id"
    records = [dict(row) for row in connection.execute(query, parameters).fetchall()]
    connection.close()

    summaries = []
    exported_frames = 0
    exported_audio = 0

    for record in records:
        if record["game"] != "fortnite":
            continue
        if record["status"] not in ("confirmed", "rejected"):
            continue

        window = record_window(record)
        if window is None:
            summaries.append(
                {
                    "id": record["id"],
                    "status": record["status"],
                    "skipped": "source media not found",
                }
            )
            continue

        video, start, end = window
        duration = probe_duration(video)
        if duration is not None:
            start = max(0.0, start - args.padding)
            end = min(duration, end + args.padding)
        if end <= start:
            summaries.append(
                {
                    "id": record["id"],
                    "status": record["status"],
                    "skipped": "empty time window",
                }
            )
            continue

        class_name = event_class(record["event_type"], record["category"])
        summaries.append(
            {
                "id": record["id"],
                "status": record["status"],
                "event": class_name,
                "video": str(video),
                "start": round(start, 3),
                "end": round(end, 3),
            }
        )

        if args.dry_run:
            continue

        for split in ("train", "val"):
            (dataset / "images" / split).mkdir(parents=True, exist_ok=True)
            (dataset / "labels" / split).mkdir(parents=True, exist_ok=True)

        with tempfile.TemporaryDirectory(prefix="fortnite-events-") as temp_name:
            temp_dir = Path(temp_name)
            frames = extract_frames(video, start, end, args.fps, temp_dir)
            if len(frames) > args.max_frames_per_record:
                step = max(1, len(frames) / args.max_frames_per_record)
                frames = [frames[min(len(frames) - 1, int(index * step))] for index in range(args.max_frames_per_record)]

            for frame_number, frame in enumerate(frames):
                split = split_name(record["id"], frame_number, args.train_split, args.seed)
                stem = f"fortnite_{record['id']:06d}_{frame_number:06d}"
                image_path = dataset / "images" / split / f"{stem}.jpg"
                label_path = dataset / "labels" / split / f"{stem}.txt"
                shutil.copy2(frame, image_path)

                if record["status"] == "confirmed":
                    class_id = CLASS_NAMES.index(class_name)
                    if args.full_frame:
                        box_x, box_y, box_w, box_h = 0.5, 0.5, 1.0, 1.0
                    else:
                        roi_x, roi_y, roi_w, roi_h = roi
                        box_x = roi_x + roi_w / 2.0
                        box_y = roi_y + roi_h / 2.0
                        box_w = roi_w
                        box_h = roi_h
                    label_path.write_text(
                        f"{class_id} {box_x:.6f} {box_y:.6f} {box_w:.6f} {box_h:.6f}\n",
                        encoding="utf-8",
                    )
                else:
                    label_path.write_text("", encoding="utf-8")
                exported_frames += 1

        if not args.no_audio:
            audio_status = "confirmed" if record["status"] == "confirmed" else "rejected"
            audio_path = dataset / "audio" / audio_status / f"fortnite_{record['id']:06d}.wav"
            if extract_audio(video, start, end, audio_path):
                exported_audio += 1

    if not args.dry_run:
        dataset.mkdir(parents=True, exist_ok=True)
        data_yaml = dataset / "data.yaml"
        data_yaml.write_text(
            "\n".join(
                [
                    f"path: {dataset}",
                    "train: images/train",
                    "val: images/val",
                    "names:",
                    *[f"  {index}: {name}" for index, name in enumerate(CLASS_NAMES)],
                    "",
                ]
            ),
            encoding="utf-8",
        )

        manifest = dataset / "review-dataset.jsonl"
        with manifest.open("w", encoding="utf-8") as handle:
            for summary in summaries:
                handle.write(json.dumps(summary) + "\n")

    print(f"Review records considered: {len(records)}")
    print(f"Fortnite records with media: {sum('skipped' not in item for item in summaries)}")
    print(f"Frames exported: {exported_frames}")
    print(f"Audio clips exported: {exported_audio}")
    print(f"Visual classes: {', '.join(CLASS_NAMES)}")
    print(f"ROI: {','.join(f'{value:.3f}' for value in roi)}")
    if args.dry_run:
        print("Dry run: no dataset files changed")
    else:
        print(f"Dataset: {dataset}")
        print(f"Data YAML: {dataset / 'data.yaml'}")


if __name__ == "__main__":
    main()
