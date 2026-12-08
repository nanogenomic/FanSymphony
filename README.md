# FanSymphony

Acoustic fan tuner for servers with auto discovery of fans, and adjustment of fan curves to create harmonic acoustic frequencies without warbling.

![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20%7C%20Linux-0ea5e9)
![License](https://img.shields.io/badge/license-MIT-10b981)

---

## Why FanSymphony?

Multi-server racks and GPU workstations rarely fail acoustically because of total airflow volume — they become exhausting because multiple fans land within `1–18 Hz` of each other in **blade-pass frequency (BPF)**:

$$f_{\text{BPF}} = \frac{\text{RPM} \times N_{\text{blades}}}{60}$$

Two fans spinning at `7,600 RPM` and `7,680 RPM` with `7` blades (`886.7 Hz` vs `896.0 Hz`) produce an audible `9.3 Hz` **beating / warble** that punches straight through room noise. FanSymphony replaces guesswork and fixed manual speeds with **real-time microphone DSP + multi-host fan discovery + harmonic curve synthesis**:

- **Harmonic Intervals over Unison Clashes:** Scores and tunes PWM rungs toward consonant ratios (`1:2`, `2:3`, `3:4`, `4:5`, `5:6`) while keeping thermal margins untouched.
- **Plomp-Levelt + Perceptual Dissonance:** Uses audibility-weighted Plomp-Levelt roughness and `0.3–25 Hz` log-Gaussian beat kernels, explicitly discounting low-level AC mains hum (`60/120/180/240 Hz`).
- **48 kHz Accelerate vDSP Engine:** Live FFT spectrum, spectrogram waterfall, **5-Band Warble Radar** (`Sub <180 Hz`, `Mid 180–320 Hz`, `Main 320–650 Hz`, `High 650–1200 Hz`, `Harsh >1200 Hz`), and **Click-to-Solo** bandpass playback.

---

## Key Capabilities

### 1. Universal Network & Route Auto-Discovery
- **Tailscale peers:** Automatically parses `tailscale status --json` to find online Linux machines on your tailnet.
- **SSH routes (`~/.ssh/config`):** Parses direct hosts, custom ports/users, `ProxyJump` relays, and optional gateway LAN hops (`--gateway`).
- **Custom pointed routes:** Add arbitrary `user@host` targets with optional jump hosts from the **Devices & Calibrate** sheet.
- **Per-Node Acoustic Roles:** Mark any node **Controllable**, **Acoustic Peer (Read-Only Lock)** (factored into room harmonics without ever touching its fans), or **Ignored** (auto-applied to fanless cloud VMs / mobile endpoints).

### 2. Automated Hardware & Fan Calibration
- **Read-only Linux capability probe** classifies each machine across:
  - `hwmon` PWM/tach controllers (`/sys/class/hwmon/hwmon*/pwm*`, desktop/workstation boards, `liquidctl`)
  - Server BMCs (`Supermicro IPMI`, `TYAN IPMI`, `Dell iDRAC IPMI`, generic `/dev/ipmi*`)
  - GPU & PCIe accelerator emitters (`NVIDIA NVML` via `nvidia-smi`, accelerator `hwmon` sensors)
- **Thermal-guarded `hwmon` sweep:** Safely maps PWM zones to tachometers, detects hardware RPM plateaus and hunting/jitter boundaries (with mandatory `<86 °C` thermal abort and `finally` restoration of original PWM enable/duty settings), infers blade counts ($N = \text{round}(60 f_{\text{peak}} / \text{RPM})$), and verifies whether a machine is physically in the same room via mic correlation.

### 3. 24/7 Perceptual Ingest & Online Learner (`scripts/fansymphony_ingest.py`)
- Streams continuous `48 kHz` PCM over SSH (or HTTP `POST /pcm` to `127.0.0.1:19110`) into a persistent NumPy ring buffer.
- Rejects speech/claps/door slams and learns quiet empirical per-gear acoustic costs continuously.

---

## Project Layout

```text
FanSymphony/
├── Sources/
│   ├── DSP/AcousticEngine.swift          # Accelerate vDSP FFT, Plomp-Levelt dissonance, Warble Radar, harmonic curve synthesizer
│   ├── Audio/MicCapture.swift            # 48 kHz AVAudioEngine capture & Click-to-Solo bandpass monitor
│   ├── Remote/NetworkDiscovery.swift     # Tailscale + ~/.ssh/config + gateway discovery, hwmon/IPMI probe, thermal-guarded calibrator
│   ├── Remote/FleetSSHBridge.swift       # Env-configurable multi-host SSH bridge & live PCM streamer
│   └── UI/
│       ├── FanSymphonyApp.swift          # Main SwiftUI cockpit
│       └── DeviceDiscoverySheet.swift    # Network discovery, role locking & node calibration UI
├── Tests/FanSymphonyTests.swift          # 18 native Swift DSP, discovery & auto-calibration tests
├── scripts/
│   ├── build_macos_app.sh                # Compiles & packages FanSymphony.app + Desktop DMG
│   ├── run_discovery_probe.swift/.sh     # CLI Tailscale/SSH read-only hardware autodetector
│   └── fansymphony_ingest.py             # Linux 48 kHz HTTP/SSH acoustic ingest & online room learner
├── tests/test_fansymphony_ingest.py      # pytest suite for Python perceptual DSP & learner
└── Resources/Info.plist
```

---

## Quick Start (macOS 14+ Apple Silicon)

### Run Native Swift Tests (`18/18`)
```bash
mkdir -p build
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 -parse-as-library \
  -framework Foundation -framework Accelerate -framework AVFoundation -framework CoreAudio \
  Sources/DSP/AcousticEngine.swift \
  Sources/Audio/MicCapture.swift \
  Sources/Remote/NetworkDiscovery.swift \
  Tests/FanSymphonyTests.swift \
  -o build/FanSymphonyTests
./build/FanSymphonyTests
```

### Build & Package `FanSymphony.app`
```bash
bash scripts/build_macos_app.sh
```

### Run CLI Network + Hardware Discovery (Read-Only)
```bash
bash scripts/run_discovery_probe.sh
# Optionally include LAN peers behind an SSH gateway:
bash scripts/run_discovery_probe.sh --gateway my-jump-host
```

### Run Python Companion Tests (`pytest`)
```bash
pip install numpy scipy pytest
pytest -q tests/test_fansymphony_ingest.py
```

---

## Configuration (Environment Variables)

Both the macOS SSH bridge and `scripts/fansymphony_ingest.py` can be configured without editing code:

| Variable | Purpose | Default |
|---|---|---|
| `FANSYMPHONY_PRIMARY_HOST` | Primary SSH target for live PCM ingest / Fan Sync | `server-a` |
| `FANSYMPHONY_SECONDARY_HOST` | Secondary synchronized server alias | `server-b` |
| `FANSYMPHONY_CHASSIS_HOST` | Chassis / GPU server alias | `gpu-node` |
| `FANSYMPHONY_REF_HOST` | Read-only acoustic peer host (empty disables) | `""` |
| `FANSYMPHONY_LIVE_DIR` | Directory for telemetry & learned room profiles | `~/.local/share/fansymphony/live` |
| `FANSYMPHONY_INGEST_SCRIPT` | Path to remote `fansymphony_ingest.py` | `~/.local/bin/fansymphony_ingest.py` |
| `FANSYMPHONY_CHASSIS_STATE_URL` | Optional HTTP JSON `/state` endpoint for chassis daemon | `""` |

---

## Safety Guarantees

- **Discovery & probing are strictly read-only:** Zero `sudo`, zero PWM writes, and zero IPMI raw commands during host discovery.
- **No blind BMC guesswork:** IPMI backends require `/dev/ipmi*` (or an active daemon); unknown boards fail closed to read-only.
- **Thermal guardrails:** Every automated `hwmon` sweep continuously monitors temperature sensors (`>= 86 °C` abort) and restores original `pwm*_enable` and duty values in a `finally` block.

## License

MIT — see [LICENSE](LICENSE).
