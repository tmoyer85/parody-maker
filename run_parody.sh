#!/usr/bin/env bash
# run_parody.sh — chain Demucs → RVC → FFmpeg into a finished parody MP3.
#
# Usage: ./run_parody.sh [-p <project>] [--sample] [options]
#
# Project / modes:
#   -p, --project <slug> Use projects/<slug>/ for input, work, output & saved settings.conf
#   (default)            Full track → output/final_parody.mp3 (skips Stage 1 if cached)
#   --sample, --test     15 s preview → output/sample_parody.mp3
#     --start HH:MM:SS   clip start     (default 00:00:00, or auto via --auto-sync)
#     --duration SEC     clip length    (default 15)
#   --mix-only           Skip Stages 1 & 2 and re-mix cached stems directly
#   --auto-sync          Run analyze_take.py to auto-set pitch, delay, start & auto-level
#
# Voice / mix:
#   --voice <name>       RVC model in models/voices/ (fetch via ./0_fetch_voice.sh; omit → raw vocals)
#   --pitch <st>         pitch shift in semitones for RVC (default 0)
#   --vocal-gain <dB>    vocal level trim in the mix (default 0)
#   --inst-gain <dB>     instrumental level in the mix (default 0)
#   --index-rate <0-1>   RVC index strength (default 0.45)
#   --protect <0-0.5>    RVC consonant protection (default 0.40)
#   --rms-mix-rate <0-1> loudness envelope mix (default 0.5)
#   --f0-filter <N>      median filter radius on F0, 0=off (default 3)
#   --vocal-delay <ms>   shift vocals later to align with beat (default 0)
#   --vocal-grit <0-1>   vocal rasp/saturation + presence (default 0)
#   --auto-level         enable section-tracking vocal rider (default ON in full mode)
#   --no-auto-level      disable section-tracking vocal rider
#
# Inputs / misc:
#   --song <file>        original song   (default <base>/input/original.mp3)
#   --vocals <file>      your vocal take (default <base>/input/my_vocals.wav)
#   --force-separate     re-run Demucs even if no_vocals.wav exists
#   --drive <song>       upload finished MP3 to Google Drive (Parody-Maker/<abbrev>/)
#   -y, --yes            don't prompt on low-swap warning
#   -h, --help
set -euo pipefail
LOG_TAG=parody
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
cd "$STACK_DIR"

