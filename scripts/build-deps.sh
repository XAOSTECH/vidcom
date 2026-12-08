#!/bin/bash
# build-deps.sh - Install VIDCOM dependencies (TensorRT, ONNX Runtime, jq)
# Run this in existing container OR these get baked into Dockerfile on rebuild

set -euo pipefail

# Colours for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Configuration
ONNX_VERSION="${ONNX_VERSION:-1.20.1}"
TENSORRT_VERSION="${TENSORRT_VERSION:-10.8.0}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

run_as_owner() {
    local project_owner
    project_owner=$(stat -c '%U' "$PROJECT_DIR")
    if [[ $(id -u) -eq 0 ]] && id "$project_owner" >/dev/null 2>&1; then
        sudo -u "$project_owner" -H "$@"
    else
        "$@"
    fi
}

# Ensure standard CUDA path is included (especially when run with sudo)
if [[ -d "/usr/local/cuda/bin" ]] && [[ ":$PATH:" != *":/usr/local/cuda/bin:"* ]]; then
    export PATH="/usr/local/cuda/bin:$PATH"
fi
if [[ -x "/usr/local/cuda/bin/nvcc" ]] && [[ ":$PATH:" != *":/usr/local/cuda/bin:"* ]]; then
    export PATH="/usr/local/cuda/bin:$PATH"
fi

# Detect CUDA version
if command -v nvcc &>/dev/null; then
    CUDA_VERSION=$(nvcc --version | grep -oP 'release \K[0-9]+\.[0-9]+')
    log_info "Detected CUDA version: $CUDA_VERSION"
else
    log_error "CUDA not found. Install CUDA toolkit first."
    exit 1
fi

# Determine CUDA major version for package selection
CUDA_MAJOR=$(echo "$CUDA_VERSION" | cut -d. -f1)
log_info "CUDA major version: $CUDA_MAJOR"

#------------------------------------------------------------------------------
# jq - JSON processor (apt)
#------------------------------------------------------------------------------
install_jq() {
    log_info "Installing jq..."
    if command -v jq &>/dev/null; then
        log_info "jq already installed: $(jq --version)"
        return 0
    fi
    
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends jq
    log_info "jq installed: $(jq --version)"
}

#------------------------------------------------------------------------------
# bc - Calculator for shell scripts (apt)
#------------------------------------------------------------------------------
install_bc() {
    log_info "Installing bc..."
    if command -v bc &>/dev/null; then
        log_info "bc already installed"
        return 0
    fi
    
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends bc
    log_info "bc installed"
}

#------------------------------------------------------------------------------
# OCR + Python ML stack (tesseract for Fortnite kill-feed detection + venv for training/converting Crispy-style models). Durable across container rebuilds.
#------------------------------------------------------------------------------
install_ocr_stack() {
    log_info "Installing OCR + Python ML stack..."

    # Tesseract OCR engine (CLI used by the Fortnite elimination detector)
    if ! command -v tesseract &>/dev/null || ! dpkg -s python3-venv >/dev/null 2>&1; then
        sudo apt-get update
        sudo apt-get install -y --no-install-recommends \
            tesseract-ocr python3-venv python3-pip
    else
        log_info "tesseract already installed: $(tesseract --version 2>&1 | head -1)"
    fi

    local CONTAINER_PY="/opt/venvs/ultralytics/bin/python"
    if [[ -x "$CONTAINER_PY" ]] &&
       "$CONTAINER_PY" -c 'import numpy, PIL' >/dev/null 2>&1; then
        log_info "Using container Ultralytics environment: $CONTAINER_PY"
        log_info "OCR stack ready"
        return 0
    fi

    # Project venv fallback for environments where /opt is unavailable.
    local VENV_DIR="${PROJECT_DIR}/.venv"
    if [[ ! -x "$VENV_DIR/bin/python" ]] ||
       ! "$VENV_DIR/bin/python" -c 'import sys; assert sys.prefix != sys.base_prefix' >/dev/null 2>&1 ||
       ! "$VENV_DIR/bin/python" -c 'import numpy, onnx, onnxruntime, PIL' >/dev/null 2>&1; then
        log_info "Creating Python venv at $VENV_DIR"
        rm -rf "$VENV_DIR"
        run_as_owner python3 -m venv "$VENV_DIR"
    fi
    # shellcheck disable=SC1091
    run_as_owner "$VENV_DIR/bin/pip" install --upgrade pip
    run_as_owner "$VENV_DIR/bin/pip" install \
        numpy onnx onnxruntime pillow

    log_info "OCR stack installed (tesseract + venv at $VENV_DIR)"
}

