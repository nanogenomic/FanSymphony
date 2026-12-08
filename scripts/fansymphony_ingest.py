#!/usr/bin/env python3
"""fansymphony_ingest.py — Persistent 48 kHz raw-PCM audio ingest + real-time DSP server.

Receives continuous 48 kHz mono int16 LE PCM audio over stdin from FanSymphony.app
via SSH pipe or HTTP POST /pcm, maintains a 30s NumPy ring buffer, writes 2 Hz acoustic
telemetry to FANSYMPHONY_LIVE_DIR/latest.json, and serves localhost HTTP endpoints on
127.0.0.1:19110:
  GET /health
  GET /live
  GET /measure?sec=4.0   (blocks for sec seconds of FRESH post-request audio)
  GET /wav?sec=10.0      (returns RIFF WAV of last sec seconds)
"""
from __future__ import annotations

import argparse
import json
import math
import os
import signal
import struct
import subprocess
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import numpy as np
from scipy import signal as sp_signal
from scipy.ndimage import median_filter

SAMPLE_RATE = 48_000
RING_SECONDS = 30
RING_CAP = SAMPLE_RATE * RING_SECONDS
LIVE_DIR = Path(os.environ.get("FANSYMPHONY_LIVE_DIR", str(Path.home() / ".local" / "share" / "fansymphony" / "live")))
PID_FILE = LIVE_DIR / "ingest.pid"
LATEST_JSON = LIVE_DIR / "latest.json"
HISTORY_JSONL = LIVE_DIR / "history.jsonl"
LEARNED_PROFILE_JSON = LIVE_DIR / "learned_acoustic_profile.json"
PRIMARY_STATE_URL = os.environ.get("FANSYMPHONY_PRIMARY_STATE_URL", "http://127.0.0.1:19109/state")
SECONDARY_STATE_URL = os.environ.get("FANSYMPHONY_SECONDARY_STATE_URL", "")
CHASSIS_STATE_URL = os.environ.get("FANSYMPHONY_CHASSIS_STATE_URL", "")
CHASSIS_SSH_HOST = os.environ.get("FANSYMPHONY_CHASSIS_HOST", "")
REF_SSH_HOST = os.environ.get("FANSYMPHONY_REF_SSH", "")
BMC_CACHE_JSON = Path(os.environ.get("FANSYMPHONY_BMC_CACHE", "/run/bmc-fan-cache.json"))
TELEMETRY_SNAPSHOT_JSON = os.environ.get("FANSYMPHONY_TELEMETRY_JSON", "")
HTTP_HOST = os.environ.get("FANSYMPHONY_HTTP_HOST", "127.0.0.1")
HTTP_PORT = int(os.environ.get("FANSYMPHONY_HTTP_PORT", "19110"))


def a_weight_db(f: np.ndarray | float) -> np.ndarray | float:
    f_arr = np.maximum(np.asarray(f, dtype=np.float64), 1.0)
    f2 = f_arr * f_arr
    c1 = 12194.0 ** 2
    c2 = 20.6 ** 2
    c3 = 107.7 ** 2
    c4 = 737.9 ** 2
    num = c1 * (f2 * f2)
    den = (f2 + c2) * np.sqrt((f2 + c3) * (f2 + c4)) * (f2 + c1)
    ra = num / np.maximum(den, 1e-30)
    return 20.0 * np.log10(np.maximum(ra, 1e-15)) + 2.0


def is_mains_hum(freq_hz: float) -> bool:
    for m in (60.0, 120.0, 180.0, 240.0):
        if abs(freq_hz - m) <= 1.8:
            return True
    return False


def audibility_weight(level_dba: float) -> float:
    x = max(0.08, min(1.0, (float(level_dba) + 84.0) / 36.0))
    return x ** 1.35


def beat_freq_kernel(df: float) -> float:
    if df < 0.3 or df > 25.0:
        return 0.0
    return math.exp(-((math.log(max(df, 0.5) / 5.0)) ** 2) / 1.4)


def plomp_levelt(f1: float, f2: float, a1: float = 1.0, a2: float = 1.0) -> float:
    f_min = min(f1, f2)
    if f_min <= 20.0:
        return 0.0
    df = abs(f2 - f1)
    s = 0.24 / (0.021 * f_min + 19.0)
    return max(0.0, min(a1, a2) * (math.exp(-3.5 * s * df) - math.exp(-5.75 * s * df)))


def classify_interval(f0: float, f1: float) -> str:
    f_lo, f_hi = min(f0, f1), max(f0, f1)
    df = f_hi - f_lo
    r = f_hi / max(f_lo, 1.0)
    if df <= 25.0 or r < 1.03:
        return f"Unison Beat ({df:.1f} Hz @ {f_lo:.0f}/{f_hi:.0f}Hz)"
    if r < 1.09:
        return "Minor 2nd (dissonant)"
    if r < 1.16:
        return "Major 2nd (9:8)"
    if r < 1.225:
        return "Minor 3rd (6:5)"
    if r < 1.295:
        return "Major 3rd (4:5)"
    if r < 1.38:
        return "Perfect 4th (3:4)"
    if r < 1.46:
        return "Tritone"
    if r < 1.56:
        return "Perfect 5th (2:3)"
    if r < 1.72:
        return "6th"
    if r < 1.92:
        return "7th"
    if r <= 2.08:
        return "Octave (1:2)"
    return f"Wide ({r:.2f}x)"


