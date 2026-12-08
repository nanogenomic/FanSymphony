"""fansymphony.dsp — pure NumPy/SciPy perceptual DSP with native-app parity.

Perceptual kernels mirror ``scripts/fansymphony_ingest.py`` (A-weighting, Plomp-Levelt
roughness, audibility weighting, mains-hum tagging) and ``Sources/Remote``
AutoCalibrationMath (blade inference, plateau/jitter, zone mapping, in-room detection).

No host-specific names, no I/O: everything here is deterministic and headless-safe.
"""
from __future__ import annotations

import math
import time

import numpy as np
from scipy import signal as sp_signal
from scipy.ndimage import median_filter

SAMPLE_RATE = 48_000

# Five perceptual warble bands (dark-PWA radar order, low -> harsh).
WARBLE_BANDS = (
    ("Sub (<180)", 20.0, 180.0),
    ("Mid (180-320)", 180.0, 320.0),
    ("Main (320-650)", 320.0, 650.0),
    ("High (650-1200)", 650.0, 1200.0),
    ("Harsh (>1200)", 1200.0, 20_000.0),
)

_MUSIC_NAMES = ("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")


# ---------------------------------------------------------------------------
# Perceptual kernels (parity with ingest DSP)
# ---------------------------------------------------------------------------

def a_weight_db(f):
    """A-weighting curve in dB for frequency (Hz, scalar or array)."""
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
    """True when a peak sits on a 60/120/180/240 Hz mains-hum harmonic."""
    for m in (60.0, 120.0, 180.0, 240.0):
        if abs(freq_hz - m) <= 1.8:
            return True
    return False


def audibility_weight(level_dba: float) -> float:
    """0..1 audibility ramp mapped over the -84..-48 dBA comfort band."""
    x = max(0.08, min(1.0, (float(level_dba) + 84.0) / 36.0))
    return x ** 1.35


def beat_freq_kernel(df: float) -> float:
    """Perceptual roughness weight for a beat frequency (peak around ~5 Hz)."""
    if df < 0.3 or df > 25.0:
        return 0.0
    return math.exp(-((math.log(max(df, 0.5) / 5.0)) ** 2) / 1.4)


def plomp_levelt(f1: float, f2: float, a1: float = 1.0, a2: float = 1.0) -> float:
    """Plomp-Levelt dissonance curve for a tone pair (relative amplitudes a1/a2)."""
    f_min = min(f1, f2)
    if f_min <= 20.0:
        return 0.0
    df = abs(f2 - f1)
    s = 0.24 / (0.021 * f_min + 19.0)
    return max(0.0, min(a1, a2) * (math.exp(-3.5 * s * df) - math.exp(-5.75 * s * df)))


def classify_interval(f0: float, f1: float) -> str:
    """Musical interval label for a two-tone pair (unison-beat aware)."""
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


def musical_note(freq_hz: float) -> str | None:
    """Nearest equal-tempered note for a frequency, or None if >45 cents off."""
    if freq_hz is None or freq_hz <= 0.0:
        return None
    midi = 69.0 + 12.0 * math.log2(float(freq_hz) / 440.0)
    n = int(round(midi))
    if abs(midi - n) > 0.45:
        return None
    octave = n // 12 - 1
    return f"{_MUSIC_NAMES[n % 12]}{octave} ({float(freq_hz):.1f} Hz)"


# ---------------------------------------------------------------------------
# Envelope / beat-band analysis (parity with ingest band_beat_analysis)
# ---------------------------------------------------------------------------

