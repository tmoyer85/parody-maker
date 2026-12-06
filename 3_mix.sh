#!/usr/bin/env bash
# Stage 3 — Final mix with FFmpeg (amix + loudnorm) → MP3.
#
# Usage: 3_mix.sh <instrumental> <vocals> <output.mp3> [options]
#   --vocal-gain <dB>   gain applied to vocals before mixing   (default 0, e.g. 3 or -2.5)
#   --inst-gain <dB>    gain applied to instrumental           (default 0)
#   --lufs <LUFS>       integrated loudness target             (default -14)
#   --bitrate <rate>    MP3 bitrate                            (default 320k)
#   --vocal-delay <ms>  shift vocals later to fix sync         (default 0)
#   --vocal-grit <0-1>  subtle vocal rasp/saturation + presence (default 0)
#   --auto-level        ride vocal gain smoothly across quiet verses & loud choruses
set -euo pipefail
LOG_TAG=mix
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help ]] && usage 0
[[ $# -ge 3 ]] || usage 1
INST="$1"; VOC="$2"; OUT="$3"; shift 3
VGAIN=0; IGAIN=0; LUFS=-14; BITRATE=320k; DELAY=0; VGRIT=0; AUTO_LEVEL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --vocal-gain) VGAIN="$2"; shift 2 ;;
    --inst-gain)  IGAIN="$2"; shift 2 ;;
    --lufs)       LUFS="$2"; shift 2 ;;
    --bitrate)    BITRATE="$2"; shift 2 ;;
    --vocal-delay) DELAY="$2"; shift 2 ;;
    --vocal-grit)  VGRIT="$2"; shift 2 ;;
    --auto-level)  AUTO_LEVEL=1; shift ;;
    -h|--help) usage 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done
num='^[+-]?[0-9]+([.][0-9]+)?$'
nonneg='^[+]?[0-9]+([.][0-9]+)?$'
[[ "$VGAIN" =~ $num && "$IGAIN" =~ $num && "$LUFS" =~ $num ]] || die "Gains/LUFS must be numbers"
[[ "$DELAY" =~ $nonneg ]] || die "--vocal-delay must be a non-negative number"
[[ "$VGRIT" =~ $nonneg ]] && awk -v g="$VGRIT" 'BEGIN { exit !(g >= 0 && g <= 1) }' || die "--vocal-grit must be between 0 and 1"
require_cmds ffmpeg ffprobe
[[ -f "$INST" ]] || die "Instrumental not found: $INST"
[[ -f "$VOC" ]]  || die "Vocals not found: $VOC"
mkdir -p "$(dirname "$OUT")"

VOC_IN="$VOC"
TMP_VOC=""
cleanup() { [[ -z "$TMP_VOC" ]] || rm -f "$TMP_VOC"; }
trap cleanup EXIT
if ((AUTO_LEVEL)); then
  require_venv
  TMP_VOC="$(mktemp /tmp/parody_autolevel.XXXXXX.wav)"
  "$VENV_PY" "$STACK_DIR/rvc/auto_level.py" "$INST" "$VOC" "$TMP_VOC" --delay-ms "$DELAY"
  VOC_IN="$TMP_VOC"
fi

GRIT_FILTER=""
if awk -v g="$VGRIT" 'BEGIN { exit !(g > 0) }'; then
  read -r drive_db comp_db pres_db air_db < <(awk -v g="$VGRIT" 'BEGIN { printf "%.2f %.2f %.2f %.2f\n", g*9.0, -(g*7.5), g*4.5, g*3.0 }')
  GRIT_FILTER="highpass=f=100,equalizer=f=3200:t=q:w=1.2:g=${pres_db},treble=f=7000:g=${air_db},volume=${drive_db}dB,asoftclip=type=tanh:threshold=0.55:oversample=2,volume=${comp_db}dB,"
fi

FILTER="[0:a]aresample=44100,aformat=sample_fmts=fltp:channel_layouts=stereo,volume=${IGAIN}dB[i];"
FILTER+="[1:a]aresample=44100,aformat=sample_fmts=fltp:channel_layouts=stereo,adelay=${DELAY}:all=1,${GRIT_FILTER}volume=${VGAIN}dB[v];"
FILTER+="[i][v]amix=inputs=2:duration=first:dropout_transition=0:normalize=0[m];"
FILTER+="[m]loudnorm=I=${LUFS}:TP=-1.0:LRA=11,aresample=44100[out]"

extra=""
((AUTO_LEVEL)) && extra+=", auto-level"
awk -v d="$DELAY" 'BEGIN { exit !(d > 0) }' && extra+=", delay ${DELAY} ms"
awk -v g="$VGRIT" 'BEGIN { exit !(g > 0) }' && extra+=", grit ${VGRIT}"
log "Mixing (vocal ${VGAIN} dB, inst ${IGAIN} dB, target ${LUFS} LUFS${extra}) → $OUT"
ffmpeg -nostdin -hide_banner -loglevel error -y -i "$INST" -i "$VOC_IN" \
  -filter_complex "$FILTER" -map "[out]" -c:a libmp3lame -b:a "$BITRATE" "$OUT"
ok "Wrote $OUT ($(printf '%.1f' "$(audio_duration "$OUT")")s)"
