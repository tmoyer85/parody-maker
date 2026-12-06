#!/usr/bin/env bash
# Sync parody stems, vocal takes, and final mixes with Google Drive (Parody-Maker/).
#
# Usage:
#   drive_sync.sh slug "<song title>"
#   drive_sync.sh ls [<song_or_slug>]
#   drive_sync.sh push <song_or_slug> [--stems|--outputs|--all|--file <path>] [--dry-run]
#   drive_sync.sh pull <song_or_slug> [--out <path>]
#
# Subfolder names abbreviate the song title into a short kebab-case slug
# (e.g. "Artist Name - My Song (Official Audio)" -> my-song).
set -euo pipefail
LOG_TAG=drive
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
CONF="$STACK_DIR/drive.conf"
DRIVE_ROOT_NAME="Parody-Maker"
DRIVE_ROOT_ID="YOUR_PARODY_MAKER_FOLDER_ID"
if [[ -f "$CONF" ]]; then source "$CONF"; fi

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[[ "${1:-}" == -h || "${1:-}" == --help || $# -eq 0 ]] && usage 0

PY="/usr/bin/python3"
[[ -x "$PY" ]] || PY="$(command -v python3)"

slugify() {
  "$PY" - "$1" <<'PY'
import re, sys
s = sys.argv[1].strip()
if " - " in s:
    s = s.split(" - ", 1)[1]
s = re.sub(r"\([^)]*\)|\[[^\]]*\]", " ", s)
s = re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")
if len(s) > 24:
    cut = s[:24]
    if "-" in cut:
        cut = cut.rsplit("-", 1)[0]
    s = cut or s[:24]
print(s or "parody")
PY
}

find_in_json() {
  # Usage: find_in_json <json> <name> [<mimeType>]
  "$PY" - "$1" "$2" "${3:-}" <<'PY'
import json, sys
items = json.loads(sys.argv[1] or "[]")
name, mime = sys.argv[2], sys.argv[3]
for item in items:
    if item.get("name") == name and (not mime or item.get("mimeType") == mime):
        print(item.get("id", ""))
        break
PY
}

extract_created_id() {
  "$PY" - "$1" <<'PY'
import json, re, sys
raw = sys.argv[1].strip()
try:
    data = json.loads(raw)
    if isinstance(data, list):
        data = data[0] if data else {}
    if isinstance(data, dict) and data.get("id"):
        print(data["id"])
        sys.exit(0)
except Exception:
    pass
m = re.search(r"\bID:\s*([A-Za-z0-9_-]+)", raw)
if m:
    print(m.group(1))
PY
}

list_folder_table() {
  "$PY" - "$1" <<'PY'
import json, sys
items = json.loads(sys.argv[1] or "[]")
if not items:
    print("  (empty)")
    sys.exit(0)
for item in sorted(items, key=lambda x: (x.get("mimeType") != "application/vnd.google-apps.folder", x.get("name", "").lower())):
    is_dir = item.get("mimeType") == "application/vnd.google-apps.folder"
    kind = "DIR " if is_dir else "FILE"
    size = item.get("size")
    sz = f"{int(size)/(1024*1024):.1f} MB" if size and str(size).isdigit() else "-"
    mod = (item.get("modifiedTime") or "")[:19].replace("T", " ")
    print(f"  [{kind}] {item.get('name',''):<28} {sz:>10}  {mod}  ({item.get('id','')})")
PY
}

pick_vocal_json() {
  "$PY" - "$1" <<'PY'
import json, os, sys
items = json.loads(sys.argv[1] or "[]")
ignore = {"original.mp3", "no_vocals.wav", "orig_vocals.wav", "sample_parody.mp3", "final_parody.mp3"}
audio_exts = {".wav", ".mp3", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".webm"}
candidates = []
for item in items:
    if item.get("mimeType") == "application/vnd.google-apps.folder":
        continue
    name = item.get("name", "")
    if name.lower() in ignore:
        continue
    stem, ext = os.path.splitext(name.lower())
    if ext not in audio_exts:
        continue
    pref = 0 if stem == "my_vocals" else 1
    candidates.append((pref, item.get("modifiedTime") or "", name, item.get("id", "")))
if not candidates:
    sys.exit(1)
# Prefer stem == my_vocals; within same preference pick most recently modified.
candidates.sort(key=lambda x: (x[0], "" if x[1] else "0"), reverse=False)
if candidates[0][0] == 0:
    chosen = max([c for c in candidates if c[0] == 0], key=lambda c: c[1])
else:
    chosen = max(candidates, key=lambda c: c[1])
print(f"{chosen[3]}\t{chosen[2]}")
PY
}

require_gdrive() {
  [[ -f "$CONF" ]] || die "Missing Drive config: $CONF (copy drive.conf.example to drive.conf and set DRIVE_ROOT_ID)"
  require_cmds gdrive
}

run_gdrive() {
  local out
  if ! out="$(gdrive "$@")"; then
    die "gdrive $* failed (in Antigravity sessions, invoke bare 'gdrive' directly; standalone use requires 'gdrive auth login')."
  fi
  printf '%s' "$out"
}

resolve_song_folder() {
  local slug="$1" create="${2:-0}"
  local root_json folder_id mk_json
  root_json="$(run_gdrive readonly ls "$DRIVE_ROOT_ID" --json)"
  folder_id="$(find_in_json "$root_json" "$slug" "application/vnd.google-apps.folder")"
  if [[ -z "$folder_id" && "$create" == 1 ]]; then
    log "Creating Drive folder $DRIVE_ROOT_NAME/$slug/"
    mk_json="$(run_gdrive mutate mkdir "$slug" --parent "$DRIVE_ROOT_ID" --json)"
    folder_id="$(extract_created_id "$mk_json")"
    if [[ -z "$folder_id" ]]; then
      root_json="$(run_gdrive readonly ls "$DRIVE_ROOT_ID" --json)"
      folder_id="$(find_in_json "$root_json" "$slug" "application/vnd.google-apps.folder")"
    fi
  fi
  printf '%s' "$folder_id"
}

CMD="$1"; shift
case "$CMD" in
  slug)
    [[ $# -ge 1 ]] || usage 1
    slugify "$1"
    ;;

  ls)
    require_gdrive
    if [[ $# -eq 0 ]]; then
      log "Listing $DRIVE_ROOT_NAME/ ($DRIVE_ROOT_ID)"
      ROOT_JSON="$(run_gdrive readonly ls "$DRIVE_ROOT_ID" --json)"
      list_folder_table "$ROOT_JSON"
      run_gdrive readonly url "$DRIVE_ROOT_ID"; echo
    else
      SLUG="$(slugify "$1")"
      FOLDER_ID="$(resolve_song_folder "$SLUG" 0)"
      [[ -n "$FOLDER_ID" ]] || die "Folder '$SLUG' not found under $DRIVE_ROOT_NAME/"
      log "Listing $DRIVE_ROOT_NAME/$SLUG/ ($FOLDER_ID)"
      FOLDER_JSON="$(run_gdrive readonly ls "$FOLDER_ID" --json)"
      list_folder_table "$FOLDER_JSON"
      run_gdrive readonly url "$FOLDER_ID"; echo
    fi
    ;;

  push)
    [[ $# -ge 1 ]] || usage 1
    SONG_ARG="$1"; shift
    SLUG="$(slugify "$SONG_ARG")"
    BASE_DIR="$STACK_DIR"
    [[ -d "$STACK_DIR/projects/$SLUG" ]] && BASE_DIR="$STACK_DIR/projects/$SLUG"
    MODE="stems"
    DRY_RUN=0
    FILES=()
    REMOTE_NAMES=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --stems)   MODE="stems"; shift ;;
        --outputs) MODE="outputs"; shift ;;
        --all)     MODE="all"; shift ;;
        --file)    MODE="files"; FILES+=("$2"); REMOTE_NAMES+=("$(basename "$2")"); shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage 0 ;;
        *) die "Unknown option for push: $1" ;;
      esac
    done
    if [[ "$MODE" == "stems" || "$MODE" == "all" ]]; then
      [[ -f "$BASE_DIR/input/original.mp3" ]] && { FILES+=("$BASE_DIR/input/original.mp3"); REMOTE_NAMES+=("original.mp3"); }
      [[ -f "$BASE_DIR/work/full/no_vocals.wav" ]] && { FILES+=("$BASE_DIR/work/full/no_vocals.wav"); REMOTE_NAMES+=("no_vocals.wav"); }
      [[ -f "$BASE_DIR/work/full/vocals.wav" ]] && { FILES+=("$BASE_DIR/work/full/vocals.wav"); REMOTE_NAMES+=("orig_vocals.wav"); }
    fi
    if [[ "$MODE" == "outputs" || "$MODE" == "all" ]]; then
      for f in "$BASE_DIR/output/sample_parody.mp3" "$BASE_DIR/output/final_parody.mp3"; do
        [[ -f "$f" ]] && { FILES+=("$f"); REMOTE_NAMES+=("$(basename "$f")"); }
      done
    fi
    ((${#FILES[@]} > 0)) || die "No local files found to upload for mode '$MODE' in $BASE_DIR."
    for f in "${FILES[@]}"; do
      [[ -f "$f" ]] || die "File not found: $f"
    done

    if ((DRY_RUN)); then
      log "Dry run for $DRIVE_ROOT_NAME/$SLUG/ (source: ${BASE_DIR#$STACK_DIR/}):"
      printf 'gdrive mutate mkdir "%s" --parent %s --json\n' "$SLUG" "$DRIVE_ROOT_ID"
      for i in "${!FILES[@]}"; do
        f="${FILES[$i]}"
        rname="${REMOTE_NAMES[$i]}"
        if [[ "$rname" != "$(basename "$f")" ]]; then
          printf 'cp %q "/tmp/%s" && gdrive mutate upload "/tmp/%s" --parent <FOLDER_ID>\n' "$f" "$rname" "$rname"
        else
          printf 'gdrive mutate upload %q --parent <FOLDER_ID>\n' "$f"
        fi
      done
      exit 0
    fi

    require_gdrive
    FOLDER_ID="$(resolve_song_folder "$SLUG" 1)"
    [[ -n "$FOLDER_ID" ]] || die "Could not resolve or create Drive folder '$SLUG'"

    STAGE_TMP="$(mktemp -d /tmp/parody_push.XXXXXX)"
    trap 'rm -rf "$STAGE_TMP"' EXIT
    EXISTING_JSON="$(run_gdrive readonly ls "$FOLDER_ID" --json)"
    for i in "${!FILES[@]}"; do
      f="${FILES[$i]}"
      base="${REMOTE_NAMES[$i]}"
      upload_src="$f"
      if [[ "$base" != "$(basename "$f")" ]]; then
        cp -f "$f" "$STAGE_TMP/$base"
        upload_src="$STAGE_TMP/$base"
      fi
      existing_id="$(find_in_json "$EXISTING_JSON" "$base")"
      if [[ -n "$existing_id" ]]; then
        log "Updating $base in $DRIVE_ROOT_NAME/$SLUG/"
        run_gdrive mutate update "$existing_id" "$upload_src" >/dev/null
      else
        log "Uploading $base → $DRIVE_ROOT_NAME/$SLUG/"
        run_gdrive mutate upload "$upload_src" --parent "$FOLDER_ID" >/dev/null
      fi
    done
    URL="$(run_gdrive readonly url "$FOLDER_ID")"
    ok "Synced ${#FILES[@]} file(s) to $DRIVE_ROOT_NAME/$SLUG/ ($URL)"
    ;;

  pull)
    [[ $# -ge 1 ]] || usage 1
    SONG_ARG="$1"; shift
    SLUG="$(slugify "$SONG_ARG")"
    OUT="$STACK_DIR/input/my_vocals.wav"
    [[ -d "$STACK_DIR/projects/$SLUG" ]] && OUT="$STACK_DIR/projects/$SLUG/input/my_vocals.wav"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --out) OUT="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        *) die "Unknown option for pull: $1" ;;
      esac
    done

    require_gdrive
    require_cmds ffmpeg ffprobe
    FOLDER_ID="$(resolve_song_folder "$SLUG" 0)"
    [[ -n "$FOLDER_ID" ]] || die "Folder '$SLUG' not found under $DRIVE_ROOT_NAME/"

    ITEMS_JSON="$(run_gdrive readonly ls "$FOLDER_ID" --json)"
    if ! PICK="$(pick_vocal_json "$ITEMS_JSON")"; then
      warn "No vocal recording found in $DRIVE_ROOT_NAME/$SLUG/. Folder contents:"
      list_folder_table "$ITEMS_JSON" >&2
      die "Upload your vocal recording (e.g. my_vocals.wav / .m4a / .mp3) to $DRIVE_ROOT_NAME/$SLUG/ and retry."
    fi
    FILE_ID="${PICK%%$'\t'*}"
    FILE_NAME="${PICK#*$'\t'}"

    TMP="$(mktemp -d /tmp/parody_pull.XXXXXX)"
    trap 'rm -rf "$TMP"' EXIT
    DL="$TMP/$FILE_NAME"
    log "Downloading $FILE_NAME from $DRIVE_ROOT_NAME/$SLUG/"
    run_gdrive readonly download "$FILE_ID" --out "$DL" >/dev/null

    mkdir -p "$(dirname "$OUT")"
    fmt="$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate -of csv=p=0 "$DL" 2>/dev/null || true)"
    if [[ "${FILE_NAME,,}" == *.wav && "$fmt" == "pcm_s16le,44100" ]]; then
      cp -f "$DL" "$OUT"
    else
      log "Converting $FILE_NAME ($fmt) → 44.1 kHz PCM WAV"
      ffmpeg -nostdin -hide_banner -loglevel error -y -i "$DL" -ar 44100 -c:a pcm_s16le "$OUT"
    fi
    ok "Saved vocal take → $OUT ($(printf '%.1f' "$(audio_duration "$OUT")")s)"
    ;;

  *)
    die "Unknown subcommand: $CMD (expected: slug, ls, push, pull)"
    ;;
esac
