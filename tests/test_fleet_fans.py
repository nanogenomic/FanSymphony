"""Fleet-fans hardening tests: config-driven sources, blades math, error redaction,
read-only mode, and /api/fans schema — with zero reliance on private hosts."""
from __future__ import annotations

import json
import re
import socket
import threading
import urllib.error
import urllib.request

import pytest

from fansymphony import server
from fansymphony.server import FleetFans, build_server, load_fleet_config

FAKE_STATE = {
    "host": "node-a", "ts": 1.0, "tctl": 55.0, "cpu_t_ema": 50.0,
    "cpu_harmonic_mode": "off", "training_mode_active": False,
    "local_cpu_rpm": 1800, "local_cpu_duty": 40, "cpu_target_rpm": None,
    "local_case_duty": 30, "cpu_busy_pct": 12.0, "guard_hits": [],
}


@pytest.fixture()
def empty_config(tmp_path, monkeypatch):
    cfg = tmp_path / "fleet.json"
    cfg.write_text(json.dumps({"sources": {}, "blades": {}}), encoding="utf-8")
    monkeypatch.setenv("FANSYMPHONY_FLEET_CONFIG", str(cfg))
    for k in ("FANSYMPHONY_ALPHA_STATE", "FANSYMPHONY_BETA_STATE", "FANSYMPHONY_DELTA_SSH"):
        monkeypatch.delenv(k, raising=False)
    return cfg


@pytest.fixture()
def hub_server(empty_config):
    srv = build_server("127.0.0.1", 0)
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        yield srv
    finally:
        srv.hub.stop_event.set()
        srv.fleet.stop.set()
        srv.shutdown()
        srv.server_close()


# ---------------------------------------------------------------------------
# Config loading
# ---------------------------------------------------------------------------
def test_empty_config_makes_zero_network_calls(monkeypatch, empty_config):
    def boom(*args, **kwargs):
        raise AssertionError("network call attempted with empty fleet config")

    monkeypatch.setattr(server.urllib.request, "urlopen", boom)
    monkeypatch.setattr(server.subprocess, "run", boom)
    ff = FleetFans()
    ff.refresh()
    snap = ff.snapshot()
    assert snap["hosts"] == {}
    assert "ts" in snap


def test_json_config_loading(tmp_path, monkeypatch):
    cfg = tmp_path / "fleet.json"
    cfg.write_text(json.dumps({
        "sources": {"alpha": "http://100.64.0.10:19109/state", "delta": "chassis-1"},
        "blades": {"CPU fan": 9, "case": 7},
    }), encoding="utf-8")
    monkeypatch.setenv("FANSYMPHONY_FLEET_CONFIG", str(cfg))
    for k in ("FANSYMPHONY_ALPHA_STATE", "FANSYMPHONY_BETA_STATE", "FANSYMPHONY_DELTA_SSH"):
        monkeypatch.delenv(k, raising=False)

    c = load_fleet_config()
    assert c["sources"]["alpha"] == "http://100.64.0.10:19109/state"
    assert c["sources"]["delta"] == "chassis-1"
    assert "beta" not in c["sources"]
    assert c["blades"] == {"CPU fan": 9, "case": 7}

    # Env overrides win when non-empty; empty values are skipped.
    monkeypatch.setenv("FANSYMPHONY_ALPHA_STATE", "http://100.64.0.77:19109/state")
    monkeypatch.setenv("FANSYMPHONY_BETA_STATE", "")
    c = load_fleet_config()
    assert c["sources"]["alpha"] == "http://100.64.0.77:19109/state"
    assert "beta" not in c["sources"]

    # Missing/garbage config file degrades to empty, never raises.
    monkeypatch.delenv("FANSYMPHONY_ALPHA_STATE")
    monkeypatch.setenv("FANSYMPHONY_FLEET_CONFIG", str(tmp_path / "nope.json"))
    assert load_fleet_config() == {"sources": {}, "blades": {}}


