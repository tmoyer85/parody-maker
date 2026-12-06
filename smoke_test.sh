#!/usr/bin/env bash
# smoke_test.sh — generate 20 s of dummy sine-wave audio and run the pipeline in --sample mode.
#
# Creates test/dummy_song.mp3 (bass + "melody" + "vocal" tones) and test/dummy_vocals.wav,
# then runs: ./run_parody.sh --sample --yes --song test/dummy_song.mp3 --vocals test/dummy_vocals.wav
# RVC is skipped automatically if models/voices/ contains no .pth (or pass a --voice here).
set -euo pipefail
LOG_TAG=smoke
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
cd "$STACK_DIR"
mkdir -p test

log "Generating 20 s dummy audio with ffmpeg"
ffmpeg -nostdin -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=110:duration=20" \
  -f lavfi -i "sine=frequency=440:duration=20" \
  -f lavfi -i "sine=frequency=660:duration=20,tremolo=f=5:d=0.6" \
  -filter_complex "[0]volume=0.5[a];[1]volume=0.25[b];[2]volume=0.35[c];[a][b][c]amix=inputs=3:normalize=0,aformat=channel_layouts=stereo" \
  -ar 44100 -c:a libmp3lame -b:a 192k test/dummy_song.mp3
ffmpeg -nostdin -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=523.25:duration=20,tremolo=f=4:d=0.7,volume=0.5" \
  -ar 44100 -ac 1 test/dummy_vocals.wav

./run_parody.sh --sample --yes --song test/dummy_song.mp3 --vocals test/dummy_vocals.wav "$@"

OUT=output/sample_parody.mp3
dur=$(audio_duration "$OUT")
for f in work/sample/original_clip.wav work/sample/no_vocals.wav work/sample/vocals.wav "$OUT"; do
  [[ -s "$f" ]] || die "Expected output missing: $f"
done
awk -v d="$dur" 'BEGIN { exit !(d > 14.5 && d < 15.5) }' || die "Sample length ${dur}s, expected ~15s"
ok "SMOKE TEST PASSED: $OUT is ${dur}s"