usage() { sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# Pre-scan for -h/--help and -p/--project so settings.conf loads before CLI overrides.
PROJECT=""
ARGS=("$@")
for ((i = 0; i < ${#ARGS[@]}; i++)); do
  case "${ARGS[$i]}" in
    -h|--help) usage 0 ;;
    -p|--project)
      ((i + 1 < ${#ARGS[@]})) || die "Missing value for ${ARGS[$i]}"
      PROJECT="${ARGS[$((i + 1))]}"
      i=$((i + 1))
      ;;
  esac
done

BASE_DIR="$STACK_DIR"
if [[ -n "$PROJECT" ]]; then
  BASE_DIR="$STACK_DIR/projects/$PROJECT"
  mkdir -p "$BASE_DIR/input" "$BASE_DIR/work" "$BASE_DIR/output"
fi

SAMPLE=0; START=00:00:00; DURATION=15
VOICE=""; PITCH=0; VGAIN=0; IGAIN=0
INDEX_RATE=0.45; PROTECT=0.40; RMS_MIX=0.5; F0_FILTER=3
VDELAY=0; VGRIT=0; AUTO_LEVEL=""
FORCE_SEP=0; MIX_ONLY=0; AUTO_SYNC=0; DRIVE_SONG=""
SONG=""; MYVOX=""

if [[ -n "$PROJECT" && -f "$BASE_DIR/settings.conf" ]]; then
  # shellcheck disable=SC1091
  source "$BASE_DIR/settings.conf"
  log "Loaded saved settings from projects/$PROJECT/settings.conf"
fi

SET_START=0; SET_PITCH=0; SET_VDELAY=0; SET_AUTO_LEVEL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--project)    PROJECT="$2"; shift 2 ;;
    --sample|--test) SAMPLE=1; shift ;;
    --start)         START="$2"; SET_START=1; shift 2 ;;
    --duration)      DURATION="$2"; shift 2 ;;
    --voice)         VOICE="$2"; shift 2 ;;
    --pitch)         PITCH="$2"; SET_PITCH=1; shift 2 ;;
    --vocal-gain)    VGAIN="$2"; shift 2 ;;
    --inst-gain)     IGAIN="$2"; shift 2 ;;
    --index-rate)    INDEX_RATE="$2"; shift 2 ;;
    --protect)       PROTECT="$2"; shift 2 ;;
    --rms-mix-rate)  RMS_MIX="$2"; shift 2 ;;
    --f0-filter)     F0_FILTER="$2"; shift 2 ;;
    --vocal-delay)   VDELAY="$2"; SET_VDELAY=1; shift 2 ;;
    --vocal-grit)    VGRIT="$2"; shift 2 ;;
    --auto-level)    AUTO_LEVEL=1; SET_AUTO_LEVEL=1; shift ;;
    --no-auto-level) AUTO_LEVEL=0; SET_AUTO_LEVEL=1; shift ;;
    --mix-only)      MIX_ONLY=1; shift ;;
    --auto-sync)     AUTO_SYNC=1; shift ;;
    --song)          SONG="$2"; shift 2 ;;
    --vocals)        MYVOX="$2"; shift 2 ;;
    --force-separate) FORCE_SEP=1; shift ;;
    --drive)         DRIVE_SONG="$2"; shift 2 ;;
    -y|--yes)        export ASSUME_YES=1; shift ;;
    -h|--help)       usage 0 ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
done

require_venv; require_cmds ffmpeg ffprobe
DEFAULT_SONG="$BASE_DIR/input/original.mp3"
DEFAULT_MYVOX="$BASE_DIR/input/my_vocals.wav"
[[ -n "$SONG" ]]  || SONG="$DEFAULT_SONG"
[[ -n "$MYVOX" ]] || MYVOX="$DEFAULT_MYVOX"
WORK_ROOT="$BASE_DIR/work"
OUT_DIR="$BASE_DIR/output"
mkdir -p "$OUT_DIR" "$WORK_ROOT"

if ((!MIX_ONLY)); then
  [[ -f "$SONG" ]]  || die "Original song not found: $SONG"
  [[ -f "$MYVOX" ]] || die "Your vocal take not found: $MYVOX"
fi

if ((AUTO_SYNC)); then
  ORIG_STEM="$WORK_ROOT/full/vocals.wav"
  INST_STEM="$WORK_ROOT/full/no_vocals.wav"
  if [[ -f "$MYVOX" && -f "$ORIG_STEM" ]]; then
    log "Running --auto-sync vocal analysis..."
    ANALYZE_ARGS=("$MYVOX" "$ORIG_STEM")
    [[ -f "$INST_STEM" ]] && ANALYZE_ARGS+=("$INST_STEM")
    SYNC_JSON="$("$VENV_PY" "$STACK_DIR/rvc/analyze_take.py" "${ANALYZE_ARGS[@]}" --json)"
    read -r SYNC_START SYNC_DELAY SYNC_PITCH SYNC_AL < <(/usr/bin/python3 - "$SYNC_JSON" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
print(d["recommended_start"], d["recommended_delay_ms"], d["recommended_pitch"], 1 if d["recommend_auto_level"] else 0)
PY
)
    ((SET_VDELAY == 0)) && VDELAY="$SYNC_DELAY"
    ((SET_PITCH == 0))  && PITCH="$SYNC_PITCH"
    ((SAMPLE == 1 && SET_START == 0)) && START="$SYNC_START"
    ((SAMPLE == 0 && SET_AUTO_LEVEL == 0)) && AUTO_LEVEL="$SYNC_AL"
    log "Auto-sync: start=$START delay=${VDELAY}ms pitch=${PITCH}st auto_level=${AUTO_LEVEL:-default}"
  else
    warn "--auto-sync skipped (needs both $MYVOX and $ORIG_STEM)."
  fi
