"""fansymphony.server — stdlib ThreadingHTTPServer serving the dark-PWA hub.

Zero third-party web deps. Serves the offline PWA (static assets, no CDNs) plus a
REST API for live audio DSP, fleet discovery, read-only probing, role/lock
management, thermal-guarded calibration, and the harmonic gear solver.
"""
from __future__ import annotations

import json
import os
import socket
import subprocess
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

import numpy as np

from . import __version__
from . import discovery
from .dsp import SAMPLE_RATE, analyze_audio, suggest_harmonic_targets

STATIC_DIR = Path(__file__).resolve().parent / "static"

_CONTENT_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".json": "application/json",
    ".webmanifest": "application/manifest+json",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".ico": "image/x-icon",
}

_MAX_PCM_BYTES = 4_000_000
_ANALYSIS_WINDOW_SECONDS = 3.0


class HubState:
    """Shared state: PCM ring buffer + latest analysis + device/persistence state."""

    def __init__(self):
        self.lock = threading.Lock()
        self.samples: list[np.ndarray] = []
        self.n_samples = 0
        self.last_rx_ts = 0.0
        self.latest_result: dict = {
            "spl_dba": -120.0, "rms_linear": 0.0, "beat_hz": 0.0,
            "beat_swing_db": 0.0, "dissonance": 0.0, "interval": "Silent",
            "top_peaks": [], "warble_bands": {}, "spectrum_hz": [], "spectrum_dba": [],
            "streaming": False,
        }
        self.stop_event = threading.Event()
        self.persist_lock = threading.Lock()
        self.state: dict = discovery.load_state()

    # ---- audio ------------------------------------------------------------
    def push_samples(self, arr: np.ndarray) -> None:
        cap = SAMPLE_RATE * 8  # keep 8 s
        with self.lock:
            self.samples.append(arr)
            self.n_samples += len(arr)
            self.last_rx_ts = time.time()
            total = sum(len(s) for s in self.samples)
            while total > cap and self.samples:
                total -= len(self.samples[0])
                self.samples.pop(0)

    def window(self, seconds: float) -> np.ndarray | None:
        with self.lock:
            if not self.samples:
                return None
            want = int(seconds * SAMPLE_RATE)
            chunks: list[np.ndarray] = []
            remaining = want
            for s in reversed(self.samples):
                if len(s) <= remaining:
                    chunks.append(s)
                    remaining -= len(s)
                else:
                    chunks.append(s[-remaining:] if remaining > 0 else s[:0])
                    break
            chunks.reverse()
            return np.concatenate(chunks) if chunks else None

    def stream_age(self) -> float | None:
        with self.lock:
            if not self.last_rx_ts:
                return None
            return time.time() - self.last_rx_ts

    # ---- persistence --------------------------------------------------------
    def update_state(self, mutate) -> dict:
        with self.persist_lock:
            mutate(self.state)
            discovery.save_state(self.state)
            return json.loads(json.dumps(self.state))


def analysis_worker(state: HubState, interval: float = 1.0) -> None:
    """Background DSP loop: analyze the freshest 3 s window ~1 Hz."""
    while not state.stop_event.is_set():
        age = state.stream_age()
        buf = state.window(_ANALYSIS_WINDOW_SECONDS) if age is not None and age < 3.0 else None
        if buf is not None and len(buf) >= 4096:
            try:
                res = analyze_audio(buf, SAMPLE_RATE)
                res["streaming"] = True
                with state.lock:
                    state.latest_result = res
            except Exception:
                pass
        state.stop_event.wait(interval)


