import Foundation
import SwiftUI

@MainActor
final class IOSFanSymphonyModel: ObservableObject {
    @Published var micActive: Bool = false
    @Published var hubConnected: Bool = false
    @Published var streamToHub: Bool = false
    @Published var hubURL: String = "http://127.0.0.1:19110"
    @Published var fans: FleetFansResponse? = nil
    @Published var fansError: String? = nil
    @Published var fansLastFetchOK: Bool = false
    @Published var gatewayHost: String = ""
    @Published var snapshot: AcousticSnapshot? = nil
    @Published var soloBandLabel: String? = nil
    @Published var statusText: String = "Ready — tap Start Mic or connect Hub"
    @Published var devices: [HubDevice] = []
    @Published var busy: Bool = false

    @Published var leaderRpmText: String = "2100"
    @Published var leaderBlades: Int = 7
    @Published var followerBlades: Int = 7

    private let mic = IOSMicCapture(maxSeconds: 12.0)
    private let bandMonitor = IOSBandAudioMonitor()
    private let dsp = AcousticEngine()
    private let client = HubClient()
    private var timer: Timer? = nil
    private var streamingTaskRunning: Bool = false
    private var fansPollTask: Task<Void, Never>? = nil

    static let hubURLDefaultsKey = "fansymphony_hub_url"

    /// Persisted hub address: UserDefaults > app Info.plist default > loopback fallback.
    static func loadPersistedHubURL() -> String {
        let stored = UserDefaults.standard.string(forKey: hubURLDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stored.isEmpty { return stored }
        let fromPlist = (Bundle.main.object(forInfoDictionaryKey: "FanSymphonyDefaultHubURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !fromPlist.isEmpty { return fromPlist }
        return "http://127.0.0.1:19110"
    }

    func setHubURL(_ url: String) {
        hubURL = url
        UserDefaults.standard.set(url, forKey: Self.hubURLDefaultsKey)
    }

    init() {
        hubURL = Self.loadPersistedHubURL()
        mic.onPcmChunk = { [weak self] chunk in
            Task { @MainActor in
                guard let self, self.streamToHub, !self.streamingTaskRunning else { return }
                self.streamingTaskRunning = true
                let ok = await self.client.postPCM(samples: chunk)
                self.hubConnected = ok
                self.streamingTaskRunning = false
            }
        }
    }

    func toggleMic() async {
        if micActive {
            mic.stop()
            bandMonitor.stop()
            soloBandLabel = nil
            timer?.invalidate()
            timer = nil
            micActive = false
            statusText = "Mic stopped"
            return
        }
        guard await IOSMicCapture.ensurePermission() else {
            statusText = "Microphone permission denied in iOS Settings"
            return
        }
        do {
            client.baseURL = hubURL
            try mic.start()
            micActive = true
            statusText = "Listening @ 48 kHz"
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    await self?.analyzeOnce()
                }
            }
        } catch {
            statusText = "Mic error: \(error.localizedDescription)"
        }
    }

    private func analyzeOnce() async {
        let samples = mic.snapshotSamples(seconds: 3.0)
        guard samples.count >= 16_000 else { return }
        let engine = dsp
        let snap = await Task.detached(priority: .userInitiated) {
            engine.analyze(samples: samples, sampleRate: 48_000.0)
        }.value
        self.snapshot = snap
    }

    func toggleSolo(band: WarbleBandMetric) {
        if soloBandLabel == band.label {
            bandMonitor.stop()
            soloBandLabel = nil
            return
        }
        let samples = mic.snapshotSamples(seconds: 4.0)
        guard samples.count >= 8_000 else {
            statusText = "Record at least 1s before soloing band"
            return
        }
        let filtered = AcousticEngine.bandpassFilter(samples: samples, sampleRate: 48_000.0, lowHz: band.lowHz, highHz: band.highHz)
        bandMonitor.play(samples: filtered, sampleRate: 48_000.0)
        soloBandLabel = band.label
    }

    func refreshDevices() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        client.baseURL = hubURL
        hubConnected = await client.checkHealth()
        do {
            devices = try await client.discoverAndProbe(gateway: gatewayHost.trimmingCharacters(in: .whitespaces))
            statusText = "Probed \(devices.count) device(s)"
        } catch {
            statusText = "Hub error: \(error.localizedDescription)"
        }
    }