fi

if [[ -z "$AUTO_LEVEL" ]]; then
  if ((SAMPLE)); then AUTO_LEVEL=0; else AUTO_LEVEL=1; fi
fi

# Decide whether RVC runs.
RUN_RVC=0
if [[ -n "$VOICE" ]]; then
  RUN_RVC=1
else
  shopt -s nullglob; pths=(models/voices/*.pth models/voices/*/*.pth); shopt -u nullglob
  if ((${#pths[@]} == 0)); then
    warn "No --voice given and no .pth models in models/voices/ → skipping RVC (mixing your raw vocals)."
  else
    warn "No --voice given → skipping RVC. Available: $(printf '%s ' "${pths[@]##*/}")"
  fi
fi

((MIX_ONLY)) || check_swap
T0=$SECONDS

trim_clip() {
  local src="$1" dst="$2" start_pos="${3:-$START}"
  ffmpeg -nostdin -hide_banner -loglevel error -y -ss "$start_pos" -t "$DURATION" -i "$src" \
    -ar 44100 -ac 2 -c:a pcm_s16le "$dst"
  [[ -s "$dst" ]] || die "Trim produced no audio for $src (start beyond end?)"
}

compute_sample_sync() {
  /usr/bin/python3 - "$START" "$VDELAY" <<'PY'
import sys
parts = [float(p) for p in sys.argv[1].split(":")]
start_sec = sum(v * (60 ** i) for i, v in enumerate(reversed(parts)))
vdelay_ms = float(sys.argv[2])
vox_start = max(0.0, start_sec - vdelay_ms / 1000.0)
mix_delay = max(0, round(vdelay_ms - (start_sec - vox_start) * 1000.0))
print(f"{vox_start:.3f} {mix_delay}")
PY
}

if ((SAMPLE)); then
  WORK="$WORK_ROOT/sample"; OUT="$OUT_DIR/sample_parody.mp3"
  read -r VOX_START MIX_DELAY < <(compute_sample_sync)
  if ((MIX_ONLY)); then
    log "MIX-ONLY SAMPLE mode ($WORK → $OUT)"
    [[ -f "$WORK/no_vocals.wav" ]] || die "--mix-only requires $WORK/no_vocals.wav"
  else
    rm -rf "$WORK"; mkdir -p "$WORK"
    log "SAMPLE mode: ${DURATION}s from ${START}"
    if [[ "$VDELAY" != 0 ]]; then
      log "Sync offset: trimming vocals from ${VOX_START}s (+${MIX_DELAY} ms residual delay)"
    fi
    trim_clip "$MYVOX" "$WORK/my_vocals_clip.wav" "$VOX_START"
    VOX_IN="$WORK/my_vocals_clip.wav"
    if [[ "$SONG" == "$DEFAULT_SONG" && -f "$WORK_ROOT/full/no_vocals.wav" && $FORCE_SEP == 0 ]]; then
      log "Stage 1 skipped: trimming cached ${WORK_ROOT#$STACK_DIR/}/full/no_vocals.wav"
      trim_clip "$WORK_ROOT/full/no_vocals.wav" "$WORK/no_vocals.wav" "$START"
    else
      trim_clip "$SONG" "$WORK/original_clip.wav" "$START"
      SONG_IN="$WORK/original_clip.wav"
      "$STACK_DIR/1_separate.sh" "$SONG_IN" "$WORK"
    fi
  fi
else
  WORK="$WORK_ROOT/full"; OUT="$OUT_DIR/final_parody.mp3"
  MIX_DELAY="$VDELAY"
  if ((MIX_ONLY)); then
    log "MIX-ONLY FULL mode ($WORK → $OUT)"
    [[ -f "$WORK/no_vocals.wav" ]] || die "--mix-only requires $WORK/no_vocals.wav"
    VOX_IN="$MYVOX"
  else
    mkdir -p "$WORK"
    log "FULL mode"
    SONG_IN="$SONG"; VOX_IN="$MYVOX"
    if [[ -f "$WORK/no_vocals.wav" && $FORCE_SEP == 0 ]]; then
      log "Stage 1 skipped: ${WORK#$STACK_DIR/}/no_vocals.wav exists (use --force-separate to redo)"
    else
      "$STACK_DIR/1_separate.sh" "$SONG_IN" "$WORK"
    fi
  fi
fi

if ((MIX_ONLY)); then
  if ((RUN_RVC)); then
    [[ -f "$WORK/ai_vocals.wav" ]] || die "--mix-only requires $WORK/ai_vocals.wav (run without --mix-only first)."
    VOCALS_FOR_MIX="$WORK/ai_vocals.wav"
    log "Stages 1 & 2 skipped (--mix-only using cached ai_vocals.wav)"
  else
    VOCALS_FOR_MIX="${VOX_IN:-$WORK/my_vocals_clip.wav}"
    [[ -f "$VOCALS_FOR_MIX" ]] || die "--mix-only requires vocal file: $VOCALS_FOR_MIX"
    log "Stages 1 & 2 skipped (--mix-only using raw vocals)"
  fi
elif ((RUN_RVC)); then
  "$STACK_DIR/2_convert.sh" "$VOX_IN" "$WORK/ai_vocals.wav" "$VOICE" "$PITCH" \
    --index-rate "$INDEX_RATE" --protect "$PROTECT" --rms-mix-rate "$RMS_MIX" --f0-filter "$F0_FILTER"
  VOCALS_FOR_MIX="$WORK/ai_vocals.wav"
else
  log "Stage 2 skipped (no voice model)"
  VOCALS_FOR_MIX="$VOX_IN"
fi

AUTO_LEVEL_ARGS=()
((AUTO_LEVEL)) && AUTO_LEVEL_ARGS=(--auto-level)
"$STACK_DIR/3_mix.sh" "$WORK/no_vocals.wav" "$VOCALS_FOR_MIX" "$OUT" \
  --vocal-gain "$VGAIN" --inst-gain "$IGAIN" --vocal-delay "$MIX_DELAY" --vocal-grit "$VGRIT" "${AUTO_LEVEL_ARGS[@]}"

if [[ -n "$PROJECT" ]]; then
  cat > "$BASE_DIR/settings.conf" <<EOF
# Saved parody-stack settings for project '$PROJECT'
VOICE=$(printf '%q' "$VOICE")
PITCH=$(printf '%q' "$PITCH")
INDEX_RATE=$(printf '%q' "$INDEX_RATE")
PROTECT=$(printf '%q' "$PROTECT")
RMS_MIX=$(printf '%q' "$RMS_MIX")
F0_FILTER=$(printf '%q' "$F0_FILTER")
VDELAY=$(printf '%q' "$VDELAY")
VGRIT=$(printf '%q' "$VGRIT")
VGAIN=$(printf '%q' "$VGAIN")
IGAIN=$(printf '%q' "$IGAIN")
AUTO_LEVEL=$(printf '%q' "$AUTO_LEVEL")
START=$(printf '%q' "$START")
DURATION=$(printf '%q' "$DURATION")
EOF
fi

if [[ -n "$DRIVE_SONG" ]]; then
  if command -v gdrive >/dev/null 2>&1; then
    "$STACK_DIR/drive_sync.sh" push "$DRIVE_SONG" --file "$OUT"
  else
    warn "gdrive CLI not found in PATH; skipping Google Drive upload."
  fi
fi

ok "Done in $((SECONDS - T0))s → $OUT"