# ---------------------------------------------------------------------------
# Read-only fleet fan telemetry for the phone "Fans" tab.
# Fleet targets are config-driven only — nothing is hard-coded:
#   * FANSYMPHONY_FLEET_CONFIG points at a JSON fleet config file, else
#     ~/.config/fansymphony/fleet.json is used when present.
#   * Optional env overrides (skipped when empty): FANSYMPHONY_ALPHA_STATE,
#     FANSYMPHONY_BETA_STATE, FANSYMPHONY_DELTA_SSH.
# Sources beginning with http:// or https:// are polled over HTTP; any other
# value is treated as a BatchMode SSH target. An optional per-fan "blades"
# map (fan label -> blade count) feeds blade-pass frequency math.
# Never writes to any fan, never uses sudo.
# ---------------------------------------------------------------------------
_HTTP_TIMEOUT_SECONDS = 2.5
_SSH_TIMEOUT_SECONDS = 6.0
_FLEET_MAX_WORKERS = 4


def _read_only_mode() -> bool:
    return os.environ.get("FANSYMPHONY_READONLY", "") == "1"


def load_fleet_config() -> dict:
    """Load fleet sources + per-fan blade counts; empty dict fields when unset."""
    path = os.environ.get("FANSYMPHONY_FLEET_CONFIG", "").strip()
    if not path:
        default = Path.home() / ".config" / "fansymphony" / "fleet.json"
        if default.is_file():
            path = str(default)
    raw: dict = {}
    if path:
        try:
            loaded = json.loads(Path(path).read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                raw = loaded
        except (OSError, ValueError):
            raw = {}
    sources = dict(raw.get("sources") or {})
    blades = dict(raw.get("blades") or {})
    for name, env_key in (("alpha", "FANSYMPHONY_ALPHA_STATE"),
                          ("beta", "FANSYMPHONY_BETA_STATE"),
                          ("delta", "FANSYMPHONY_DELTA_SSH")):
        override = os.environ.get(env_key, "")
        if override:
            sources[name] = override
    return {"sources": sources, "blades": blades}


def _sanitize_fleet_error(exc: Exception) -> str:
    """Map any failure to a generic token: never leak URLs, IPs, or SSH targets."""
    if isinstance(exc, (TimeoutError, socket.timeout)):
        return "timeout"
    return "unreachable"


class FleetFans:
    def __init__(self, interval: float = 8.0, config: dict | None = None):
        self.interval = interval
        self.lock = threading.Lock()
        self.data: dict = {"ts": 0, "hosts": {}}
        self.stop = threading.Event()
        cfg = load_fleet_config() if config is None else config
        self.sources = {str(k): str(v).strip()
                        for k, v in (cfg.get("sources") or {}).items() if str(v).strip()}
        self.blades_by_label: dict = {}
        for label, count in (cfg.get("blades") or {}).items():
            try:
                self.blades_by_label[str(label)] = int(count)
            except (TypeError, ValueError):
                pass

    @staticmethod
    def _fetch_http(url: str) -> dict:
        with urllib.request.urlopen(url, timeout=_HTTP_TIMEOUT_SECONDS) as r:
            return json.loads(r.read().decode())

    @staticmethod
    def _fetch_ssh(target: str) -> dict:
        out = subprocess.run(
            ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", target,
             "cat /var/lib/gpufand/state.json"],
            capture_output=True, text=True, timeout=_SSH_TIMEOUT_SECONDS)
        if out.returncode != 0:
            raise RuntimeError("unreachable")
        return json.loads(out.stdout)

    @staticmethod
    def _norm_alpha_beta(name: str, j: dict) -> dict:
        return {
            "name": name, "host": j.get("host"), "ok": True, "ts": j.get("ts"),
            "temps": {"CPU Tctl": j.get("tctl"), "CPU EMA": j.get("cpu_t_ema")},
            "mode": j.get("cpu_harmonic_mode"),
            "training": bool(j.get("training_mode_active")),
            "fans": [{"label": "CPU fan", "rpm": j.get("local_cpu_rpm", j.get("cpu_rpm")),
                      "duty": j.get("local_cpu_duty", j.get("cpu_duty")),
                      "target_rpm": j.get("cpu_target_rpm")},
                     {"label": "Case fans (x4)", "rpm": None,
                      "duty": j.get("local_case_duty", j.get("case_duty"))}],
            "notes": ["cpu busy %.0f%%" % j["cpu_busy_pct"]] if j.get("cpu_busy_pct") is not None else [],
            "guard_hits": j.get("guard_hits") or [],
        }

    @staticmethod
    def _norm_ssh(name: str, j: dict) -> dict:
        fans = [{"label": k, "rpm": v, "duty": None} for k, v in (j.get("fans") or {}).items()]
        for i, r in enumerate(j.get("tt_rpms") or []):
            fans.append({"label": "TT card %d" % i, "rpm": r, "duty": None})
        if fans:
            for f in fans:
                if f["label"] in ("FAN1", "FAN2", "FAN3", "FAN4", "FAN5"):
                    f["duty"] = j.get("zone0")
                elif f["label"] == "FANB":
                    f["duty"] = j.get("zone1")
        return {
            "name": name, "host": name, "ok": True, "ts": j.get("ts"),
            "temps": {"GPU": j.get("gpu_c"), "CPU": j.get("cpu_c"), "TT ASIC": j.get("tt_c")},
            "mode": j.get("reason"), "training": False, "fans": fans,
            "notes": ["zone0 (case) %s%%, zone1 (FANB) %s%%" % (j.get("zone0"), j.get("zone1")),
                      "TT acoustic: %s" % j.get("tt_summary")],
            "guard_hits": [],
        }

    def _annotate_blades(self, host: dict) -> None:
        """Attach configured blade counts + blade-pass Hz (only when rpm > 0)."""
        for f in host.get("fans", []):
            blades = self.blades_by_label.get(f.get("label"))
            rpm = f.get("rpm")
            f["blades"] = blades
            if blades and isinstance(rpm, (int, float)) and rpm > 0:
                f["bpf_hz"] = round(rpm * blades / 60.0, 2)

    def _refresh_host(self, name: str, target: str) -> tuple:
        try:
            if target.startswith(("http://", "https://")):
                host = self._norm_alpha_beta(name, self._fetch_http(target))
            else:
                host = self._norm_ssh(name, self._fetch_ssh(target))
            self._annotate_blades(host)
            return name, host
        except Exception as exc:  # one host down must not blank the others
            return name, {"name": name, "ok": False, "error": _sanitize_fleet_error(exc),
                          "fans": [], "temps": {}}

    def refresh(self) -> None:
        hosts: dict = {}
        if self.sources:
            with ThreadPoolExecutor(max_workers=_FLEET_MAX_WORKERS) as pool:
                futures = [pool.submit(self._refresh_host, name, target)
                           for name, target in self.sources.items()]
                for fut in as_completed(futures):
                    name, host = fut.result()
                    hosts[name] = host
        with self.lock:
            self.data = {"ts": time.time(), "hosts": hosts}

    def loop(self) -> None:
        while not self.stop.is_set():
            self.refresh()
            self.stop.wait(self.interval)

    def snapshot(self) -> dict:
        with self.lock:
            return json.loads(json.dumps(self.data, default=str))


