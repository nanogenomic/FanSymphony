"""fansymphony.server — stdlib ThreadingHTTPServer serving the dark-PWA hub.

Zero third-party web deps. Serves the offline PWA (static assets, no CDNs) plus a
REST API for live audio DSP, fleet discovery, read-only probing, role/lock
management, thermal-guarded calibration, and the harmonic gear solver.
"""
from __future__ import annotations

import json
import threading
import time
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


def build_server(host: str = "127.0.0.1", port: int = 19110) -> HubServer:
    """Construct a hub server (port=0 for ephemeral/test ports)."""
    hub = HubState()
    server = HubServer((host, port), HubHandler)
    server.hub = hub
    t = threading.Thread(target=analysis_worker, args=(hub,), daemon=True)
    server.analysis_thread = t
    t.start()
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