#------------------------------------------------------------------------------
# Training/export stack (Ultralytics + Hugging Face Hub)
#------------------------------------------------------------------------------
install_training_stack() {
    log_info "Installing training/export stack..."

    local CONTAINER_PY="/opt/venvs/ultralytics/bin/python"
    if [[ -x "$CONTAINER_PY" ]] &&
       "$CONTAINER_PY" -c 'import ultralytics, torch' >/dev/null 2>&1; then
        log_info "Using container Ultralytics environment: $CONTAINER_PY"
        "$CONTAINER_PY" -c 'import ultralytics, torch; print(f"Ultralytics {ultralytics.__version__}")'
        log_info "Training/export stack ready"
        return 0
    fi

    local VENV_DIR="${PROJECT_DIR}/.venv"
    if [[ ! -x "$VENV_DIR/bin/python" ]]; then
        run_as_owner python3 -m venv "$VENV_DIR"
    fi

    # PIP_NO_CACHE_DIR avoids resumable partial-wheel residue; resume-retries
    # allows the large Torch wheel to survive brief network interruptions.
    run_as_owner env PIP_NO_CACHE_DIR=1 PIP_RESUME_RETRIES=100 \
        "$VENV_DIR/bin/pip" install --timeout 60 --retries 100 \
        --resume-retries 100 \
        ultralytics huggingface_hub

    log_info "Training/export stack installed"
}

#------------------------------------------------------------------------------
# TensorRT - High-performance inference (apt from NVIDIA repos)
#------------------------------------------------------------------------------
install_tensorrt() {
    log_info "Installing TensorRT..."
    
    # Check if already installed
    if dpkg -l | grep -q libnvinfer; then
        log_info "TensorRT already installed"
        dpkg-query -W 'libnvinfer*' 2>/dev/null | head -3 || true
        return 0
    fi
    
    # TensorRT is available from cuda-keyring repos (already installed in container)
    sudo apt-get update
    
    # CUDA 13.5 repositories expose TensorRT runtime package 11.
    sudo apt-get install -y --no-install-recommends \
        libnvinfer11 \
        libnvinfer-lean11 \
        libnvinfer-vc-plugin11 \
        libnvinfer-dispatch11 \
        libnvinfer-headers-dev
    
    # Lock versions to prevent accidental upgrades
    sudo apt-mark hold libnvinfer11 libnvinfer-lean11 libnvinfer-vc-plugin11 libnvinfer-dispatch11 2>/dev/null || true
    
    log_info "TensorRT installed successfully"
    dpkg-query -W 'libnvinfer*' 2>/dev/null | head -5 || true
}