def infer_peak_source(
    freq_hz: float,
    snr_arr: np.ndarray,
    df: float,
    alpha_rpm: float | None,
    beta_rpm: float | None,
    psu_rpms: list[float],
    delta_bh_rpms: list[float] | None = None,
    delta_case_fans: dict[str, float] | None = None,
    delta_gpu_rpm: float | None = None,
    zeta_gpu_rpms: list[float] | None = None,
) -> tuple[int | None, float | None, str]:
    for idx_m, m_hz in enumerate((60.0, 120.0, 180.0, 240.0), start=1):
        if abs(freq_hz - m_hz) <= 1.8:
            return None, None, f"Mains Hum (60Hzx{idx_m})"
    candidates = (7, 5, 9, 4, 11)
    primary_hints: list[tuple[str, float, tuple[int, ...], float]] = []
    for idx, bh_rpm in enumerate(delta_bh_rpms or ()):
        if bh_rpm and bh_rpm > 400.0:
            primary_hints.append((f"Delta BH{idx}", float(bh_rpm), (11,), max(12.0, freq_hz * 0.028)))
    for fan_name, fan_rpm in sorted((delta_case_fans or {}).items()):
        if fan_rpm and fan_rpm > 400.0:
            # Supermicro tach reads in ~140 RPM steps, so allow +/-14 Hz / 4% at low BPF
            primary_hints.append((f"Delta {fan_name}", float(fan_rpm), (7, 9, 5), max(14.0, freq_hz * 0.04)))
    if alpha_rpm and alpha_rpm > 500.0:
        primary_hints.append(("Alpha CPU?", float(alpha_rpm), candidates, max(15.0, freq_hz * 0.03)))
    if beta_rpm and beta_rpm > 500.0:
        primary_hints.append(("Beta CPU?", float(beta_rpm), candidates, max(15.0, freq_hz * 0.03)))
    for idx, prpm in enumerate(psu_rpms):
        if prpm and prpm > 3000.0:
            primary_hints.append((f"PSU{idx}", float(prpm), (4, 5, 6, 7), max(16.0, freq_hz * 0.03)))

    blower_hints: list[tuple[str, float, tuple[int, ...], float]] = []
    if delta_gpu_rpm and delta_gpu_rpm > 400.0:
        blower_hints.append(("Delta GPU0", float(delta_gpu_rpm), (1, 15), max(3.5, freq_hz * 0.008)))
    for idx, zrpm in enumerate(zeta_gpu_rpms or ()):
        if zrpm and zrpm > 400.0:
            blower_hints.append((f"Zeta GPU{idx}", float(zrpm), (1, 15), max(3.5, freq_hz * 0.008)))

    for is_blower, group in ((False, primary_hints), (True, blower_hints)):
        best_match: tuple[float, int, float, str] | None = None
        for lbl, rpm, blades_list, tol in group:
            f0 = rpm / 60.0
            for n in blades_list:
                err1 = abs(freq_hz - f0 * n)
                if err1 <= tol:
                    cand = (err1, n, round(freq_hz / n * 60.0, 1), f"{lbl} ({n}b)")
                    if best_match is None or cand[0] < best_match[0]:
                        best_match = cand
                if not is_blower:
                    err2 = abs(freq_hz - f0 * n * 2.0)
                    if err2 <= max(8.0, tol * 1.15):
                        cand2 = (err2, n, round(freq_hz / (2 * n) * 60.0, 1), f"{lbl} 2x({n}b)")
                        if best_match is None or cand2[0] < best_match[0]:
                            best_match = cand2
        if best_match is not None:
            return best_match[1], best_match[2], best_match[3]

    best_n = None
    best_score = 0.0
    for n in candidates:
        f0 = freq_hz / n
        if f0 < 25.0 or f0 > 350.0:
            continue
        score = 0.0
        for mult in (1, 2, n - 1, n + 1, 2 * n):
            ft = f0 * mult
            k0 = max(1, int(math.floor((ft - 1.5) / df)))
            k1 = min(len(snr_arr) - 1, int(math.ceil((ft + 1.5) / df)))
            if k1 >= k0:
                mx = float(np.max(snr_arr[k0 : k1 + 1]))
                if mx >= 6.0:
                    score += mx
        if score > best_score:
            best_score = score
            best_n = n
    if best_score >= 14.0 and best_n is not None:
        return best_n, round(freq_hz / best_n * 60.0, 1), f"Fan ({best_n}b)"
    return None, None, "Tone"


