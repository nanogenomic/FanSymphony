"""Cross-platform tests for FanSymphony v1.1.0 Track 1.

Covers: DSP parity vs the reference ingest script, Windows CRLF SSH config
parsing, Tailscale status JSON, WMI/Linux hwmon probe classification (incl.
strict IPMI gating), AutoCalibrationMath parity, harmonic gear solver, and
live ThreadingHTTPServer(port=0) integration tests.
"""
from __future__ import annotations

import importlib.util
import json
import math
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

import numpy as np
import pytest

from fansymphony import dsp, discovery
from fansymphony.server import build_server

REPO = Path(__file__).resolve().parent.parent
INGEST_PATH = REPO / "scripts" / "fansymphony_ingest.py"


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

def _load_ingest():
    spec = importlib.util.spec_from_file_location("fs_ingest_ref", str(INGEST_PATH))
    mod = importlib.util.module_from_spec(spec)
    sys.modules["fs_ingest_ref"] = mod
    spec.loader.exec_module(mod)
    return mod


def _http(url: str, method: str = "GET", body: bytes | None = None,
          content_type: str = "application/json", timeout: float = 5.0):
    req = urllib.request.Request(url, data=body, method=method,
                                 headers={"Content-Type": content_type})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()


def _post_json(url: str, obj: dict):
    return _http(url, method="POST", body=json.dumps(obj).encode("utf-8"))


# ---------------------------------------------------------------------------
# DSP parity (pure kernels vs the reference ingest implementation)
# ---------------------------------------------------------------------------

def test_dsp_kernel_parity_with_ingest():
    ref = _load_ingest()
    rng = np.random.default_rng(7)
    freqs = np.unique(np.concatenate([
        rng.uniform(20.0, 16_000.0, 64), np.array([60.0, 120.0, 601.4, 2400.0]),
    ]))
    mine = np.asarray(dsp.a_weight_db(freqs), dtype=np.float64)
    theirs = np.asarray(ref.a_weight_db(freqs), dtype=np.float64)
    assert np.allclose(mine, theirs, atol=1e-9)

    for f0, f1 in ((595.0, 601.4), (647.0, 863.0), (120.0, 240.0), (440.0, 440.5)):
        assert math.isclose(dsp.plomp_levelt(f0, f1), ref.plomp_levelt(f0, f1), abs_tol=1e-12)
        assert dsp.classify_interval(f0, f1) == ref.classify_interval(f0, f1)
        assert math.isclose(dsp.beat_freq_kernel(abs(f1 - f0)),
                            ref.beat_freq_kernel(abs(f1 - f0)), abs_tol=1e-12)

    for dba in (-90.0, -60.0, -48.0, -20.0, 10.0):
        assert math.isclose(dsp.audibility_weight(dba), ref.audibility_weight(dba), abs_tol=1e-12)

    for f in (58.5, 60.0, 119.0, 120.0, 181.5, 240.0, 595.0):
        assert dsp.is_mains_hum(f) == ref.is_mains_hum(f)


def test_musical_note_and_interval_edges():
    assert dsp.musical_note(440.0).startswith("A4")
    assert dsp.musical_note(261.63).startswith("C4")
    assert dsp.musical_note(0) is None
    assert "Unison Beat" in dsp.classify_interval(595.0, 601.4)
    assert "Perfect 4th" in dsp.classify_interval(647.0, 863.0)
    assert "Octave" in dsp.classify_interval(300.0, 600.0)


# ---------------------------------------------------------------------------
# analyze_audio behavior (parity targets from the ingest test suite)
# ---------------------------------------------------------------------------

