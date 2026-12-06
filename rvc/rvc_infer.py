#!/usr/bin/env python3
"""Headless, CPU-only RVC inference CLI for the parody stack.

Uses upstream RVC (RVC-Project/Retrieval-based-Voice-Conversion-WebUI)
synthesizer + RMVPE + pipeline code (vendored under ./infer, MIT license),
with a fairseq-free HuBERT loader (infer/hubert.py).

Example:
  python rvc_infer.py -i vocals.wav -o ai_vocals.wav -m models/voices/Bob.pth \
      --index models/voices/Bob.index --pitch -2
"""

import argparse
import logging
import os
import subprocess
import sys
import time
import warnings
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
warnings.filterwarnings("ignore", category=FutureWarning)
warnings.filterwarnings("ignore", category=UserWarning)

import numpy as np  # noqa: E402
import soundfile as sf  # noqa: E402
import torch  # noqa: E402

SR_ALIASES = {"32k": 32000, "40k": 40000, "48k": 48000}


class CpuConfig:
    device = "cpu"
    is_half = False
    # RVC's low-memory slicing preset (seconds): pad / query / center / max.
    x_pad, x_query, x_center, x_max = 1, 5, 30, 32


def load_audio_16k(path):
    cmd = [
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
        "-i", str(path), "-f", "f32le", "-acodec", "pcm_f32le",
        "-ac", "1", "-ar", "16000", "-",
    ]
    raw = subprocess.run(cmd, check=True, capture_output=True).stdout
    return np.frombuffer(raw, dtype=np.float32).copy()


def load_voice(pth_path):
    from infer.module.models import (
        SynthesizerTrnMs256NSFsid,
        SynthesizerTrnMs256NSFsid_nono,
        SynthesizerTrnMs768NSFsid,
        SynthesizerTrnMs768NSFsid_nono,
    )

    try:
        cpt = torch.load(pth_path, map_location="cpu", weights_only=True)
    except Exception:
        # Some community models pickle extra metadata (e.g. numpy scalars).
        cpt = torch.load(pth_path, map_location="cpu", weights_only=False)
    if "weight" not in cpt or "config" not in cpt:
        raise SystemExit(
            f"{pth_path} is not an RVC inference model (needs 'weight' + 'config'). "
            "Use the small exported .pth (e.g. 'MyVoice.pth'), not a G_/D_ training checkpoint."
        )
    cfg = list(cpt["config"])
    if isinstance(cfg[-1], str):
        cfg[-1] = SR_ALIASES.get(cfg[-1], cfg[-1])
    tgt_sr = int(cfg[-1])
    cfg[-3] = cpt["weight"]["emb_g.weight"].shape[0]  # n_spk
    if_f0 = int(cpt.get("f0", 1))
    version = cpt.get("version", "v1")
    cls = {
        ("v1", 1): SynthesizerTrnMs256NSFsid,
        ("v1", 0): SynthesizerTrnMs256NSFsid_nono,
        ("v2", 1): SynthesizerTrnMs768NSFsid,
        ("v2", 0): SynthesizerTrnMs768NSFsid_nono,
    }[(version, if_f0)]
    net_g = cls(*cfg, is_half=False)
    if hasattr(net_g, "enc_q"):
        del net_g.enc_q
    missing, unexpected = net_g.load_state_dict(cpt["weight"], strict=False)
    missing = [k for k in missing if not k.startswith("enc_q.")]
    if missing:
        raise SystemExit(f"Voice model is missing weights: {missing[:8]} ...")
    return net_g.eval().float(), tgt_sr, if_f0, version


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-i", "--input", required=True, help="input vocal track (any ffmpeg format)")
    ap.add_argument("-o", "--output", required=True, help="output .wav path")
    ap.add_argument("-m", "--model", required=True, help="RVC voice model .pth")
    ap.add_argument("--index", default="", help="optional .index file for the voice")
    ap.add_argument("--pitch", type=float, default=0, help="pitch shift in semitones")
    ap.add_argument("--f0-method", default="rmvpe", choices=["rmvpe", "pm"])
    ap.add_argument("--index-rate", type=float, default=0.75, help="0..1 feature retrieval strength")
    ap.add_argument("--protect", type=float, default=0.33, help="0..0.5 consonant/breath protection")
    ap.add_argument("--rms-mix-rate", type=float, default=0.25, help="0..1, 1 = keep converted loudness envelope")
    ap.add_argument("--f0-filter", type=int, default=3, help="odd median filter size on F0 to suppress octave glitches, 0=off")
    ap.add_argument("--speaker-id", type=int, default=0)
    ap.add_argument("--resample-sr", type=int, default=0, help="output sample rate (0 = model native)")
    ap.add_argument("--base-dir", default=str(HERE.parent / "models" / "base"),
                    help="folder containing hubert_base.pt and rmvpe.pt")
    ap.add_argument("--threads", type=int, default=os.cpu_count() or 4)
    args = ap.parse_args()

    logging.basicConfig(level=logging.WARNING, format="[rvc] %(message)s")
    torch.set_num_threads(args.threads)
    base = Path(args.base_dir)
    for f in ("hubert_base.pt", "rmvpe.pt"):
        if not (base / f).is_file():
            raise SystemExit(f"Missing base model: {base / f}")
    os.environ["rmvpe_root"] = str(base)

    from infer.hubert import load_hubert
    from infer.vc.pipeline import Pipeline

    t0 = time.time()
    print(f"[rvc] loading voice model {args.model}", flush=True)
    net_g, tgt_sr, if_f0, version = load_voice(args.model)
    print(f"[rvc]   version={version} f0={if_f0} sr={tgt_sr}", flush=True)
    hubert = load_hubert(str(base / "hubert_base.pt"))
    audio = load_audio_16k(args.input)
    peak = np.abs(audio).max() / 0.95 if audio.size else 0
    if peak > 1:
        audio /= peak
    print(f"[rvc] converting {audio.size / 16000:.1f}s of audio "
          f"(pitch {args.pitch:+g}, f0={args.f0_method}, index={'yes' if args.index else 'no'})", flush=True)

    pipe = Pipeline(tgt_sr, CpuConfig())
    times = [0, 0, 0]
    index = args.index if args.index and os.path.isfile(args.index) else ""
    with torch.inference_mode():
        out = pipe.pipeline(
            hubert, net_g, args.speaker_id, audio, times, args.pitch,
            args.f0_method, index, args.index_rate, if_f0, tgt_sr,
            args.resample_sr, args.rms_mix_rate, version, args.protect,
            filter_radius=args.f0_filter,
        )
    out_sr = args.resample_sr if args.resample_sr >= 16000 and args.resample_sr != tgt_sr else tgt_sr
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    sf.write(args.output, out, out_sr, subtype="PCM_16")
    print(f"[rvc] wrote {args.output} ({out_sr} Hz) in {time.time() - t0:.1f}s "
          f"[hubert {times[0]:.1f}s, f0 {times[1]:.1f}s, synth {times[2]:.1f}s]", flush=True)


if __name__ == "__main__":
    main()
