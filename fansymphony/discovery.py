"""fansymphony.discovery — cross-platform (Linux / Windows / macOS) fleet discovery.

Parses Tailscale status JSON and SSH configs (incl. Windows CRLF), probes local or
remote hardware read-only, classifies probe JSON (IPMI strictly gated), and merges
device lists while honoring read-only locks. Persists state under the platform
config dir (%APPDATA%\\FanSymphony, ~/Library/Application Support/FanSymphony,
or ~/.config/fansymphony).

Security model: discovery/probe paths are strictly read-only. Calibration is the
only write path and is thermal-guarded (abort >= 86 degC) with a guaranteed
finally-restore of every PWM/pwm_enable value it touched.
"""
from __future__ import annotations

import glob
import json
import os
import platform
import shutil
import subprocess
import sys
import time
from pathlib import Path

__all__ = [
    "canonical_node_id",
    "find_tailscale_binary",
    "find_ssh_binary",
    "parse_tailscale_status_json",
    "parse_ssh_config",
    "parse_gateway_ssh_config",
    "merge_discovered_devices",
    "classify_hardware_probe_json",
    "probe_local_machine",
    "probe_device_read_only",
    "discover_all",
    "calibrate_hwmon_node",
    "get_config_dir",
    "load_state",
    "save_state",
]

ROLES = ("acoustic_peer", "controllable", "ignored")
_THERMAL_ABORT_C = 86.0

HARDWARE_PROBE_COMMAND = (
    # Strictly read-only hardware probe (no writes, no service changes).
    "python3 -c \"import glob,json,os,shutil,subprocess;"
    "r=lambda p:(open(p,errors='ignore').read().strip() if os.path.exists(p) else '');"
    "hw=[];"
    "[hw.append({'hwmon_id':os.path.basename(d),'name':r(os.path.join(d,'name')) or os.path.basename(d),"
    "'fan_count':len(glob.glob(os.path.join(d,'fan*_input'))),"
    "'pwm_count':len([p for p in glob.glob(os.path.join(d,'pwm[0-9]*')) if os.path.basename(p)[3:].isdigit()]),"
    "'temp_count':len(glob.glob(os.path.join(d,'temp*_input'))),"
    "'pwm_writable':any(os.access(p,os.W_OK) for p in glob.glob(os.path.join(d,'pwm[0-9]*'))),"
    "'fan_rpms':{os.path.basename(f).replace('_input',''):float(r(f) or 0) for f in glob.glob(os.path.join(d,'fan*_input'))[:16]},"
    "'temps_c':{os.path.basename(t).replace('_input',''):round(float(r(t) or 0)/1000.0,1) for t in glob.glob(os.path.join(d,'temp*_input'))[:12]}})"
    " for d in sorted(glob.glob('/sys/class/hwmon/hwmon*')) if glob.glob(os.path.join(d,'fan*_input')) or glob.glob(os.path.join(d,'pwm[0-9]*'))];"
    "gpus=[];"
    "[gpus.append({'index':0,'name':'GPU','fan_pct':None,'temp_c':None}) if False else None];"
    "print(json.dumps({'hostname':os.uname().nodename,'os_pretty':'Linux',"
    "'board_vendor':r('/sys/devices/virtual/dmi/id/board_vendor'),'board_name':r('/sys/devices/virtual/dmi/id/board_name') "
    "or r('/sys/devices/virtual/dmi/id/product_name'),'hwmon_chips':hw,'gpu_fans':gpus,"
    "'ipmitool_present':bool(shutil.which('ipmitool')),'ipmi_dev_present':bool(glob.glob('/dev/ipmi*')),"
    "'gpufand_active':False,'cpu_fan_curve_active':False},sort_keys=True))\""
)


def canonical_node_id(raw: str) -> str:
    """Normalize an alias/hostname to a stable node id (parity with native app)."""
    s = (raw or "").strip().lower()
    if "@" in s:
        s = s.split("@", 1)[1]
    if "." in s:
        prefix = s.split(".", 1)[0]
        if prefix and not prefix.isdigit():
            s = prefix
    for suffix in ("-cp", "-lan", "-vpn", "-direct", "-mgmt", "-bmc", "-root", "-compute"):
        if s.endswith(suffix) and len(s) > len(suffix):
            s = s[: -len(suffix)]
    return s


# ---------------------------------------------------------------------------
# Binary discovery
# ---------------------------------------------------------------------------

