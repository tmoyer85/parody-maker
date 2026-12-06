![Parody Maker Banner](assets/banner.png)

# Parody Maker — 100% Local CLI AI Audio Parody Pipeline (Raspberry Pi 5, CPU-Only)

A headless, 100% CLI-based AI audio parody studio designed to run **CPU-only on an 8 GB Raspberry Pi 5 (ARM64 Debian/Raspberry Pi OS)** — no NVIDIA GPU, no cloud compute fees, and no WebUI required.

```
original.mp3 ──► 1_separate.sh (Demucs htdemucs) ──► no_vocals.wav ──┐
my_vocals.wav ─► 2_convert.sh  (RVC v1/v2, RMVPE) ─► ai_vocals.wav ──┴─► 3_mix.sh (auto-level + grit + loudnorm) ─► final_parody.mp3
```

## Features
- **CPU-only ARM64 stack:** Isolated Python 3.12 environment (`uv`) with CPU PyTorch `2.8.0`, Demucs `4.0.1`, `faiss-cpu`, `librosa`, and `ffmpeg`.
- **Fairseq-free RVC v2 engine:** Loads `hubert_base.pt` directly into `torchaudio`'s HuBERT-Base alongside `rmvpe.pt` pitch extraction and a 3-frame F0 median glitch filter — eliminating `fairseq` and `transformers` build issues on ARM64 / Python 3.12.
- **Automated vocal diagnostics (`analyze_take.sh`):** Measures vocal onset (`--start`), 10 ms RMS beat offset (`--vocal-delay`), median F0 octave shift (`--pitch`), and instrumental dynamic swing (`--auto-level`).
- **Studio mixing (`3_mix.sh`):** Section-tracking `--auto-level` vocal rider (`rvc/auto_level.py`), optional `--vocal-grit` preamp saturation/presence, and `-14 LUFS` `loudnorm`.
- **Per-song workspaces & instant re-mixes:** `projects/<slug>/` isolation with auto-saved `settings.conf`, 15-second `--sample` auditioning, and `--mix-only` tweaks in ~17 seconds without re-running Demucs or RVC.
- **Optional Google Drive sync (`drive_sync.sh`):** Push stripped backing tracks (`no_vocals.wav`) to Drive, record parody vocals on your phone/other devices, and pull them back automatically.

---

## Requirements & Setup

### Hardware & OS
- Raspberry Pi 5 (8 GB RAM recommended, 64-bit Debian Trixie / Bookworm ARM64) or any Linux x86_64/ARM64 host
- **Swap:** At least **4 GB total swap** is recommended so full-track RVC (~4.8 GB peak RSS) does not OOM an 8 GB Pi 5:
  ```bash
  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile
  sudo swapon -p 10 /swapfile && echo '/swapfile none swap sw,pri=10 0 0' | sudo tee -a /etc/fstab
  ```

### System Packages & Install
Install system dependencies (`uv` from Astral, plus Debian packages):
```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
sudo apt update && sudo apt install -y ffmpeg libsndfile1 libportaudio2 soundstretch yt-dlp
```

Clone and run `./setup.sh` (creates Python 3.12 `.venv`, installs CPU PyTorch + Demucs + RVC deps, and downloads `hubert_base.pt` & `rmvpe.pt` into `models/base/`):
```bash
git clone https://github.com/tmoyer85/parody-maker.git
cd parody-maker
./setup.sh
./smoke_test.sh   # generates a 20 s dummy sine-wave test and verifies trimming, Demucs & FFmpeg
```

---

## End-to-End Per-Song Workflow

### 1. Prepare a song project
Create a project folder under `projects/<slug>/` and drop in your backing song (`input/original.mp3` or `.wav`), or fetch a royalty-free / Creative Commons track with `0_fetch_song.sh`:
```bash
mkdir -p projects/my-song/{input,work/full,output}
cp /path/to/song.mp3 projects/my-song/input/original.mp3
./1_separate.sh projects/my-song/input/original.mp3 projects/my-song/work/full
# Produces no_vocals.wav (karaoke instrumental) and vocals.wav (original vocal stem)

# Or fetch & separate a royalty-free / CC-licensed track directly:
# ./0_fetch_song.sh "<url>" -p my-song --separate
```