def band_beat_analysis(
    x: np.ndarray, sr: int, f_lo: float, f_hi: float, label: str, a_weight: bool = False
) -> dict:
    """Hilbert-envelope amplitude-modulation analysis of one band."""
    if len(x) < sr // 2 or f_hi <= f_lo + 2.0 or f_hi >= sr * 0.48:
        return {
            "band": label, "beat_hz": 0.0, "period_s": 0.0,
            "mod_depth_pct": 0.0, "prominence_db": 0.0, "swing_db": 0.0,
        }
    sos = sp_signal.butter(4, [max(20.0, f_lo), min(f_hi, sr * 0.47)], btype="bandpass", fs=sr, output="sos")
    y = sp_signal.sosfiltfilt(sos, x)
    if a_weight:
        Y = np.fft.rfft(y)
        fy = np.fft.rfftfreq(len(y), 1.0 / sr)
        aw = np.where(fy < 30.0, 0.0, 10.0 ** (a_weight_db(fy) / 20.0))
        y = np.fft.irfft(Y * aw, n=len(y))

    env = np.abs(sp_signal.hilbert(y))
    edge = min(len(env) // 10, int(sr * 0.1))
    env = env[edge:len(env) - edge] if len(env) > 2 * edge + 480 else env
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


def _infer_peak_source(freq_hz: float, snr_arr: np.ndarray, df: float) -> tuple[int | None, float | None, str]:
    """Blade-count / source inference from a local spectral peak (no host hints)."""
    for idx_m, m_hz in enumerate((60.0, 120.0, 180.0, 240.0), start=1):
        if abs(freq_hz - m_hz) <= 1.8:
            return None, None, f"Mains Hum (60Hzx{idx_m})"
    candidates = (7, 5, 9, 4, 11, 3)
    best_score = 0.0
    best_n: int | None = None
    for n in candidates:
        ft = freq_hz / n
        if ft <= 6.0:
            continue
        score = 0.0
        for k in range(1, 5):
            hz = ft * k
            if hz > 4000.0:
                break
            k0 = max(0, int(math.floor((hz - 1.0) / df)))
            k1 = min(len(snr_arr) - 1, int(math.ceil((hz + 1.5) / df)))
            if k1 >= k0:
                mx = float(np.max(snr_arr[k0:k1 + 1]))
                if mx >= 6.0:
                    score += mx
        if score > best_score:
            best_score = score
            best_n = n
    if best_score >= 14.0 and best_n is not None:
        return best_n, round(freq_hz / best_n * 60.0, 1), f"Fan ({best_n}b)"
    return None, None, "Tone"


# ---------------------------------------------------------------------------
# Full analysis
# ---------------------------------------------------------------------------

def analyze_audio(samples: np.ndarray, sample_rate: int = SAMPLE_RATE) -> dict:
    """Full perceptual analysis of mono float samples at ``sample_rate`` Hz.

    Returns a dict with: spl_dba, rms_linear, beat_hz, beat_swing_db,
    dissonance (0..100), interval, top_peaks, warble_bands (5 perceptual bands),
    spectrum_hz / spectrum_dba (downsampled to <= 180 bins).
    """
    x = np.asarray(samples, dtype=np.float64)
    sr = int(sample_rate)
    n_raw = len(x)
    dur = n_raw / float(sr) if sr else 0.0
    empty_bands = {name: {"beat_hz": 0.0, "mod_depth_pct": 0.0, "swing_db": 0.0}
                   for name, _, _ in WARBLE_BANDS}
    if n_raw < 4096:
        return {
            "ts": time.time(), "duration_s": round(dur, 2), "spl_dba": -120.0,
            "rms_linear": 0.0, "beat_hz": 0.0, "beat_swing_db": 0.0,
            "dissonance": 0.0, "interval": "Silent", "top_peaks": [],
            "warble_bands": empty_bands, "spectrum_hz": [], "spectrum_dba": [],
        }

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

    # Median-filtered SNR floor over the audible fan band.
    med_bins = max(5, int(round(20.0 / df)) | 1)
    m_band = (freqs >= 40.0) & (freqs <= 3600.0)
    f_sub = freqs[m_band]
    db_sub = db[m_band]
    dba_sub = dba[m_band]
    floor_sub = median_filter(db_sub, size=med_bins)
    snr_sub = db_sub - floor_sub

    dist = max(2, int(round(1.0 / df)))
    idx, _ = sp_signal.find_peaks(snr_sub, distance=dist, height=7.0, prominence=5.5)

    full_snr = np.zeros_like(db)
    full_snr[m_band] = snr_sub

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

    top_peaks = []
    for d_a, d_r, sn, fr in peaks_raw[:16]:
        blades, rpm_inf, hint = _infer_peak_source(fr, full_snr, df)
        top_peaks.append({
            "freq_hz": round(fr, 2),
            "level_dba": round(d_a, 2),
            "level_db": round(d_r, 2),
            "snr_db": round(sn, 1),
            "blades": blades,
            "inferred_rpm": rpm_inf,
            "source": hint,
            "note": musical_note(fr),
        })

    # Broadband beat analysis + 5-band warble radar + narrowband around top peak.
    bb = band_beat_analysis(x, sr, 50.0, 4000.0, "Broadband (50-4000 Hz)", a_weight=True)
    warble_bands: dict[str, dict] = {}
    for name, lo, hi in WARBLE_BANDS:
        warble_bands[name] = band_beat_analysis(x, sr, lo, hi, name)

    nb = None
    if top_peaks:
        f_top = top_peaks[0]["freq_hz"]
        nb = band_beat_analysis(x, sr, max(30.0, f_top - 25.0), min(sr * 0.45, f_top + 25.0),
                                f"Around {f_top:.0f} Hz")
    dom_beat_hz = bb["beat_hz"]
    dom_depth = bb["mod_depth_pct"]
    cands = [c for c in ([nb] if nb else []) + [warble_bands[n] for n, _, _ in WARBLE_BANDS]
             if c["mod_depth_pct"] >= max(8.0, bb["mod_depth_pct"] * 1.4)]
    if cands:
        best = max(cands, key=lambda c: c["mod_depth_pct"])
        dom_beat_hz = best["beat_hz"]
        dom_depth = best["mod_depth_pct"]
    dom_swing = max(bb["swing_db"], *(c["swing_db"] for c in cands)) if cands else bb["swing_db"]

    # Perceptual Plomp-Levelt + audibility-weighted roughness (mains-aware).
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
                pair_cost = d + 0.28 * min(ai, aj) * beat_freq_kernel(df_p)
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

    # Downsampled spectrum for the PWA canvas (<= 180 bins, 40..3600 Hz).
    n_bins = min(180, max(1, len(f_sub) // 20))
    edges = np.linspace(0, len(f_sub), n_bins + 1).astype(int)
    spectrum_hz: list[float] = []
    spectrum_dba: list[float] = []
    for i in range(n_bins):
        k0, k1 = int(edges[i]), int(edges[i + 1])
        if k1 <= k0:
            continue
        spectrum_hz.append(round(float(np.mean(f_sub[k0:k1])), 2))
        spectrum_dba.append(round(float(np.mean(dba_sub[k0:k1])), 2))

    return {
        "ts": round(time.time(), 3),
        "duration_s": round(dur, 2),
        "spl_dba": round(spl_dba, 2),
        "rms_linear": round(rms_lin, 6),
        "beat_hz": round(dom_beat_hz, 3),
        "beat_period_s": round(1.0 / dom_beat_hz, 3) if dom_beat_hz > 0.05 else 0.0,
        "beat_depth_pct": round(dom_depth, 2),
        "beat_swing_db": round(dom_swing, 2),
        "dissonance": round(diss_score, 2),
        "interval": interval_lbl,
        "top_peaks": top_peaks,
        "warble_bands": warble_bands,
        "spectrum_hz": spectrum_hz,
        "spectrum_dba": spectrum_dba,
    }


# ---------------------------------------------------------------------------
# AutoCalibrationMath parity (native app: pure, deterministic)
# ---------------------------------------------------------------------------

def infer_blade_count(peak_freq_hz: float, rpm: float):
    """(blades, error_hz) when a peak + tach reading imply a plausible blade count."""
    if not (peak_freq_hz > 40.0 and rpm > 400.0):
        return None
    raw = 60.0 * peak_freq_hz / rpm
    rounded = int(round(raw))
    if rounded < 3 or rounded > 17:
        return None
    expected_hz = rounded * rpm / 60.0
    err = abs(peak_freq_hz - expected_hz)
    if err > max(4.0, 0.03 * peak_freq_hz):
        return None
    return rounded, err


def detect_plateau_and_jitter(samples):
    """Group (pwm, rpm) samples into per-PWM median plateaus + jittery PWM list."""
    grouped: dict[int, list[float]] = {}
    for pwm, rpm in samples:
        if rpm > 100.0:
            grouped.setdefault(int(pwm), []).append(float(rpm))
    plateaus: dict[int, float] = {}
    jitter: list[int] = []
    for pwm, vals in grouped.items():
        vals_sorted = sorted(vals)
        n = len(vals_sorted)
        mid = n // 2
        med = vals_sorted[mid] if n % 2 == 1 else 0.5 * (vals_sorted[mid - 1] + vals_sorted[mid])
        plateaus[pwm] = med
        if (vals_sorted[-1] - vals_sorted[0]) >= 100.0:
            jitter.append(pwm)
    return plateaus, sorted(jitter)


def infer_zone_fan_mapping(baseline_rpms: dict, pulsed_rpms: dict, min_delta_rpm: float = 120.0):
    """Fan names whose RPM moved >= min_delta_rpm under a PWM pulse."""
    mapped = []
    for fan, p_rpm in pulsed_rpms.items():
        b_rpm = baseline_rpms.get(fan, p_rpm)
        if abs(p_rpm - b_rpm) >= min_delta_rpm:
            mapped.append(fan)
    return sorted(mapped)


def detect_same_room_presence(baseline_peak_db: float, pulsed_peak_db: float, matched_blade_count):
    """(in_room, delta_db) from a pulsed-vs-baseline acoustic peak."""
    delta = pulsed_peak_db - baseline_peak_db
    present = (delta >= 2.5) or (matched_blade_count is not None and delta >= 1.5)
    return present, delta


# ---------------------------------------------------------------------------
# Harmonic gear solver
# ---------------------------------------------------------------------------

HARMONIC_RATIOS = ((1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (5, 4))


def suggest_harmonic_targets(
    leader_rpm: float,
    leader_blades: int = 7,
    follower_blades: int = 7,
    min_rpm: float = 1200.0,
    max_rpm: float = 9000.0,
) -> list[dict]:
    """Rank consonant follower-RPM targets for a leader fan (blade-tone ratios).

    Each ratio ``n:m`` targets a blade-passing-tone interval of n:m between the
    leader and the follower. Returns candidates sorted by ascending ``cost``
    (lower is better; in-range consonant targets first).
    """
    if leader_rpm <= 0.0 or leader_blades <= 0 or follower_blades <= 0:
        return []
    leader_bpf = leader_rpm / 60.0 * leader_blades
    out: list[dict] = []
    for rank, (num, den) in enumerate(HARMONIC_RATIOS):
        tone_ratio = num / den  # follower tone / leader tone
        follower_rpm = leader_rpm * tone_ratio * (leader_blades / follower_blades)
        in_range = min_rpm <= follower_rpm <= max_rpm
        snapped = min(max(follower_rpm, min_rpm), max_rpm)
        follower_bpf = snapped / 60.0 * follower_blades
        beat_hz = abs(follower_bpf - leader_bpf)
        # Cost: exact-ratio rank first, then penalize residual beating in the
        # perceptually rough 0.3..25 Hz band (a near-unison clash you can hear).
        cost = 0.40 * rank + (0.60 * beat_freq_kernel(beat_hz) if beat_hz <= 25.0 else 0.0)
        if not in_range:
            cost += 2.0
        out.append({
            "ratio_label": f"{num}:{den}",
            "target_rpm": round(snapped, 1),
            "in_range": in_range,
            "beat_hz": round(beat_hz, 3),
            "leader_bpf_hz": round(leader_bpf, 3),
            "follower_bpf_hz": round(follower_bpf, 3),
            "cost": round(cost, 4),
            "note": musical_note(leader_bpf),
        })
    out.sort(key=lambda d: d["cost"])
    return out