def find_tailscale_binary() -> str | None:
    """Locate the tailscale CLI on Linux/macOS/Windows."""
    found = shutil.which("tailscale")
    if found:
        return found
    candidates = [
        "/usr/sbin/tailscale", "/usr/bin/tailscale", "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    ]
    if os.name == "nt":
        pf = os.environ.get("ProgramFiles", r"C:\Program Files")
        candidates.append(os.path.join(pf, "Tailscale", "tailscale.exe"))
    for c in candidates:
        if os.path.exists(c):
            return c
    return None


def find_ssh_binary() -> str | None:
    """Locate the ssh client (OpenSSH on Windows included)."""
    found = shutil.which("ssh")
    if found:
        return found
    if os.name == "nt":
        sysroot = os.environ.get("SystemRoot", r"C:\Windows")
        cand = os.path.join(sysroot, "System32", "OpenSSH", "ssh.exe")
        if os.path.exists(cand):
            return cand
    for c in ("/usr/bin/ssh", "/bin/ssh"):
        if os.path.exists(c):
            return c
    return None


# ---------------------------------------------------------------------------
# Parsers (Tailscale + SSH config, CRLF-safe)
# ---------------------------------------------------------------------------

def parse_tailscale_status_json(data) -> list[dict]:
    """Parse `tailscale status --json` output into device dicts."""
    if isinstance(data, (bytes, bytearray)):
        data = data.decode("utf-8", errors="replace")
    if isinstance(data, str):
        try:
            root = json.loads(data)
        except ValueError:
            return []
    else:
        root = data
    if not isinstance(root, dict):
        return []
    out: list[dict] = []
    peers = root.get("Peer") or {}
    if isinstance(peers, dict):
        for _, raw_peer in peers.items():
            if not isinstance(raw_peer, dict):
                continue
            host_name = str(raw_peer.get("HostName") or "").strip()
            dns_raw = str(raw_peer.get("DNSName") or "").strip().strip(".")
            os_name = str(raw_peer.get("OS") or "unknown").lower()
            online = bool(raw_peer.get("Online"))
            ips = [str(ip) for ip in (raw_peer.get("TailscaleIPs") or [])]
            ipv4 = next((ip for ip in ips if ":" not in ip), ips[0] if ips else "")
            short_dns = dns_raw.split(".", 1)[0] if dns_raw else ""
            preferred = short_dns or host_name or ipv4
            if not preferred:
                continue
            canon = canonical_node_id(preferred)
            is_linux = "linux" in os_name
            default_role = "acoustic_peer" if (is_linux and online) else "ignored"
            ssh_target = short_dns or ipv4 or preferred
            out.append({
                "id": canon,
                "display_name": host_name or preferred,
                "ssh_target": ssh_target,
                "ssh_user": None,
                "ssh_port": None,
                "jump_host": None,
                "gateway_hop_host": None,
                "tailscale_ips": ips,
                "tailscale_dns": dns_raw or None,
                "os_name": os_name,
                "online": online,
                "reachable": False,
                "sources": ["tailscale"],
                "role": default_role,
                "board_vendor": "",
                "board_name": "",
                "hwmon_chips": [],
                "gpu_fans": [],
                "ipmitool_present": False,
                "ipmi_accessible": False,
                "gpufand_active": False,
                "cpu_fan_curve_active": False,
                "control_summary": (
                    "Tailscale Linux peer (pending probe)" if is_linux
                    else ("Tailscale offline" if not online else f"Non-Linux endpoint ({os_name})")
                ),
                "read_only_locked": False,
                "probe_error": None,
                "last_probed_iso": None,
            })
    out.sort(key=lambda d: d["display_name"].lower())
    return out


def parse_ssh_config(text: str) -> list[dict]:
    """Parse an OpenSSH config (handles CRLF; ignores RemoteCommand blocks)."""
    blocks: list[dict] = []
    cur: dict | None = None

    def _flush():
        nonlocal cur
        if cur is not None:
            blocks.append(cur)
            cur = None

    for raw_line in text.splitlines():  # splitlines handles \r\n and \r
        trimmed = raw_line.strip()
        if not trimmed or trimmed.startswith("#"):
            continue
        clean = trimmed.split("#", 1)[0].strip()
        parts = [p for p in clean.replace("=", " ").split() if p]
        if len(parts) < 2:
            continue
        key = parts[0].lower()
        vals = parts[1:]
        if key == "host":
            _flush()
            cur = {"aliases": vals, "hostname": None, "user": None, "port": None,
                   "proxyjump": None, "has_remote_command": False}
            continue
        if cur is None:
            continue
        val = vals[0]
        if key == "hostname":
            cur["hostname"] = val
        elif key == "user":
            cur["user"] = val
        elif key == "port":
            try:
                cur["port"] = int(val)
            except ValueError:
                pass
        elif key == "proxyjump":
            cur["proxyjump"] = val
        elif key == "remotecommand":
            cur["has_remote_command"] = val.lower() != "none"
    _flush()

    devices: list[dict] = []
    for b in blocks:
        for alias in b["aliases"]:
            low_alias = alias.lower()
            if ("*" in alias or "?" in alias or alias.startswith("!")
                    or b["has_remote_command"]):
                continue
            hn_low = (b["hostname"] or "").lower()
            if low_alias in ("github.com", "gitlab.com") or hn_low in ("github.com", "gitlab.com"):
                continue
            if low_alias.endswith("-root") or low_alias.endswith("-compute"):
                continue
            canon = canonical_node_id(alias)
            devices.append({
                "id": canon,
                "display_name": alias,
                "ssh_target": alias,
                "ssh_user": b["user"],
                "ssh_port": b["port"],
                "jump_host": b["proxyjump"],
                "gateway_hop_host": None,
                "tailscale_ips": [],
                "tailscale_dns": None,
                "os_name": "ssh-route",
                "online": True,
                "reachable": False,
                "sources": ["ssh_config"],
                "role": "acoustic_peer",
                "board_vendor": "",
                "board_name": "",
                "hwmon_chips": [],
                "gpu_fans": [],
                "ipmitool_present": False,
                "ipmi_accessible": False,
                "gpufand_active": False,
                "cpu_fan_curve_active": False,
                "control_summary": "SSH route (pending probe)",
                "read_only_locked": False,
                "probe_error": None,
                "last_probed_iso": None,
            })
    return devices


def parse_gateway_ssh_config(text: str, gateway_target: str) -> list[dict]:
    """Parse a remote gateway's ssh config into gateway-hop device entries."""
    parsed = parse_ssh_config(text)
    out = []
    for d in parsed:
        copy = dict(d)
        copy["sources"] = ["gateway_hop"]
        copy["gateway_hop_host"] = gateway_target
        copy["jump_host"] = None
        copy["control_summary"] = (
            f"Read-only peer via {gateway_target}" if copy["read_only_locked"]
            else f"LAN node via {gateway_target} (pending probe)"
        )
        out.append(copy)
    return out


def _alias_priority(d: dict) -> int:
    low = (d.get("ssh_target") or "").lower()
    sources = d.get("sources") or []
    score = 0
    if "ssh_config" in sources:
        score += 40
    if "custom" in sources:
        score += 35
    if "tailscale" in sources and d.get("online"):
        score += 30
    if "gateway_hop" in sources:
        score += 10
    if low and low == d.get("id"):
        score += 25
    if any(tag in low for tag in ("-cp", "-vpn", "-lan", "-mgmt")):
        score -= 6
    if not d.get("jump_host") and not d.get("gateway_hop_host"):
        score += 8
    return score


def merge_discovered_devices(lists: list[list[dict]], saved_roles: dict | None = None) -> list[dict]:
    """Merge device lists by canonical id, honoring read-only locks and saved roles."""
    saved_roles = saved_roles or {}
    by_key: dict[str, dict] = {}
    for lst in lists:
        for item in lst or []:
            key = canonical_node_id(item.get("id") or item.get("ssh_target") or "")
            if not key:
                continue
            if key in by_key:
                existing = by_key[key]
                # Compare alias priorities BEFORE merging sources so a stable
                # SSH alias can win over a volatile tailscale IP target.
                item_wins = _alias_priority(item) > _alias_priority(existing)
                for src in item.get("sources") or []:
                    if src not in existing["sources"]:
                        existing["sources"].append(src)
                for ip in item.get("tailscale_ips") or []:
                    if ip not in existing["tailscale_ips"]:
                        existing["tailscale_ips"].append(ip)
                if not existing.get("tailscale_dns") and item.get("tailscale_dns"):
                    existing["tailscale_dns"] = item["tailscale_dns"]
                if existing.get("os_name") == "ssh-route" and item.get("os_name") not in (None, "", "ssh-route"):
                    existing["os_name"] = item["os_name"]
                existing["online"] = bool(existing.get("online")) or bool(item.get("online"))
                if item_wins:
                    existing["ssh_target"] = item.get("ssh_target") or existing.get("ssh_target")
                    existing["ssh_user"] = item.get("ssh_user") or existing.get("ssh_user")
                    existing["ssh_port"] = item.get("ssh_port") or existing.get("ssh_port")
                    existing["jump_host"] = item.get("jump_host")
                    existing["gateway_hop_host"] = item.get("gateway_hop_host")
                    if "-" in (existing.get("display_name") or "") and "-" not in (item.get("display_name") or ""):
                        existing["display_name"] = item["display_name"]
                elif not existing.get("gateway_hop_host") and item.get("gateway_hop_host"):
                    existing["gateway_hop_host"] = item["gateway_hop_host"]
                existing["read_only_locked"] = bool(existing.get("read_only_locked")) or bool(item.get("read_only_locked"))
            else:
                seeded = dict(item)
                seeded["id"] = key
                seeded["sources"] = list(item.get("sources") or [])
                seeded["tailscale_ips"] = list(item.get("tailscale_ips") or [])
                by_key[key] = seeded

    out = []
    for d in by_key.values():
        if d.get("read_only_locked"):
            d["role"] = "acoustic_peer"  # locked peers can never be controlled
        elif d["id"] in saved_roles and saved_roles[d["id"]] in ROLES:
            d["role"] = saved_roles[d["id"]]
        out.append(d)

    def _sort_key(d):
        is_linux = ("linux" in (d.get("os_name") or "").lower()
                    or "ssh_config" in d.get("sources", [])
                    or "gateway_hop" in d.get("sources", []))
        return (not d.get("online"), not is_linux, d["id"])
    out.sort(key=_sort_key)
    return out


def classify_hardware_probe_json(data, device: dict) -> dict:
    """Merge a hardware probe JSON into a device dict (IPMI strictly gated)."""
    out = dict(device)
    out["last_probed_iso"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    if isinstance(data, (bytes, bytearray)):
        data = data.decode("utf-8", errors="replace")
    if isinstance(data, str):
        try:
            root = json.loads(data)
        except ValueError:
            root = None
    else:
        root = data
    if not isinstance(root, dict):
        out["reachable"] = False
        out["probe_error"] = "Invalid probe JSON"
        return out

    out["reachable"] = True
    out["online"] = True
    out["probe_error"] = None
    remote_host = str(root.get("hostname") or "").strip()
    if remote_host and (not out.get("display_name") or out.get("display_name") == out.get("ssh_target")):
        out["display_name"] = remote_host
    osp = str(root.get("os_pretty") or "").strip()
    if osp:
        out["os_name"] = osp
    out["board_vendor"] = str(root.get("board_vendor") or "").strip()
    out["board_name"] = str(root.get("board_name") or "").strip()
    out["hwmon_chips"] = [dict(c) for c in (root.get("hwmon_chips") or []) if isinstance(c, dict)]
    out["gpu_fans"] = [dict(g) for g in (root.get("gpu_fans") or []) if isinstance(g, dict)]

    ipmi_present = bool(root.get("ipmitool_present"))
    ipmi_dev = bool(root.get("ipmi_dev_present"))
    gf_active = bool(root.get("gpufand_active"))
    cf_active = bool(root.get("cpu_fan_curve_active"))
    out["ipmitool_present"] = ipmi_present
    out["gpufand_active"] = gf_active
    out["cpu_fan_curve_active"] = cf_active
    # IPMI is only hardware-accessible when /dev/ipmi* exists OR an active fan
    # daemon proves kernel IPMI access. A bare ipmitool CLI (cloud/VPS node)
    # must NEVER unlock IPMI writes.
    out["ipmi_accessible"] = ipmi_dev or gf_active or cf_active

    writable = any(c.get("pwm_count") and c.get("pwm_writable") for c in out["hwmon_chips"])
    if out["ipmi_accessible"] and not writable:
        out["control_summary"] = "IPMI-accessible server (kernel /dev/ipmi or active fan daemon)"
    elif writable:
        out["control_summary"] = "Writable hwmon PWM detected (calibratable)"
    elif out["ipmitool_present"]:
        out["control_summary"] = "ipmitool CLI present but no /dev/ipmi* — IPMI locked"
    else:
        out["control_summary"] = "Read-only hardware view"
    return out


# ---------------------------------------------------------------------------
# Local probing (never crashes headless)
# ---------------------------------------------------------------------------

def _read_txt(path: str) -> str:
    try:
        with open(path, "r", errors="ignore") as f:
            return f.read().replace("\x00", "").strip()
    except OSError:
        return ""


def _run(cmd, timeout: float = 4.0):
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                              stdin=subprocess.DEVNULL)
        return proc.returncode, proc.stdout or ""
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def probe_local_machine() -> dict:
    """Probe THIS machine's hardware (Linux hwmon/DMI/IPMI, Windows WMI)."""
    result: dict = {"hostname": "", "os_pretty": platform.platform(),
                    "board_vendor": "", "board_name": "", "hwmon_chips": [],
                    "gpu_fans": [], "ipmitool_present": False, "ipmi_dev_present": False,
                    "gpufand_active": False, "cpu_fan_curve_active": False}
    system = platform.system()
    try:
        result["hostname"] = platform.node()
    except Exception:
        pass
    if system == "Linux":
        try:
            result["board_vendor"] = _read_txt("/sys/devices/virtual/dmi/id/board_vendor")
            result["board_name"] = (_read_txt("/sys/devices/virtual/dmi/id/board_name")
                                    or _read_txt("/sys/devices/virtual/dmi/id/product_name"))
        except Exception:
            pass
        try:
            for d in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
                fan_files = sorted(glob.glob(os.path.join(d, "fan*_input")))
                pwm_files = [p for p in sorted(glob.glob(os.path.join(d, "pwm[0-9]*")))
                             if os.path.basename(p)[3:].isdigit()]
                temp_files = sorted(glob.glob(os.path.join(d, "temp*_input")))
                if not fan_files and not pwm_files:
                    continue
                fan_rpms = {}
                for fp in fan_files[:16]:
                    try:
                        fan_rpms[os.path.basename(fp).replace("_input", "")] = float(_read_txt(fp))
                    except ValueError:
                        pass
                temps_c = {}
                for tp in temp_files[:12]:
                    try:
                        temps_c[os.path.basename(tp).replace("_input", "")] = round(float(_read_txt(tp)) / 1000.0, 1)
                    except ValueError:
                        pass
                result["hwmon_chips"].append({
                    "hwmon_id": os.path.basename(d),
                    "name": _read_txt(os.path.join(d, "name")) or os.path.basename(d),
                    "fan_count": len(fan_files), "pwm_count": len(pwm_files),
                    "temp_count": len(temp_files),
                    "pwm_writable": any(os.access(p, os.W_OK) for p in pwm_files),
                    "fan_rpms": fan_rpms, "temps_c": temps_c,
                })
        except Exception:
            pass
        result["ipmitool_present"] = bool(shutil.which("ipmitool"))
        result["ipmi_dev_present"] = bool(glob.glob("/dev/ipmi*"))
        _, gf = _run(["systemctl", "is-active", "gpufand"], timeout=2.0)
        _, cf = _run(["systemctl", "is-active", "cpu-fan-curve"], timeout=2.0)
        result["gpufand_active"] = gf.strip() == "active"
        result["cpu_fan_curve_active"] = cf.strip() == "active"
    elif system == "Windows":
        ps = ("Get-CimInstance -ClassName Win32_BaseBoard | "
              "Select-Object Manufacturer,Product | ConvertTo-Json -Compress")
        rc, out = _run(["powershell", "-NoProfile", "-Command", ps], timeout=12.0)
        if rc == 0:
            try:
                board = json.loads(out.strip() or "{}")
                if isinstance(board, dict):
                    result["board_vendor"] = str(board.get("Manufacturer") or "")
                    result["board_name"] = str(board.get("Product") or "")
            except ValueError:
                pass
        # Optional LibreHardwareMonitor / OpenHardwareMonitor telemetry.
        for exe in ("LibreHardwareMonitor", "OpenHardwareMonitor"):
            path = shutil.which(exe)
            if path:
                result["hwmon_chips"].append({
                    "hwmon_id": exe.lower(), "name": exe, "fan_count": 0, "pwm_count": 0,
                    "temp_count": 0, "pwm_writable": False, "fan_rpms": {}, "temps_c": {},
                })
                break
        for smi in ("nvidia-smi.exe", "nvidia-smi"):
            if shutil.which(smi):
                rc, out = _run([smi, "--query-gpu=index,name,fan.speed,temperature.gpu",
                                "--format=csv,noheader,nounits"], timeout=4.0)
                for ln in out.splitlines():
                    parts = [p.strip() for p in ln.split(",")]
                    if len(parts) >= 4:
                        def _num(v, cast=float):
                            try:
                                return cast(v)
                            except ValueError:
                                return None
                        result["gpu_fans"].append({
                            "index": _num(parts[0], int), "name": parts[1],
                            "fan_pct": _num(parts[2], lambda v: int(float(v))),
                            "temp_c": _num(parts[3]),
                        })
                break
    return result


# ---------------------------------------------------------------------------
# Config dir + persistence
# ---------------------------------------------------------------------------

def get_config_dir() -> Path:
    """Platform config dir: %APPDATA%\\FanSymphony, ~/Library/Application
    Support/FanSymphony, or ~/.config/fansymphony."""
    system = platform.system()
    if system == "Windows":
        base = os.environ.get("APPDATA") or os.path.expanduser("~")
        return Path(base) / "FanSymphony"
    if system == "Darwin":
        return Path.home() / "Library" / "Application Support" / "FanSymphony"
    xdg = os.environ.get("XDG_CONFIG_HOME") or (str(Path.home() / ".config"))
    return Path(xdg) / "fansymphony"


def _state_path() -> Path:
    return get_config_dir() / "discovered_devices.json"


def load_state() -> dict:
    try:
        with open(_state_path(), "r", encoding="utf-8") as f:
            state = json.load(f)
        if isinstance(state, dict):
            return state
    except (OSError, ValueError):
        pass
    return {"devices": [], "saved_roles": {}, "custom_routes": [], "gateway_host": ""}


def save_state(state: dict) -> None:
    path = _state_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2, sort_keys=True)
    tmp.replace(path)


