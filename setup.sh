#!/usr/bin/env bash
# Setup script for parody-maker (Raspberry Pi 5 / Debian ARM64, CPU-only PyTorch).
#
# Usage: ./setup.sh [--skip-models]
#   --skip-models   Create .venv and install Python deps without downloading base .pt models
set -euo pipefail
LOG_TAG=setup
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
cd "$STACK_DIR"

usage() { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

SKIP_MODELS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-models) SKIP_MODELS=1; shift ;;
    -h|--help)     usage 0 ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
done

require_cmds uv ffmpeg ffprobe curl

missing_apt=()
dpkg -s libsndfile1 >/dev/null 2>&1   || missing_apt+=(libsndfile1)
dpkg -s libportaudio2 >/dev/null 2>&1 || missing_apt+=(libportaudio2)
command -v soundstretch >/dev/null 2>&1 || missing_apt+=(soundstretch)
command -v yt-dlp >/dev/null 2>&1       || missing_apt+=(yt-dlp)
if ((${#missing_apt[@]} > 0)); then
  warn "Optional/recommended system packages missing: ${missing_apt[*]}"
  warn "Install with: sudo apt update && sudo apt install -y ${missing_apt[*]}"
fi

SWAP_NOW="$(swap_mib)"
if (( SWAP_NOW < 4096 )); then
  warn "Swap is ${SWAP_NOW} MiB (< 4096 MiB recommended for 8 GB RAM Pi 5)."
  warn "To add a 4 GB swapfile on Debian/Raspberry Pi OS:"
  warn "  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile"
  warn "  sudo swapon -p 10 /swapfile && echo '/swapfile none swap sw,pri=10 0 0' | sudo tee -a /etc/fstab"
fi

mkdir -p input work output projects models/base models/voices models/torch

if [[ ! -x "$VENV_PY" ]]; then
  log "Creating Python 3.12 virtual environment with uv..."
  uv venv --python 3.12 .venv
else
  log "Using existing Python venv at .venv"
fi

log "Installing CPU-only PyTorch 2.8.0 + torchaudio 2.8.0..."
uv pip install --python .venv --index-url https://download.pytorch.org/whl/cpu \
  "torch==2.8.0" "torchaudio==2.8.0"

log "Installing Demucs 4.0.1 and RVC inference dependencies..."
uv pip install --python .venv -c constraints.txt \
  --extra-index-url https://download.pytorch.org/whl/cpu \
  --index-strategy unsafe-best-match \
  "demucs==4.0.1" soundfile faiss-cpu librosa scipy

if ((!SKIP_MODELS)); then
  BASE_URL="https://huggingface.co/lj1995/VoiceConversionWebUI/resolve/main"
  for model in hubert_base.pt rmvpe.pt; do
    dest="models/base/$model"
    if [[ -f "$dest" ]]; then
      log "Base model already exists: $dest"
    else
      log "Downloading $model → $dest"
      curl -fL --retry 3 -o "$dest.part" "$BASE_URL/$model"
      mv -f "$dest.part" "$dest"
    fi
  done
else
  log "Skipping base model download (--skip-models)."
fi

ok "Setup complete!"
log "Next: run ./smoke_test.sh to verify Demucs separation and FFmpeg mixing."
