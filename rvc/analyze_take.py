#!/usr/bin/env python3
"""Diagnostic tool comparing a user's vocal recording against the original vocals.

Measures:
  * Original vocal onset time (so --sample skips silent intros)
  * Beat timing offset via 10 ms RMS envelope cross-correlation (--vocal-delay)
  * Median vocal pitch vs original pitch (--pitch octave recommendation)
  * Instrumental dynamic swing (whether --auto-level is recommended)
"""

import argparse
import json
import sys
from pathlib import Path

import librosa
import numpy as np
import soundfile as sf


def load_mono(path: str) -> tuple[np.ndarray, int]:
    y, sr = sf.read(path, dtype="float32")
    if y.ndim > 1:
        y = y.mean(axis=1)
    return y, sr


def hop_rms(x: np.ndarray, sr: int, hop_sec: float) -> np.ndarray:
    hop = max(1, int(round(hop_sec * sr)))
    n_hops = len(x) // hop
    if n_hops < 1:
        return np.array([float(np.sqrt(np.mean(x**2)))], dtype=np.float32) if x.size else np.zeros(1, dtype=np.float32)
    return np.sqrt(np.mean(x[: n_hops * hop].reshape(n_hops, hop) ** 2, axis=1))


def find_onset_sec(orig_mono: np.ndarray, sr: int, thresh: float = 0.03) -> float:
    hop_sec = 0.05
    env = hop_rms(orig_mono, sr, hop_sec)
    run = 0
    for idx, val in enumerate(env):
        if val > thresh:
            run += 1
            if run >= 3:
                return float((idx - 2) * hop_sec)
        else:
            run = 0
    return 0.0


def fmt_hhmmss(sec: float) -> str:
    s = max(0, int(sec))
    h, rem = divmod(s, 3600)
    m, sec_i = divmod(rem, 60)
    return f"{h:02d}:{m:02d}:{sec_i:02d}"


def measure_delay_ms(
    user_mono: np.ndarray, sr_u: int, orig_mono: np.ndarray, sr_o: int, onset_sec: float
) -> tuple[int, float]:
    hop_sec = 0.01
    win_start = max(0.0, onset_sec - 4.0)
    win_dur = 45.0
    u_seg = user_mono[int(win_start * sr_u) : int((win_start + win_dur) * sr_u)]
    o_seg = orig_mono[int(win_start * sr_o) : int((win_start + win_dur) * sr_o)]
    eu = hop_rms(u_seg, sr_u, hop_sec)
    eo = hop_rms(o_seg, sr_o, hop_sec)
    n = min(len(eu), len(eo))
    if n < 200:
        return 0, 0.0
    eu = eu[:n]
    eo = eo[:n]
    eu_z = (eu - eu.mean()) / (eu.std() + 1e-9)
    eo_z = (eo - eo.mean()) / (eo.std() + 1e-9)

    min_lag = -300  # -3000 ms
    max_lag = 500   # +5000 ms
    best_corr = -1.0
    best_lag = 0
    for lag in range(min_lag, max_lag + 1):
        if lag >= 0:
            if n - lag < 100:
                continue
            c = float(np.mean(eu_z[: n - lag] * eo_z[lag:]))
        else:
            if n + lag < 100:
                continue
            c = float(np.mean(eu_z[-lag:] * eo_z[: n + lag]))
        if c > best_corr:
            best_corr = c
            best_lag = lag
    return best_lag * 10, best_corr


def median_f0(mono: np.ndarray, sr: int, start_sec: float, dur_sec: float = 20.0) -> float:
    seg = mono[int(max(0.0, start_sec) * sr) : int((max(0.0, start_sec) + dur_sec) * sr)]
    if seg.size < sr // 2:
        return 0.0
    if sr != 16000:
        seg = librosa.resample(seg, orig_sr=sr, target_sr=16000)
    f0, voiced, _ = librosa.pyin(seg, fmin=65, fmax=900, sr=16000)
    v = f0[voiced & np.isfinite(f0)]
    return float(np.median(v)) if v.size else 0.0


