# shellcheck shell=bash
# Shared helpers for the parody-stack scripts. Source, don't execute.

STACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV_PY="$STACK_DIR/.venv/bin/python"
export TORCH_HOME="$STACK_DIR/models/torch"          # Demucs weights live here, not ~/.cache
export HAILORT_LOGGER_PATH=/tmp/hailort.log
export OMP_NUM_THREADS="${OMP_NUM_THREADS:-4}"
export PYTHONWARNINGS="${PYTHONWARNINGS:-ignore}"

if [[ -t 2 ]]; then C_B=$'\e[1m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_G=$'\e[32m'; C_0=$'\e[0m'; else C_B= C_Y= C_R= C_G= C_0=; fi
log()  { printf '%s[%s]%s %s\n' "$C_B" "${LOG_TAG:-parody}" "$C_0" "$*" >&2; }
warn() { printf '%s[%s] WARNING:%s %s\n' "$C_Y" "${LOG_TAG:-parody}" "$C_0" "$*" >&2; }
die()  { printf '%s[%s] ERROR:%s %s\n' "$C_R" "${LOG_TAG:-parody}" "$C_0" "$*" >&2; exit 1; }
ok()   { printf '%s[%s]%s %s\n' "$C_G" "${LOG_TAG:-parody}" "$C_0" "$*" >&2; }

require_venv() {
  [[ -x "$VENV_PY" ]] || die "Python venv missing at $STACK_DIR/.venv (see README.md to recreate)."
}

require_cmds() {
  local c missing=()
  for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
  ((${#missing[@]} == 0)) || die "Missing system command(s): ${missing[*]}"
}

# Total swap in MiB (rounded to nearest MiB so a 4 GiB swapfile with 4 KiB header = 4096).
swap_mib() { awk '/^SwapTotal:/ {printf "%d", ($2 + 512) / 1024}' /proc/meminfo; }

# Warn (and optionally ask) when swap < 4 GiB before heavy models run.
# Honors ASSUME_YES=1 to skip the interactive prompt.
check_swap() {
  [[ "${SWAP_CHECKED:-0}" == 1 ]] && return 0
  export SWAP_CHECKED=1
  local s; s=$(swap_mib)
  if (( s < 4096 )); then
    warn "Swap is only ${s} MiB (< 4096 MiB). Demucs/RVC on long tracks can push 8 GB RAM into OOM."
    warn "Mitigations: close browsers, use --sample first, or enlarge swap (see README.md)."
    if [[ "${ASSUME_YES:-0}" != 1 && -t 0 ]]; then
      read -r -p "Continue anyway? [y/N] " ans
      [[ "$ans" =~ ^[Yy] ]] || die "Aborted by user (low swap)."
    fi
  fi
}

# Duration of an audio file in seconds (float).
audio_duration() {
  ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$1" 2>/dev/null
}

# Run a command and print wall time + peak RSS (GNU time if available).
timed() {
  local label="$1"; shift
  local t0=$SECONDS
  if [[ -x /usr/bin/time ]]; then
    local tf; tf=$(mktemp)
    /usr/bin/time -f '%M' -o "$tf" "$@" || { local rc=$?; rm -f "$tf"; return $rc; }
    local kb; kb=$(tail -1 "$tf"); rm -f "$tf"
    log "$label finished in $((SECONDS - t0))s (peak RSS $((kb / 1024)) MiB)"
  else
    # Fallback: measure peak RSS of the child via Python's resource module.
    local kb
    kb=$("$VENV_PY" -c 'import resource,subprocess,sys
rc=subprocess.call(sys.argv[1:], stdout=sys.stderr)
print(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss); sys.exit(rc)' "$@") || return $?
    log "$label finished in $((SECONDS - t0))s (peak RSS $((kb / 1024)) MiB)"
  fi
}