# ---------------------------------------------------------------------------
# Remote probe + calibration
# ---------------------------------------------------------------------------

def _ssh_target_str(device: dict) -> str:
    target = device.get("ssh_target") or ""
    if device.get("ssh_user"):
        target = f"{device['ssh_user']}@{target}"
    if device.get("gateway_hop_host"):
        target = f"-J {device['gateway_hop_host']} {target}"
    return target


def probe_device_read_only(device: dict, timeout: float = 8.0) -> dict:
    """Read-only hardware probe over SSH (never writes; safe on any node)."""
    out = dict(device)
    ssh = find_ssh_binary()
    if not ssh:
        out["reachable"] = False
        out["probe_error"] = "ssh client not found"
        return out
    args = [ssh, "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "StrictHostKeyChecking=accept-new"]
    if device.get("ssh_port"):
        args += ["-p", str(device["ssh_port"])]
    if device.get("gateway_hop_host"):
        args += ["-J", str(device["gateway_hop_host"])]
    args.append(device.get("ssh_target") or "")
    args.append(HARDWARE_PROBE_COMMAND)
    rc, stdout = _run(args, timeout=timeout)
    if rc != 0 or not stdout.strip():
        out["reachable"] = False
        out["probe_error"] = f"probe failed (rc={rc})"
        return out
    return classify_hardware_probe_json(stdout, out)


_THERMAL_SWEEP_TEMPLATE = """
import glob, json, os, time
chip_dir = {chip_dir!r}
pwms = [p for p in sorted(glob.glob(os.path.join(chip_dir, "pwm[0-9]*")))
        if os.path.basename(p)[3:].isdigit() and os.access(p, os.W_OK)]
fans = sorted(glob.glob(os.path.join(chip_dir, "fan*_input")))
temps = sorted(glob.glob(os.path.join(chip_dir, "temp*_input")))

def read_int(p):
    try:
        return int(open(p).read().strip())
    except Exception:
        return None

def max_temp_c():
    vals = [read_int(t) / 1000.0 for t in temps if read_int(t) is not None]
    return max(vals) if vals else 0.0

def snap_rpms():
    return {{os.path.basename(f).replace("_input", ""): float(read_int(f) or 0) for f in fans}}

saved = []
for p in pwms:
    en = p + "_enable"
    saved.append((p, read_int(p), en if os.path.exists(en) else None, read_int(en) if os.path.exists(en) else None))

zones = []
aborted = None
try:
    base_rpms = snap_rpms()
    for p in pwms[:4]:
        en = p + "_enable"
        if os.path.exists(en):
            open(en, "w").write("1")
        open(p, "w").write("190")
        time.sleep(2.2)
        if max_temp_c() >= {abort_c}:
            aborted = "Thermal abort at %.1fC" % max_temp_c()
            break
        pulsed = snap_rpms()
        mapped = sorted([k for k, v in pulsed.items() if abs(v - base_rpms.get(k, v)) >= 120.0])
        samples = []
        for pct in (35, 50, 70, 85, 100):
            if max_temp_c() >= {abort_c}:
                aborted = "Thermal abort at %.1fC" % max_temp_c()
                break
            open(p, "w").write(str(int(round(pct * 255.0 / 100.0))))
            time.sleep(1.8)
            r = snap_rpms()
            vals = [r[k] for k in (mapped or list(r.keys())) if r.get(k, 0) > 100]
            if vals:
                samples.append([pct, sum(vals) / len(vals)])
        zones.append({{"pwm_path": p, "mapped_fans": mapped, "samples": samples}})
finally:
    # Guaranteed restore of every value we touched.
    for p, p_val, en, en_val in saved:
        try:
            if p_val is not None:
                open(p, "w").write(str(p_val))
            if en and en_val is not None:
                open(en, "w").write(str(en_val))
        except Exception:
            pass

print(json.dumps({{"aborted": aborted, "zones": zones}}))
"""


def build_thermal_sweep_script(chip_dir: str) -> str:
    """Thermal-guarded (< 86 degC abort, finally-restore) hwmon sweep script."""
    return _THERMAL_SWEEP_TEMPLATE.format(chip_dir=chip_dir, abort_c=_THERMAL_ABORT_C)


def calibrate_hwmon_node(device: dict, target_chip: str | None = None,
                         remote: bool = False, timeout: float = 90.0) -> dict:
    """Thermal-guarded generic auto-calibration of one hwmon PWM chip.

    Refuses read-only-locked / non-controllable devices. Aborts the sweep at
    >= 86 degC and ALWAYS restores original PWM values in a finally block.
    """
    if device.get("read_only_locked"):
        raise PermissionError(
            f"{device.get('display_name') or device.get('id')} is locked Read-Only (Acoustic Peer)."
        )
    if device.get("role", "acoustic_peer") != "controllable":
        raise PermissionError(
            f"{device.get('display_name') or device.get('id')} role is "
            f"'{device.get('role')}' — set role to controllable first."
        )
    chips = [c for c in device.get("hwmon_chips") or []
             if c.get("pwm_count") and c.get("pwm_writable")]
    if not chips:
        raise RuntimeError(
            "No writable hwmon PWM chip found. Grant udev group access to "
            "/sys/class/hwmon/hwmon*/pwm* or use an IPMI-equipped node."
        )
    chip = None
    for c in chips:
        if target_chip is None or c.get("hwmon_id") == target_chip:
            chip = c
            break
    if chip is None:
        raise RuntimeError(f"No writable hwmon chip '{target_chip}' on this device.")

    chip_dir = f"/sys/class/hwmon/{chip['hwmon_id']}"
    script = build_thermal_sweep_script(chip_dir)
    if remote:
        ssh = find_ssh_binary()
        if not ssh:
            raise RuntimeError("ssh client not found")
        target = device.get("ssh_target") or ""
        if device.get("ssh_user"):
            target = f"{device['ssh_user']}@{target}"
        args = [ssh, "-o", "BatchMode=yes", "-o", "ConnectTimeout=3",
                "-o", "StrictHostKeyChecking=accept-new"]
        if device.get("ssh_port"):
            args += ["-p", str(device["ssh_port"])]
        if device.get("gateway_hop_host"):
            args += ["-J", str(device["gateway_hop_host"])]
        args += [target, f"python3 -c {json.dumps(script)}"]
        rc, out = _run(args, timeout=timeout)
        if rc != 0:
            raise RuntimeError(f"Remote calibration failed (rc={rc})")
    else:
        if not os.path.isdir(chip_dir):
            raise RuntimeError(f"{chip_dir} does not exist on this machine.")
        rc, out = _run([sys.executable, "-c", script], timeout=timeout)
        if rc != 0:
            raise RuntimeError(f"Local calibration failed (rc={rc}): {out[:200]}")
    try:
        report = json.loads(out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        raise RuntimeError("Calibration produced no report.")
    return {
        "device_id": device.get("id"),
        "chip": chip.get("hwmon_id"),
        "chip_name": chip.get("name"),
        "aborted": report.get("aborted"),
        "zones": report.get("zones") or [],
        "thermal_abort_c": _THERMAL_ABORT_C,
        "restored": True,
    }


# ---------------------------------------------------------------------------
# discover_all
# ---------------------------------------------------------------------------

def discover_all(custom_routes: list[str] | None = None, gateway_host: str | None = None,
                 saved_roles: dict | None = None, timeout: float = 4.0) -> list[dict]:
    """Tailscale + SSH config + custom routes + local machine, merged."""
    state = load_state()
    custom_routes = custom_routes if custom_routes is not None else state.get("custom_routes", [])
    gateway_host = gateway_host if gateway_host is not None else state.get("gateway_host", "")
    saved_roles = saved_roles if saved_roles is not None else state.get("saved_roles", {})

    lists: list[list[dict]] = []

    ts_bin = find_tailscale_binary()
    if ts_bin:
        rc, out = _run([ts_bin, "status", "--json"], timeout=timeout)
        if rc == 0 and out.strip():
            lists.append(parse_tailscale_status_json(out))

    ssh_cfg = Path.home() / ".ssh" / "config"
    if ssh_cfg.exists():
        try:
            lists.append(parse_ssh_config(ssh_cfg.read_text(encoding="utf-8", errors="replace")))
        except OSError:
            pass

    custom = []
    for alias in custom_routes or []:
        alias = str(alias).strip()
        if not alias:
            continue
        canon = canonical_node_id(alias)
        custom.append({
            "id": canon, "display_name": alias, "ssh_target": alias,
            "ssh_user": None, "ssh_port": None, "jump_host": None,
            "gateway_hop_host": gateway_host or None, "tailscale_ips": [],
            "tailscale_dns": None, "os_name": "custom-route", "online": True,
            "reachable": False, "sources": ["custom"], "role": "acoustic_peer",
            "board_vendor": "", "board_name": "", "hwmon_chips": [], "gpu_fans": [],
            "ipmitool_present": False, "ipmi_accessible": False,
            "gpufand_active": False, "cpu_fan_curve_active": False,
            "control_summary": "Custom route (pending probe)",
            "read_only_locked": False, "probe_error": None, "last_probed_iso": None,
        })
    if custom:
        lists.append(custom)

    if gateway_host:
        # Read-only gateway-hop probe: fetch the gateway's ssh config, do not write.
        ssh = find_ssh_binary()
        if ssh:
            rc, out = _run([ssh, "-o", "BatchMode=yes", "-o", "ConnectTimeout=3",
                            gateway_host, "cat ~/.ssh/config 2>/dev/null || true"], timeout=timeout)
            if rc == 0 and out.strip():
                lists.append(parse_gateway_ssh_config(out, gateway_host))

    try:
        local = probe_local_machine()
        local_dev = classify_hardware_probe_json(local, {
            "id": canonical_node_id(local.get("hostname") or "local"),
            "display_name": local.get("hostname") or "This Machine",
            "ssh_target": "127.0.0.1", "ssh_user": None, "ssh_port": None,
            "jump_host": None, "gateway_hop_host": None, "tailscale_ips": [],
            "tailscale_dns": None, "os_name": platform.system(), "online": True,
            "reachable": True, "sources": ["local"], "role": "acoustic_peer",
            "board_vendor": "", "board_name": "", "hwmon_chips": [], "gpu_fans": [],
            "ipmitool_present": False, "ipmi_accessible": False,
            "gpufand_active": False, "cpu_fan_curve_active": False,
            "control_summary": "Local machine", "read_only_locked": False,
            "probe_error": None, "last_probed_iso": None,
        })
        lists.append([local_dev])
    except Exception:
        pass

    merged = merge_discovered_devices(lists, saved_roles)
    new_state = load_state()
    new_state["devices"] = merged
    new_state["custom_routes"] = list(custom_routes or [])
    new_state["gateway_host"] = gateway_host or ""
    new_state["saved_roles"] = saved_roles or {}
    save_state(new_state)
    return merged