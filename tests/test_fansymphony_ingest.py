"""Unit & integration tests for fansymphony_ingest.py perceptual DSP and OnlineAcousticLearner."""
from __future__ import annotations

import importlib.util
import json
import math
import sys
from pathlib import Path

import numpy as np

INGEST_PATH = Path(__file__).resolve().parent.parent / "scripts" / "fansymphony_ingest.py"


def load_ingest():
    spec = importlib.util.spec_from_file_location("fansymphony_ingest_mod", str(INGEST_PATH))
    mod = importlib.util.module_from_spec(spec)
    sys.modules["fansymphony_ingest_mod"] = mod
    spec.loader.exec_module(mod)
    return mod


def test_perceptual_dissonance_non_saturating_and_mains_tagging():
    mod = load_ingest()
    sr = 48_000
    t = np.arange(sr * 4, dtype=np.float64) / sr

    # 1. Quiet room with 120 Hz AC mains hum + single clean 210 Hz fan tone (-60 dBFS)
    quiet = (0.0008 * np.sin(2 * math.pi * 120.0 * t)
             + 0.0006 * np.sin(2 * math.pi * 210.0 * t)
             + 0.00008 * np.random.default_rng(42).standard_normal(len(t))).astype(np.float32)
    r_quiet = mod.analyze_audio(quiet, sr)
    assert r_quiet["dissonance"] < 30.0, f"Quiet room saturated: {r_quiet['dissonance']}"
    mains_pks = [p for p in r_quiet["top_peaks"] if abs(p["freq_hz"] - 120.0) < 2.0]
    assert mains_pks and "Mains Hum" in mains_pks[0]["source"]
    assert "Unison Beat" not in r_quiet["interval"]

    # 2. Loud 6.4 Hz unison warble (595 + 601.4 Hz) must score dramatically higher (> 65)
    warble = (0.20 * np.sin(2 * math.pi * 595.0 * t)
              + 0.20 * np.sin(2 * math.pi * 601.4 * t)).astype(np.float32)
    r_warble = mod.analyze_audio(warble, sr)
    assert r_warble["dissonance"] > 65.0, f"Loud warble too low: {r_warble['dissonance']}"
    assert r_warble["dissonance"] > r_quiet["dissonance"] + 40.0
    assert "Unison Beat" in r_warble["interval"]

    # 3. Consonant Perfect 4th (647 + 863 Hz) must score far below loud warble
    p4 = (0.20 * np.sin(2 * math.pi * 647.0 * t)
          + 0.20 * np.sin(2 * math.pi * 863.0 * t)).astype(np.float32)
    r_p4 = mod.analyze_audio(p4, sr)
    assert r_p4["dissonance"] < 15.0
    assert "Perfect 4th" in r_p4["interval"]


def test_real_sweep_shows_informative_spread():
    mod = load_ingest()
    # Synthetic multi-gear chassis sweep (clean harmonic gear vs beating clash gear)
    sample_rows = [
        {
            "z0": 8, "z1": 70,
            "top_peaks": [
                {"freq_hz": 120.0, "level_dba": -52.0},
                {"freq_hz": 228.7, "level_dba": -58.0},
                {"freq_hz": 304.9, "level_dba": -60.0},
            ],
        },
        {
            "z0": 14, "z1": 65,
            "top_peaks": [
                {"freq_hz": 245.0, "level_dba": -42.0},
                {"freq_hz": 251.5, "level_dba": -43.0},
                {"freq_hz": 120.0, "level_dba": -56.0},
            ],
        },
    ]
    scores = []
    for row in sample_rows:
        pks = row["top_peaks"]
        max_dba = pks[0]["level_dba"]
        rels = [10.0 ** ((p["level_dba"] - max_dba) / 20.0) for p in pks]
        auds = [mod.audibility_weight(p["level_dba"]) for p in pks]
        mains = [mod.is_mains_hum(p["freq_hz"]) for p in pks]
        s = 0.0
        for i in range(len(pks)):
            for j in range(i + 1, len(pks)):
                if mains[i] and mains[j]:
                    continue
                ai, aj = rels[i] * auds[i], rels[j] * auds[j]
                pc = mod.plomp_levelt(pks[i]["freq_hz"], pks[j]["freq_hz"], ai, aj)
                pc += 0.28 * min(ai, aj) * mod.beat_freq_kernel(abs(pks[i]["freq_hz"] - pks[j]["freq_hz"]))
                if mains[i] or mains[j]:
                    pc *= 0.15
                s += pc
        sc = 100.0 * (1.0 - math.exp(-s / 0.42))
        scores.append((row["z0"], row["z1"], sc))
    vals = [v for _, _, v in scores]
    assert max(vals) < 95.0, "No saturation at 100.0"
    assert (max(vals) - min(vals)) > 20.0, f"Expected meaningful spread, got {vals}"
    s_8_70 = next(v for z0, z1, v in scores if z0 == 8 and z1 == 70)
    s_14_65 = next(v for z0, z1, v in scores if z0 == 14 and z1 == 65)
    assert s_8_70 < s_14_65


def test_online_acoustic_learner_rejects_speech_and_ranks_gears(tmp_path, monkeypatch):
    mod = load_ingest()
    monkeypatch.setattr(mod, "LIVE_DIR", tmp_path)
    monkeypatch.setattr(mod, "LEARNED_PROFILE_JSON", tmp_path / "learned.json")
    learner = mod.OnlineAcousticLearner(push_chassis=False, min_samples=4)

    # Speech burst must be rejected
    assert learner.observe({
        "spl_dba": -22.0, "swing_db": 24.0, "dissonance": 80.0,
        "delta": {"reachable": True, "zone0": 10, "zone1": 85},
    }) is None
    assert learner.total_clean_frames == 0

    # Feed 6 clean observations at z0=10 (quiet) and 6 at z0=12 (noisier)
    for _ in range(6):
        learner.observe({
            "spl_dba": -54.0, "swing_db": 4.2, "dissonance": 15.0,
            "delta": {"reachable": True, "zone0": 10, "zone1": 85},
        })
        learner.observe({
            "spl_dba": -50.5, "swing_db": 9.8, "dissonance": 48.0,
            "delta": {"reachable": True, "zone0": 12, "zone1": 95},
        })
    prof = learner.snapshot()
    assert prof["total_clean_frames"] == 12
    assert prof["z0_penalty"]["10"] == 0.0
    assert prof["z0_penalty"]["12"] > 10.0
    assert prof["z0_penalty"]["14"] >= 18.0
    assert prof["z1_penalty"]["85"] == 0.0
    assert prof["z1_penalty"]["95"] > 5.0
