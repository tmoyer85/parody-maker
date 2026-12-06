#!/usr/bin/env python3
"""Section-tracking vocal rider for parody-stack.

Measures the macro loudness contour of the instrumental track (100 ms hops,
4.0 s smoothing) and rides vocal gain smoothly so vocals stay tucked cleanly
in quiet verses while cutting clearly through loud choruses.
"""

import argparse
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.ndimage import uniform_filter1d


def hop_rms_db(mono: np.ndarray, sr: int, hop_sec: float = 0.1) -> np.ndarray:
    hop = max(1, int(round(hop_sec * sr)))
    n_hops = max(1, len(mono) // hop)
    if len(mono) < hop:
        rms = np.array([float(np.sqrt(np.mean(mono**2)))], dtype=np.float32)
    else:
        trimmed = mono[: n_hops * hop].reshape(n_hops, hop)
        rms = np.sqrt(np.mean(trimmed**2, axis=1))
    return 20.0 * np.log10(np.maximum(rms, 1e-6))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("instrumental", help="path to instrumental audio (.wav)")
    ap.add_argument("vocals", help="path to vocal audio (.wav)")
    ap.add_argument("output", help="path to leveled output (.wav)")
    ap.add_argument("--delay-ms", type=float, default=0.0, help="vocal delay applied later in mix")
    ap.add_argument("--offset-db", type=float, default=0.5, help="target vocal offset vs chorus instrumental")
    ap.add_argument("--slope", type=float, default=0.65, help="tracking slope (0=flat, 1=1:1 with inst)")
    args = ap.parse_args()

    inst, sr_i = sf.read(args.instrumental, dtype="float32")
    voc, sr_v = sf.read(args.vocals, dtype="float32")
    inst_mono = inst.mean(axis=1) if inst.ndim > 1 else inst
    voc_mono = voc.mean(axis=1) if voc.ndim > 1 else voc

    hop_sec = 0.1
    inst_db = hop_rms_db(inst_mono, sr_i, hop_sec)
    voc_db = hop_rms_db(voc_mono, sr_v, hop_sec)

    # Smooth instrumental over 4.0s (40 x 100ms hops) and clamp to musical range.
    inst_macro_all = np.clip(uniform_filter1d(inst_db, size=40, mode="nearest"), -28.0, -10.0)

    # Align each vocal 100ms frame with where it actually lands in the instrumental (+delay_ms).
    delay_hops = max(0, int(round((args.delay_ms / 1000.0) / hop_sec)))
    idx = np.clip(np.arange(len(voc_db)) + delay_hops, 0, len(inst_macro_all) - 1)
    inst_macro_db = inst_macro_all[idx]

    inst_ref_db = float(np.percentile(inst_macro_all, 85))
    active = voc_db[voc_db > -35.0]
    voc_active_db = float(np.median(active)) if active.size else -20.0

    gain_db = (inst_ref_db + args.offset_db - voc_active_db) + args.slope * (
        inst_macro_db - inst_ref_db
    )
    gain_db = np.clip(gain_db, -6.0, 6.0)
    gain_db = uniform_filter1d(gain_db, size=30, mode="nearest")

    # Interpolate 100ms frame gains cleanly to per-sample gain curve.
    frame_centers = (np.arange(len(gain_db)) + 0.5) * (hop_sec * sr_v)
    sample_idx = np.arange(len(voc), dtype=np.float64)
    per_sample_db = np.interp(sample_idx, frame_centers, gain_db)
    gain_lin = np.power(10.0, per_sample_db / 20.0).astype(np.float32)

    if voc.ndim > 1:
        leveled = voc * gain_lin[:, None]
    else:
        leveled = voc * gain_lin

    peak = float(np.max(np.abs(leveled))) if leveled.size else 0.0
    if peak > 0.98:
        leveled = leveled * (0.98 / peak)

    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    sf.write(args.output, leveled, sr_v, subtype="PCM_16")
    print(
        f"[auto-level] inst_ref={inst_ref_db:+.1f} dBFS, voc_active={voc_active_db:+.1f} dBFS, "
        f"gain={gain_db.min():+.1f}/{np.median(gain_db):+.1f}/{gain_db.max():+.1f} dB (min/med/max)",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