def test_analyze_audio_warble_p4_quiet():
    sr = 48_000
    t = np.arange(sr * 3, dtype=np.float64) / sr

    warble = (0.20 * np.sin(2 * math.pi * 595.0 * t)
              + 0.20 * np.sin(2 * math.pi * 601.4 * t)).astype(np.float32)
    r = dsp.analyze_audio(warble, sr)
    assert r["dissonance"] > 65.0, r["dissonance"]
    assert "Unison Beat" in r["interval"]
    assert 0.4 <= r["beat_hz"] <= 20.0  # 6.4 Hz warble regime
    assert set(r["warble_bands"]) == {"Sub (<180)", "Mid (180-320)", "Main (320-650)",
                                      "High (650-1200)", "Harsh (>1200)"}
    assert r["warble_bands"]["Main (320-650)"]["beat_hz"] > 3.0
    assert len(r["spectrum_hz"]) <= 180 and len(r["spectrum_dba"]) == len(r["spectrum_hz"])
    assert r["rms_linear"] > 0.1 and r["spl_dba"] > -30.0

    p4 = (0.20 * np.sin(2 * math.pi * 647.0 * t)
          + 0.20 * np.sin(2 * math.pi * 863.0 * t)).astype(np.float32)
    r4 = dsp.analyze_audio(p4, sr)
    assert r4["dissonance"] < 15.0
    assert "Perfect 4th" in r4["interval"]

    quiet = (0.0008 * np.sin(2 * math.pi * 120.0 * t)
             + 0.0006 * np.sin(2 * math.pi * 210.0 * t)
             + 0.00008 * np.random.default_rng(42).standard_normal(len(t))).astype(np.float32)
    rq = dsp.analyze_audio(quiet, sr)
    assert rq["dissonance"] < 30.0
    assert "Unison Beat" not in rq["interval"]

    silent = dsp.analyze_audio(np.zeros(100, dtype=np.float32), sr)
    assert silent["interval"] == "Silent" and silent["warble_bands"]


# ---------------------------------------------------------------------------
# AutoCalibrationMath parity
# ---------------------------------------------------------------------------

def test_auto_calibration_math():
    blades = dsp.infer_blade_count(700.0, 6000.0)  # 7 blades @ 6000 rpm -> 700 Hz BPF
    assert blades is not None and blades[0] == 7
    assert dsp.infer_blade_count(30.0, 6000.0) is None       # freq too low
    assert dsp.infer_blade_count(700.0, 100.0) is None       # rpm too low
    assert dsp.infer_blade_count(699.0, 5000.0) is None      # implausible blade count

    plateaus, jitter = dsp.detect_plateau_and_jitter([
        (40, 1200.0), (40, 1210.0), (40, 1190.0),
        (80, 1500.0), (80, 1300.0), (80, 1650.0),   # spread >= 100 -> jitter
        (120, 50.0),                                 # below 100 rpm ignored
    ])
    assert plateaus[40] == pytest.approx(1200.0)
    assert plateaus[80] == pytest.approx(1500.0)
    assert jitter == [80]
    assert 120 not in plateaus

    mapped = dsp.infer_zone_fan_mapping(
        {"fan_a": 1000.0, "fan_b": 900.0},
        {"fan_a": 1400.0, "fan_b": 950.0},
    )
    assert mapped == ["fan_a"]

    present, delta = dsp.detect_same_room_presence(-60.0, -55.0, None)
    assert present and delta == pytest.approx(5.0)
    present2, _ = dsp.detect_same_room_presence(-60.0, -58.0, 7)
    assert present2  # matched blade count lowers the threshold to 1.5 dB
    present3, _ = dsp.detect_same_room_presence(-60.0, -58.0, None)
    assert not present3


# ---------------------------------------------------------------------------
# Harmonic gear solver
# ---------------------------------------------------------------------------

def test_suggest_harmonic_targets():
    targets = dsp.suggest_harmonic_targets(2000.0, leader_blades=7, follower_blades=7)
    assert len(targets) == 6
    labels = {t["ratio_label"] for t in targets}
    assert labels == {"1:2", "2:3", "3:4", "4:5", "5:6", "5:4"}
    costs = [t["cost"] for t in targets]
    assert costs == sorted(costs)  # ranked ascending
    for t in targets:
        assert t["target_rpm"] >= 1200.0
        # equal blade counts: target rpm = leader_rpm * ratio
        num, den = (int(x) for x in t["ratio_label"].split(":"))
        expected = 2000.0 * num / den
        if 1200.0 <= expected <= 9000.0:
            assert t["target_rpm"] == pytest.approx(expected, abs=0.2)
            assert t["in_range"]
    # out-of-range ratios are still reported but penalized
    tiny = dsp.suggest_harmonic_targets(100.0, min_rpm=1200.0, max_rpm=9000.0)
    assert all(t["target_rpm"] >= 1200.0 for t in tiny)
    assert dsp.suggest_harmonic_targets(0.0) == []


# ---------------------------------------------------------------------------
# Discovery parsers (Tailscale + Windows CRLF SSH config + classification)
# ---------------------------------------------------------------------------