### 2. Get an RVC v2 voice model
Search Hugging Face for `.pth` + `.index` voice models (or drop your own `.pth` and `.index` files into `models/voices/<voice_name>/`):
```bash
./0_fetch_voice.sh --search "Vocalist Name"
./0_fetch_voice.sh my_voice owner/repo-name
```

### 3. Record your parody take & analyze timing/pitch
Listen to `projects/my-song/work/full/no_vocals.wav` on headphones, record your vocals, and save to `projects/my-song/input/my_vocals.wav`. Then run diagnostics:
```bash
./analyze_take.sh -p my-song
```
This prints the original vocal onset time, exact millisecond beat offset (`--vocal-delay`), recommended octave pitch shift (`--pitch`), and whether `--auto-level` is needed.

### 4. Preview (15 s), render full track, and tweak in seconds
```bash
# 15-second preview (auto-sync detects start, delay, and octave pitch)
./run_parody.sh -p my-song --sample --auto-sync --voice my_voice

# Render full track (--auto-level defaults ON in full mode; saves settings.conf)
./run_parody.sh -p my-song --auto-sync --voice my_voice --vocal-grit 0.45

# Fast mix tweaks (~17s) using cached Demucs + RVC stems and saved settings.conf
./run_parody.sh -p my-song --mix-only --vocal-gain 1.5
```
Run `./run_parody.sh --help` for all flags (`--inst-gain`, `--index-rate`, `--protect`, `--rms-mix-rate`, `--f0-filter`, `--no-auto-level`, `--force-separate`, etc.).

---

## Optional Google Drive Sync
To record vocals on your phone or another device and sync stems/mixes via Drive (`gdrive` CLI):
1. Copy `drive.conf.example` to `drive.conf` and fill in your Google Drive folder IDs.
2. Sync per-song folders (`Parody-Maker/<slug>/`):
   ```bash
   ./drive_sync.sh push my-song       # uploads original.mp3, no_vocals.wav, orig_vocals.wav
   ./drive_sync.sh pull my-song       # downloads your uploaded recording → projects/my-song/input/my_vocals.wav
   ./drive_sync.sh ls my-song         # lists folder contents & Drive URL
   ./run_parody.sh -p my-song --mix-only --drive my-song
   ```
*(Demucs's extracted vocal stem is uploaded as `orig_vocals.wav` so it never collides with user recordings named `Vocals.wav`.)*

---

## Raspberry Pi 5 Measured Benchmarks (3:44 Track, CPU-Only)
| Stage | Wall Time | Peak RSS |
|---|---|---|
| Stage 1 — Demucs (`htdemucs`, `-j 4 --segment 7`) | ~10 min (`598s`) | ~3.3 GB |
| Stage 2 — 15s RVC v2 sample preview | ~70s | ~3.3 GB |
| Stage 2 — Full-track RVC v2 (`222s` vocals) | ~15 min (`904s`) | ~4.8 GB |
| Stage 3 — `--mix-only` (`--auto-level` + FFmpeg) | **~17s** | < 300 MB |

---

## Technical Notes
- **Demucs pinned to `4.0.1`:** `4.1.0` pulls in `sphn` (Rust), which currently fails to build on ARM64 Linux.
- **Headless RVC:** Vendored inference modules under `rvc/infer/` (MIT license, see [rvc/LICENSE.RVC](rvc/LICENSE.RVC)) with CUDA graphs stubbed for CPU (`rvc/tools/cuda_graph.py`), lazy optional `parselmouth` import (`rmvpe` works out of the box), and `rvc/infer/hubert.py` loading fairseq `hubert_base.pt` into `torchaudio.models.hubert_base()`.

## Responsible Use & Credits
- Intended for personal, educational, and creative use with royalty-free, Creative Commons, or properly licensed audio and consensual voice models. Do not redistribute copyrighted tracks or publish unauthorized voice clones commercially.
- Built on [RVC (Retrieval-based-Voice-Conversion-WebUI)](https://github.com/RVC-Project/Retrieval-based-Voice-Conversion-WebUI) (MIT, `rvc/LICENSE.RVC`) and Meta's [Demucs](https://github.com/facebookresearch/demucs) (MIT).
- Repository code is released under the [MIT License](LICENSE).