    func toggleRole(dev: HubDevice, role: String, locked: Bool) async {
        client.baseURL = hubURL
        do {
            let updated = try await client.setRole(deviceId: dev.id, role: role, readOnlyLocked: locked)
            if let idx = devices.firstIndex(where: { $0.id == updated.id }) {
                devices[idx] = updated
            }
        } catch {
            statusText = "Role update error: \(error.localizedDescription)"
        }
    }

    func calibrate(dev: HubDevice) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        client.baseURL = hubURL
        do {
            _ = try await client.calibrate(deviceId: dev.id)
            statusText = "Calibrated \(dev.display_name)"
        } catch {
            statusText = "Calibrate error: \(error.localizedDescription)"
        }
    }

    // ---- Fleet fan telemetry polling ------------------------------------

    func refreshFans() async {
        client.baseURL = hubURL
        do {
            let resp = try await client.fetchFans()
            fans = resp
            fansError = nil
            fansLastFetchOK = true
        } catch {
            fansLastFetchOK = false
            fansError = error.localizedDescription
        }
    }

    /// Polls /api/fans every 5 seconds while the Fans tab is visible.
    func setFansPolling(active: Bool) {
        if active {
            guard fansPollTask == nil else { return }
            fansPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refreshFans()
                    if Task.isCancelled { break }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                }
            }
        } else {
            fansPollTask?.cancel()
            fansPollTask = nil
        }
    }

    func harmonicSuggestions() -> [(label: String, targetRpm: Double, beatHz: Double, cost: Double)] {
        let rpm = max(400.0, Double(leaderRpmText) ?? 2100.0)
        let fLeader = rpm * Double(leaderBlades) / 60.0
        let ratios: [(String, Double)] = [("1:2", 0.5), ("2:3", 2.0 / 3.0), ("3:4", 0.75), ("4:5", 0.8), ("5:6", 5.0 / 6.0), ("5:4", 1.25)]
        return ratios.compactMap { lbl, r in
            let tgt = rpm * r * Double(leaderBlades) / Double(max(3, followerBlades))
            guard tgt >= 600.0 && tgt <= 9500.0 else { return nil }
            let fFollow = tgt * Double(followerBlades) / 60.0
            let df = abs(fFollow - fLeader)
            let cost = AcousticEngine.plompLeveltDissonance(f1: fLeader, f2: fFollow, a1: 1.0, a2: 1.0)
            return (lbl, tgt, df, cost)
        }.sorted { $0.cost < $1.cost }
    }
}

@main
struct FanSymphonyiOSApp: App {
    @StateObject private var model = IOSFanSymphonyModel()
    @State private var selectedTab: Int = 0

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                FansTabView(model: model)
                    .tabItem { Label("Fans", systemImage: "fanblades") }
                    .tag(0)
                MeterTabView(model: model)
                    .tabItem { Label("Meter", systemImage: "waveform.path.ecg") }
                    .tag(1)
                DevicesTabView(model: model)
                    .tabItem { Label("Devices", systemImage: "network") }
                    .tag(2)
                HarmonicTabView(model: model)
                    .tabItem { Label("Harmonic", systemImage: "tuningfork") }
                    .tag(3)
            }
            .preferredColorScheme(.dark)
            .onAppear { model.setFansPolling(active: selectedTab == 0) }
            .onChange(of: selectedTab) { _, newValue in
                model.setFansPolling(active: newValue == 0)
            }
        }
    }
}

struct MeterTabView: View {
    @ObservedObject var model: IOSFanSymphonyModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    let s = model.snapshot
                    HStack(spacing: 10) {
                        kpiBox(title: "SPL", value: s.map { String(format: "%.1f dBA", $0.splDba) } ?? "--", accent: .cyan)
                        kpiBox(title: "BEAT", value: s.map { String(format: "%.2f Hz", $0.dominantBeatHz) } ?? "--", accent: .orange)
                        kpiBox(title: "DISSONANCE", value: s.map { String(format: "%.1f", $0.dissonanceScore) } ?? "--", accent: (s?.dissonanceScore ?? 0) > 55 ? .red : .green)
                    }

                    Text(s?.intervalLabel ?? model.statusText)
                        .font(.subheadline).bold()
                        .foregroundColor(.cyan)