CRLF_SSH_CONFIG = (
    "Host node-one\r\n"
    "    HostName 10.20.30.40\r\n"
    "    User op\r\n"
    "    Port 2222\r\n"
    "\r\n"
    "Host proxy-entry\r\n"
    "    HostName 10.20.30.99\r\n"
    "    RemoteCommand cat /proc/stat\r\n"
    "    RequestTTY yes\r\n"
    "\r\n"
    "Host wildcard-*\r\n"
    "    HostName 10.20.30.50\r\n"
    "\r\n"
    "Host github.com\r\n"
    "    HostName github.com\r\n"
    "\r\n"
    "Host node-b-root\r\n"
    "    HostName 10.20.30.60\r\n"
    "# trailing comment\r\n"
    "Host cp-node\r\n"
    "    HostName 10.20.30.70\r\n"
)


def _empty_device(display_name: str, **over) -> dict:
    base = {
        "id": display_name, "display_name": display_name, "ssh_target": display_name,
        "ssh_user": None, "ssh_port": None, "jump_host": None, "gateway_hop_host": None,
        "tailscale_ips": [], "tailscale_dns": None, "os_name": "ssh-route", "online": True,
        "reachable": False, "sources": ["ssh_config"], "role": "acoustic_peer",
        "board_vendor": "", "board_name": "", "hwmon_chips": [], "gpu_fans": [],
        "ipmitool_present": False, "ipmi_accessible": False, "gpufand_active": False,
        "cpu_fan_curve_active": False, "control_summary": "", "read_only_locked": False,
        "probe_error": None, "last_probed_iso": None,
    }
    base.update(over)
    return base


def test_parse_ssh_config_windows_crlf():
    devices = discovery.parse_ssh_config(CRLF_SSH_CONFIG)
    ids = {d["id"] for d in devices}
    # RemoteCommand block, wildcard, github, and -root suffix aliases are skipped.
    assert "node-one" in ids
    assert "cp-node" in ids  # -cp prefix is canonicalized, not skipped
    assert "proxy-entry" not in ids
    assert "wildcard" not in ids
    assert "github" not in ids
    assert "node-b" not in ids
    node = next(d for d in devices if d["display_name"] == "node-one")
    assert node["ssh_user"] == "op"
    assert node["ssh_port"] == 2222
    assert node["ssh_target"] == "node-one"
    assert all("\r" not in json.dumps(d) for d in devices)  # CRLF fully handled


def test_parse_tailscale_status_json():
    status = {
        "Peer": {
            "peer1": {
                "HostName": "peer-one", "DNSName": "peer-one.lane.ts.net.",
                "OS": "Linux", "Online": True, "TailscaleIPs": ["100.64.0.2", "fd7a::2"],
            },
            "peer2": {
                "HostName": "tablet", "DNSName": "tablet.lane.ts.net.",
                "OS": "iOS", "Online": True, "TailscaleIPs": ["100.64.0.3"],
            },
            "peer3": {
                "HostName": "offline-node", "DNSName": "offline-node.lane.ts.net.",
                "OS": "Linux", "Online": False, "TailscaleIPs": [],
            },
        }
    }
    devices = discovery.parse_tailscale_status_json(json.dumps(status))
    assert len(devices) == 3
    by_name = {d["display_name"]: d for d in devices}
    assert by_name["peer-one"]["role"] == "acoustic_peer"
    assert by_name["peer-one"]["ssh_target"] == "peer-one"
    assert "100.64.0.2" in by_name["peer-one"]["tailscale_ips"]
    assert by_name["tablet"]["role"] == "ignored"  # non-Linux -> ignored
    assert by_name["offline-node"]["role"] == "ignored"
    assert discovery.parse_tailscale_status_json("{not json") == []


