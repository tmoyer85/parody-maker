#!/usr/bin/env bash
# Analyze your vocal take against extracted original vocals for onset, delay, pitch & dynamics.
#
# Usage:
#   analyze_take.sh [--project|-p <slug>] [--json]
#   analyze_take.sh <user_vocals> <orig_vocals> [instrumental] [--json]
set -euo pipefail
LOG_TAG=analyze
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help ]] && usage 0

PROJECT=""
JSON_FLAG=()
POS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--project) PROJECT="$2"; shift 2 ;;
    --json) JSON_FLAG=(--json); shift ;;
    -h|--help) usage 0 ;;
    *) POS+=("$1"); shift ;;
  esac
done

require_venv
if [[ ${#POS[@]} -ge 2 ]]; then
  USER_VOX="${POS[0]}"
  ORIG_VOX="${POS[1]}"
  INST="${POS[2]:-}"
else
  BASE="$STACK_DIR"
  [[ -n "$PROJECT" ]] && BASE="$STACK_DIR/projects/$PROJECT"
  USER_VOX="$BASE/input/my_vocals.wav"
  ORIG_VOX="$BASE/work/full/vocals.wav"
  INST="$BASE/work/full/no_vocals.wav"
fi

[[ -f "$USER_VOX" ]] || die "User vocals not found: $USER_VOX"
[[ -f "$ORIG_VOX" ]] || die "Original vocals not found: $ORIG_VOX"
ARGS=("$USER_VOX" "$ORIG_VOX")
[[ -n "$INST" && -f "$INST" ]] && ARGS+=("$INST")
exec "$VENV_PY" "$STACK_DIR/rvc/analyze_take.py" "${ARGS[@]}" "${JSON_FLAG[@]}"
