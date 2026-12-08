"""fansymphony.cli — serve / discover / calibrate / doctor subcommands.

Headless-safe on Linux (and Windows/macOS): doctor never crashes when hardware
interfaces, tailscale, or ssh are absent.
"""
from __future__ import annotations

import argparse
import json
import platform
import sys

from . import __version__


def cmd_serve(args) -> int:
    from .server import serve
    serve(host=args.host, port=args.port)
    return 0


def cmd_discover(args) -> int:
    from . import discovery
    custom = [s.strip() for s in (args.custom or "").split(",") if s.strip()] or None
    devices = discovery.discover_all(custom_routes=custom, gateway_host=args.gateway or None)
    print(json.dumps(devices, indent=2))
    return 0


def cmd_calibrate(args) -> int:
    from . import discovery
    state = discovery.load_state()
    device = None
    for d in state.get("devices", []):
        if d.get("id") == args.device_id or d.get("display_name") == args.device_id:
            device = d
            break
    if device is None:
        print(f"error: device '{args.device_id}' not found — run `fansymphony discover` first.",
              file=sys.stderr)
        return 2
    try:
        remote = bool(device.get("ssh_target")) and device.get("ssh_target") != "127.0.0.1"
        report = discovery.calibrate_hwmon_node(device, target_chip=args.chip, remote=remote)
    except (PermissionError, RuntimeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 3
    print(json.dumps(report, indent=2))
    return 0


def cmd_doctor(args) -> int:
    """Environment self-check. Never raises; prints a report and exits 0/1."""
    checks: list[tuple[str, bool, str]] = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        checks.append((name, ok, detail))

    check("python>=3.10", sys.version_info >= (3, 10), platform.python_version())
    try:
        import numpy
        check("numpy", True, numpy.__version__)
    except ImportError as exc:
        check("numpy", False, str(exc))
    try:
        import scipy
        check("scipy", True, scipy.__version__)
    except ImportError as exc:
        check("scipy", False, str(exc))

    from .server import STATIC_DIR
    for fname in ("index.html", "styles.css", "app.js", "manifest.webmanifest", "sw.js"):
        check(f"static/{fname}", (STATIC_DIR / fname).is_file())

    from . import discovery
    check("tailscale binary", discovery.find_tailscale_binary() is not None,
          discovery.find_tailscale_binary() or "not installed (optional)")
    check("ssh binary", discovery.find_ssh_binary() is not None,
          discovery.find_ssh_binary() or "not installed (optional)")

    cfg = discovery.get_config_dir()
    try:
        cfg.mkdir(parents=True, exist_ok=True)
        probe = cfg / ".doctor-write-test"
        probe.write_text("ok")
        probe.unlink()
        check("config dir writable", True, str(cfg))
    except OSError as exc:
        check("config dir writable", False, str(exc))

    # Local hardware probe must never crash headless.
    try:
        local = discovery.probe_local_machine()
        check("local hw probe", True,
              f"{len(local.get('hwmon_chips', []))} hwmon chips, "
              f"{len(local.get('gpu_fans', []))} gpus, ipmi_dev={local.get('ipmi_dev_present')}")
    except Exception as exc:  # pragma: no cover
        check("local hw probe", False, str(exc))

    print(f"FanSymphony doctor v{__version__} ({platform.system()} {platform.machine()})")
    failed = False
    for name, ok, detail in checks:
        optional = name in ("tailscale binary", "ssh binary")
        mark = "ok " if ok else ("skip" if optional and not ok else "FAIL")
        if not ok and not (optional and name in ("tailscale binary", "ssh binary")):
            failed = True
        print(f"  [{mark:>4}] {name}: {detail}")
    # Optional-dependency note (mic capture via sounddevice, if desired).
    try:
        import sounddevice  # noqa: F401
        print("  [ ok ] sounddevice (mic) available")
    except ImportError:
        print("  [skip] sounddevice (mic): pip install 'fansymphony[mic]' (optional)")
    print("doctor:", "FAIL" if failed else "OK")
    return 1 if failed else 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="fansymphony",
                                     description="FanSymphony fan-acoustics hub")
    parser.add_argument("--version", action="version", version=__version__)
    sub = parser.add_subparsers(dest="command")

    p_serve = sub.add_parser("serve", help="serve the dark-PWA hub + REST API")
    p_serve.add_argument("--host", default="127.0.0.1")
    p_serve.add_argument("--port", type=int, default=19110)
    p_serve.set_defaults(func=cmd_serve)

    p_disc = sub.add_parser("discover", help="tailscale + ssh + local autodiscovery")
    p_disc.add_argument("--custom", default="", help="comma-separated custom routes")
    p_disc.add_argument("--gateway", default="", help="gateway hop host (read-only)")
    p_disc.set_defaults(func=cmd_discover)

    p_cal = sub.add_parser("calibrate", help="thermal-guarded auto-calibrate a device")
    p_cal.add_argument("device_id")
    p_cal.add_argument("--chip", default=None, help="hwmon chip id (e.g. hwmon2)")
    p_cal.set_defaults(func=cmd_calibrate)

    p_doc = sub.add_parser("doctor", help="environment self-check")
    p_doc.set_defaults(func=cmd_doctor)

    args = parser.parse_args(argv)
    if not getattr(args, "func", None):
        parser.print_help()
        return 0
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())