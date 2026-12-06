#!/usr/bin/env bash
# Stage 2 — Voice conversion with RVC (CPU, rmvpe pitch extraction).
#
# Usage: 2_convert.sh <input_vocals> <output_wav> <voice_model_name> [pitch_semitones] [extra rvc_infer.py args]
#
# <voice_model_name> is looked up in models/voices/ as any of:
#   models/voices/<name>.pth                (+ optional <name>.index / *<name>*.index)
#   models/voices/<name>/*.pth              (+ optional *.index in that folder)
# or may be a direct path to a .pth file.
# Extra args are passed to rvc/rvc_infer.py, e.g. --index-rate 0.5 --protect 0.4
set -euo pipefail
LOG_TAG=convert
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help ]] && usage 0
[[ $# -ge 3 ]] || usage 1
INPUT="$1"; OUTPUT="$2"; VOICE="$3"; shift 3
PITCH=0
if [[ $# -gt 0 && "$1" =~ ^[+-]?[0-9]+([.][0-9]+)?$ ]]; then PITCH="$1"; shift; fi

require_venv; require_cmds ffmpeg
[[ -f "$INPUT" ]] || die "Input vocals not found: $INPUT"
VOICES="$STACK_DIR/models/voices"

# Resolve voice model + index.
PTH=""; INDEX=""; idx=()
VOICE_NAME="${VOICE%.pth}"
shopt -s nullglob nocaseglob
if [[ -f "$VOICE" && "$VOICE" == *.pth ]]; then
  PTH="$VOICE"
  vdir="$(dirname "$VOICE")"
  vbase="$(basename "${VOICE%.pth}")"
  idx=("${VOICE%.pth}".index "$vdir"/*"$vbase"*.index)
elif [[ -f "$VOICES/$VOICE_NAME.pth" ]]; then
  PTH="$VOICES/$VOICE_NAME.pth"
  idx=("$VOICES/$VOICE_NAME.index" "$VOICES"/*"$VOICE_NAME"*.index)
elif [[ -d "$VOICES/$VOICE_NAME" ]]; then
  p=("$VOICES/$VOICE_NAME"/*.pth); [[ ${#p[@]} -gt 0 ]] && PTH="${p[0]}"
  idx=("$VOICES/$VOICE_NAME"/*.index)
fi
[[ -n "$PTH" ]] || die "Voice model '$VOICE' not found. Put <name>.pth (+ .index) in $VOICES/"
for f in "${idx[@]}"; do [[ -f "$f" ]] && { INDEX="$f"; break; }; done
shopt -u nullglob nocaseglob

for f in hubert_base.pt rmvpe.pt; do
  [[ -f "$STACK_DIR/models/base/$f" ]] || die "Missing base model models/base/$f"
done

IDX_LABEL="none"
[[ -n "$INDEX" ]] && IDX_LABEL="$(basename "$INDEX")"
log "Voice: $(basename "$PTH")  index: $IDX_LABEL  pitch: ${PITCH} st"
mkdir -p "$(dirname "$OUTPUT")"
idx_args=()
[[ -n "$INDEX" ]] && idx_args=(--index "$INDEX")
timed "RVC" "$VENV_PY" "$STACK_DIR/rvc/rvc_infer.py" \
  -i "$INPUT" -o "$OUTPUT" -m "$PTH" "${idx_args[@]}" \
  --pitch "$PITCH" --f0-method rmvpe "$@"
ok "Wrote $OUTPUT"