def band_beat_analysis(
    x: np.ndarray, sr: int, f_lo: float, f_hi: float, label: str, a_weight: bool = False
) -> dict:
    if len(x) < sr // 2 or f_hi <= f_lo + 2.0 or f_hi >= sr * 0.48:
        return {
            "band": label, "beat_hz": 0.0, "period_s": 0.0,
            "mod_depth_pct": 0.0, "prominence_db": 0.0, "swing_db": 0.0,
        }
    sos = sp_signal.butter(4, [max(20.0, f_lo), f_hi], btype="bandpass", fs=sr, output="sos")
    y = sp_signal.sosfiltfilt(sos, x)
    if a_weight:
        Y = np.fft.rfft(y)
        fy = np.fft.rfftfreq(len(y), 1.0 / sr)
        aw = np.where(fy < 30.0, 0.0, 10.0 ** (a_weight_db(fy) / 20.0))
        y = np.fft.irfft(Y * aw, n=len(y))

    env = np.abs(sp_signal.hilbert(y))
    edge = min(len(env) // 10, int(sr * 0.1))
    env = env[edge : len(env) - edge] if len(env) > 2 * edge + 480 else env
    env_d = sp_signal.decimate(sp_signal.decimate(env, 12, zero_phase=True), 20, zero_phase=True)
    sr_e = sr / 240.0
    if len(env_d) < 32:
        return {
            "band": label, "beat_hz": 0.0, "period_s": 0.0,
            "mod_depth_pct": 0.0, "prominence_db": 0.0, "swing_db": 0.0,
        }
    em = max(float(np.mean(env_d)), 1e-12)
    env_db = 20.0 * np.log10(np.maximum(env_d, 1e-12))
    swing_db = float(np.percentile(env_db, 95) - np.percentile(env_db, 5))

    eac = env_d - em
    w = np.hanning(len(eac))
    n_fft = max(1024, 1 << int(math.ceil(math.log2(len(eac)))))
    E = np.fft.rfft(eac * w, n=n_fft)
    fe = np.fft.rfftfreq(n_fft, 1.0 / sr_e)
    mod_pct = (2.0 * np.abs(E) / (max(float(np.sum(w)), 1.0) * em)) * 100.0

    m = (fe >= 0.4) & (fe <= 28.0)
    fm = fe[m]
    mm = mod_pct[m]
    if len(mm) < 5:
        return {
            "band": label, "beat_hz": 0.0, "period_s": 0.0,
            "mod_depth_pct": 0.0, "prominence_db": 0.0, "swing_db": round(swing_db, 2),
        }
    floor_pct = max(float(np.median(mm)), 0.05)
    df_e = float(fm[1] - fm[0])
    dist = max(1, int(round(0.3 / df_e)))
    idx, _ = sp_signal.find_peaks(mm, distance=dist, prominence=max(0.8, floor_pct * 0.4))
    best_hz = 0.0
    best_pct = 0.0
    best_prom = 0.0
    if len(idx) > 0:
        best_i = int(idx[np.argmax(mm[idx])])
        if 0 < best_i < len(mm) - 1:
            a, b, c = mm[best_i - 1], mm[best_i], mm[best_i + 1]
            denom = a - 2.0 * b + c
            delta = max(-0.5, min(0.5, 0.5 * (a - c) / denom)) if abs(denom) > 1e-12 else 0.0
            best_hz = float(fm[best_i] + delta * df_e)
        else:
            best_hz = float(fm[best_i])
        best_pct = float(mm[best_i])
        best_prom = 20.0 * math.log10(max(best_pct / floor_pct, 1.0))

    return {
        "band": label,
        "beat_hz": round(best_hz, 3),
        "period_s": round(1.0 / best_hz, 3) if best_hz > 0.05 else 0.0,
        "mod_depth_pct": round(best_pct, 2),
        "prominence_db": round(best_prom, 2),
        "swing_db": round(swing_db, 2),
    }


def analyze_audio(
    samples: np.ndarray,
    sr: int = SAMPLE_RATE,
    alpha_st: dict | None = None,
    beta_st: dict | None = None,
    psu_rpms: list[float] | None = None,
    delta_st: dict | None = None,
    zeta_st: dict | None = None,
) -> dict:
    ts = time.time()
    n_raw = len(samples)
    dur = n_raw / float(sr)
    if n_raw < 4096:
        return {
            "ts": ts, "duration_s": round(dur, 2), "spl_dba": -120.0, "rms": 0.0,
            "beat_hz": 0.0, "beat_period_s": 0.0, "beat_depth_pct": 0.0,
            "swing_db": 0.0, "narrowband_beat_hz": 0.0, "narrowband_swing_db": 0.0,
            "dissonance": 0.0, "interval": "Silent", "composite_cost": 0.0,
            "top_peaks": [], "beat_bands": [],
            "alpha": alpha_st or {}, "beta": beta_st or {},
        }

    x = samples.astype(np.float64)
    x = x - np.mean(x)
    rms_lin = float(np.sqrt(np.mean(x * x)))

    win = np.hanning(len(x))
    n_fft = max(len(x), 1 << int(math.ceil(math.log2(len(x)))))
    spec = np.fft.rfft(x * win, n=n_fft)
    freqs = np.fft.rfftfreq(n_fft, 1.0 / sr)
    df = float(freqs[1] - freqs[0])
    amp = 2.0 * np.abs(spec) / max(float(np.sum(win)), 1.0)
    db = 20.0 * np.log10(np.maximum(amp, 1e-12))
    dba = db + a_weight_db(freqs)

    m_spl = (freqs >= 30.0) & (freqs <= 16_000.0)
    a_lin = 10.0 ** (dba[m_spl] / 20.0)
    spl_dba = 20.0 * math.log10(max(float(np.sqrt(0.5 * np.sum(a_lin * a_lin))), 1e-12))

    # Median SNR floor over 20 Hz window
    med_bins = max(5, int(round(20.0 / df)) | 1)
    m_band = (freqs >= 40.0) & (freqs <= 3600.0)
    f_sub = freqs[m_band]
    db_sub = db[m_band]
    dba_sub = dba[m_band]
    floor_sub = median_filter(db_sub, size=med_bins)
    snr_sub = db_sub - floor_sub

    dist = max(2, int(round(1.0 / df)))
    idx, _ = sp_signal.find_peaks(snr_sub, distance=dist, height=7.0, prominence=5.5)

    a_rpm = alpha_st.get("cpu_rpm") if alpha_st else None
    b_rpm = beta_st.get("cpu_rpm") if beta_st else None
    psus = psu_rpms or []
    d_bh_rpms = list((delta_st or {}).get("blackhole_rpms") or [])
    d_case_fans = dict((delta_st or {}).get("case_fans") or {})
    d_gpu_rpm = (delta_st or {}).get("gpu_fan_rpm")
    z_gpu_rpms = list((zeta_st or {}).get("gpu_fan_rpms") or [])

    peaks_raw = []
    for k in idx:
        if 0 < k < len(db_sub) - 1:
            a, b, c = db_sub[k - 1], db_sub[k], db_sub[k + 1]
            denom = a - 2.0 * b + c
            delta = max(-0.5, min(0.5, 0.5 * (a - c) / denom)) if abs(denom) > 1e-12 else 0.0
            f_ex = float(f_sub[k] + delta * df)
        else:
            f_ex = float(f_sub[k])
        peaks_raw.append((float(dba_sub[k]), float(db_sub[k]), float(snr_sub[k]), f_ex))
    peaks_raw.sort(reverse=True)

    # Full-range SNR array mapped by index for harmonic comb
    full_snr = np.zeros_like(db)
    full_snr[m_band] = snr_sub

    top_peaks = []
    for d_a, d_r, sn, fr in peaks_raw[:16]:
        blades, rpm_inf, hint = infer_peak_source(
            fr, full_snr, df, a_rpm, b_rpm, psus, d_bh_rpms, d_case_fans, d_gpu_rpm, z_gpu_rpms
        )
        top_peaks.append({
            "freq_hz": round(fr, 2),
            "level_dba": round(d_a, 2),
            "level_db": round(d_r, 2),
            "snr_db": round(sn, 1),
            "blades": blades,
            "inferred_rpm": rpm_inf,
            "source": hint,
        })

    # Multi-band Hilbert beat analysis
    beat_bands = [
        band_beat_analysis(x, sr, 50.0, 4000.0, "Broadband (50-4000 Hz)", a_weight=True),
        band_beat_analysis(x, sr, 550.0, 650.0, "Mid-low (550-650 Hz)"),
        band_beat_analysis(x, sr, 650.0, 1050.0, "Mid BPF (650-1050 Hz)"),
        band_beat_analysis(x, sr, 1050.0, 2000.0, "Upper BPF (1050-2000 Hz)"),
    ]
    if top_peaks:
        f_top = top_peaks[0]["freq_hz"]
        nb = band_beat_analysis(x, sr, max(30.0, f_top - 25.0), min(sr * 0.45, f_top + 25.0), f"Around {f_top:.0f} Hz")
        beat_bands.append(nb)
    else:
        nb = beat_bands[0]

    bb = beat_bands[0]
    use_nb = nb["mod_depth_pct"] >= max(8.0, bb["mod_depth_pct"] * 1.4)
    dom_beat_hz = nb["beat_hz"] if use_nb else bb["beat_hz"]
    dom_depth = nb["mod_depth_pct"] if use_nb else bb["mod_depth_pct"]
    dom_period = round(1.0 / dom_beat_hz, 3) if dom_beat_hz > 0.05 else 0.0
    dom_swing = max(bb["swing_db"], nb["swing_db"])

    # Perceptual Plomp-Levelt + audibility-weighted beat roughness (non-saturating, mains-aware)
    diss = 0.0
    interval_lbl = "Clean Single Tone" if top_peaks else "Quiet"
    if top_peaks:
        max_dba = top_peaks[0]["level_dba"]
        rels = [10.0 ** ((p["level_dba"] - max_dba) / 20.0) for p in top_peaks]
        auds = [audibility_weight(p["level_dba"]) for p in top_peaks]
        mains = [is_mains_hum(p["freq_hz"]) for p in top_peaks]
        worst_pair = (0, -1, 0.0)
        for i in range(len(top_peaks)):
            for j in range(i + 1, len(top_peaks)):
                if mains[i] and mains[j]:
                    continue
                fi, fj = top_peaks[i]["freq_hz"], top_peaks[j]["freq_hz"]
                ai, aj = rels[i] * auds[i], rels[j] * auds[j]
                d = plomp_levelt(fi, fj, ai, aj)
                df_p = abs(fi - fj)
                beat_pen = 0.28 * min(ai, aj) * beat_freq_kernel(df_p)
                pair_cost = d + beat_pen
                if mains[i] or mains[j]:
                    pair_cost *= 0.15
                diss += pair_cost
                ratio = max(fi, fj) / max(min(fi, fj), 1.0)
                is_harm = (abs(ratio - 2.0) < 0.015 or abs(ratio - 3.0) < 0.015) and df_p > 25.0
                if not is_harm and not (mains[i] or mains[j]) and pair_cost > worst_pair[2]:
                    worst_pair = (i, j, pair_cost)
        aud_room = max(0.15, min(1.0, (spl_dba + 72.0) / 28.0))
        if 0.4 <= dom_beat_hz <= 20.0 and dom_depth >= 12.0:
            diss += 0.0035 * dom_depth * aud_room
        if worst_pair[1] > 0 and worst_pair[2] >= 0.045:
            interval_lbl = classify_interval(
                top_peaks[worst_pair[0]]["freq_hz"],
                top_peaks[worst_pair[1]]["freq_hz"],
            )
        else:
            non_mains = [p for p in top_peaks if not is_mains_hum(p["freq_hz"])]
            if len(non_mains) >= 2:
                f0 = non_mains[0]["freq_hz"]
                for p in non_mains[1:]:
                    ratio = max(p["freq_hz"], f0) / max(min(p["freq_hz"], f0), 1.0)
                    if abs(ratio - 2.0) < 0.015 or abs(ratio - 3.0) < 0.015:
                        continue
                    interval_lbl = classify_interval(f0, p["freq_hz"])
                    break
            elif non_mains:
                interval_lbl = "Clean Single Tone"
            else:
                interval_lbl = "Mains Hum Only"
    diss_score = 100.0 * (1.0 - math.exp(-max(0.0, diss) / 0.42))
    cost = 0.40 * max(0.0, spl_dba + 90.0) + 0.35 * diss_score + 0.25 * min(100.0, dom_swing * 4.0)

    return {
        "ts": round(ts, 3),
        "duration_s": round(dur, 2),
        "spl_dba": round(spl_dba, 2),
        "rms": round(rms_lin, 6),
        "beat_hz": round(dom_beat_hz, 3),
        "beat_period_s": dom_period,
        "beat_depth_pct": round(dom_depth, 2),
        "swing_db": round(bb["swing_db"], 2),
        "narrowband_beat_hz": round(nb["beat_hz"], 3),
        "narrowband_swing_db": round(nb["swing_db"], 2),
        "dissonance": round(diss_score, 2),
        "interval": interval_lbl,
        "composite_cost": round(cost, 2),
        "top_peaks": top_peaks,
        "beat_bands": beat_bands,
        "alpha": alpha_st or {},
        "beta": beta_st or {},
        "delta": delta_st or {},
        "zeta": zeta_st or {},
    }


def write_wav_bytes(samples: np.ndarray, sr: int = SAMPLE_RATE) -> bytes:
    pcm = np.clip(samples * 32767.0, -32768.0, 32767.0).astype("<i2").tobytes()
    hdr = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF", 36 + len(pcm), b"WAVE", b"fmt ",
        16, 1, 1, sr, sr * 2, 2, 16, b"data", len(pcm),
    )
    return hdr + pcm