def test_classify_hardware_probe_linux_ipmi_gating():
    base = _empty_device("srv-1")
    # ipmitool CLI alone must NOT unlock IPMI (cloud/VPS safety).
    probe = {"hostname": "srv-1", "os_pretty": "Ubuntu 22.04 LTS",
             "board_vendor": "Acme", "board_name": "X13",
             "hwmon_chips": [], "gpu_fans": [],
             "ipmitool_present": True, "ipmi_dev_present": False,
             "gpufand_active": False, "cpu_fan_curve_active": False}
    dev = discovery.classify_hardware_probe_json(probe, base)
    assert dev["reachable"] and dev["ipmi_accessible"] is False
    assert "locked" in dev["control_summary"].lower()

    # /dev/ipmi* present -> accessible.
    probe["ipmi_dev_present"] = True
    assert discovery.classify_hardware_probe_json(probe, base)["ipmi_accessible"] is True

    # active fan daemon proves kernel IPMI even without the device node.
    probe["ipmi_dev_present"] = False
    probe["gpufand_active"] = True
    assert discovery.classify_hardware_probe_json(probe, base)["ipmi_accessible"] is True

    # Windows WMI probe classification.
    win_probe = {"hostname": "DESKTOP-WS1", "os_pretty": "Windows 11 Pro",
                 "board_vendor": "Acme", "board_name": "Z690",
                 "hwmon_chips": [], "gpu_fans": [{"index": 0, "name": "GPU", "fan_pct": 40, "temp_c": 55}],
                 "ipmitool_present": False, "ipmi_dev_present": False,
                 "gpufand_active": False, "cpu_fan_curve_active": False}
    dev_w = discovery.classify_hardware_probe_json(
        win_probe,
        _empty_device("ws1", os_name="windows", role="ignored", sources=["tailscale"]))
    assert dev_w["reachable"] and dev_w["os_name"] == "Windows 11 Pro"
    assert dev_w["board_name"] == "Z690" and len(dev_w["gpu_fans"]) == 1
    assert dev_w["ipmi_accessible"] is False

    # hwmon writable chip -> calibratable summary.
    hw_probe = dict(probe, ipmi_dev_present=False, gpufand_active=False,
                    hwmon_chips=[{"hwmon_id": "hwmon0", "name": "nct6798", "fan_count": 3,
                                  "pwm_count": 2, "temp_count": 4, "pwm_writable": True,
                                  "fan_rpms": {"fan1": 1200.0}, "temps_c": {"temp1": 45.0}}])
    dev_h = discovery.classify_hardware_probe_json(hw_probe, base)
    assert "calibratable" in dev_h["control_summary"].lower()
    assert discovery.classify_hardware_probe_json("garbage", base)["probe_error"]


def test_probe_local_machine_headless_safe():
    result = discovery.probe_local_machine()
    assert isinstance(result, dict)
    assert "hwmon_chips" in result and "gpu_fans" in result
    assert set(result) <= {"hostname", "os_pretty", "board_vendor", "board_name",
                           "hwmon_chips", "gpu_fans", "ipmitool_present",
                           "ipmi_dev_present", "gpufand_active", "cpu_fan_curve_active"}


def test_gateway_ssh_config_and_merge_read_only_lock():
    gateway_devices = discovery.parse_gateway_ssh_config(CRLF_SSH_CONFIG, "gateway-1")
    hop = next(d for d in gateway_devices if d["display_name"] == "node-one")
    assert hop["sources"] == ["gateway_hop"]
    assert hop["gateway_hop_host"] == "gateway-1"
    assert "gateway-1" in hop["control_summary"]

    ts = [_empty_device("node-one", os_name="linux", sources=["tailscale"], role="controllable",
                        tailscale_ips=["100.64.0.9"], ssh_target="100.64.0.9", online=True)]
    ssh = discovery.parse_ssh_config(CRLF_SSH_CONFIG)
    locked = [dict(d, read_only_locked=True) for d in ssh if d["display_name"] == "node-one"]
    merged = discovery.merge_discovered_devices([ts, locked, gateway_devices],
                                                saved_roles={"node-one": "controllable"})
    node = next(d for d in merged if d["id"] == "node-one")
    # read-only lock wins over saved controllable role and merges sources
    assert node["role"] == "acoustic_peer"
    assert node["read_only_locked"] is True
    assert set(node["sources"]) >= {"tailscale", "ssh_config", "gateway_hop"}
    assert node["ssh_target"] == "node-one"  # ssh_config alias has higher priority


def test_calibrate_refuses_read_only_and_thermal_guard_present():
    locked = _empty_device("x", role="controllable", read_only_locked=True)
    with pytest.raises(PermissionError):
        discovery.calibrate_hwmon_node(locked, remote=False)
    peer = _empty_device("y", role="acoustic_peer")
    with pytest.raises(PermissionError):
        discovery.calibrate_hwmon_node(peer, remote=False)
    script = discovery.build_thermal_sweep_script("/sys/class/hwmon/hwmon9")
    assert "86.0" in script and "finally:" in script
    assert 'open(p, "w").write(str(p_val))' in script  # guaranteed restore


def test_config_dir_platform(monkeypatch, tmp_path):
    monkeypatch.setenv("APPDATA", str(tmp_path / "roaming"))
    monkeypatch.setattr(discovery.platform, "system", lambda: "Windows")
    assert discovery.get_config_dir() == tmp_path / "roaming" / "FanSymphony"
    monkeypatch.setattr(discovery.platform, "system", lambda: "Darwin")
    assert "Library" in str(discovery.get_config_dir())
    monkeypatch.setattr(discovery.platform, "system", lambda: "Linux")
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "cfg"))
    assert discovery.get_config_dir() == tmp_path / "cfg" / "fansymphony"


