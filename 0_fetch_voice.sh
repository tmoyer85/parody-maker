#!/usr/bin/env bash
# Stage 0 — Search Hugging Face and install an RVC voice model (.pth + .index).
#
# Usage:
#   0_fetch_voice.sh --search <query> [--limit N]
#   0_fetch_voice.sh <voice_name> <hf_repo_or_url> [--file NAME] [--force]
#
# Installs into models/voices/<voice_name>/ and validates the .pth and .index.
set -euo pipefail
LOG_TAG=fetch
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help || $# -eq 0 ]] && usage 0

require_venv
exec "$VENV_PY" "$STACK_DIR/rvc/fetch_voice.py" "$@"