def poll_fleet_cached(cache: dict) -> tuple[dict, dict, list[float], dict, dict]:
    now = time.time()
    if now - cache.get("ts", 0.0) < 2.0:
        return cache["alpha"], cache["beta"], cache["psus"], cache.get("delta", {}), cache.get("zeta", {})

    def get_json(url: str) -> dict:
        if not url:
            return {}
        try:
            with urllib.request.urlopen(url, timeout=1.2) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except (OSError, ValueError) as exc:
            print(f"fansymphony_ingest: warn {url}: {exc}", file=sys.stderr)
            return {}

    a = get_json(PRIMARY_STATE_URL)
    b = get_json(SECONDARY_STATE_URL)
    psus: list[float] = []
    if BMC_CACHE_JSON.exists():
        try:
            bmc = json.loads(BMC_CACHE_JSON.read_text())
            fans = bmc.get("fans", {})
            for k in ("PSU0_FAN", "PSU1_FAN"):
                r = (fans.get(k) or {}).get("rpm")
                if r:
                    psus.append(float(r))
                    a.setdefault(k.lower(), float(r))
        except (OSError, ValueError) as exc:
            print(f"fansymphony_ingest: warn bmc-cache: {exc}", file=sys.stderr)

    d_st = dict(cache.get("delta") or {})
    z_st = dict(cache.get("zeta") or {})
    if now - cache.get("dz_ts", 0.0) >= 10.0:
        nvml_py = (
            "import ctypes\n"
            "nv = ctypes.CDLL('libnvidia-ml.so.1')\n"
            "assert nv.nvmlInit_v2() == 0\n"
            "c = ctypes.c_uint()\n"
            "nv.nvmlDeviceGetCount_v2(ctypes.byref(c))\n"
            "class F(ctypes.Structure):\n"
            "    _fields_ = [('v', ctypes.c_uint), ('f', ctypes.c_uint), ('s', ctypes.c_uint)]\n"
            "for k in range(c.value):\n"
            "    h, t, p = ctypes.c_void_p(), ctypes.c_uint(), ctypes.c_uint()\n"
            "    nv.nvmlDeviceGetHandleByIndex_v2(k, ctypes.byref(h))\n"
            "    nv.nvmlDeviceGetTemperature(h, 0, ctypes.byref(t))\n"
            "    nv.nvmlDeviceGetFanSpeed(h, ctypes.byref(p))\n"
            "    info = F((1 << 24) | ctypes.sizeof(F), 0, 0)\n"
            "    rc = nv.nvmlDeviceGetFanSpeedRPM(h, ctypes.byref(info))\n"
            "    print(f'GPU={t.value}:{p.value}:{info.s if rc == 0 else 0}')\n"
            "nv.nvmlShutdown()"
        )
        # Fast HTTP path via gpufand (/state) if configured; optional SSH fallback
        delta_http_ok = False
        if CHASSIS_STATE_URL:
            try:
                with urllib.request.urlopen(CHASSIS_STATE_URL, timeout=0.6) as resp:
                    st_json = json.loads(resp.read().decode("utf-8", "ignore"))
                if isinstance(st_json, dict) and st_json.get("zone0") is not None:
                    d_st = {
                        "reachable": True,
                        "blackhole_rpms": list(st_json.get("tt_rpms") or []),
                        "gpu_temp_c": st_json.get("gpu_c"),
                        "gpu_fan_pct": None,
                        "gpu_fan_rpm": None,
                        "cpu_c": st_json.get("cpu_c"),
                        "tt_c": st_json.get("tt_c"),
                        "zone0": st_json.get("zone0"),
                        "zone1": st_json.get("zone1"),
                        "engaged": bool(st_json.get("engaged")),
                        "case_fans": dict(st_json.get("fans") or {}),
                        "harmonic_z0": st_json.get("harmonic_z0"),
                        "harmonic_z1": st_json.get("harmonic_z1"),
                        "calibration_loaded": bool(st_json.get("calibration_loaded")),
                        "acoustic_profile_loaded": bool(st_json.get("acoustic_profile_loaded")),
                        "peer_freq_count": st_json.get("peer_freq_count", 0),
                    }
                    delta_http_ok = True
            except Exception:
                delta_http_ok = False

        if not delta_http_ok and CHASSIS_SSH_HOST:
          try:
            dp = subprocess.run(
                [
                    "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=2", CHASSIS_SSH_HOST,
                    "cat /sys/class/hwmon/hwmon*/fan1_input 2>/dev/null; echo ---NV---; "
                    f"python3 -c \"{nvml_py}\" 2>/dev/null || true; echo ---ST---; "
                    "cat /var/lib/gpufand/state.json 2>/dev/null || echo '{}'; echo ---IPMI---; "
                    "sudo -n ipmitool -S /var/lib/gpufand/sdr.cache sdr type Fan 2>/dev/null || true",
                ],
                capture_output=True, stdin=subprocess.DEVNULL, text=True, timeout=3.5,
            )
            if dp.returncode == 0:
                bh_part, _, rest = dp.stdout.partition("---NV---")
                nv_part, _, rest2 = rest.partition("---ST---")
                st_part, _, ipmi_part = rest2.partition("---IPMI---")
                bh_rpms = []
                for line in bh_part.splitlines():
                    s = line.strip()
                    if s.isdigit():
                        bh_rpms.append(float(s))
                gpu_temp = None
                gpu_fan = None
                gpu_fan_rpm = None
                for line in nv_part.splitlines():
                    if line.startswith("GPU="):
                        parts = line[4:].split(":")
                        try:
                            gpu_temp = float(parts[0])
                            gpu_fan = int(float(parts[1]))
                            if len(parts) >= 3 and float(parts[2]) > 0:
                                gpu_fan_rpm = float(parts[2])
                        except (ValueError, IndexError):
                            pass
                        break
                st_json: dict = {}
                try:
                    st_json = json.loads(st_part.strip() or "{}")
                except ValueError:
                    st_json = {}
                case_fans: dict[str, float] = {}
                for line in ipmi_part.splitlines():
                    if "RPM" in line and "|" in line:
                        parts = line.split("|")
                        name = parts[0].strip()
                        val_str = parts[-1].strip().split()[0]
                        try:
                            case_fans[name] = float(val_str)
                        except ValueError:
                            pass
                d_st = {
                    "reachable": True,
                    "blackhole_rpms": bh_rpms,
                    "gpu_temp_c": st_json.get("gpu_c") if st_json.get("gpu_c") is not None else gpu_temp,
                    "gpu_fan_pct": gpu_fan,
                    "gpu_fan_rpm": gpu_fan_rpm,
                    "cpu_c": st_json.get("cpu_c"),
                    "tt_c": st_json.get("tt_c"),
                    "zone0": st_json.get("zone0"),
                    "zone1": st_json.get("zone1"),
                    "engaged": bool(st_json.get("engaged")),
                    "case_fans": case_fans,
                }
          except (OSError, subprocess.SubprocessError) as exc:
            print(f"fansymphony_ingest: warn chassis poll: {exc}", file=sys.stderr)

        # Read-only reference node telemetry from optional FANSYMPHONY_TELEMETRY_JSON or SSH
        zeta_snap_ok = False
        if TELEMETRY_SNAPSHOT_JSON:
          try:
            snap_p = Path(TELEMETRY_SNAPSHOT_JSON)
            if snap_p.exists() and (now - snap_p.stat().st_mtime) < 300.0:
                snap = json.loads(snap_p.read_text())
                znode = (snap.get("nodes") or {}).get(REF_SSH_HOST or "ref") or {}
                gpus = znode.get("gpus") or []
                if gpus:
                    gpu_fans = [int(float(g.get("fan_pct") or g.get("fan_speed_pct") or 0)) for g in gpus]
                    gpu_temps = [float(g.get("temp_c") or g.get("temperature_c") or 0) for g in gpus]
                    gpu_rpms = [round(fp * 33.5, 1) for fp in gpu_fans]
                    z_st = {
                        "reachable": True,
                        "gpu_fan_pcts": gpu_fans,
                        "gpu_fan_rpms": gpu_rpms,
                        "gpu_temps_c": gpu_temps,
                        "gpu_max_temp_c": max(gpu_temps) if gpu_temps else None,
                        "case_duty_text": "",
                    }
                    zeta_snap_ok = True
          except Exception:
            zeta_snap_ok = False

        if not zeta_snap_ok and REF_SSH_HOST:
          try:
            zp = subprocess.run(
                [
                    "ssh", "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-o", "ConnectTimeout=2", REF_SSH_HOST,
                    f"python3 -c \"{nvml_py}\" 2>/dev/null || true; "
                    "journalctl -u chassis-casefan -n 1 --no-pager 2>/dev/null | sed -n 's/.*status: \\(.*\\) CPU .*/CASE=\\1/p'",
                ],
                capture_output=True, stdin=subprocess.DEVNULL, text=True, timeout=3.0,
            )
            if zp.returncode == 0:
                gpu_fans = []
                gpu_rpms = []
                gpu_temps = []
                case_txt = ""
                for line in zp.stdout.splitlines():
                    if line.startswith("GPU="):
                        parts = line[4:].split(":")
                        try:
                            gpu_temps.append(float(parts[0]))
                            gpu_fans.append(int(float(parts[1])))
                            gpu_rpms.append(float(parts[2]) if len(parts) >= 3 else 0.0)
                        except (ValueError, IndexError):
                            pass
                    elif line.startswith("CASE="):
                        case_txt = line[5:].strip()
                z_st = {
                    "reachable": True,
                    "gpu_fan_pcts": gpu_fans,
                    "gpu_fan_rpms": gpu_rpms,
                    "gpu_temps_c": gpu_temps,
                    "gpu_max_temp_c": max(gpu_temps) if gpu_temps else None,
                    "case_duty_text": case_txt,
                }
          except (OSError, subprocess.SubprocessError) as exc:
            print(f"fansymphony_ingest: warn ref-host poll: {exc}", file=sys.stderr)
        cache["dz_ts"] = now

    cache.update({"ts": now, "alpha": a, "beta": b, "psus": psus, "delta": d_st, "zeta": z_st})
    return a, b, psus, d_st, z_st