class HubHandler(BaseHTTPRequestHandler):
    server_version = f"FanSymphony/{__version__}"
    hub: HubState  # injected via build_server

    # ---- helpers ----------------------------------------------------------
    def _cors(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")

    def _send_json(self, code: int, obj) -> None:
        body = json.dumps(obj, default=str).encode("utf-8")
        self.send_response(code)
        self._cors()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_body_json(self):
        try:
            nbytes = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            nbytes = 0
        if nbytes <= 0 or nbytes > 1_000_000:
            return None
        raw = self.rfile.read(nbytes)
        try:
            return json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return None

    def _serve_static(self, rel: str) -> None:
        name = (rel or "/").lstrip("/") or "index.html"
        static_root = STATIC_DIR.resolve()
        path = (static_root / name).resolve()
        try:
            path.relative_to(static_root)  # path-traversal guard
        except ValueError:
            self.send_error(404)
            return
        if not path.is_file():
            # SPA fallback
            path = static_root / "index.html"
            if not path.is_file():
                self.send_error(404)
                return
        body = path.read_bytes()
        ctype = _CONTENT_TYPES.get(path.suffix.lower(), "application/octet-stream")
        self.send_response(200)
        self._cors()
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    # ---- HTTP verbs ---------------------------------------------------------
    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        hub: HubState = self.server.hub
        if path in ("/", "/index.html"):
            self._serve_static(path)
        elif path == "/health":
            age = hub.stream_age()
            self._send_json(200, {
                "ok": True,
                "app": "fansymphony",
                "version": __version__,
                "streaming": age is not None and age < 3.0,
                "sample_rate": SAMPLE_RATE,
                "last_rx_age_s": round(age, 2) if age is not None else None,
            })
        elif path == "/live":
            with hub.lock:
                res = dict(hub.latest_result)
            self._send_json(200, res)
        elif path == "/api/fans":
            self._send_json(200, self.server.fleet.snapshot())
        elif path == "/api/devices":
            with hub.persist_lock:
                self._send_json(200, {"devices": hub.state.get("devices", []),
                                      "custom_routes": hub.state.get("custom_routes", []),
                                      "gateway_host": hub.state.get("gateway_host", "")})
        else:
            self._serve_static(path)

    def do_POST(self):
        parsed = urlparse(self.path)
        path = parsed.path
        hub: HubState = self.server.hub

        if path == "/pcm":
            try:
                nbytes = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self.send_error(400)
                return
            if nbytes <= 0 or nbytes > _MAX_PCM_BYTES:
                self.send_error(400)
                return
            raw = self.rfile.read(nbytes)
            usable = len(raw) & ~1
            if usable > 0:
                arr = (np.frombuffer(raw[:usable], dtype="<i2").astype(np.float32) / 32768.0)
                hub.push_samples(arr)
            self._send_json(200, {"ok": True, "rx_bytes": usable})
            return

        body = self._read_body_json() or {}

        if path == "/api/discover":
            try:
                devices = discovery.discover_all(
                    custom_routes=body.get("custom_routes"),
                    gateway_host=body.get("gateway_host"),
                    saved_roles=hub.state.get("saved_roles", {}),
                )
                hub.update_state(lambda s: s.update({"devices": devices}))
                self._send_json(200, {"ok": True, "devices": devices})
            except Exception as exc:  # headless-safe: never crash the hub
                self._send_json(200, {"ok": False, "error": str(exc), "devices": []})
        elif path == "/api/probe":
            device_id = body.get("device_id") or body.get("id")
            device = self._find_device(hub, device_id)
            if device is None:
                self._send_json(404, {"ok": False, "error": f"Unknown device '{device_id}'"})
                return
            result = discovery.probe_device_read_only(device)
            hub.update_state(lambda s, r=result: self._upsert(s, r))
            self._send_json(200, {"ok": True, "device": result})
        elif path == "/api/routes":
            routes = body.get("custom_routes")
            gateway = body.get("gateway_host")
            def _mutate(s: dict) -> None:
                if isinstance(routes, list):
                    s["custom_routes"] = [str(r) for r in routes if str(r).strip()]
                if gateway is not None:
                    s["gateway_host"] = str(gateway).strip()
            snap = hub.update_state(_mutate)
            self._send_json(200, {"ok": True, "custom_routes": snap.get("custom_routes", []),
                                  "gateway_host": snap.get("gateway_host", "")})
        elif path == "/api/devices/role":
            device_id = body.get("device_id") or body.get("id")
            role = body.get("role", "acoustic_peer")
            locked = bool(body.get("read_only_locked"))
            if role not in discovery.ROLES:
                self._send_json(400, {"ok": False, "error": f"Invalid role '{role}'"})
                return
            device = self._find_device(hub, device_id)
            if device is None:
                self._send_json(404, {"ok": False, "error": f"Unknown device '{device_id}'"})
                return
            def _mutate_role(s: dict) -> None:
                for d in s.get("devices", []):
                    if d.get("id") == device_id:
                        d["role"] = "acoustic_peer" if locked else role
                        d["read_only_locked"] = locked
                s.setdefault("saved_roles", {})[device_id] = "acoustic_peer" if locked else role
            snap = hub.update_state(_mutate_role)
            self._send_json(200, {"ok": True, "devices": snap.get("devices", [])})
        elif path == "/api/calibrate" and _read_only_mode():
            self._send_json(403, {"ok": False, "error": "hub is read-only (FANSYMPHONY_READONLY=1); calibration disabled"})
        elif path == "/api/calibrate":
            device_id = body.get("device_id") or body.get("id")
            device = self._find_device(hub, device_id)
            if device is None:
                self._send_json(404, {"ok": False, "error": f"Unknown device '{device_id}'"})
                return
            try:
                report = discovery.calibrate_hwmon_node(
                    device, target_chip=body.get("chip"),
                    remote=bool(device.get("ssh_target")) and device.get("ssh_target") != "127.0.0.1",
                )
                self._send_json(200, {"ok": True, "report": report})
            except (PermissionError, RuntimeError) as exc:
                self._send_json(409, {"ok": False, "error": str(exc)})
            except Exception as exc:
                self._send_json(500, {"ok": False, "error": str(exc)})
        elif path == "/api/harmonic-solve":
            try:
                targets = suggest_harmonic_targets(
                    float(body.get("leader_rpm", 0.0)),
                    leader_blades=int(body.get("leader_blades", 7)),
                    follower_blades=int(body.get("follower_blades", 7)),
                    min_rpm=float(body.get("min_rpm", 1200.0)),
                    max_rpm=float(body.get("max_rpm", 9000.0)),
                )
                self._send_json(200, {"ok": True, "targets": targets})
            except (TypeError, ValueError) as exc:
                self._send_json(400, {"ok": False, "error": f"Invalid input: {exc}"})
        else:
            self.send_error(404)

    # ---- misc ----------------------------------------------------------
    @staticmethod
    def _find_device(hub: HubState, device_id):
        with hub.persist_lock:
            for d in hub.state.get("devices", []):
                if d.get("id") == device_id or d.get("display_name") == device_id:
                    return dict(d)
        return None

    @staticmethod
    def _upsert(state: dict, device: dict) -> None:
        devs = state.setdefault("devices", [])
        for i, d in enumerate(devs):
            if d.get("id") == device.get("id"):
                devs[i] = device
                return
        devs.append(device)

    def log_message(self, fmt, *args):  # quiet by default
        return


class HubServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    hub: HubState
    fleet: "FleetFans"


def build_server(host: str = "127.0.0.1", port: int = 19110) -> HubServer:
    """Construct a hub server (port=0 for ephemeral/test ports)."""
    hub = HubState()
    server = HubServer((host, port), HubHandler)
    server.hub = hub
    t = threading.Thread(target=analysis_worker, args=(hub,), daemon=True)
    server.analysis_thread = t
    t.start()
    server.fleet = FleetFans()
    threading.Thread(target=server.fleet.loop, daemon=True).start()
    return server


def serve(host: str = "127.0.0.1", port: int = 19110) -> None:
    server = build_server(host, port)
    actual_port = server.server_address[1]
    print(f"FanSymphony hub v{__version__} listening on http://{host}:{actual_port}")
    print(f"Static PWA:  http://{host}:{actual_port}/   (installable dark PWA, offline-capable)")
    print("Press Ctrl+C to stop.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.hub.stop_event.set()
        server.shutdown()
        server.server_close()