def measure_inst_swing(inst_path: str) -> float:
    inst_mono, sr_i = load_mono(inst_path)
    rms = hop_rms(inst_mono, sr_i, 0.1)
    db = 20.0 * np.log10(np.maximum(rms, 1e-6))
    # Smooth over 4.0s (40 x 100ms hops) using simple moving average.
    kernel = np.ones(40, dtype=np.float32) / 40.0
    smooth = np.convolve(db, kernel, mode="valid") if db.size >= 40 else db
    return float(np.percentile(smooth, 85) - np.percentile(smooth, 20))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("user_vocals", help="path to user vocal recording")
    ap.add_argument("orig_vocals", help="path to extracted original vocals")
    ap.add_argument("instrumental", nargs="?", default="", help="optional instrumental path")
    ap.add_argument("--json", action="store_true", help="output JSON instead of text report")
    args = ap.parse_args()

    for p in (args.user_vocals, args.orig_vocals):
        if not Path(p).is_file():
            raise SystemExit(f"File not found: {p}")

    user_mono, sr_u = load_mono(args.user_vocals)
    orig_mono, sr_o = load_mono(args.orig_vocals)

    onset_sec = find_onset_sec(orig_mono, sr_o)
    rec_start = fmt_hhmmss(onset_sec)
    delay_ms, sync_corr = measure_delay_ms(user_mono, sr_u, orig_mono, sr_o, onset_sec)
    rec_delay = max(0, delay_ms)

    user_start = max(0.0, onset_sec - delay_ms / 1000.0)
    user_f0 = median_f0(user_mono, sr_u, user_start, 20.0)
    orig_f0 = median_f0(orig_mono, sr_o, onset_sec, 20.0)
    if user_f0 > 0 and orig_f0 > 0:
        semitone_diff = float(12.0 * np.log2(orig_f0 / user_f0))
        rec_pitch = int(12 * round(semitone_diff / 12.0))
    else:
        semitone_diff = 0.0
        rec_pitch = 0

    inst_swing = None
    rec_auto_level = True
    if args.instrumental and Path(args.instrumental).is_file():
        inst_swing = round(measure_inst_swing(args.instrumental), 2)
        rec_auto_level = inst_swing >= 4.0

    result = {
        "orig_onset_sec": round(onset_sec, 2),
        "recommended_start": rec_start,
        "delay_ms": int(delay_ms),
        "recommended_delay_ms": int(rec_delay),
        "sync_corr": round(sync_corr, 3),
        "user_f0_hz": round(user_f0, 1),
        "orig_f0_hz": round(orig_f0, 1),
        "semitone_diff": round(semitone_diff, 2),
        "recommended_pitch": int(rec_pitch),
        "inst_swing_db": inst_swing,
        "recommend_auto_level": bool(rec_auto_level),
    }

    if args.json:
        print(json.dumps(result, indent=2))
        return 0

    print(f"Original vocal onset: {onset_sec:.2f}s  (--start {rec_start})")
    if delay_ms < 0:
        print(
            f"Beat offset:          {delay_ms:+d} ms (user behind beat; corr={sync_corr:.3f}; clamping --vocal-delay 0)"
        )
    else:
        print(
            f"Beat offset:          {delay_ms:+d} ms (user ahead of beat; corr={sync_corr:.3f}; --vocal-delay {rec_delay})"
        )
    print(
        f"Median F0:            user={user_f0:.1f} Hz vs orig={orig_f0:.1f} Hz "
        f"({semitone_diff:+.2f} st -> octave --pitch {rec_pitch})"
    )
    if inst_swing is not None:
        al_flag = " --auto-level" if rec_auto_level else ""
        print(
            f"Instrumental swing:   {inst_swing:.1f} dB (p85-p20) -> "
            f"{'recommend --auto-level' if rec_auto_level else 'steady level'}"
        )
    else:
        al_flag = ""
    print(
        "\nSuggested preview command:\n"
        f"  ./run_parody.sh --sample --start {rec_start} --voice <voice> "
        f"--pitch {rec_pitch} --vocal-delay {rec_delay}{al_flag}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
