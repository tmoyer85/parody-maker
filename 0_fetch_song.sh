#!/usr/bin/env bash
# Stage 0 — Download a YouTube song into projects/<slug>/input/original.mp3.
#
# Usage: 0_fetch_song.sh <youtube_url> [--project|-p <slug>] [--separate]
# Note: intended for royalty-free, Creative Commons, or audio you own/have rights to use.
set -euo pipefail
LOG_TAG=song
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help || $# -eq 0 ]] && usage 0

URL="$1"; shift
PROJECT=""; SEPARATE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--project) PROJECT="$2"; shift 2 ;;
    --separate)   SEPARATE=1; shift ;;
    -h|--help)    usage 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

require_cmds yt-dlp ffmpeg
log "Inspecting metadata for $URL"
META="$(yt-dlp --no-playlist --js-runtimes node --skip-download --print title --print duration_string "$URL")"
TITLE="$(printf '%s\n' "$META" | sed -n '1p')"
DURATION="$(printf '%s\n' "$META" | sed -n '2p')"
[[ -n "$TITLE" ]] || die "Could not fetch title for $URL"

if [[ -z "$PROJECT" ]]; then
  PROJECT="$("$STACK_DIR/drive_sync.sh" slug "$TITLE")"
fi
PDIR="$STACK_DIR/projects/$PROJECT"
mkdir -p "$PDIR/input" "$PDIR/work/full" "$PDIR/output"

log "Downloading '$TITLE' ($DURATION) → projects/$PROJECT/input/original.mp3"
yt-dlp --no-playlist --js-runtimes node -x --audio-format mp3 --audio-quality 0 \
  --force-overwrites -o "$PDIR/input/original.%(ext)s" "$URL"

cat > "$PDIR/source.txt" <<EOF
title: $TITLE
url: $URL
duration: $DURATION
slug: $PROJECT
downloaded_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
ok "Saved projects/$PROJECT/input/original.mp3"

if ((SEPARATE)); then
  "$STACK_DIR/1_separate.sh" "$PDIR/input/original.mp3" "$PDIR/work/full"
fi
