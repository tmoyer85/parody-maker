#!/usr/bin/env bash
# Stage 1 — Vocal separation with Demucs (htdemucs, CPU, karaoke/two-stem mode).
#
# Usage: 1_separate.sh <input_audio> <output_dir> [--segment N] [--jobs N]
# Produces: <output_dir>/no_vocals.wav (instrumental) and <output_dir>/vocals.wav
set -euo pipefail
LOG_TAG=separate
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help ]] && usage 0
[[ $# -ge 2 ]] || usage 1
INPUT="$1"; OUTDIR="$2"; shift 2
# htdemucs was trained on 7.8 s windows; 7 s keeps per-job memory small.
# With -j 4 this peaks well under 4 GB on the Pi 5.
SEGMENT="${DEMUCS_SEGMENT:-7}"
JOBS="${DEMUCS_JOBS:-4}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --segment) SEGMENT="$2"; shift 2 ;;
    --jobs|-j) JOBS="$2"; shift 2 ;;
    -h|--help) usage 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

require_venv; require_cmds ffmpeg ffprobe
[[ -f "$INPUT" ]] || die "Input not found: $INPUT"
check_swap
mkdir -p "$OUTDIR"
TMP="$(mktemp -d "$OUTDIR/.demucs.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

DUR="$(audio_duration "$INPUT")"; DUR="${DUR:-0}"
log "Separating $(basename "$INPUT") ($(printf '%.1f' "$DUR")s) → $OUTDIR  [htdemucs, cpu, -j $JOBS, segment ${SEGMENT}s]"
timed "Demucs" "$VENV_PY" -m demucs.separate \
  --two-stems=vocals -n htdemucs -d cpu -j "$JOBS" --segment "$SEGMENT" \
  --filename "{stem}.{ext}" -o "$TMP" "$INPUT"

for stem in no_vocals vocals; do
  [[ -f "$TMP/htdemucs/$stem.wav" ]] || die "Demucs did not produce $stem.wav"
  mv -f "$TMP/htdemucs/$stem.wav" "$OUTDIR/$stem.wav"
done
ok "Wrote $OUTDIR/no_vocals.wav and $OUTDIR/vocals.wav"
