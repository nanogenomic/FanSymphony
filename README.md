# FanSymphony

Acoustic fan tuner for servers with auto discovery of fans, and adjustment of fan curves to create harmonic acoustic frequencies without warbling.

![Platform](https://img.shields.io/badge/platforms-macOS%20%7C%20Linux%20%7C%20Windows%20%7C%20iOS%20%7C%20Android-0ea5e9)
![License](https://img.shields.io/badge/license-MIT-10b981)

<p align="center">
  <img src="docs/images/fansymphony-macos-hero.jpg" alt="FanSymphony macOS live acoustic spectrum, waterfall, 5-band warble radar, and automatic harmonic fan tuning UI" width="100%">
</p>

---

## Cross-Platform Architecture

| Platform | Runtime & UI | Mic DSP | Network / Fan Discovery & Calibration |
|---|---|---|---|
| **macOS 14+** | Native SwiftUI (`Sources/`) | 48 kHz `Accelerate` vDSP + Click-to-Solo | Native Tailscale + `~/.ssh/config` + `ProxyJump` + Gateway LAN + IPMI / `hwmon` |
| **Linux** | Python Hub + Offline Dark PWA (`fansymphony/`) | WebAudio 48 kHz / `scipy` FFT + Click-to-Solo | Native `/sys/class/hwmon` + `/dev/ipmi*` + NVML + Tailscale + SSH |
| **Windows 10/11** | Python Hub + Offline Dark PWA (`fansymphony/`) | WebAudio 48 kHz / `scipy` FFT + Click-to-Solo | Tailscale (`tailscale.exe`) + OpenSSH + WMI / LibreHardwareMonitor / NVML |
| **iOS 17+** | Native SwiftUI (`ios/`) | `AVAudioEngine` + `Accelerate` vDSP + Click-to-Solo | Streams to / controls any LAN or Tailscale `fansymphony serve` Hub |
| **Android 8+ (API 26+)** | Native Kotlin + Jetpack Compose (`android/`) | `AudioRecord` 48 kHz + Radix-2 FFT + Warble Radar | Streams to / controls any LAN or Tailscale `fansymphony serve` Hub |

---

## Why FanSymphony?

Multi-server racks and GPU workstations rarely fail acoustically because of total airflow volume — they become exhausting because multiple fans land within `1–18 Hz` of each other in **blade-pass frequency (BPF)**:

$$f_{\text{BPF}} = \frac{\text{RPM} \times N_{\text{blades}}}{60}$$

Two fans spinning at `7,600 RPM` and `7,680 RPM` with `7` blades (`886.7 Hz` vs `896.0 Hz`) produce an audible `9.3 Hz` **beating / warble** that punches straight through room noise. FanSymphony replaces fixed manual PWM percentages with **real-time microphone DSP + multi-host fan discovery + harmonic curve synthesis**:

- **Harmonic Intervals over Unison Clashes:** Ranks consonant targets (`1:2`, `2:3`, `3:4`, `4:5`, `5:6`, `5:4`) while keeping cooling margins intact.
- **Perceptual Plomp-Levelt Dissonance:** Uses audibility-weighted roughness + `0.3–25 Hz` log-Gaussian beat kernels, discounting low-level AC mains hum (`60/120/180/240 Hz`).
- **5-Band Warble Radar & Click-to-Solo:** Separates beating energy across `Sub (<180)`, `Mid (180–320)`, `Main (320–650)`, `High (650–1200)`, and `Harsh (>1200 Hz)` bands so you can isolate and listen to the exact offending frequency band.

---

## Quick Start by Platform

### Linux (Desktop, Workstation, or Headless Hub)
```bash
bash scripts/install_linux.sh
# Or install directly in your environment:
pip install -e ".[dev]"
fansymphony doctor
fansymphony discover
fansymphony serve --host 0.0.0.0 --port 19110
```
Open `http://127.0.0.1:19110` (or `http://<your-tailscale-host>:19110`) in any Chromium/Firefox browser and install it as an offline-capable **PWA** (`Install FanSymphony`).

### Windows 10 / 11 (PowerShell)
```powershell
powershell -ExecutionPolicy Bypass -File scripts\install_windows.ps1
# Or manually:
pip install -e ".[dev]"
fansymphony doctor
fansymphony serve --host 127.0.0.1 --port 19110
```
Open `http://127.0.0.1:19110` in Edge or Chrome to capture your mic via WebAudio, auto-discover Tailscale + OpenSSH peers + Windows WMI/NVML hardware, and optionally install the offline PWA to your Desktop.

### macOS 14+ (Apple Silicon Native App)
```bash
# Run all 18 native DSP + discovery + auto-calibration tests
mkdir -p build
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 -parse-as-library \
  -framework Foundation -framework Accelerate -framework AVFoundation -framework CoreAudio \
  Sources/DSP/AcousticEngine.swift Sources/Audio/MicCapture.swift Sources/Remote/NetworkDiscovery.swift Tests/FanSymphonyTests.swift \
  -o build/FanSymphonyTests
./build/FanSymphonyTests

# Build & package /Applications/FanSymphony.app + Desktop DMG
bash scripts/build_macos_app.sh

# Or run CLI read-only Tailscale/SSH hardware autodetection
bash scripts/run_discovery_probe.sh
```

### iOS 17+ (Xcode / Apple Silicon Mac)
The iOS app shares `Sources/DSP/AcousticEngine.swift` directly with macOS (`Meter`, `Devices`, and `Harmonic` tabs):
```bash
brew install xcodegen
cd ios
xcodegen generate
open FanSymphonyiOS.xcodeproj
```
Or build headless for iOS Simulator:
```bash
cd ios && xcodegen generate
xcodebuild -project FanSymphonyiOS.xcodeproj -scheme FanSymphonyiOS \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

### Android 8+ (Kotlin + Jetpack Compose)
Open `android/` in **Android Studio**, or build & run unit tests via Gradle `8.10.2`:
```bash
cd android
gradle testDebugUnitTest assembleDebug
```
Output APK: `android/app/build/outputs/apk/debug/app-debug.apk`. Both iOS and Android apps work **standalone** as mobile 48 kHz harmonic acoustic meters and **paired over Tailscale/LAN** with any `fansymphony serve` Hub.

---

## Running Tests

```bash
# Python DSP, cross-platform Linux/Windows/Tailscale/SSH discovery & live HTTP Hub tests
pytest -q tests/test_fansymphony_ingest.py tests/test_cross_platform.py

# macOS Swift DSP & autodiscovery tests (on macOS)
./build/FanSymphonyTests
```

---

## Configuration (Environment Variables)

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
- **Explicit Read-Only Locks:** Any host marked `read_only_locked` (or `Acoustic Peer`) can never be calibrated or mutated, while still informing room harmonics.
- **Thermal guardrails:** Every automated `hwmon` sweep continuously monitors temperature sensors (`>= 86 °C` abort) and restores original `pwm*_enable` and duty values in a `finally` block.

## License

MIT — see [LICENSE](LICENSE).