# ---------------------------------------------------------------------------
# Live HTTP integration (ThreadingHTTPServer on port 0)
# ---------------------------------------------------------------------------

@pytest.fixture(scope="module")
def hub_server():
    server = build_server("127.0.0.1", 0)
    base = f"http://127.0.0.1:{server.server_address[1]}"
    t = threading.Thread(target=server.serve_forever, daemon=True)
    t.start()
    try:
        yield base
    finally:
        server.hub.stop_event.set()
        server.shutdown()
        server.server_close()


def _warble_pcm(seconds: float = 3.0) -> bytes:
    sr = 48_000
    n = int(sr * seconds)
    t = np.arange(n, dtype=np.float64) / sr
    sig = (0.20 * np.sin(2 * math.pi * 595.0 * t)
           + 0.20 * np.sin(2 * math.pi * 601.4 * t))
    return np.clip(sig * 32767.0, -32768, 32767).astype("<i2").tobytes()


def test_http_index_and_health(hub_server):
    status, body = _http(hub_server + "/")
    assert status == 200
    assert b"FanSymphony" in body and b"manifest.webmanifest" in body
    status, body = _http(hub_server + "/health")
    assert status == 200
    health = json.loads(body)
    assert health["ok"] and health["sample_rate"] == 48_000
    # static assets served offline (zero CDNs)
    for asset in ("/styles.css", "/app.js", "/manifest.webmanifest", "/sw.js", "/icon.svg"):
        status, _ = _http(hub_server + asset)
        assert status == 200


def test_http_pcm_stream_to_live_dissonance(hub_server):
    status, body = _http(hub_server + "/pcm", method="POST", body=_warble_pcm(3.0),
                        content_type="application/octet-stream")
    assert status == 200
    assert json.loads(body)["rx_bytes"] > 100_000

    deadline = time.time() + 15.0
    live = {}
    while time.time() < deadline:
        _, body = _http(hub_server + "/live")
        live = json.loads(body)
        if live.get("dissonance", 0) > 0:
            break
        time.sleep(0.5)
    assert live["dissonance"] > 65.0, live
    assert "Unison Beat" in live["interval"]
    assert set(live["warble_bands"]) == {"Sub (<180)", "Mid (180-320)", "Main (320-650)",
                                         "High (650-1200)", "Harsh (>1200)"}


def test_http_routes_and_role_lock(hub_server, monkeypatch, tmp_path):
    # isolate persistence from the user's real config dir
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path))

    status, body = _post_json(hub_server + "/api/routes",
                              {"custom_routes": ["node-one", "node-two"], "gateway_host": "gw-1"})
    assert status == 200
    snap = json.loads(body)
    assert snap["custom_routes"] == ["node-one", "node-two"]
    assert snap["gateway_host"] == "gw-1"

    # Discover always yields at least the local machine (headless-safe).
    status, body = _post_json(hub_server + "/api/discover", {})
    assert status == 200
    devices = json.loads(body)["devices"]
    assert devices, "local device should always be discovered"
    local_id = devices[0]["id"]

    status, body = _post_json(hub_server + "/api/devices/role",
                              {"device_id": local_id, "role": "controllable",
                               "read_only_locked": True})
    assert status == 200
    after = json.loads(body)["devices"]
    node = next(d for d in after if d["id"] == local_id)
    assert node["read_only_locked"] is True
    assert node["role"] == "acoustic_peer"  # lock forces acoustic peer

    # unknown device -> 404, invalid role -> 400
    status, _ = _post_json(hub_server + "/api/devices/role",
                           {"device_id": "nope-404", "role": "controllable"})
    assert status == 404
    status, _ = _post_json(hub_server + "/api/devices/role",
                           {"device_id": local_id, "role": "wizard"})
    assert status == 400


def test_http_harmonic_solve(hub_server):
    status, body = _post_json(hub_server + "/api/harmonic-solve",
                              {"leader_rpm": 2000, "leader_blades": 7, "follower_blades": 7})
    assert status == 200
    targets = json.loads(body)["targets"]
    assert len(targets) == 6
    costs = [t["cost"] for t in targets]
    assert costs == sorted(costs)
    labels = {t["ratio_label"] for t in targets}
    assert labels == {"1:2", "2:3", "3:4", "4:5", "5:6", "5:4"}
    status, body = _post_json(hub_server + "/api/harmonic-solve", {"leader_rpm": "oops"})
    assert status == 400