# ---------------------------------------------------------------------------
# Blades + blade-pass math
# ---------------------------------------------------------------------------
def test_per_fan_blades_and_bpf_math(monkeypatch):
    monkeypatch.setattr(FleetFans, "_fetch_http", staticmethod(lambda url: dict(FAKE_STATE)))
    ff = FleetFans(config={
        "sources": {"alpha": "http://100.64.0.10:19109/state"},
        "blades": {"CPU fan": 9},
    })
    ff.refresh()
    host = ff.snapshot()["hosts"]["alpha"]
    assert host["ok"] is True
    cpu, case = host["fans"]
    assert cpu["label"] == "CPU fan"
    assert cpu["blades"] == 9
    assert cpu["bpf_hz"] == pytest.approx(1800 * 9 / 60.0)
    # Fan without configured blades: no blades, no bpf (rpm is None here anyway).
    assert case["blades"] is None
    assert "bpf_hz" not in case


def test_bpf_not_emitted_for_zero_rpm(monkeypatch):
    state = dict(FAKE_STATE, local_cpu_rpm=0)
    monkeypatch.setattr(FleetFans, "_fetch_http", staticmethod(lambda url: dict(state)))
    ff = FleetFans(config={"sources": {"alpha": "http://100.64.0.10:19109/state"},
                           "blades": {"CPU fan": 9}})
    ff.refresh()
    cpu = ff.snapshot()["hosts"]["alpha"]["fans"][0]
    assert "bpf_hz" not in cpu
    assert cpu["blades"] == 9


# ---------------------------------------------------------------------------
# Error-string redaction
# ---------------------------------------------------------------------------
def test_error_strings_redact_urls_and_ips(monkeypatch):
    def refused(url):
        raise urllib.error.URLError(
            "refused connecting to http://192.168.77.5:19109/state (user@secret-host)")

    monkeypatch.setattr(FleetFans, "_fetch_http", staticmethod(refused))
    ff = FleetFans(config={"sources": {"alpha": "http://192.168.77.5:19109/state"}})
    ff.refresh()
    snap = ff.snapshot()
    assert snap["hosts"]["alpha"]["error"] == "unreachable"
    blob = json.dumps(snap)
    assert "192.168" not in blob
    assert "19109" not in blob
    assert "secret-host" not in blob
    assert "http" not in blob


def test_timeout_maps_to_generic_token(monkeypatch):
    def slow(url):
        raise socket.timeout("timed out reaching http://192.168.77.5:19109")

    monkeypatch.setattr(FleetFans, "_fetch_http", staticmethod(slow))
    ff = FleetFans(config={"sources": {"alpha": "http://192.168.77.5:19109/state"}})
    ff.refresh()
    assert ff.snapshot()["hosts"]["alpha"]["error"] == "timeout"


def test_no_private_defaults_in_module():
    src = open(server.__file__, encoding="utf-8").read()
    assert not re.search(r"10\.10\.\d+\.\d+", src)
    # No hard-coded ssh-host default next to the delta override env key.
    assert 'FANSYMPHONY_DELTA_SSH", "delta"' not in src


# ---------------------------------------------------------------------------
# HTTP surface: read-only mode + /api/fans schema
# ---------------------------------------------------------------------------
def test_readonly_blocks_calibrate(hub_server, monkeypatch):
    monkeypatch.setenv("FANSYMPHONY_READONLY", "1")
    port = hub_server.server_address[1]
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/api/calibrate",
        data=json.dumps({"device_id": "any"}).encode(),
        headers={"Content-Type": "application/json"}, method="POST")
    with pytest.raises(urllib.error.HTTPError) as err:
        urllib.request.urlopen(req, timeout=5)
    assert err.value.code == 403
    body = json.loads(err.value.read().decode())
    assert body["ok"] is False


def test_api_fans_schema(hub_server):
    port = hub_server.server_address[1]
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/fans", timeout=5) as r:
        assert r.status == 200
        data = json.loads(r.read().decode())
    assert set(data) == {"ts", "hosts"}
    assert isinstance(data["ts"], (int, float))
    assert isinstance(data["hosts"], dict)
    assert data["hosts"] == {}  # empty config -> no sources polled