                    IOSSpectrumCanvas(snap: s)
                        .frame(height: 180)
                        .background(Color(white: 0.11))
                        .cornerRadius(10)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("5-Band Warble Radar (Tap to Solo)")
                            .font(.caption).bold()
                            .foregroundColor(.secondary)
                        ForEach(s?.warbleBands ?? []) { band in
                            Button {
                                model.toggleSolo(band: band)
                            } label: {
                                HStack {
                                    Text(band.label).font(.caption).bold()
                                    Spacer()
                                    Text(String(format: "%.2f Hz | %.1f dB | %.1f dBA", band.warbleHz, band.swingDb, band.peakDba))
                                        .font(.caption.monospacedDigit())
                                    Image(systemName: model.soloBandLabel == band.label ? "speaker.wave.2.fill" : "speaker.wave.1")
                                }
                                .padding(8)
                                .background(model.soloBandLabel == band.label ? Color.cyan.opacity(0.22) : Color(white: 0.13))
                                .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        Task { await model.toggleMic() }
                    } label: {
                        Label(model.micActive ? "Stop Microphone" : "Start Microphone (48 kHz)", systemImage: model.micActive ? "stop.circle.fill" : "mic.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.micActive ? .red : .teal)
                }
                .padding()
            }
            .navigationTitle("FanSymphony")
        }
    }

    private func kpiBox(title: String, value: String, accent: Color) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption2).foregroundColor(.secondary)
            Text(value).font(.headline.monospacedDigit()).foregroundColor(accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(white: 0.12))
        .cornerRadius(8)
    }
}

struct IOSSpectrumCanvas: View {
    let snap: AcousticSnapshot?

    var body: some View {
        Canvas { ctx, size in
            guard let snap, snap.spectrumBinsDba.count > 4 else { return }
            let vals = snap.spectrumBinsDba
            var path = Path()
            for i in vals.indices {
                let x = size.width * CGFloat(i) / CGFloat(max(1, vals.count - 1))
                let norm = max(0.0, min(1.0, (vals[i] + 100.0) / 85.0))
                let y = size.height * (1.0 - CGFloat(norm))
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(.cyan), lineWidth: 1.6)
        }
    }
}

struct DevicesTabView: View {
    @ObservedObject var model: IOSFanSymphonyModel

    var body: some View {
        NavigationStack {
            List {
                Section("FanSymphony Hub (Tailscale / LAN)") {
                    TextField("http://server-host:19110", text: Binding(
                        get: { model.hubURL },
                        set: { model.setHubURL($0) }
                    ))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Optional Gateway Hop Host", text: $model.gatewayHost)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Toggle("Stream Mic PCM -> Hub", isOn: $model.streamToHub)
                    Button {
                        Task { await model.refreshDevices() }
                    } label: {
                        Label(model.busy ? "Discovering..." : "Autodiscover & Probe", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .disabled(model.busy)
                }

                Section("Discovered Devices (\(model.devices.count))") {
                    ForEach(model.devices) { dev in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(dev.display_name).bold()
                                Spacer()
                                Text(dev.role).font(.caption).foregroundColor(.cyan)
                            }
                            if let summary = dev.control_summary {
                                Text(summary).font(.caption).foregroundColor(.secondary)
                            }
                            HStack {
                                Button(dev.read_only_locked == true ? "Unlock" : "Lock Read-Only") {
                                    let nextLock = !(dev.read_only_locked ?? false)
                                    let nextRole = nextLock ? "Acoustic Peer (Read-Only)" : dev.role
                                    Task { await model.toggleRole(dev: dev, role: nextRole, locked: nextLock) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Spacer()

                                Button("Calibrate") {
                                    Task { await model.calibrate(dev: dev) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(model.busy || dev.role != "Controllable" || dev.read_only_locked == true)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Network & Devices")
        }
    }
}

struct HarmonicTabView: View {
    @ObservedObject var model: IOSFanSymphonyModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Leader Fan") {
                    TextField("Leader RPM", text: $model.leaderRpmText)
                        .keyboardType(.numberPad)
                    Stepper("Leader Blades: \(model.leaderBlades)", value: $model.leaderBlades, in: 3...17)
                    Stepper("Follower Blades: \(model.followerBlades)", value: $model.followerBlades, in: 3...17)
                }
                Section("Harmonic Target Speeds (Consonant Ratios)") {
                    ForEach(model.harmonicSuggestions(), id: \.label) { item in
                        HStack {
                            Text(item.label).bold().foregroundColor(.cyan)
                            Spacer()
                            Text(String(format: "%.0f RPM  (Δ %.1f Hz)", item.targetRpm, item.beatHz))
                                .font(.callout.monospacedDigit())
                        }
                    }
                }
            }
            .navigationTitle("Harmonic Solver")
        }
    }
}