#------------------------------------------------------------------------------
# ONNX Runtime - ML inference engine (pre-built binary, no pip)
#------------------------------------------------------------------------------
install_onnxruntime() {
    log_info "Installing ONNX Runtime ${ONNX_VERSION} (C API)..."
    
    # Check if already installed
    if [[ -f /usr/local/lib/libonnxruntime.so ]]; then
        log_info "ONNX Runtime already installed at /usr/local/lib/libonnxruntime.so"
        if [[ -f /opt/onnxruntime/lib/libonnxruntime.so ]]; then
            ln -sfn /opt/onnxruntime/lib/libonnxruntime.so /usr/local/lib/libonnxruntime.so.1
            ldconfig
        fi
        return 0
    fi
    
    local TMPDIR=$(mktemp -d)
    cd "$TMPDIR"
    
    # Download GPU build (includes CUDA and TensorRT execution providers)
    local ARCHIVE="onnxruntime-linux-x64-gpu-${ONNX_VERSION}.tgz"
    local URL="https://github.com/microsoft/onnxruntime/releases/download/v${ONNX_VERSION}/${ARCHIVE}"
    
    log_info "Downloading from: $URL"
    wget -q --show-progress "$URL" -O "$ARCHIVE" || {
        log_error "Failed to download ONNX Runtime. Check version availability."
        log_info "Available versions: https://github.com/microsoft/onnxruntime/releases"
        rm -rf "$TMPDIR"
        exit 1
    }
    
    tar -xzf "$ARCHIVE"
    
    local EXTRACTED_DIR="onnxruntime-linux-x64-gpu-${ONNX_VERSION}"
    
    # Install headers
    log_info "Installing headers to /usr/local/include/onnxruntime/"
    sudo mkdir -p /usr/local/include/onnxruntime
    sudo cp -r "${EXTRACTED_DIR}"/include/* /usr/local/include/
    
    # Install libraries
    log_info "Installing libraries to /usr/local/lib/"
    sudo cp "${EXTRACTED_DIR}"/lib/libonnxruntime*.so* /usr/local/lib/
    
    # Update library cache
    sudo ldconfig
    
    # Create pkg-config file (ONNX Runtime doesn't ship one)
    log_info "Creating pkg-config file..."
    sudo mkdir -p /usr/local/lib/pkgconfig
    sudo tee /usr/local/lib/pkgconfig/onnxruntime.pc > /dev/null << EOF
prefix=/usr/local
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: ONNX Runtime
Description: ONNX Runtime - cross-platform ML inference engine
Version: ${ONNX_VERSION}
Libs: -L\${libdir} -lonnxruntime
Cflags: -I\${includedir}
EOF
    
    # Create CMake config file
    log_info "Creating CMake config..."
    sudo mkdir -p /usr/local/share/cmake/onnxruntime
    sudo tee /usr/local/share/cmake/onnxruntime/onnxruntimeConfig.cmake > /dev/null << 'EOF'
# ONNXRuntime CMake Config
# Usage: find_package(onnxruntime REQUIRED)
#        target_link_libraries(mytarget onnxruntime::onnxruntime)

set(ONNXRUNTIME_INCLUDE_DIR "/usr/local/include")
set(ONNXRUNTIME_LIBRARY "/usr/local/lib/libonnxruntime.so")

if(NOT TARGET onnxruntime::onnxruntime)
    add_library(onnxruntime::onnxruntime SHARED IMPORTED)
    set_target_properties(onnxruntime::onnxruntime PROPERTIES
        IMPORTED_LOCATION "${ONNXRUNTIME_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${ONNXRUNTIME_INCLUDE_DIR}"
    )
endif()

set(onnxruntime_FOUND TRUE)
EOF
    
    # Cleanup
    cd /
    rm -rf "$TMPDIR"
    
    log_info "ONNX Runtime ${ONNX_VERSION} installed successfully"
    log_info "  Headers: /usr/local/include/onnxruntime_c_api.h"
    log_info "  Library: /usr/local/lib/libonnxruntime.so"
}

#------------------------------------------------------------------------------
# Verify installation
#------------------------------------------------------------------------------
verify_installation() {
    log_info "Verifying installation..."
    
    local ERRORS=0

    # Install the general YOLO26 ONNX weight bundled with the container when available.
    if [[ -f /opt/models/yolo26n.onnx ]]; then
        mkdir -p "$PROJECT_DIR/models"
        cp --update=none /opt/models/yolo26n.onnx "$PROJECT_DIR/models/yolo26n.onnx"
        chown "$(stat -c '%u:%g' "$PROJECT_DIR")" "$PROJECT_DIR/models/yolo26n.onnx" 2>/dev/null || true
        log_info "✓ YOLO26n weight: $PROJECT_DIR/models/yolo26n.onnx"
    elif [[ -f "$PROJECT_DIR/models/yolo26n.onnx" ]]; then
        log_info "✓ YOLO26n weight: $PROJECT_DIR/models/yolo26n.onnx"
    else
        log_warn "⚠ YOLO26n weight not found"
    fi
    
    # Check jq
    if command -v jq &>/dev/null; then
        log_info "✓ jq: $(jq --version)"
    else
        log_error "✗ jq not found"
        ((ERRORS++))
    fi
    
    # Check bc
    if command -v bc &>/dev/null; then
        log_info "✓ bc: installed"
    else
        log_error "✗ bc not found"
        ((ERRORS++))
    fi
    
    # Check ONNX Runtime
    if [[ -f /usr/local/lib/libonnxruntime.so ]]; then
        log_info "✓ ONNX Runtime: /usr/local/lib/libonnxruntime.so"
    else
        log_error "✗ ONNX Runtime not found"
        ((ERRORS++))
    fi

    # Check tesseract
    if command -v tesseract &>/dev/null; then
        log_info "✓ tesseract: $(tesseract --version 2>&1 | head -1)"
    else
        log_error "✗ tesseract not found"
        ((ERRORS++))
    fi

    # Check training/export stack
    if [[ -x "/opt/venvs/ultralytics/bin/python" ]] &&
       "/opt/venvs/ultralytics/bin/python" -c 'import ultralytics, torch' >/dev/null 2>&1; then
        log_info "✓ Training/export stack: container Ultralytics"
    elif [[ -x "$PROJECT_DIR/.venv/bin/python" ]] &&
         "$PROJECT_DIR/.venv/bin/python" -c 'import ultralytics, torch' >/dev/null 2>&1; then
        log_info "✓ Training/export stack: project Ultralytics"
    else
        log_warn "⚠ Training/export stack not installed"
    fi
    
    # Check TensorRT
    if dpkg-query -W -f='${Status}' libnvinfer11 2>/dev/null | grep -q "ok installed"; then
        local TRT_VER=$(dpkg-query -W -f='${Version}' libnvinfer-lean11 2>/dev/null || dpkg-query -W -f='${Version}' libnvinfer11 2>/dev/null || echo "unknown")
        log_info "✓ TensorRT: $TRT_VER"
    else
        log_warn "⚠ TensorRT not installed (optional for CUDA EP)"
    fi
    
    # Check FFmpeg NVENC
    if timeout 10 ffmpeg -hide_banner -loglevel error \
        -f lavfi -i "nullsrc=s=256x256:d=1" \
        -c:v h264_nvenc -f null - >/dev/null 2>&1; then
        log_info "✓ FFmpeg NVENC: available"
    else
        log_warn "⚠ FFmpeg NVENC GPU encode test failed"
    fi
    
    if [[ $ERRORS -eq 0 ]]; then
        log_info "All dependencies installed successfully!"
        return 0
    else
        log_error "$ERRORS dependency/dependencies failed to install"
        return 1
    fi
}

#------------------------------------------------------------------------------
# Main
#------------------------------------------------------------------------------
main() {
    log_info "=========================================="
    log_info "VIDCOM Dependency Installation"
    log_info "=========================================="
    
    install_jq
    install_bc
    install_ocr_stack
    install_training_stack
    install_tensorrt
    install_onnxruntime
    
    echo ""
    verify_installation
    
    echo ""
    log_info "Done! You can now build VIDCOM with 'make'"
}

main "$@"