class PCMStreamState:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.cond = threading.Condition(self.lock)
        self.ring = np.zeros(RING_CAP, dtype=np.float32)
        self.write_idx = 0
        self.filled = 0
        self.total_samples = 0
        self.bytes_rx = 0
        self.last_rx_ts = 0.0
        self.stop_event = threading.Event()
        self.latest_result: dict = {
            "ts": 0.0, "duration_s": 0.0, "spl_dba": -120.0, "beat_hz": 0.0,
            "dissonance": 0.0, "interval": "Waiting for PCM", "composite_cost": 0.0,
        }
        self.fleet_cache: dict = {}

    def push_samples(self, arr: np.ndarray, nbytes: int) -> None:
        n = len(arr)
        if n == 0:
            return
        with self.cond:
            if n >= RING_CAP:
                self.ring[:] = arr[-RING_CAP:]
                self.write_idx = 0
                self.filled = RING_CAP
            else:
                first = min(n, RING_CAP - self.write_idx)
                self.ring[self.write_idx : self.write_idx + first] = arr[:first]
                rem = n - first
                if rem > 0:
                    self.ring[:rem] = arr[first:]
                self.write_idx = (self.write_idx + n) % RING_CAP
                self.filled = min(RING_CAP, self.filled + n)
            self.total_samples += n
            self.bytes_rx += nbytes
            self.last_rx_ts = time.time()
            self.cond.notify_all()

    def latest(self, seconds: float) -> np.ndarray:
        req = max(1, min(RING_CAP, int(round(seconds * SAMPLE_RATE))))
        with self.lock:
            n = min(req, self.filled)
            if n == 0:
                return np.zeros(0, dtype=np.float32)
            start = (self.write_idx - n) % RING_CAP
            if start + n <= RING_CAP:
                return self.ring[start : start + n].copy()
            first = RING_CAP - start
            return np.concatenate((self.ring[start:], self.ring[: n - first]))

    def measure_fresh(self, seconds: float) -> tuple[bool, np.ndarray]:
        req = max(SAMPLE_RATE // 2, min(RING_CAP, int(round(seconds * SAMPLE_RATE))))
        deadline = time.time() + seconds + 10.0
        with self.cond:
            target = self.total_samples + req
            while not self.stop_event.is_set() and self.total_samples < target:
                rem = deadline - time.time()
                if rem <= 0:
                    return False, np.zeros(0, dtype=np.float32)
                self.cond.wait(timeout=min(0.5, rem))
            if self.total_samples < target:
                return False, np.zeros(0, dtype=np.float32)
        return True, self.latest(seconds)


def acquire_single_instance_pid() -> None:
    LIVE_DIR.mkdir(parents=True, exist_ok=True)
    if PID_FILE.exists():
        try:
            old_pid = int(PID_FILE.read_text().strip())
            if old_pid > 1 and old_pid != os.getpid():
                cmd_path = Path(f"/proc/{old_pid}/cmdline")
                if cmd_path.exists() and "fansymphony_ingest.py" in cmd_path.read_text(errors="ignore"):
                    os.kill(old_pid, signal.SIGTERM)
                    for _ in range(15):
                        if not Path(f"/proc/{old_pid}").exists():
                            break
                        time.sleep(0.1)
        except (OSError, ValueError) as exc:
            print(f"fansymphony_ingest: stale pid check: {exc}", file=sys.stderr)
    PID_FILE.write_text(f"{os.getpid()}\n")


def release_pid() -> None:
    try:
        if PID_FILE.exists() and PID_FILE.read_text().strip() == str(os.getpid()):
            PID_FILE.unlink()
    except OSError as exc:
        print(f"fansymphony_ingest: release_pid: {exc}", file=sys.stderr)


class OnlineAcousticLearner:
    """Continuously learns room-mic acoustic cost per chassis (z0, z1) gear from quiet ambient frames."""

    # Empirical high-gear prior (never erased by partial low-gear observations)
    PRIOR_Z0 = {13: 16.0, 14: 18.0, 15: 20.0, 16: 22.0, 20: 26.0, 22: 30.0}
    PRIOR_Z1 = {75: 8.0, 80: 6.0}

    def __init__(self, push_chassis: bool = False, min_samples: int = 12, push_interval_s: float = 300.0) -> None:
        self.push_chassis = push_chassis
        self.min_samples = max(4, int(min_samples))
        self.push_interval_s = max(30.0, float(push_interval_s))
        self.lock = threading.Lock()
        self.z0_stats: dict[int, dict[str, float]] = {}
        self.z1_stats: dict[int, dict[str, float]] = {}
        self.last_push_ts = 0.0
        self.total_clean_frames = 0
        self._load_existing()

    def _load_existing(self) -> None:
        if not LEARNED_PROFILE_JSON.exists():
            return
        try:
            data = json.loads(LEARNED_PROFILE_JSON.read_text())
            for k, v in (data.get("z0_stats") or {}).items():
                self.z0_stats[int(k)] = dict(v)
            for k, v in (data.get("z1_stats") or {}).items():
                self.z1_stats[int(k)] = dict(v)
            self.total_clean_frames = int(data.get("total_clean_frames", 0))
        except Exception:
            pass

    @staticmethod
    def _update_bucket(store: dict[int, dict[str, float]], key: int, spl: float, diss: float, swing: float, alpha: float = 0.12) -> None:
        b = store.get(key)
        if b is None:
            store[key] = {"n": 1.0, "spl_ema": spl, "diss_ema": diss, "swing_ema": swing}
        else:
            b["n"] = b.get("n", 0.0) + 1.0
            a = max(alpha, 1.0 / b["n"])
            b["spl_ema"] = (1.0 - a) * b["spl_ema"] + a * spl
            b["diss_ema"] = (1.0 - a) * b["diss_ema"] + a * diss
            b["swing_ema"] = (1.0 - a) * b["swing_ema"] + a * swing

    @staticmethod
    def _bucket_cost(b: dict[str, float]) -> float:
        return 1.35 * max(0.0, b["spl_ema"] + 75.0) + 0.50 * b["diss_ema"] + 1.2 * b["swing_ema"]

    def observe(self, res: dict) -> dict | None:
        spl = float(res.get("spl_dba", 0.0))
        swing = float(res.get("swing_db", 99.0))
        diss = float(res.get("dissonance", 0.0))
        d = res.get("delta") or {}
        # Reject speech/claps/door slams/offline delta
        if not d.get("reachable") or spl >= -35.0 or spl <= -100.0 or swing >= 18.0:
            return None
        z0 = d.get("zone0")
        z1 = d.get("zone1")
        if z0 is None or z1 is None:
            return None
        z0i, z1i = int(z0), int(z1)
        if not (8 <= z0i <= 25 and 70 <= z1i <= 100):
            return None
        with self.lock:
            self._update_bucket(self.z0_stats, z0i, spl, diss, swing)
            self._update_bucket(self.z1_stats, z1i, spl, diss, swing)
            self.total_clean_frames += 1
            prof = self._build_profile_locked()
        if self.total_clean_frames % 10 == 0:
            self._save_local(prof)
            if self.push_chassis and (time.time() - self.last_push_ts) >= self.push_interval_s:
                self._maybe_push_chassis(prof)
        return prof

    def _build_profile_locked(self) -> dict:
        z0_pen: dict[str, float] = {str(k): v for k, v in self.PRIOR_Z0.items()}
        z1_pen: dict[str, float] = {str(k): v for k, v in self.PRIOR_Z1.items()}
        z0_ready = {k: self._bucket_cost(v) for k, v in self.z0_stats.items() if v.get("n", 0) >= self.min_samples}
        if len(z0_ready) >= 2:
            best0 = min(z0_ready.values())
            for k, c in sorted(z0_ready.items()):
                pen = round(max(0.0, min(35.0, (c - best0) * 1.25)), 2)
                if k in self.PRIOR_Z0:
                    pen = max(pen, self.PRIOR_Z0[k] * 0.5)
                z0_pen[str(k)] = pen
        z1_ready = {k: self._bucket_cost(v) for k, v in self.z1_stats.items() if v.get("n", 0) >= self.min_samples}
        if len(z1_ready) >= 2:
            best1 = min(z1_ready.values())
            for k, c in sorted(z1_ready.items()):
                z1_pen[str(k)] = round(max(0.0, min(30.0, (c - best1) * 1.1)), 2)
        return {
            "schema": "gpufand-acoustic-profile/v1",
            "source": "fansymphony-online-room-learner",
            "updated_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "total_clean_frames": self.total_clean_frames,
            "z0_penalty": z0_pen,
            "z1_penalty": z1_pen,
            "z0_stats": {str(k): {sk: round(sv, 2) for sk, sv in v.items()} for k, v in sorted(self.z0_stats.items())},
            "z1_stats": {str(k): {sk: round(sv, 2) for sk, sv in v.items()} for k, v in sorted(self.z1_stats.items())},
        }

    def snapshot(self) -> dict:
        with self.lock:
            return self._build_profile_locked()

    def _save_local(self, prof: dict) -> None:
        try:
            LIVE_DIR.mkdir(parents=True, exist_ok=True)
            tmp = LEARNED_PROFILE_JSON.with_suffix(".json.tmp")
            tmp.write_text(json.dumps(prof, indent=2, sort_keys=True) + "\n")
            os.replace(tmp, LEARNED_PROFILE_JSON)
        except OSError as exc:
            print(f"fansymphony_ingest: learner save warn: {exc}", file=sys.stderr)

    def _maybe_push_chassis(self, prof: dict) -> None:
        if not CHASSIS_SSH_HOST:
            return
        # Only push if at least 2 distinct z0 or z1 gears met min_samples
        has_learned = (
            sum(1 for v in self.z0_stats.values() if v.get("n", 0) >= self.min_samples) >= 2
            or sum(1 for v in self.z1_stats.values() if v.get("n", 0) >= self.min_samples) >= 2
        )
        if not has_learned:
            return
        payload = json.dumps({
            "schema": prof["schema"],
            "source": prof["source"],
            "updated_utc": prof["updated_utc"],
            "z0_penalty": prof["z0_penalty"],
            "z1_penalty": prof["z1_penalty"],
        }, indent=2, sort_keys=True) + "\n"
        try:
            r = subprocess.run(
                ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", CHASSIS_SSH_HOST,
                 "cat > /etc/gpufand/acoustic_profile.json.tmp && mv -f /etc/gpufand/acoustic_profile.json.tmp /etc/gpufand/acoustic_profile.json"],
                input=payload, text=True, capture_output=True, timeout=5.0,
            )
            if r.returncode == 0:
                self.last_push_ts = time.time()
                print(f"fansymphony_ingest: pushed online learned acoustic_profile.json to {CHASSIS_SSH_HOST}", file=sys.stderr)
        except Exception as exc:
            print(f"fansymphony_ingest: chassis profile push warn: {exc}", file=sys.stderr)


