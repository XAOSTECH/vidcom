# vidcom

<p align="center">
  <a href="https://github.com/XAOSTECH/vidcom"><img alt="GitHub repo" src="https://img.shields.io/badge/GitHub-XAOSTECH%2Fvidcom-181717?style=for-the-badge&logo=github"></a>
  <a href="https://github.com/XAOSTECH/vidcom/releases"><img alt="GitHub release" src="https://img.shields.io/github/v/release/XAOSTECH/vidcom?style=for-the-badge&logo=semantic-release&color=blue"></a>
  <a href="https://github.com/XAOSTECH/vidcom/blob/main/LICENSE"><img alt="Licence" src="https://img.shields.io/badge/licence-GPL--3.0-green?style=for-the-badge"></a>
</p>













<p align="center">
  <a href="https://github.com/xaoscience/vidcom/actions">
    <img alt="CI Status" src="https://github.com/xaoscience/vidcom/actions/workflows/bash-lint.yml/badge.svg?branch=Main>
  </a>
  <a href="https://github.com/xaoscience/vidcom/issues">
    <img alt="Issues" src="https://img.shields.io/github/issues/xaoscience/vidcom?style=flat-square&logo=github&color=yellow">
  </a>
  <a href="https://github.com/xaoscience/vidcom/pulls">
    <img alt="Pull Requests" src="https://img.shields.io/github/issues-pr/xaoscience/vidcom?style=flat-square&logo=github&color=purple">
  </a>
  <a href="https://github.com/xaoscience/vidcom/stargazers">
    <img alt="Stars" src="https://img.shields.io/github/stars/xaoscience/vidcom?style=flat-square&logo=github&color=gold">
  </a>
  <a href="https://github.com/xaoscience/vidcom/network/members">
    <img alt="Forks" src="https://img.shields.io/github/forks/xaoscience/vidcom?style=flat-square&logo=github">
  </a>
</p>

<p align="center">
  <img alt="Last Commit" src="https://img.shields.io/github/last-commit/xaoscience/vidcom?style=flat-square&logo=git&color=blue">
  <img alt="Repo Size" src="https://img.shields.io/github/repo-size/xaoscience/vidcom?style=flat-square&logo=files&color=teal">
  <img alt="Code Size" src="https://img.shields.io/github/languages/code-size/xaoscience/vidcom?style=flat-square&logo=files&color=orange">
  <img alt="Contributors" src="https://img.shields.io/github/contributors/xaoscience/vidcom?style=flat-square&logo=github&color=green">
</p>

<p align="center">
  <img alt="Stability" src="https://img.shields.io/badge/stability-beta-yellow?style=flat-square">
  <img alt="Maintenance" src="https://img.shields.io/maintenance/yes/2026?style=flat-square">
</p>

---

<p align="center">
  <b>Video Compilations</b>
</p>

---

## 📋 Table of Contents

- [Overview](#-overview)
- [Features](#-features)
- [Installation](#-installation)
- [Usage](#-usage)
- [Configuration](#-configuration)
- [Documentation](#-documentation)
- [Contributing](#-contributing)
- [Roadmap](#-roadmap)
- [Support](#-support)
- [Licence](#-licence)
- [Acknowledgements](#-acknowledgements)

---

## 🔍 Overview

VIDCOM is a high-performance video compilation pipeline designed for gaming content creators. It automatically detects highlights (kills, headshots, clutches) from gaming streams and compiles them into YouTube Shorts-ready vertical videos.

### Why vidcom?

- **Pure C Implementation** - Minimal dependencies, maximum performance with ONNX Runtime
- **GPU Accelerated** - NVENC/NVDEC encoding with CUDA inference for real-time processing
- **Game-Specific Detection** - Optimised ROI regions for Fortnite, Valorant, CS2, Overwatch, Apex
- **End-to-End Pipeline** - From raw stream to uploaded YouTube Short in one command

---

## ✨ Features

- 🎮 **YOLO Highlight Detection** - ML-based detection of kills, headshots, assists, and action moments
- 🚀 **GPU Acceleration** - CUDA inference + NVENC encoding for real-time processing
- 📦 **Multi-Game Support** - Fortnite, Valorant, CS2, Overwatch, Apex Legends
- 🔧 **Automated Pipeline** - Fetch → Detect → Encode → Upload workflow
- ⚡ **Batch Processing** - Process entire streams or multiple videos at once
- 🎬 **YouTube Integration** - Direct upload to YouTube with metadata

---

## 📥 Installation

### Prerequisites

- NVIDIA GPU with CUDA 11.8+ support
- FFmpeg 6.0+ with NVENC support
- ONNX Runtime 1.20+ (bundled)
- Linux (Ubuntu 22.04+ recommended)

### Quick Start

```bash
# Clone the repository
git clone https://github.com/xaoscience/vidcom.git
cd vidcom

# Install dependencies
./scripts/build-deps.sh

# Build
make

# Verify installation
./build/vidcom help
```

### Building from Source

```bash
# Install build dependencies (Ubuntu/Debian)
sudo apt install build-essential libavcodec-dev libavformat-dev \
    libavutil-dev libswscale-dev libsqlite3-dev

# Build with CUDA support
make CUDA=1

# Or CPU-only build
make CUDA=0
```

---

## 🚀 Usage

### Highlight Detection

Detect highlights (kills, headshots, etc.) in gaming footage:

```bash
# Basic usage
./build/vidcom highlights video.mp4

# With game-specific optimisation
./build/vidcom highlights stream.mp4 --game fortnite --confidence 0.6

# Verbose output
./build/vidcom highlights gameplay.mp4 --game valorant -v
```

### Batch Processing with Auto-Detection

```bash
# Auto-detect and process highlights
./scripts/process-batch.sh stream.mp4 --auto --game fortnite --max-clips 5

# Upload to YouTube
./scripts/process-batch.sh stream.mp4 --auto --game valorant --upload --privacy unlisted
```

### Manual Manifest Processing

Create a manifest file (`highlights.jsonl`):
```json
{"input": "stream.mp4", "start": "01:23:45", "duration": 55, "title": "Epic Kill", "tags": "fortnite,gaming"}
{"input": "stream.mp4", "start": "02:10:30", "duration": 45, "title": "Clutch Win", "tags": "fortnite,clutch"}
```

Process the manifest:
```bash
./scripts/process-batch.sh highlights.jsonl --upload
```

### Training a Custom Model

1. Collect training data:
```bash
./scripts/collect-training-data.sh videos/ --game fortnite --fps 2
```

2. Label frames with LabelImg or CVAT

3. Train the model:
```bash
./scripts/train-highlight-model.sh --data datasets/highlight_detection/data.yaml --epochs 100
```

### YouTube setup

Create an API key for playlist and category discovery, then export it:

```bash
export YOUTUBE_API_KEY="your-api-key"
```

API discovery does not use OAuth and does not download video media.

Create one named OAuth profile for each publishing channel:

```bash
mkdir -p ~/.config/vidcom/profiles/clips
cp /path/to/client_secrets.json ~/.config/vidcom/profiles/clips/client_secrets.json
./scripts/yt-auth.sh --profile clips --setup
```

Choose the target Google account or brand account in the browser. VIDCOM stores only a refresh token and access token, in a profile directory restricted to the current user.

### Source acquisition

Metadata discovery supports playlists, owned-channel videos and category searches:

```bash
./scripts/yt-fetch.sh find-playlist "Fortnite"
./scripts/yt-fetch.sh list-playlist "PLxxxxxxxx"
./scripts/yt-fetch.sh channel-videos "UCxxxxxxxx"
./scripts/yt-fetch.sh category-videos gaming 50
```

Local exports and downloaded VODs can be imported directly:

```bash
./scripts/yt-fetch.sh import-local /path/to/vods
```

yt-dlp is available only by explicit opt-in for owned and authorised videos:

```bash
./scripts/yt-fetch.sh download "video-id" --method yt-dlp
```

YouTube Studio can be opened with an isolated named browser profile:

```bash
./scripts/yt-fetch.sh studio "channel-id" studio
```

Use the Studio Downloads page to obtain the highest-quality owned source. Browser automation never receives or stores account passwords.

### Community Fortnite weight

VIDCOM also supports the community-maintained Fortnite YOLO11m player/head weight:

1. Open https://huggingface.co/jparedesDS/fortnite-yolo11m
2. Accept the model agreement.
3. Create an access token.
4. Export the token and download the weight:

```bash
export HF_TOKEN="your-hugging-face-token"
./scripts/download-community-model.sh --game fortnite --export-onnx
```

If download returns HTTP 403, diagnose the account and repository access:

```bash
./scripts/download-community-model.sh --diagnose
```

To request access and wait for manual approval:

```bash
./scripts/download-community-model.sh \
  --game fortnite \
  --export-onnx \
  --request-access \
  --wait-for-access
```

For a first headless gate submission, establish the isolated browser login once:

```bash
./scripts/download-community-model.sh --login-browser
```

Sign in once in the opened Hugging Face browser, close it, then rerun:

```bash
./scripts/download-community-model.sh \
  --game fortnite \
  --export-onnx \
  --request-access \
  --wait-for-access
```

VIDCOM then loads the live gate text in headless Chromium and requires an explicit
`Y/Enter` confirmation before clicking the repository's agree-and-request button.

The browser flow cannot impersonate or bypass the repository owner's manual approval.

### Community model discovery

Search public Hugging Face repositories without a token:

```bash
./scripts/download-community-model.sh search "yolo fortnite" --filter object-detection --limit 10
./scripts/download-community-model.sh search valorant --limit 10
./scripts/download-community-model.sh list keremberke --limit 20
```

Inspect repository metadata and files:

```bash
./scripts/download-community-model.sh info jparedesDS/fortnite-yolo11m
./scripts/download-community-model.sh files jparedesDS/fortnite-yolo11m main
```

Download a named file into the local community-model directory:

```bash
./scripts/download-community-model.sh download \
  jparedesDS/fortnite-yolo11m \
  fortnite-yolo11m.pt \
  --revision main \
  --output models/community/fortnite-yolo11m.pt
```

### Full dependency environment

Inside workspace:

```bash
docker system df
sudo ./scripts/build-deps.sh
rm -rf .venv
python3 -m venv .venv
.venv/bin/pip install --upgrade pip
.venv/bin/pip install numpy pillow onnx onnxruntime huggingface_hub
make clean
make
make test
```

Only export/download tooling requires Torch and Ultralytics:

```bash
.venv/bin/pip install ultralytics
./scripts/download-community-model.sh fortnite --export-onnx
```

If the container reports an `oserror` or partial extraction despite available host space, stop active containers and rebuild the dev container rather than deleting broad host storage. 

For fine-grained tokens, scope repository read access. Accept the model agreement using the same account.

This weight detects Fortnite players and heads. It is not an elimination classifier and
VIDCOM does not create cuts from it alone. Elimination candidates require stable killcounter evidence and banner evidence before appearing in the review queue.

### Local Fortnite event training

Hugging Face access is optional. VIDCOM can build a Fortnite-specific YOLO model entirely from local VODs and reviewed clips.

Set the local player name once:

```dotenv
PLAYER_CHARACTER_NAME=YourFortniteName
FORTNITE_BANNER_REGION=0.25,0.40,0.50,0.22
```

Run OCR detection and encode candidates without uploading:

```bash
./scripts/process-batch.sh /workspaces/CST/vidcom/output/source/FortniteVOD_testfile_1800megabytes.mp4 \
  --auto --game fortnite --format both --require-confirmation
```

Confirm or reject the queued clips:

```bash
./scripts/review-clips.sh list pending
./scripts/review-clips.sh confirm 42 "The banner and knock-down sound match"
./scripts/review-clips.sh reject 43 "False-positive banner"
```

Export confirmed frames as weakly labelled YOLO examples and rejected frames as negatives:

```bash
./scripts/prepare-fortnite-dataset.py --status all --fps 2 --padding 2
./scripts/prepare-fortnite-dataset.py --status all --dry-run
```

The exported visual classes are `knockdown`, `headshot` and `elimination`. Confirmed frames use the configured banner ROI by default. Rejected frames provide empty-label negatives. The exporter also writes 16 kHz mono WAV files for later audio confirmation.

Train from the container-managed Ultralytics environment:

```bash
./scripts/train-fortnite-events.sh \
  --data datasets/fortnite-events/data.yaml \
  --epochs 100 --batch 16 --imgsz 640 --device 0
```

The script writes `models/fortnite-events.onnx`, records `fortnite-events` in the model registry and makes it the local default for Fortnite. Training can be resumed with `--resume`. Hugging Face publishing remains optional.

### Clip formats and confirmation

Generate vertical, horizontal or both formats:

```bash
./scripts/process-batch.sh stream.mp4 --auto --game fortnite --format vertical
./scripts/process-batch.sh stream.mp4 --auto --game fortnite --format horizontal
./scripts/process-batch.sh stream.mp4 --auto --game fortnite --format both
```

Long unattended runs should require confirmation before upload:

```bash
./scripts/process-batch.sh stream.mp4 --auto --game fortnite --format both --require-confirmation --upload
./scripts/review-clips.sh list pending
./scripts/review-clips.sh confirm 42 "Correct highlight"
./scripts/review-clips.sh reject 43 "False positive"
```

Schedule repeated batch runs, with confirmation still required before upload:

```bash
./scripts/schedule-batch.sh install "0 3 * * *" -- /workspaces/CST/vidcom/output/source/vod.mp4 --auto --game fortnite --format both --require-confirmation
./scripts/schedule-batch.sh list
```

---

## ⚙️ Configuration

### Configuration File

Edit `config/vidcom.conf`:

```ini
[general]
verbose = 1
use_gpu = true
device_id = 0

[highlight_detection]
# Path to YOLO ONNX model
highlight_model = models/highlight_yolov8n.onnx

# Detection confidence (0.0-1.0)
confidence_threshold = 0.5

# Game type for optimised detection
game = fortnite

# Segment timing
padding_before = 4.0
padding_after = 2.0
merge_threshold = 3.0

[encoding]
shorts_width = 1080
shorts_height = 1920
quality = 20
max_duration = 60
```

### Supported Games

| Game | Flag | Detection Region |
|------|------|------------------|
| Fortnite | `--game fortnite` | Top-right kill feed |
| Valorant | `--game valorant` | Centre kill confirmation |
| CS2 | `--game csgo2` | Top-right killfeed |
| Overwatch | `--game overwatch` | Centre elimination popup |
| Apex Legends | `--game apex` | Top-right kill feed |

### Highlight Classes

| Class | Description |
|-------|-------------|
| `KILL` | Standard elimination |
| `HEADSHOT` | Headshot indicator |
| `ASSIST` | Assist notification |
| `DOWN` | Enemy knocked (BR games) |
| `MULTI_KILL` | Double/triple/quad kills |
| `CLUTCH` | 1vX clutch situations |
| `ACTION` | High-action moments |

---

## 📚 Documentation

| Document | Description |
|----------|-------------|
| [📖 Getting Started](docs/GETTING_STARTED.md) | Quick start guide |
| [📋 API Reference](docs/API.md) | Complete API documentation |
| [🔧 Configuration](docs/CONFIGURATION.md) | Configuration options |
| [❓ FAQ](docs/FAQ.md) | Frequently asked questions |

---

## 🤝 Contributing

Contributions are welcome! Please read our [Contributing Guidelines](CONTRIBUTING.md) before submitting PRs.

1. Fork the repository
2. Create your feature branch (`git checkout -b feature/AmazingFeature`)
3. Commit your changes (`git commit -m 'Add some AmazingFeature'`)
4. Push to the branch (`git push origin feature/AmazingFeature`)
5. Open a Pull Request

See also: [Code of Conduct](CODE_OF_CONDUCT.md) | [Security Policy](SECURITY.md)

---

## 🗺️ Roadmap

- [x] {{COMPLETED_FEATURE_1}}
- [x] {{COMPLETED_FEATURE_2}}
- [ ] {{PLANNED_FEATURE_1}}
- [ ] {{PLANNED_FEATURE_2}}
- [ ] {{PLANNED_FEATURE_3}}

See the [open issues](https://github.com/xaoscience/vidcom/issues) for a full list of proposed features and known issues.

---

## 💬 Support

- 📧 **Email**: {{SUPPORT_EMAIL}}
- 💻 **Issues**: [GitHub Issues](https://github.com/xaoscience/vidcom/issues)
- 💬 **Discussions**: [GitHub Discussions](https://github.com/xaoscience/vidcom/discussions)
- 📝 **Wiki**: [GitHub Wiki](https://github.com/xaoscience/vidcom/wiki)

---

## 📄 Licence

Distributed under the GPL-3.0 License. See [`LICENSE`](LICENSE) for more information.

---

## 🙏 Acknowledgements

- {{ACKNOWLEDGMENT_1}}
- {{ACKNOWLEDGMENT_2}}
- {{ACKNOWLEDGMENT_3}}

---

<p align="center">
  <a href="https://github.com/xaoscience">
    <img src="https://img.shields.io/badge/Made%20with%20%E2%9D%A4%EF%B8%8F%20by-xaoscience-red?style=for-the-badge">
  </a>
</p>

<p align="center">
  <a href="#vidcom">⬆️ Back to Top</a>
</p>

<!-- TREE-VIZ-START -->

![Git Tree Visualisation](../.github/static/tree-viz/git-tree-mini.svg)

[Full SVG](../.github/static/tree-viz/git-tree.svg) · [Interactive version](../.github/static/tree-viz/git-tree.html) · [View data](../.github/static/tree-viz/git-tree-data.json)

<!-- TREE-VIZ-END -->