def _daemon_alive() -> bool:
    try:
        with urllib.request.urlopen(f"http://{HTTP_HOST}:{HTTP_PORT}/health", timeout=0.6) as resp:
            return resp.status == 200
    except Exception:
        return False


def _run_stdin_forwarder() -> int:
    """Forward raw int16 PCM stdin chunks to an already-running fansymphony-ingest daemon via POST /pcm."""
    stream = sys.stdin.buffer
    carry = b""
    batch = bytearray()
    url = f"http://{HTTP_HOST}:{HTTP_PORT}/pcm"
    chunk_target = 19_200  # 200 ms @ 48 kHz int16 mono
    while True:
        try:
            chunk = stream.read1(8192) if hasattr(stream, "read1") else stream.read(8192)
        except OSError:
            break
        if not chunk:
            break
        buf = carry + chunk
        usable = len(buf) & ~1
        carry = buf[usable:]
        if usable > 0:
            batch.extend(buf[:usable])
        if len(batch) >= chunk_target:
            try:
                req = urllib.request.Request(url, data=bytes(batch), method="POST",
                                             headers={"Content-Type": "application/octet-stream"})
                with urllib.request.urlopen(req, timeout=2.0):
                    pass
            except Exception as exc:
                print(f"fansymphony_ingest forwarder warn: {exc}", file=sys.stderr)
                time.sleep(0.5)
            batch.clear()
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="FanSymphony 48 kHz PCM ingest + perceptual DSP + online learner")
    ap.add_argument("--daemon", action="store_true", help="Run persistently without exiting on stdin EOF (accepts POST /pcm)")
    ap.add_argument("--push-chassis-profile", "--push-delta-profile", dest="push_chassis_profile", action="store_true", help="Auto-push learned acoustic_profile.json to FANSYMPHONY_CHASSIS_HOST")
    args = ap.parse_args(argv)

    # Seamless Mac-app bridge: if a persistent daemon already owns :19110 and we were launched as an SSH stdin pipe,
    # forward PCM into the daemon instead of killing it!
    if not args.daemon and _daemon_alive():
        return _run_stdin_forwarder()

    acquire_single_instance_pid()
    state = PCMStreamState()
    learner = OnlineAcousticLearner(push_chassis=args.push_chassis_profile)

    def shutdown_handler(*_args) -> None:
        state.stop_event.set()
        with state.cond:
            state.cond.notify_all()

    signal.signal(signal.SIGTERM, shutdown_handler)
    signal.signal(signal.SIGINT, shutdown_handler)

    def stdin_reader() -> None:
        stream = sys.stdin.buffer
        carry = b""
        while not state.stop_event.is_set():
            try:
                chunk = stream.read1(8192) if hasattr(stream, "read1") else stream.read(8192)
            except OSError as exc:
                print(f"fansymphony_ingest: stdin read error: {exc}", file=sys.stderr)
                break
            if not chunk:
                break
            buf = carry + chunk
            usable = len(buf) & ~1
            carry = buf[usable:]
            if usable > 0:
                arr = np.frombuffer(buf[:usable], dtype="<i2").astype(np.float32) / 32768.0
                state.push_samples(arr, usable)
        state.stop_event.set()
        with state.cond:
            state.cond.notify_all()

    def analysis_worker() -> None:
        hist_count = 0
        while not state.stop_event.is_set():
            time.sleep(0.5)
            if state.stop_event.is_set():
                break
            with state.lock:
                age = time.time() - state.last_rx_ts if state.last_rx_ts > 0 else 999.0
                filled = state.filled
            if filled < SAMPLE_RATE or age > 4.0:
                continue
            win_sec = 4.0 if filled >= 4 * SAMPLE_RATE else filled / float(SAMPLE_RATE)
            samples = state.latest(win_sec)
            a_st, b_st, psus, d_st, z_st = poll_fleet_cached(state.fleet_cache)
            res = analyze_audio(samples, SAMPLE_RATE, a_st, b_st, psus, d_st, z_st)
            with state.lock:
                state.latest_result = res

            try:
                tmp = LATEST_JSON.with_suffix(".json.tmp")
                tmp.write_text(json.dumps(res, sort_keys=True) + "\n")
                os.replace(tmp, LATEST_JSON)
                summary = {
                    "ts": res["ts"], "spl_dba": res["spl_dba"],
                    "beat_hz": res["beat_hz"], "swing_db": res["swing_db"],
                    "nb_beat_hz": res["narrowband_beat_hz"], "nb_swing_db": res["narrowband_swing_db"],
                    "dissonance": res["dissonance"], "interval": res["interval"],
                    "alpha_pwm": a_st.get("cpu_duty"), "alpha_rpm": a_st.get("cpu_rpm"),
                    "beta_pwm": b_st.get("cpu_duty"), "beta_rpm": b_st.get("cpu_rpm"),
                    "delta_z0": d_st.get("zone0"), "delta_z1": d_st.get("zone1"),
                    "delta_bh": d_st.get("blackhole_rpms"),
                }
                learner.observe(res)
                with HISTORY_JSONL.open("a") as fh:
                    fh.write(json.dumps(summary, sort_keys=True) + "\n")
                hist_count += 1
                if hist_count % 200 == 0 and HISTORY_JSONL.exists():
                    lines = HISTORY_JSONL.read_text().splitlines()[-2000:]
                    htmp = HISTORY_JSONL.with_suffix(".jsonl.tmp")
                    htmp.write_text("\n".join(lines) + "\n")
                    os.replace(htmp, HISTORY_JSONL)
            except OSError as exc:
                print(f"fansymphony_ingest: write error: {exc}", file=sys.stderr)

    class ReusableServer(ThreadingHTTPServer):
        allow_reuse_address = True
        daemon_threads = True

    class Handler(BaseHTTPRequestHandler):
        def _send_json(self, code: int, obj: dict) -> None:
            payload = (json.dumps(obj, sort_keys=True) + "\n").encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)
            if parsed.path == "/health":
                with state.lock:
                    age = round(time.time() - state.last_rx_ts, 2) if state.last_rx_ts > 0 else None
                    info = {
                        "ok": True,
                        "streaming": age is not None and age < 2.5,
                        "sample_rate": SAMPLE_RATE,
                        "buffered_sec": round(state.filled / float(SAMPLE_RATE), 2),
                        "bytes_rx": state.bytes_rx,
                        "total_samples_rx": state.total_samples,
                        "last_rx_age_s": age,
                    }
                self._send_json(200, info)
            elif parsed.path == "/live":
                with state.lock:
                    res = dict(state.latest_result)
                self._send_json(200, res)
            elif parsed.path == "/measure":
                sec = max(0.5, min(20.0, float(qs.get("sec", ["4.0"])[0])))
                ok, buf = state.measure_fresh(sec)
                if not ok or len(buf) < SAMPLE_RATE // 2:
                    self._send_json(503, {"ok": False, "error": "Insufficient fresh PCM audio"})
                    return
                a_st, b_st, psus, d_st, z_st = poll_fleet_cached(state.fleet_cache)
                res = analyze_audio(buf, SAMPLE_RATE, a_st, b_st, psus, d_st, z_st)
                res["ok"] = True
                self._send_json(200, res)
            elif parsed.path == "/profile":
                self._send_json(200, learner.snapshot())
            elif parsed.path == "/wav":
                sec = max(1.0, min(30.0, float(qs.get("sec", ["10.0"])[0])))
                buf = state.latest(sec)
                if len(buf) == 0:
                    self._send_json(503, {"ok": False, "error": "No PCM buffered yet"})
                    return
                wav = write_wav_bytes(buf, SAMPLE_RATE)
                self.send_response(200)
                self.send_header("Content-Type", "audio/wav")
                self.send_header("Content-Length", str(len(wav)))
                self.end_headers()
                self.wfile.write(wav)
            else:
                self.send_error(404)

        def do_POST(self) -> None:
            parsed = urlparse(self.path)
            if parsed.path == "/pcm":
                try:
                    nbytes = int(self.headers.get("Content-Length", "0"))
                except ValueError:
                    self.send_error(400)
                    return
                if nbytes <= 0 or nbytes > 4_000_000:
                    self.send_error(400)
                    return
                raw = self.rfile.read(nbytes)
                usable = len(raw) & ~1
                if usable > 0:
                    arr = np.frombuffer(raw[:usable], dtype="<i2").astype(np.float32) / 32768.0
                    state.push_samples(arr, usable)
                self._send_json(200, {"ok": True, "rx_bytes": usable})
            else:
                self.send_error(404)

        def log_message(self, format: str, *args) -> None:
            return

    server = ReusableServer((HTTP_HOST, HTTP_PORT), Handler)
    t_srv = threading.Thread(target=server.serve_forever, daemon=True)
    t_dsp = threading.Thread(target=analysis_worker, daemon=True)
    t_srv.start()
    if not args.daemon:
        t_rx = threading.Thread(target=stdin_reader, daemon=True)
        t_rx.start()
    t_dsp.start()

    try:
        while not state.stop_event.is_set():
            state.stop_event.wait(0.5)
    finally:
        server.shutdown()
        server.server_close()
        release_pid()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
