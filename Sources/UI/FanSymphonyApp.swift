import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class FanSymphonyModel: ObservableObject {
    @Published var target: TargetSelection = .all
    @Published var micActive: Bool = false
    @Published var streamToAlpha: Bool = true
    @Published var sshConnected: Bool = false
    @Published var rawStreamConnected: Bool = false
    @Published var rawBytesSent: Int64 = 0
    @Published var lastStreamTime: Date? = nil
    @Published var statusText: String = "Ready — click Record & Stream Live"
    @Published var logs: [String] = []

    @Published var snapshot: AcousticSnapshot? = nil
    @Published var baselineSnapshot: AcousticSnapshot? = nil
    @Published var waterfallHistory: [[Double]] = []
    @Published var spectrumViewMode: Int = 2   // 0=Spectrum, 1=Waterfall, 2=Split
    @Published var beatViewMode: Int = 0       // 0=5-Band Warble Radar, 1=Envelope Beat Graph
    @Published var soloingBandLabel: String? = nil
    @Published var warbleHunterResults: [(z0: Int, z1: Int, score: Double, warbleHz: Double, swingDb: Double, splDba: Double)] = []
    @Published var historyBeatHz: [Double] = []
    @Published var historyDissonance: [Double] = []

    @Published var alphaState = NodeLiveState(host: FleetRuntimeConfig.shared.primaryHost)
    @Published var betaState = NodeLiveState(host: FleetRuntimeConfig.shared.secondaryHost)
    @Published var deltaState = DeltaLiveState()
    @Published var zetaState = ZetaLiveState()

    @Published var alphaFingerprint: AcousticFingerprint? = nil
    @Published var betaFingerprint: AcousticFingerprint? = nil
    @Published var candidates: [ChordCandidate] = []
    @Published var synthesizedCurves: SynthesizedCurves? = nil
    @Published var deltaTTCandidates: [DeltaTTCandidate] = []
    @Published var deltaMeasuredFans: [Int: [String: Double]] = [:]
    @Published var liveDeltaTTStatus: (ttDiss: Double, internalDiss: Double, summary: String)? = nil
    @Published var chordTabIsDeltaTT: Bool = false
    @Published var staticRoomPeaksHz: [Double] = []

    @Published var isBusy: Bool = false
    @Published var busyLabel: String = ""
    @Published var manualAlphaPwm: Double = 74
    @Published var manualBetaPwm: Double = 57
    @Published var manualDeltaZ0: Double = 8
    @Published var manualDeltaZ1: Double = 90
    @Published var autoStartedOnce: Bool = false
    @Published var showAdvanced: Bool = false
    @Published var dominantSourceBanner: String = ""
    @Published var discoveredDevices: [DiscoveredDevice] = []
    @Published var customRoutes: [CustomRouteEntry] = []
    @Published var calibrationProfiles: [String: NodeCalibrationProfile] = [:]
    @Published var discoveryBusy: Bool = false
    @Published var discoveryStatus: String = "Ready"
    @Published var showDevicesSheet: Bool = false
    private var savedDeviceRoles: [String: NodeAcousticRole] = [:]
    private var seededDeltaManual: Bool = false

    let mic = MicCapture(maxSeconds: 16.0)
    let bandPlayer = BandAudioPlayer()
    let dsp = AcousticEngine()
    let fleet = FleetController()
    let rawStreamer = RawAudioStreamer()

    private var uiTimer: Timer?
    private var fleetPollTick: Int = 0
    private var inFlightAnalysis: Bool = false
    private var inFlightStream: Bool = false
    private var inFlightFleetPoll: Bool = false
    private var pausedHosts: Set<String> = []
    private var activeTask: Task<Void, Never>? = nil

    init() {
        let streamer = self.rawStreamer
        mic.onPcmChunk = { chunk in
            streamer.push(samples: chunk)
        }
        let saved = NetworkDiscoveryService.loadSavedState()
        self.discoveredDevices = saved.devices
        self.customRoutes = saved.customRoutes
        self.savedDeviceRoles = saved.savedRoles
        self.calibrationProfiles = NetworkDiscoveryService.loadCalibrationProfiles()
        log("FanSymphony initialized — 48 kHz live PCM streaming + Accelerate vDSP")
    }

    func log(_ msg: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] \(msg)"
        logs.append(line)
        if logs.count > 120 { logs.removeFirst(logs.count - 120) }
        statusText = msg
    }

    func startup() {
        startTimers()
        if !autoStartedOnce {
            autoStartedOnce = true
            Task { await startMic() }
        }
        Task { await refreshFleet(checkDuo: true, includeDeltaZeta: true) }
    }

    func startTimers() {
        uiTimer?.invalidate()
        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.tick()
            }
        }
    }

    private func tick() {
        fleetPollTick += 1
        rawStreamConnected = rawStreamer.isConnected
        rawBytesSent = rawStreamer.bytesSent
        if rawStreamConnected {
            sshConnected = true
            lastStreamTime = Date()
        }
        if !inFlightFleetPoll && (fleetPollTick % 2 == 0) {
            let checkDuo = (fleetPollTick % 10 == 0)
            let includeDZ = (fleetPollTick % 6 == 0) || checkDuo
            Task { await refreshFleet(checkDuo: checkDuo, includeDeltaZeta: includeDZ) }
        }
        if micActive && !inFlightAnalysis {
            Task { await runAnalysisAndMaybeStream() }
        }
    }

    func startMic() async {
        let ok = await MicCapture.ensurePermission()
        guard ok else {
            log("Microphone permission denied — enable FanSymphony in System Settings > Privacy & Security > Microphone")
            return
        }
        do {
            try mic.start()
            micActive = true
            if streamToAlpha {
                rawStreamer.start()
                log("Recording & streaming 48 kHz live PCM -> alpha:19110 (\(mic.inputName))")
            } else {
                log("Mic active locally: \(mic.inputName) @ \(Int(mic.inputRate)) Hz")
            }
        } catch {
            log("Mic start error: \(error.localizedDescription)")
        }
    }

    func stopMic() {
        mic.stop()
        micActive = false
        rawStreamer.stop()
        rawStreamConnected = false
        log("Stopped recording & closed live stream")
    }

    func updateStreamingToggle(_ enabled: Bool) {
        if enabled && micActive {
            rawStreamer.start()
            log("Started continuous 48 kHz PCM stream -> alpha:19110")
        } else {
            rawStreamer.stop()
            rawStreamConnected = false
            if micActive { log("Paused stream -> alpha (local listening only)") }
        }
    }

    func refreshFleet(checkDuo: Bool, includeDeltaZeta: Bool = false) async {
        guard !inFlightFleetPoll else { return }
        inFlightFleetPoll = true
        defer { inFlightFleetPoll = false }
        let res = await fleet.fetchFleetState(checkDuo: checkDuo, includeDeltaZeta: includeDeltaZeta)
        self.sshConnected = res.sshOk
        if res.alpha.reachable || !self.alphaState.reachable {
            var a = res.alpha
            if !checkDuo && self.alphaState.duoUnlocked != nil { a.duoUnlocked = self.alphaState.duoUnlocked }
            self.alphaState = a
        }
        if res.beta.reachable || !self.betaState.reachable {
            var b = res.beta
            if !checkDuo && self.betaState.duoUnlocked != nil { b.duoUnlocked = self.betaState.duoUnlocked }
            self.betaState = b
        }
        if let resD = res.delta {
            var d = resD
            if !checkDuo && self.deltaState.duoUnlocked != nil { d.duoUnlocked = self.deltaState.duoUnlocked }
            if !checkDuo && self.deltaState.sudoReady { d.sudoReady = true }
            self.deltaState = d
            if !seededDeltaManual, let z0 = d.zone0Duty, let z1 = d.zone1Duty {
                seededDeltaManual = true
                manualDeltaZ0 = Double(max(8, min(65, z0)))
                manualDeltaZ1 = Double(max(35, min(100, z1)))
            }
            if !d.caseFanRpms.isEmpty || !d.blackholeRpms.isEmpty {
                let sc = AcousticEngine.computeDeltaTTScore(
                    fans: d.caseFanRpms,
                    ttRpms: d.blackholeRpms,
                    z0: d.zone0Duty ?? 8,
                    z1: d.zone1Duty ?? 70,
                    snapshot: nil
                )
                self.liveDeltaTTStatus = (sc.ttDiss, sc.internalDiss, sc.intervalSummary)
                if self.deltaTTCandidates.isEmpty {
                    self.recomputeDeltaTTCandidates()
                }
            }
        }
        if let z = res.zeta { self.zetaState = z }
    }

    private func buildExtraFanHints(alphaRpm: Double? = nil, betaRpm: Double? = nil, overrideBlackholeRpms: [Double]? = nil) -> [FanRpmHint] {
        var hints: [FanRpmHint] = []
        if let ar = alphaRpm ?? alphaState.cpuRpm {
            hints.append(FanRpmHint(label: "Alpha CPU", rpm: ar, blades: [7]))
        }
        if let br = betaRpm ?? betaState.cpuRpm {
            hints.append(FanRpmHint(label: "Beta CPU", rpm: br, blades: [7]))
        }
        let bhList = overrideBlackholeRpms ?? deltaState.blackholeRpms
        for (i, rpm) in bhList.enumerated() where rpm > 400 {
            hints.append(FanRpmHint(label: "Delta BH\(i)", rpm: rpm, blades: [11]))
        }
        for (fanName, rpm) in deltaState.caseFanRpms.sorted(by: { $0.key < $1.key }) where rpm > 400 {
            hints.append(FanRpmHint(label: "Delta \(fanName)", rpm: rpm, blades: [7, 9, 5]))
        }
        if let p0 = alphaState.psu0Rpm, p0 > 3000 {
            hints.append(FanRpmHint(label: "Alpha PSU0", rpm: p0, blades: [4, 5, 6, 7]))
        }
        if let p1 = alphaState.psu1Rpm, p1 > 3000 {
            hints.append(FanRpmHint(label: "Alpha PSU1", rpm: p1, blades: [4, 5, 6, 7]))
        }
        if let drpm = deltaState.gpuFanRpm, drpm > 400 {
            hints.append(FanRpmHint(label: "Delta GPU0", rpm: drpm, blades: [1, 15], toleranceHz: 3.5, toleranceRatio: 0.008, priority: 1))
        }
        for (i, zrpm) in zetaState.gpuFanRpms.enumerated() where zrpm > 400 {
            hints.append(FanRpmHint(label: "Zeta GPU\(i)", rpm: zrpm, blades: [1, 15], toleranceHz: 3.5, toleranceRatio: 0.008, priority: 1))
        }
        return hints
    }

    private func currentStaticBackgroundHz() -> [Double] {
        var bg = staticRoomPeaksHz
        func addBg(_ f: Double) {
            guard f >= 100.0 && f <= 2200.0 else { return }
            let rf = round(f)
            if !bg.contains(where: { abs($0 - rf) <= 4.0 }) {
                bg.append(rf)
            }
        }
        if let peaks = snapshot?.topPeaks {
            for pk in peaks where pk.freqHz > 100.0 {
                let h = pk.sourceHint
                if h.hasPrefix("Delta") || h.hasPrefix("Zeta") || h.hasPrefix("PSU") || h.hasPrefix("Alpha PSU") {
                    addBg(pk.freqHz)
                }
            }
        }
        // Inject explicit live obstacle harmonics from TT/Delta/Zeta/PSU RPM telemetry
        for rpm in deltaState.blackholeRpms where rpm > 400 {
            addBg(rpm * 11.0 / 60.0)
            addBg(rpm * 22.0 / 60.0)
        }
        for (name, rpm) in deltaState.caseFanRpms where rpm > 400 && name != "FANB" {
            addBg(rpm * 7.0 / 60.0)
            addBg(rpm * 9.0 / 60.0)
        }
        for rpm in zetaState.gpuFanRpms where rpm > 400 {
            addBg(rpm * 15.0 / 60.0)
        }
        for prpm in [alphaState.psu0Rpm, alphaState.psu1Rpm].compactMap({ $0 }) where prpm > 3000 {
            addBg(prpm * 5.0 / 60.0)
            addBg(prpm * 7.0 / 60.0)
        }
        if let aFp = alphaFingerprint {
            for f in aFp.staticBackgroundPeaksHz { addBg(f) }
        }
        if let bFp = betaFingerprint {
            for f in bFp.staticBackgroundPeaksHz { addBg(f) }
        }
        return Array(Set(bg.map { round($0) })).sorted()
    }

    private func updateSourceBanner(from snap: AcousticSnapshot) {
        if let inter = snap.dominantInterference {
            if !inter.source2.isEmpty, let f1 = inter.f1Hz, let f2 = inter.f2Hz {
                dominantSourceBanner = String(
                    format: "Active beat: %.2f Hz (%.1f dB swing @ %.0f/%.0f Hz) ← %@ × %@",
                    inter.beatHz, inter.swingDb, f1, f2, inter.source1, inter.source2
                )
            } else {
                dominantSourceBanner = String(
                    format: "Active beat: %.2f Hz (%.1f dB swing in %@) ← %@",
                    inter.beatHz, inter.swingDb, inter.bandLabel, inter.source1
                )
            }
            return
        }
        for pk in snap.topPeaks.prefix(3) {
            let h = pk.sourceHint
            if h.hasPrefix("Delta") || h.hasPrefix("Alpha") || h.hasPrefix("Beta") || h.hasPrefix("Zeta") {
                let rpmStr = pk.inferredRpm.map { String(format: " • %.0f RPM", $0) } ?? ""
                let suffix: String
                if h.hasPrefix("Delta") && target != .listenOnly {
                    suffix = " (primary steady source is Delta)"
                } else if h.hasPrefix("Zeta") {
                    suffix = " (Zeta read-only)"
                } else {
                    suffix = ""
                }
                dominantSourceBanner = String(format: "Steady peak: %.1f Hz → %@%@%@", pk.freqHz, h, rpmStr, suffix)
                return
            }
        }
        dominantSourceBanner = ""
    }

    private func runAnalysisAndMaybeStream() async {
        inFlightAnalysis = true
        defer { inFlightAnalysis = false }

        let samples = mic.latestSamples(seconds: 4.0)
        guard samples.count >= 48_000 else { return }

        let aRpm = alphaState.cpuRpm
        let bRpm = betaState.cpuRpm
        var psus: [Double] = []
        if let p0 = alphaState.psu0Rpm { psus.append(p0) }
        if let p1 = alphaState.psu1Rpm { psus.append(p1) }
        let extraHints = buildExtraFanHints()

        let engine = self.dsp
        let snap = await Task.detached(priority: .userInitiated) {
            engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, psuRpms: psus, extraFanHints: extraHints)
        }.value

        self.snapshot = snap
        if !snap.spectrumBinsDba.isEmpty {
            self.waterfallHistory.append(snap.spectrumBinsDba)
            if self.waterfallHistory.count > 72 {
                self.waterfallHistory.removeFirst(self.waterfallHistory.count - 72)
            }
        }
        self.updateSourceBanner(from: snap)
        self.historyBeatHz.append(snap.dominantBeatHz)
        if self.historyBeatHz.count > 40 { self.historyBeatHz.removeFirst() }
        self.historyDissonance.append(snap.dissonanceScore)
        if self.historyDissonance.count > 40 { self.historyDissonance.removeFirst() }

        if streamToAlpha && !rawStreamer.isConnected && !inFlightStream {
            inFlightStream = true
            let frame = LiveStreamFrame(
                ts: snap.timestamp,
                macHost: Host.current().localizedName ?? "mac",
                micDevice: mic.inputName,
                splDba: snap.splDba,
                beatHz: snap.dominantBeatHz,
                beatPeriodSec: snap.dominantBeatPeriodSec,
                beatDepthPct: snap.dominantBeatDepthPct,
                beatSwingDb: snap.beatSwingDb,
                narrowbandBeatHz: snap.narrowbandBeatHz,
                narrowbandSwingDb: snap.narrowbandSwingDb,
                dissonance: snap.dissonanceScore,
                intervalLabel: snap.intervalLabel,
                compositeCost: snap.compositeCost,
                topPeaks: Array(snap.topPeaks.prefix(8)),
                beatSpectrum: Array(snap.beatSpectrum.prefix(5)),
                alpha: alphaState,
                beta: betaState,
                delta: deltaState,
                zeta: zetaState
            )
            let controller = self.fleet
            Task { [weak self] in
                let ok = await controller.streamFrameToAlpha(frame)
                await MainActor.run {
                    if ok {
                        self?.sshConnected = true
                        self?.lastStreamTime = Date()
                    }
                    self?.inFlightStream = false
                }
            }
        }
    }

    func sendSnapshot10s() {
        guard micActive else {
            log("Start Mic first to capture a 10s acoustic snapshot")
            return
        }
        Task {
            isBusy = true
            busyLabel = "Capturing 10s snapshot..."
            defer { isBusy = false; busyLabel = "" }
            var samples = mic.latestSamples(seconds: 10.0)
            if samples.count < 48_000 * 5 {
                log("Waiting 5s to fill buffer...")
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                samples = mic.latestSamples(seconds: 10.0)
            }
            let aRpm = alphaState.cpuRpm
            let bRpm = betaState.cpuRpm
            let extraHints = buildExtraFanHints()
            let engine = self.dsp
            let snap = await Task.detached(priority: .userInitiated) {
                engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: extraHints)
            }.value
            let wav = MicCapture.writeWavData(samples: samples, sampleRate: 48_000.0)
            let ok = await fleet.uploadSnapshot(wavData: wav, snapshot: snap)
            if ok {
                log(String(format: "Sent 10s WAV + JSON to %@ (beat=%.2f Hz, diss=%.1f, %.1f dBA)", FleetRuntimeConfig.shared.primaryHost, snap.dominantBeatHz, snap.dissonanceScore, snap.splDba))
            } else {
                log("Failed uploading 10s snapshot to \(FleetRuntimeConfig.shared.primaryHost)")
            }
        }
    }

    func unlockDuo(_ host: String) {
        Task {
            isBusy = true
            busyLabel = "Sending Duo push for \(host)..."
            log("Sending Duo push for \(host) (30m) — approve on phone...")
            let res = await fleet.unlockDuo30m(host)
            if res.ok {
                log("\(host) Duo UNLOCKED (30m)")
            } else {
                log("\(host) Duo unlock failed: \(res.message)")
            }
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            isBusy = false
            busyLabel = ""
        }
    }

    func lockAllDuo() {
        Task {
            isBusy = true
            busyLabel = "Locking Duo..."
            _ = await fleet.lockDuo("alpha")
            _ = await fleet.lockDuo("beta")
            _ = await fleet.lockDuo("delta")
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            log("Duo LOCKED on alpha, beta & delta")
            isBusy = false
            busyLabel = ""
        }
    }

    private func selectedHosts() -> [String] {
        switch target {
        case .all: return ["alpha", "beta", "delta"]
        case .both: return ["alpha", "beta"]
        case .deltaTT, .delta: return ["delta"]
        case .alpha: return ["alpha"]
        case .beta: return ["beta"]
        case .listenOnly: return []
        }
    }

    private func selectedCpuHosts() -> [String] {
        selectedHosts().filter { $0 == "alpha" || $0 == "beta" }
    }

    func cancelActiveOperation() {
        activeTask?.cancel()
        Task { await restorePausedHosts() }
        log("Cancelled active sweep — restoring fan daemons")
    }

    func restorePausedHosts() async {
        let hosts = Array(pausedHosts)
        for h in hosts {
            await fleet.restoreDaemon(h)
            pausedHosts.remove(h)
        }
    }

    func autoCalibrate() {
        let allTargets = selectedHosts()
        let cpuHosts = selectedCpuHosts()
        let doDelta = allTargets.contains("delta")
        guard !allTargets.isEmpty else {
            log("Select Delta, Alpha, Beta, or All to calibrate fans")
            return
        }
        guard micActive || (doDelta && cpuHosts.isEmpty) else {
            log("Start Mic before running acoustic calibration")
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Checking sudo & starting calibration..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }

            for h in allTargets {
                let ok = await fleet.checkSudo(h)
                if !ok {
                    log("\(h) Duo is LOCKED — click Unlock \(h.capitalized) 30m first")
                    return
                }
            }

            if doDelta && !Task.isCancelled {
                await calibrateDelta()
            }

            for h in cpuHosts {
                if Task.isCancelled { break }
                let fp = await calibrateSingleHost(h)
                if let fp {
                    if h == "alpha" { self.alphaFingerprint = fp }
                    else { self.betaFingerprint = fp }
                    log("\(h) fingerprinted: \(fp.steps.count) pts, ~\(fp.inferredBladeCount) blades, resonant=\(fp.resonantPwms)")
                }
            }

            await self.restorePausedHosts()
            if !cpuHosts.isEmpty {
                recomputeCandidatesFromFingerprints()
            }
        }
    }

    private func calibrateDelta() async {
        await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        let curZ1 = deltaState.zone1Duty ?? 70
        let ttRpms = deltaState.blackholeRpms
        let duties = [8, 12, 16, 20, 24, 28, 32]
        do {
            busyLabel = "Pausing delta gpufand for calibration..."
            pausedHosts.insert("delta")
            try await fleet.pauseDeltaDaemon()
        } catch {
            log("Delta calibration pause failed: \(error.localizedDescription)")
            _ = pausedHosts.remove("delta")
            return
        }

        var measuredList: [DeltaTTCandidate] = []
        for z0 in duties {
            if Task.isCancelled { break }
            busyLabel = "Calibrating Delta Case z0=\(z0)% (Noctua z1=\(curZ1)% held)..."
            do {
                let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: z0, z1: curZ1)
                if let g = tel.gpuC, g >= 84.0 { log("Delta GPU=\(g)°C >= 84°C — stopping calibration"); break }
                if let c = tel.cpuC, c >= 89.0 { log("Delta CPU=\(c)°C >= 89°C — stopping calibration"); break }
                if let t = tel.ttC, t >= 87.0 { log("Delta TT=\(t)°C >= 87°C — stopping calibration"); break }
                if tel.stalled {
                    log("Delta anti-stall bumped z0=\(z0)% — skipping")
                    continue
                }
                if !tel.fans.isEmpty {
                    self.deltaMeasuredFans[z0] = tel.fans
                }
                let stepTT = tel.bhRpms.isEmpty ? ttRpms : tel.bhRpms
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                var snap: AcousticSnapshot? = nil
                if micActive {
                    let samples = mic.latestSamples(seconds: 3.5)
                    if samples.count >= 48_000 {
                        let engine = self.dsp
                        let aRpm = alphaState.cpuRpm
                        let bRpm = betaState.cpuRpm
                        var hints = buildExtraFanHints(overrideBlackholeRpms: stepTT)
                        for (fanName, rpm) in tel.fans.sorted(by: { $0.key < $1.key }) where rpm > 400 {
                            hints.append(FanRpmHint(label: "Delta \(fanName)", rpm: rpm, blades: [7, 9, 5]))
                        }
                        snap = await Task.detached(priority: .userInitiated) {
                            engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: hints)
                        }.value
                    }
                }
                let useFans = tel.fans.isEmpty ? AcousticEngine.estimateDeltaFans(z0: z0, z1: curZ1, liveFanaRpm: deltaState.caseFanRpms["FANA"]) : tel.fans
                let sc = AcousticEngine.computeDeltaTTScore(fans: useFans, ttRpms: stepTT, z0: z0, z1: curZ1, snapshot: snap)
                let cand = DeltaTTCandidate(
                    z0: z0, z1: curZ1, predictedFans: useFans, ttRpms: stepTT,
                    ttDissonance: sc.ttDiss, internalDissonance: sc.internalDiss,
                    intervalSummary: sc.intervalSummary, predictedCost: sc.cost,
                    measuredDba: snap != nil ? sc.bandDba : nil,
                    measuredBeatHz: snap?.dominantBeatHz,
                    measuredSwingDb: snap != nil ? sc.matchedSwingDb : nil,
                    measuredTTDiss: sc.ttDiss,
                    measuredCost: sc.cost,
                    note: "Calibrated"
                )
                measuredList.append(cand)
                let f2 = Int(useFans["FAN2"] ?? 0), f3 = Int(useFans["FAN3"] ?? 0), f5 = Int(useFans["FAN5"] ?? 0)
                log(String(format: "Delta cal z0=%d%%: F2/3/5=%d/%d/%d • TT-diss=%.0f cost=%.1f [%@]", z0, f2, f3, f5, sc.ttDiss, sc.cost, sc.intervalSummary))
            } catch {
                log("Delta cal z0=\(z0)% error: \(error.localizedDescription)")
            }
        }
        await restorePausedHosts()
        if !measuredList.isEmpty {
            measuredList.sort { $0.effectiveCost < $1.effectiveCost }
            self.deltaTTCandidates = measuredList
            self.chordTabIsDeltaTT = true
            if let win = measuredList.first {
                log(String(format: "Delta calibration done: best Case z0=%d%% (cost=%.1f, TT-diss=%.0f) [%@]", win.z0, win.effectiveCost, win.ttDissonance, win.intervalSummary))
            }
        }
    }

    private func calibrateSingleHost(_ host: String) async -> AcousticFingerprint? {
        do {
            busyLabel = "Pausing \(host) daemon..."
            pausedHosts.insert(host)
            try await fleet.pauseDaemonForControl(host)
        } catch {
            log("Error pausing \(host): \(error.localizedDescription)")
            await fleet.restoreDaemon(host)
            _ = pausedHosts.remove(host)
            return nil
        }

        let duties = [100, 90, 80, 70, 60, 50, 40]
        var steps: [CalibrationStep] = []
        var peakSets: [[TonalPeak]] = []

        for d in duties {
            if Task.isCancelled { break }
            if let t = await fleet.readTctlOnly(host),
               (t >= 92.0 || (d < 65 && t >= 90.0) || (d < 55 && t >= 84.0) || (d < 45 && t >= 76.0)) {
                log("\(host) thermal guard at \(String(format: "%.1f", t))°C — stopping before \(d)%")
                break
            }

            busyLabel = "Calibrating \(host) @ \(d)%..."
            let tel = try? await fleet.setCpuPwmAndReadTelemetry(host, duty: d)
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            let samples = mic.latestSamples(seconds: 3.0)
            let telAfter = await fleet.readTctlAndFans(host)

            let rpm = telAfter.sys3 ?? tel?.sysFan3
            let tctl = telAfter.tctl ?? tel?.tctl
            let p0 = telAfter.psu0 ?? tel?.psu0
            let p1 = telAfter.psu1 ?? tel?.psu1

            let engine = self.dsp
            let psus: [Double] = [p0, p1].compactMap { $0 }
            let aHint = host == "alpha" ? rpm : nil
            let bHint = host == "beta" ? rpm : nil
            let extraHints = buildExtraFanHints(alphaRpm: aHint, betaRpm: bHint)
            let snap = await Task.detached(priority: .userInitiated) {
                engine.analyze(
                    samples: samples,
                    sampleRate: 48_000.0,
                    alphaRpmHint: aHint,
                    betaRpmHint: bHint,
                    psuRpms: psus,
                    extraFanHints: extraHints
                )
            }.value

            peakSets.append(snap.topPeaks)
            // Find dominant moving BPF candidate across plausible blade counts (5, 7, 9, 11)
            var domBpf: Double? = nil
            var bpfLvl: Double? = nil
            if let r = rpm, r > 1000 {
                var bestDiff = 35.0
                for n in [7, 5, 9, 4, 11] {
                    let expected = r / 60.0 * Double(n)
                    for pk in snap.topPeaks {
                        let diff = abs(pk.freqHz - expected)
                        if diff < bestDiff {
                            bestDiff = diff
                            domBpf = pk.freqHz
                            bpfLvl = pk.levelDba
                        }
                    }
                }
            }

            let step = CalibrationStep(
                host: host,
                pwm: d,
                rpm: rpm,
                psu0Rpm: p0,
                psu1Rpm: p1,
                tctlC: tctl,
                splDba: snap.splDba,
                dissonance: snap.dissonanceScore,
                dominantBpfHz: domBpf,
                bpfLevelDba: bpfLvl,
                resonanceExcessDb: 0.0
            )
            steps.append(step)
            log(String(format: "%@ %d%% -> %.0f RPM, Tctl=%.1f°C, %.1f dBA, diss=%.0f", host, d, rpm ?? 0, tctl ?? 0, snap.splDba, snap.dissonanceScore))
        }

        // Compute resonance excess relative to median dBA slope and detect static PSU/case peaks
        let sorted = steps.sorted { $0.pwm < $1.pwm }
        var refined: [CalibrationStep] = []
        if sorted.count >= 3 {
            let meanPwm = sorted.map { Double($0.pwm) }.reduce(0, +) / Double(sorted.count)
            let meanDba = sorted.map { $0.splDba }.reduce(0, +) / Double(sorted.count)
            let num = sorted.map { (Double($0.pwm) - meanPwm) * ($0.splDba - meanDba) }.reduce(0, +)
            let den = sorted.map { pow(Double($0.pwm) - meanPwm, 2) }.reduce(0, +)
            let slope = den > 1e-6 ? num / den : 0.0
            let intercept = meanDba - slope * meanPwm
            for s in sorted {
                let pred = intercept + slope * Double(s.pwm)
                let excess = s.splDba - pred
                refined.append(CalibrationStep(
                    host: s.host, pwm: s.pwm, rpm: s.rpm, psu0Rpm: s.psu0Rpm, psu1Rpm: s.psu1Rpm,
                    tctlC: s.tctlC, splDba: s.splDba, dissonance: s.dissonance,
                    dominantBpfHz: s.dominantBpfHz, bpfLevelDba: s.bpfLevelDba, resonanceExcessDb: excess
                ))
            }
        } else {
            refined = sorted
        }

        // Static peaks present across >= 65% of steps within +/- 3 Hz
        var staticHz: [Double] = []
        if peakSets.count >= 3 {
            let candidates = peakSets.flatMap { $0 }.map { $0.freqHz }
            for f in candidates {
                let hits = peakSets.filter { set in set.contains { abs($0.freqHz - f) <= 3.0 } }.count
                if Double(hits) / Double(peakSets.count) >= 0.65,
                   !staticHz.contains(where: { abs($0 - f) <= 4.0 }) {
                    staticHz.append(f)
                }
            }
        }
        self.staticRoomPeaksHz = Array(Set((self.staticRoomPeaksHz + staticHz).map { round($0) })).sorted()

        let result = AcousticEngine.buildFingerprint(host: host, steps: refined, staticBackgroundHz: staticHz)
        await self.fleet.restoreDaemon(host)
        _ = self.pausedHosts.remove(host)
        return result
    }

    private func defaultAlphaFingerprint() -> AcousticFingerprint {
        AcousticFingerprint(
            host: "alpha",
            inferredBladeCount: 7,
            pwmToRpm: [[55, 5800], [60, 6300], [70, 7200], [80, 8100], [90, 8850], [100, 9700]],
            pwmToDba: [[55, -52], [70, -48], [80, -45], [90, -42], [100, -39]],
            pwmToBpfHz: [],
            resonantPwms: [],
            staticBackgroundPeaksHz: [595.0, 945.0],
            steps: []
        )
    }

    private func defaultBetaFingerprint() -> AcousticFingerprint {
        AcousticFingerprint(
            host: "beta",
            inferredBladeCount: 7,
            pwmToRpm: [[55, 5550], [60, 6000], [70, 6900], [80, 7800], [90, 8600], [100, 9400]],
            pwmToDba: [[55, -53], [70, -49], [80, -46], [90, -43], [100, -40]],
            pwmToBpfHz: [],
            resonantPwms: [],
            staticBackgroundPeaksHz: [595.0, 945.0],
            steps: []
        )
    }

    func recomputeCandidatesFromFingerprints() {
        let aFp = alphaFingerprint ?? defaultAlphaFingerprint()
        let bFp = betaFingerprint ?? defaultBetaFingerprint()
        let bgHz = currentStaticBackgroundHz()
        let ranked = AcousticOptimizer.suggestTopChords(alpha: aFp, beta: bFp, maxCandidates: 6)
        self.candidates = ranked
        let curves = AcousticOptimizer.synthesizeScalingCurves(
            alpha: aFp,
            beta: bFp,
            staticBgHz: bgHz,
            liveWinner: ranked.first,
            currentAlphaTctl: alphaState.tctl,
            currentBetaTctl: betaState.tctl
        )
        self.synthesizedCurves = curves
        if let best = ranked.first {
            log("Top analytical chord: alpha=\(best.alphaPwm)% (~\(Int(best.alphaEstRpm)) RPM), beta=\(best.betaPwm)% (~\(Int(best.betaEstRpm)) RPM) [\(best.ratioLabel)] | α-curve=\(curves.alphaCurve)")
        }
    }

    func optimizeLive() {
        guard micActive else {
            log("Start Mic before running live acoustic optimizer")
            return
        }
        let hosts = selectedCpuHosts()
        guard !hosts.isEmpty else {
            log("Select Alpha, Beta, or All to optimize CPU fans")
            return
        }
        if candidates.isEmpty { recomputeCandidatesFromFingerprints() }
        let topList = Array(candidates.prefix(6))
        guard !topList.isEmpty else { return }

        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Auditing top \(topList.count) chords live..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }

            for h in hosts {
                if !(await fleet.checkSudo(h)) {
                    log("\(h) Duo is LOCKED — unlock Duo 30m first")
                    return
                }
            }
            for h in hosts {
                do {
                    pausedHosts.insert(h)
                    try await fleet.pauseDaemonForControl(h)
                } catch {
                    log("Pause failed on \(h): \(error.localizedDescription)")
                    await self.restorePausedHosts()
                    return
                }
            }

            var updated: [ChordCandidate] = []
            let aFp = alphaFingerprint ?? defaultAlphaFingerprint()
            let bFp = betaFingerprint ?? defaultBetaFingerprint()
            let bgHz = currentStaticBackgroundHz()

            for (idx, var cand) in topList.enumerated() {
                if Task.isCancelled { break }
                busyLabel = "Testing #\(idx + 1)/\(topList.count): alpha=\(cand.alphaPwm)% beta=\(cand.betaPwm)% [\(cand.ratioLabel)]"

                // Fast thermal safety check before setting
                if hosts.contains("alpha") {
                    if let tc = await fleet.readTctlOnly("alpha"), tc >= 92.0 {
                        log("Alpha Tctl=\(String(format: "%.1f", tc))°C >= 92°C, skipping cooler candidate")
                        updated.append(cand)
                        continue
                    }
                    _ = try? await fleet.setCpuPwmAndReadTelemetry("alpha", duty: cand.alphaPwm)
                }
                if hosts.contains("beta") {
                    if let tc = await fleet.readTctlOnly("beta"), tc >= 92.0 {
                        log("Beta Tctl=\(String(format: "%.1f", tc))°C >= 92°C, skipping cooler candidate")
                        updated.append(cand)
                        continue
                    }
                    _ = try? await fleet.setCpuPwmAndReadTelemetry("beta", duty: cand.betaPwm)
                }

                try? await Task.sleep(nanoseconds: 3_500_000_000)
                let samples = mic.latestSamples(seconds: 3.5)
                let engine = self.dsp
                let aEst = cand.alphaEstRpm
                let bEst = cand.betaEstRpm
                let extraHints = buildExtraFanHints(alphaRpm: aEst, betaRpm: bEst)
                let snap = await Task.detached(priority: .userInitiated) {
                    engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aEst, betaRpmHint: bEst, extraFanHints: extraHints)
                }.value

                let aBpf = aEst / 60.0 * Double(aFp.inferredBladeCount)
                let bBpf = bEst / 60.0 * Double(bFp.inferredBladeCount)
                let ctrl = AcousticEngine.computeControllableScore(snapshot: snap, alphaBpfHz: aBpf, betaBpfHz: bBpf, staticBgHz: bgHz)

                cand.measuredDba = ctrl.bandDba
                cand.measuredDissonance = ctrl.diss
                cand.measuredBeatHz = snap.dominantBeatHz
                cand.measuredSwingDb = ctrl.nbSwingDb
                cand.measuredCost = ctrl.cost
                updated.append(cand)
                log(String(format: "Chord %d/%d (%d%%/%d%% %@): αβ=%.1f dBA, αβ-diss=%.1f, swing=%.1f dB, αβ-cost=%.1f (room %.1f)",
                           idx + 1, topList.count, cand.alphaPwm, cand.betaPwm, cand.ratioLabel,
                           ctrl.bandDba, ctrl.diss, ctrl.nbSwingDb, ctrl.cost, snap.compositeCost))
            }

            await self.restorePausedHosts()
            updated.sort { $0.effectiveCost < $1.effectiveCost }
            self.candidates = updated
            if let win = updated.first {
                self.synthesizedCurves = AcousticOptimizer.synthesizeScalingCurves(
                    alpha: aFp,
                    beta: bFp,
                    staticBgHz: bgHz,
                    liveWinner: win,
                    currentAlphaTctl: alphaState.tctl,
                    currentBetaTctl: betaState.tctl
                )
                log("Winner: alpha=\(win.alphaPwm)% / beta=\(win.betaPwm)% [\(win.ratioLabel)] — αβ-cost \(String(format: "%.1f", win.effectiveCost))")
            }
        }
    }

    func previewChord(alphaPwm: Int, betaPwm: Int) {
        let hosts = selectedCpuHosts()
        guard !hosts.isEmpty else {
            log("Select Alpha, Beta, or All to audition CPU fan ratios")
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Auditioning α \(alphaPwm)% / β \(betaPwm)% for 10s..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            for h in hosts {
                guard await fleet.checkSudo(h) else {
                    log("\(h) Duo LOCKED — unlock 30m first")
                    return
                }
            }
            for h in hosts {
                do {
                    pausedHosts.insert(h)
                    try await fleet.pauseDaemonForControl(h)
                } catch {
                    log("Preview pause failed on \(h): \(error.localizedDescription)")
                    await self.restorePausedHosts()
                    return
                }
            }
            if hosts.contains("alpha") { _ = try? await fleet.setCpuPwmAndReadTelemetry("alpha", duty: alphaPwm) }
            if hosts.contains("beta") { _ = try? await fleet.setCpuPwmAndReadTelemetry("beta", duty: betaPwm) }
            log("Previewing alpha=\(alphaPwm)%, beta=\(betaPwm)% for 10s...")
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await self.restorePausedHosts()
            log("Preview finished — restored cpu-fan-curve")
        }
    }

    func previewDelta(z0: Int, z1: Int) {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Auditioning Delta z0=\(z0)% / z1=\(z1)% for 10s..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo/Duo LOCKED — unlock Delta 30m first")
                return
            }
            do {
                try await fleet.pauseDeltaDaemon()
                pausedHosts.insert("delta")
                let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: z0, z1: z1)
                if tel.stalled {
                    log("Delta anti-stall bumped z0 — aborting 10s preview")
                } else {
                    log("Previewing Delta z0=\(z0)%, z1=\(z1)% (FAN3=\(Int(tel.fans["FAN3"] ?? 0)) FANB=\(Int(tel.fans["FANB"] ?? 0))) for 10s...")
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                }
            } catch {
                log("Delta preview error: \(error.localizedDescription)")
            }
            await self.restorePausedHosts()
            log("Delta preview finished — gpufand restored")
        }
    }

    func applyWinner(_ cand: ChordCandidate) {
        let hosts = selectedCpuHosts()
        guard !hosts.isEmpty else { return }
        let aFp = alphaFingerprint ?? defaultAlphaFingerprint()
        let bFp = betaFingerprint ?? defaultBetaFingerprint()
        let curves = AcousticOptimizer.synthesizeScalingCurves(
            alpha: aFp,
            beta: bFp,
            staticBgHz: currentStaticBackgroundHz(),
            liveWinner: cand,
            currentAlphaTctl: alphaState.tctl,
            currentBetaTctl: betaState.tctl
        )
        self.synthesizedCurves = curves
        applySynthesizedCurves(curves, hosts: hosts)
    }

    func applyCoolAlphaCurve() {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Preparing cooler α (<85°C) curve..."
            defer { isBusy = false; busyLabel = "" }

            var hasSudo = await fleet.checkSudo("alpha")
            if !hasSudo {
                busyLabel = "Approve Duo push for Alpha (<85°C curve)..."
                log("Requesting Duo push for alpha to apply cooler <85°C curve — approve on phone...")
                let res = await fleet.unlockDuo30m("alpha")
                hasSudo = res.ok
                guard hasSudo else {
                    log("Cool α aborted — Duo unlock failed: \(res.message)")
                    return
                }
                log("alpha Duo UNLOCKED (30m)")
            }

            let curves = synthesizedCurves
            let coolCurve = "55:44,70:58,76:68,80:78,84:88,87:96,90:100"
            let ratios = curves?.harmonicRatios ?? "0.5 0.6667 0.75 0.8 0.8333 1.25"
            let caseCurve = curves?.caseCurve ?? "58:40,70:60,80:80,86:92,90:100"
            let avoid = curves?.avoidRpmBandsAlpha
            do {
                try await fleet.applyConfig(
                    host: "alpha",
                    rpmTable: alphaFingerprint?.pwmToRpm,
                    harmonicRatios: ratios,
                    cpuCurve: coolCurve,
                    avoidRpmBands: avoid,
                    caseCurve: caseCurve,
                    emergencyC: 90,
                    syncDaemon: true
                )
                await refreshFleet(checkDuo: true, includeDeltaZeta: true)
                log("Applied cooler α (<85°C) curve [\(coolCurve)] emergency=90°C + synced unified daemon")
            } catch {
                log("Cool α apply error: \(error.localizedDescription)")
            }
        }
    }

    func applySynthesizedCurves(_ curves: SynthesizedCurves, hosts customHosts: [String]? = nil) {
        let hosts = customHosts ?? selectedCpuHosts()
        guard !hosts.isEmpty else {
            log("Select Alpha, Beta, or All to apply CPU scaling curves")
            return
        }
        Task {
            isBusy = true
            busyLabel = "Applying synthesized scaling curves..."
            defer { isBusy = false; busyLabel = "" }

            for h in hosts {
                guard await fleet.checkSudo(h) else {
                    log("\(h) Duo LOCKED — unlock \(h.capitalized) 30m first")
                    return
                }
            }

            do {
                if hosts.contains("alpha") {
                    try await fleet.applyConfig(
                        host: "alpha",
                        rpmTable: alphaFingerprint?.pwmToRpm,
                        harmonicRatios: curves.harmonicRatios,
                        cpuCurve: curves.alphaCurve,
                        avoidRpmBands: curves.avoidRpmBandsAlpha,
                        caseCurve: curves.caseCurve,
                        emergencyC: curves.alphaEmergencyC
                    )
                }
                if hosts.contains("beta") {
                    try await fleet.applyConfig(
                        host: "beta",
                        rpmTable: betaFingerprint?.pwmToRpm,
                        harmonicRatios: curves.harmonicRatios,
                        cpuCurve: curves.betaCurve,
                        avoidRpmBands: curves.avoidRpmBandsBeta,
                        caseCurve: curves.caseCurve
                    )
                }
                await refreshFleet(checkDuo: true, includeDeltaZeta: true)
                log("Applied scaling curves: α=\(curves.alphaCurve) | β=\(curves.betaCurve) | ratios=[\(curves.harmonicRatios)]")
            } catch {
                log("Apply error: \(error.localizedDescription)")
            }
        }
    }

    func recomputeDeltaTTCandidates() {
        let tt = deltaState.blackholeRpms
        let fana = deltaState.caseFanRpms["FANA"]
        let fixedZ1 = deltaState.zone1Duty ?? 70
        let ranked = AcousticOptimizer.suggestDeltaTTChords(ttRpms: tt, liveFanaRpm: fana, fixedZ1: fixedZ1, maxCandidates: 8)
        self.deltaTTCandidates = ranked
        if let top = ranked.first {
            let bhTxt = tt.isEmpty ? "idle" : tt.map { "\(Int($0))" }.joined(separator: "/") + " RPM"
            log("Delta↔TT top candidate: Case z0=\(top.z0)% (Noctua z1=\(fixedZ1)% held, TT-diss=\(String(format: "%.0f", top.ttDissonance)), BH=\(bhTxt)) [\(top.intervalSummary)]")
        }
    }

    func runDeltaTTOptimizer() {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Optimizing Delta ↔ TT harmonics..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            if !micActive {
                await startMic()
                if micActive {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo/Duo LOCKED — unlock Delta 30m first")
                return
            }
            _ = await optimizeDeltaTT(autoApply: true)
            await self.restorePausedHosts()
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
        }
    }

    func applyDeltaTTCandidate(_ cand: DeltaTTCandidate) {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Applying Delta z0=\(cand.z0)% / Noctua z1=\(cand.z1)%..."
            defer { isBusy = false; busyLabel = "" }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo/Duo LOCKED — unlock Delta 30m first")
                return
            }
            do {
                try await fleet.applyDeltaBaseline(z0: cand.z0, z1: cand.z1)
                manualDeltaZ0 = Double(cand.z0)
                manualDeltaZ1 = Double(cand.z1)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
                log("Applied Delta ↔ TT setting: Case z0=\(cand.z0)%, Noctua z1=\(cand.z1)% [\(cand.intervalSummary)]")
            } catch {
                log("Delta apply error: \(error.localizedDescription)")
            }
        }
    }

    private func optimizeDeltaTT(autoApply: Bool = true) async -> DeltaTTCandidate? {
        await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        let curZ0 = deltaState.zone0Duty ?? 8
        let curZ1 = deltaState.zone1Duty ?? 70
        let ttRpms = deltaState.blackholeRpms
        let fanaRpm = deltaState.caseFanRpms["FANA"]

        var analytical = AcousticOptimizer.suggestDeltaTTChords(ttRpms: ttRpms, liveFanaRpm: fanaRpm, fixedZ1: curZ1, maxCandidates: 6)
        if !analytical.contains(where: { $0.z0 == curZ0 && $0.z1 == curZ1 }) {
            let curFans = AcousticEngine.estimateDeltaFans(z0: curZ0, z1: curZ1, liveFanaRpm: fanaRpm)
            let curSc = AcousticEngine.computeDeltaTTScore(fans: curFans, ttRpms: ttRpms, z0: curZ0, z1: curZ1, snapshot: nil)
            analytical.insert(DeltaTTCandidate(
                z0: curZ0, z1: curZ1, predictedFans: curFans, ttRpms: ttRpms,
                ttDissonance: curSc.ttDiss, internalDissonance: curSc.internalDiss,
                intervalSummary: curSc.intervalSummary, predictedCost: curSc.cost,
                measuredDba: nil, measuredBeatHz: nil, measuredSwingDb: nil, measuredTTDiss: nil, measuredCost: nil,
                note: "Current baseline"
            ), at: 0)
        }

        do {
            busyLabel = "Pausing delta gpufand..."
            pausedHosts.insert("delta")
            try await fleet.pauseDeltaDaemon()
        } catch {
            log("Delta pause failed: \(error.localizedDescription)")
            _ = pausedHosts.remove("delta")
            return nil
        }

        var audited: [DeltaTTCandidate] = []
        var baselineRow: DeltaTTCandidate? = nil

        for (idx, var cand) in analytical.enumerated() {
            if Task.isCancelled { break }
            busyLabel = "Delta↔TT #\(idx + 1)/\(analytical.count): Case z0=\(cand.z0)% Noctua z1=\(cand.z1)%"
            do {
                let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: cand.z0, z1: cand.z1)
                if let g = tel.gpuC, g >= 84.0 { log("Delta GPU=\(g)°C >= 84°C — stopping Delta↔TT sweep"); break }
                if let c = tel.cpuC, c >= 89.0 { log("Delta CPU=\(c)°C >= 89°C — stopping Delta↔TT sweep"); break }
                if let t = tel.ttC, t >= 87.0 { log("Delta TT=\(t)°C >= 87°C — stopping Delta↔TT sweep"); break }
                if tel.stalled {
                    log("Delta FAN stall detected at z0=\(cand.z0)% — skipping")
                    continue
                }
                let stepTT = tel.bhRpms.isEmpty ? ttRpms : tel.bhRpms
                try? await Task.sleep(nanoseconds: 3_500_000_000)

                var snap: AcousticSnapshot? = nil
                if micActive {
                    let samples = mic.latestSamples(seconds: 3.5)
                    if samples.count >= 48_000 {
                        let engine = self.dsp
                        let aRpm = alphaState.cpuRpm
                        let bRpm = betaState.cpuRpm
                        var hints = buildExtraFanHints(overrideBlackholeRpms: stepTT)
                        for (fanName, rpm) in tel.fans.sorted(by: { $0.key < $1.key }) where rpm > 400 {
                            hints.append(FanRpmHint(label: "Delta \(fanName)", rpm: rpm, blades: [7, 9, 5]))
                        }
                        snap = await Task.detached(priority: .userInitiated) {
                            engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: hints)
                        }.value
                    }
                }

                let liveFans = tel.fans.isEmpty ? cand.predictedFans : tel.fans
                let sc = AcousticEngine.computeDeltaTTScore(fans: liveFans, ttRpms: stepTT, z0: cand.z0, z1: cand.z1, snapshot: snap)
                let updatedCand = DeltaTTCandidate(
                    z0: cand.z0, z1: cand.z1, predictedFans: liveFans, ttRpms: stepTT,
                    ttDissonance: sc.ttDiss, internalDissonance: sc.internalDiss,
                    intervalSummary: sc.intervalSummary, predictedCost: sc.cost,
                    measuredDba: snap != nil ? sc.bandDba : nil,
                    measuredBeatHz: snap?.dominantBeatHz,
                    measuredSwingDb: snap != nil ? sc.matchedSwingDb : nil,
                    measuredTTDiss: sc.ttDiss,
                    measuredCost: sc.cost,
                    note: cand.note
                )
                audited.append(updatedCand)
                if cand.z0 == curZ0 && cand.z1 == curZ1 {
                    baselineRow = updatedCand
                }
                let dbaTxt = snap != nil ? String(format: "%.1f dBA • ", sc.bandDba) : ""
                let swTxt = snap != nil ? String(format: "swing=%.1f dB • ", sc.matchedSwingDb) : ""
                log(String(format: "Delta↔TT %d/%d (z0=%d%% z1=%d%%): %@%@TT-diss=%.0f int=%.0f cost=%.1f [%@]",
                           idx + 1, analytical.count, cand.z0, cand.z1, dbaTxt, swTxt, sc.ttDiss, sc.internalDiss, sc.cost, sc.intervalSummary))
            } catch {
                log("Delta↔TT step \(cand.z0)/\(cand.z1) error: \(error.localizedDescription)")
            }
        }

        await restorePausedHosts()
        guard !audited.isEmpty else { return nil }
        audited.sort { $0.effectiveCost < $1.effectiveCost }
        self.deltaTTCandidates = audited
        self.chordTabIsDeltaTT = true

        guard let win = audited.first else { return nil }
        let baseCost = baselineRow?.effectiveCost ?? (win.effectiveCost + 2.0)
        let baseDiss = (baselineRow?.measuredTTDiss ?? baselineRow?.ttDissonance ?? 0.0) + (baselineRow?.internalDissonance ?? 0.0)
        let winDiss = (win.measuredTTDiss ?? win.ttDissonance) + win.internalDissonance
        let shouldApply = autoApply && ((baseCost - win.effectiveCost >= 1.0) || (baseDiss >= 25.0 && baseDiss - winDiss >= 8.0))
        if shouldApply && !(win.z0 == curZ0 && win.z1 == curZ1) {
            busyLabel = "Applying Delta↔TT winner z0=\(win.z0)% Noctua z1=\(win.z1)%..."
            do {
                try await fleet.applyDeltaBaseline(z0: win.z0, z1: win.z1)
                manualDeltaZ0 = Double(win.z0)
                manualDeltaZ1 = Double(win.z1)
                log(String(format: "Delta↔TT applied: Case z0=%d%% Noctua z1=%d%% (cost %.1f → %.1f, TT-diss %.0f) [%@]",
                           win.z0, win.z1, baseCost, win.effectiveCost, win.measuredTTDiss ?? win.ttDissonance, win.intervalSummary))
            } catch {
                log("Delta apply error: \(error.localizedDescription)")
            }
        } else {
            log(String(format: "Delta baseline z0=%d%% z1=%d%% already optimal (winner z0=%d%% z1=%d%% cost %.1f vs base %.1f)",
                       curZ0, curZ1, win.z0, win.z1, win.effectiveCost, baseCost))
        }
        return win
    }

    func autoTuneOneClick() {
        let hosts = selectedHosts()
        let cpuHosts = selectedCpuHosts()
        let tuneDelta = hosts.contains("delta")
        guard !hosts.isEmpty else {
            log("Switch target off 'Listen Only' before running Auto-Tune")
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Starting Auto-Tune..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }

            if !micActive {
                busyLabel = "Starting microphone & live stream..."
                await startMic()
                guard micActive else {
                    log("Auto-Tune aborted — microphone unavailable")
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }

            let baselineCost = snapshot?.compositeCost
            let baselineBeat = snapshot?.dominantBeatHz

            // Sequential Duo unlock if needed (never concurrent!)
            for h in hosts {
                if Task.isCancelled { return }
                let hasSudo = await fleet.checkSudo(h)
                if !hasSudo {
                    busyLabel = "Approve Duo push on phone for \(h.capitalized)..."
                    log("Requesting Duo push for \(h) (30m) — approve on phone...")
                    let res = await fleet.unlockDuo30m(h)
                    guard res.ok else {
                        log("Auto-Tune aborted — \(h) Duo unlock failed: \(res.message)")
                        return
                    }
                    log("\(h) Duo UNLOCKED (30m)")
                    await refreshFleet(checkDuo: true, includeDeltaZeta: true)
                }
            }

            if !cpuHosts.isEmpty {
                // Fingerprint any uncalibrated selected CPU host
                for h in cpuHosts {
                    if Task.isCancelled { await self.restorePausedHosts(); return }
                    let missing = (h == "alpha" && alphaFingerprint == nil) || (h == "beta" && betaFingerprint == nil)
                    if missing {
                        if let fp = await calibrateSingleHost(h) {
                            if h == "alpha" { self.alphaFingerprint = fp }
                            else { self.betaFingerprint = fp }
                            log("\(h) fingerprinted: \(fp.steps.count) pts, ~\(fp.inferredBladeCount) blades, resonant=\(fp.resonantPwms)")
                        }
                    }
                }

                recomputeCandidatesFromFingerprints()
                let topList = Array(candidates.prefix(5))
                if !topList.isEmpty {
                    var pausedOk = true
                    for h in cpuHosts {
                        do {
                            busyLabel = "Pausing \(h) daemon for audition..."
                            pausedHosts.insert(h)
                            try await fleet.pauseDaemonForControl(h)
                        } catch {
                            log("Auto-Tune pause failed on \(h): \(error.localizedDescription)")
                            pausedOk = false
                            break
                        }
                    }
                    if !pausedOk {
                        await self.restorePausedHosts()
                        return
                    }

                    var updated: [ChordCandidate] = []
                    let aFp = alphaFingerprint ?? defaultAlphaFingerprint()
                    let bFp = betaFingerprint ?? defaultBetaFingerprint()
                    let bgHz = currentStaticBackgroundHz()

                    for (idx, var cand) in topList.enumerated() {
                        if Task.isCancelled { break }
                        busyLabel = "Auditioning #\(idx + 1)/\(topList.count): α \(cand.alphaPwm)% / β \(cand.betaPwm)% [\(cand.ratioLabel)]"

                        if cpuHosts.contains("alpha") {
                            if let tc = await fleet.readTctlOnly("alpha"), tc >= 92.0 {
                                log("Alpha Tctl=\(String(format: "%.1f", tc))°C >= 92°C, skipping \(cand.alphaPwm)%")
                                updated.append(cand)
                                continue
                            }
                            _ = try? await fleet.setCpuPwmAndReadTelemetry("alpha", duty: cand.alphaPwm)
                        }
                        if cpuHosts.contains("beta") {
                            if let tc = await fleet.readTctlOnly("beta"), tc >= 92.0 {
                                log("Beta Tctl=\(String(format: "%.1f", tc))°C >= 92°C, skipping \(cand.betaPwm)%")
                                updated.append(cand)
                                continue
                            }
                            _ = try? await fleet.setCpuPwmAndReadTelemetry("beta", duty: cand.betaPwm)
                        }

                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        let samples = mic.latestSamples(seconds: 3.5)
                        let engine = self.dsp
                        let aEst = cand.alphaEstRpm
                        let bEst = cand.betaEstRpm
                        let extraHints = buildExtraFanHints(alphaRpm: aEst, betaRpm: bEst)
                        let snap = await Task.detached(priority: .userInitiated) {
                            engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aEst, betaRpmHint: bEst, extraFanHints: extraHints)
                        }.value

                        let aBpf = aEst / 60.0 * Double(aFp.inferredBladeCount)
                        let bBpf = bEst / 60.0 * Double(bFp.inferredBladeCount)
                        let ctrl = AcousticEngine.computeControllableScore(snapshot: snap, alphaBpfHz: aBpf, betaBpfHz: bBpf, staticBgHz: bgHz)

                        cand.measuredDba = ctrl.bandDba
                        cand.measuredDissonance = ctrl.diss
                        cand.measuredBeatHz = snap.dominantBeatHz
                        cand.measuredSwingDb = ctrl.nbSwingDb
                        cand.measuredCost = ctrl.cost
                        updated.append(cand)
                        log(String(format: "Auto-Tune %d/%d (%d%%/%d%% %@): αβ=%.1f dBA, αβ-diss=%.1f, swing=%.1f dB, αβ-cost=%.1f",
                                   idx + 1, topList.count, cand.alphaPwm, cand.betaPwm, cand.ratioLabel,
                                   ctrl.bandDba, ctrl.diss, ctrl.nbSwingDb, ctrl.cost))
                    }

                    updated.sort { $0.effectiveCost < $1.effectiveCost }
                    self.candidates = updated
                    if !Task.isCancelled, let win = updated.first {
                        let curves = AcousticOptimizer.synthesizeScalingCurves(
                            alpha: aFp,
                            beta: bFp,
                            staticBgHz: bgHz,
                            liveWinner: win,
                            currentAlphaTctl: alphaState.tctl,
                            currentBetaTctl: betaState.tctl
                        )
                        self.synthesizedCurves = curves
                        busyLabel = "Applying synthesized α+β scaling curves [\(win.ratioLabel)]..."
                        do {
                            if cpuHosts.contains("alpha") {
                                try await fleet.applyConfig(
                                    host: "alpha",
                                    rpmTable: alphaFingerprint?.pwmToRpm,
                                    harmonicRatios: curves.harmonicRatios,
                                    cpuCurve: curves.alphaCurve,
                                    avoidRpmBands: curves.avoidRpmBandsAlpha,
                                    caseCurve: curves.caseCurve,
                                    emergencyC: curves.alphaEmergencyC
                                )
                                pausedHosts.remove("alpha")
                            }
                            if cpuHosts.contains("beta") {
                                try await fleet.applyConfig(
                                    host: "beta",
                                    rpmTable: betaFingerprint?.pwmToRpm,
                                    harmonicRatios: curves.harmonicRatios,
                                    cpuCurve: curves.betaCurve,
                                    avoidRpmBands: curves.avoidRpmBandsBeta,
                                    caseCurve: curves.caseCurve
                                )
                                pausedHosts.remove("beta")
                            }
                            log("Applied scaling α=[\(curves.alphaCurve)] β=[\(curves.betaCurve)] ratios=[\(curves.harmonicRatios)]")
                        } catch {
                            log("Auto-Tune CPU apply error: \(error.localizedDescription)")
                            await self.restorePausedHosts()
                            return
                        }
                    } else {
                        await self.restorePausedHosts()
                    }
                }
            }

            if tuneDelta && !Task.isCancelled {
                _ = await optimizeDeltaTT(autoApply: true)
            }

            await self.restorePausedHosts()
            busyLabel = "Verifying settled fan acoustics (4s)..."
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            let postSamples = mic.latestSamples(seconds: 4.0)
            if postSamples.count >= 48_000 {
                let extraHints = buildExtraFanHints()
                let aRpm = alphaState.cpuRpm
                let bRpm = betaState.cpuRpm
                let engine = self.dsp
                let postSnap = await Task.detached(priority: .userInitiated) {
                    engine.analyze(samples: postSamples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: extraHints)
                }.value
                let beforeStr = baselineCost.map { String(format: "%.1f", $0) } ?? "--"
                let beatBefore = baselineBeat.map { String(format: "%.2f", $0) } ?? "--"
                log(String(format: "Auto-Tune complete! Cost %@ → %.1f | Beat %@ → %.2f Hz | Diss %.0f/100",
                           beforeStr, postSnap.compositeCost, beatBefore, postSnap.dominantBeatHz, postSnap.dissonanceScore))
            }
        }
    }

    func pinBaseline() {
        guard let snap = snapshot else { return }
        baselineSnapshot = snap
        log(String(format: "Pinned A/B baseline: %.1f dBA • swing %.1f dB • diss %.0f", snap.splDba, snap.narrowbandSwingDb, snap.dissonanceScore))
    }

    func clearBaseline() {
        baselineSnapshot = nil
        log("Cleared A/B baseline overlay")
    }

    func soloBand(label: String, lowHz: Double, highHz: Double) {
        if soloingBandLabel == label {
            stopSolo()
            return
        }
        guard micActive else {
            log("Start Mic first to solo an audio band")
            return
        }
        let samples = mic.latestSamples(seconds: 3.0)
        guard samples.count >= 16_000 else { return }
        stopSolo()
        soloingBandLabel = label
        mic.suppressCapture = true
        log(String(format: "Soloing 3s bandpass %.0f–%.0f Hz [%@] (mic muted during playback)...", lowHz, highHz, label))
        bandPlayer.playFiltered(samples: samples, sampleRate: 48_000.0, lowHz: lowHz, highHz: highHz) { [weak self] in
            Task { @MainActor in
                self?.mic.suppressCapture = false
                if self?.soloingBandLabel == label {
                    self?.soloingBandLabel = nil
                }
            }
        }
    }

    func stopSolo() {
        bandPlayer.stop()
        mic.suppressCapture = false
        soloingBandLabel = nil
    }

    func applyManualDeltaSliders() {
        let z0 = Int(round(manualDeltaZ0))
        let z1 = Int(round(manualDeltaZ1))
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Pinning Delta Case z0=\(z0)% / Noctua z1=\(z1)%..."
            defer { isBusy = false; busyLabel = "" }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo LOCKED — unlock Delta first")
                return
            }
            do {
                try await fleet.applyDeltaBaseline(z0: z0, z1: z1, pinManual: true)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
                log("Pinned Delta manually: Case Fans z0=\(z0)%, Noctua CPU z1=\(z1)% (auto-TT paused until Cap/Auto enabled)")
            } catch {
                log("Delta manual apply error: \(error.localizedDescription)")
            }
        }
    }

    func setDeltaQuietCap(maxZ0: Int) {
        let z1Auto = deltaState.z1AutoEnabled ?? true
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Updating Delta 24/7 Case ceiling → \(maxZ0)%..."
            defer { isBusy = false; busyLabel = "" }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo LOCKED")
                return
            }
            do {
                try await fleet.applyDeltaPolicy(z0Max: maxZ0, z1Auto: z1Auto, z1Fixed: z1Auto ? 75 : Int(round(manualDeltaZ1)))
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
                log("Updated Delta 24/7 Case ceiling: 8–\(maxZ0)% (Noctua Auto=\(z1Auto ? "ON" : "OFF"))")
            } catch {
                log("Delta policy error: \(error.localizedDescription)")
            }
        }
    }

    func toggleDeltaNoctuaAuto(_ enabled: Bool) {
        let z0Max = deltaState.z0MaxCap ?? 12
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Setting Delta Noctua z1 Auto → \(enabled ? "75–100%" : "Fixed")..."
            defer { isBusy = false; busyLabel = "" }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo LOCKED")
                return
            }
            do {
                try await fleet.applyDeltaPolicy(z0Max: z0Max, z1Auto: enabled, z1Fixed: enabled ? 75 : Int(round(manualDeltaZ1)))
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
                log("Delta Noctua CPU Auto \(enabled ? "ENABLED (75–100%)" : "FIXED @ \(Int(round(manualDeltaZ1)))%")")
            } catch {
                log("Delta Noctua toggle error: \(error.localizedDescription)")
            }
        }
    }

    func runDeltaWarbleHunter() {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Hunting Delta warble (1% mic sweep)..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            if !micActive {
                await startMic()
                guard micActive else {
                    log("Warble Hunter aborted — microphone unavailable")
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo LOCKED")
                return
            }

            await refreshFleet(checkDuo: false, includeDeltaZeta: true)
            let curZ1 = deltaState.zone1Duty ?? 90
            let z0Grid = [8, 9, 10, 11, 12, 13, 14]
            var z0Rows: [(z0: Int, z1: Int, score: Double, warbleHz: Double, swingDb: Double, splDba: Double, fans: [String: Double], bh: [Double])] = []

            do {
                pausedHosts.insert("delta")
                try await fleet.pauseDeltaDaemon()
            } catch {
                log("Warble Hunter pause failed: \(error.localizedDescription)")
                _ = pausedHosts.remove("delta")
                return
            }

            for (i, z0) in z0Grid.enumerated() {
                if Task.isCancelled { break }
                busyLabel = "Warble Hunter Case \(i + 1)/\(z0Grid.count): z0=\(z0)% (Noctua \(curZ1)%)"
                do {
                    let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: z0, z1: curZ1)
                    if (tel.gpuC ?? 0) >= 84.0 || (tel.cpuC ?? 0) >= 89.0 || (tel.ttC ?? 0) >= 87.0 {
                        log("Thermal guard reached during Warble Hunter — stopping safely")
                        break
                    }
                    if tel.stalled { continue }
                    try? await Task.sleep(nanoseconds: 3_500_000_000)
                    let samples = mic.latestSamples(seconds: 3.5)
                    guard samples.count >= 48_000 else { continue }
                    let engine = self.dsp
                    let aRpm = alphaState.cpuRpm
                    let bRpm = betaState.cpuRpm
                    let stepTT = tel.bhRpms.isEmpty ? deltaState.blackholeRpms : tel.bhRpms
                    var hints = buildExtraFanHints(overrideBlackholeRpms: stepTT)
                    for (fn, rpm) in tel.fans.sorted(by: { $0.key < $1.key }) where rpm > 400 {
                        hints.append(FanRpmHint(label: "Delta \(fn)", rpm: rpm, blades: [7, 9, 5]))
                    }
                    let snap = await Task.detached(priority: .userInitiated) {
                        engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: hints)
                    }.value
                    let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap)
                    z0Rows.append((z0, curZ1, wh.score, wh.maxWarbleHz, wh.maxWarbleSwing, snap.splDba, tel.fans, stepTT))
                    log(String(format: "Hunter z0=%2d%%: score=%.1f | warble=%.2fHz swing=%.1fdB [%@] | %.1f dBA",
                               z0, wh.score, wh.maxWarbleHz, wh.maxWarbleSwing, wh.maxWarbleBand, snap.splDba))
                } catch {
                    log("Hunter z0=\(z0)% error: \(error.localizedDescription)")
                }
            }

            let bestZ0 = z0Rows.min(by: { $0.score < $1.score })?.z0 ?? 10
            let z1Grid = [80, 85, 90, 95, 100]
            var z1Rows: [(z0: Int, z1: Int, score: Double, warbleHz: Double, swingDb: Double, splDba: Double)] = []
            for (i, z1) in z1Grid.enumerated() {
                if Task.isCancelled { break }
                busyLabel = "Warble Hunter Noctua \(i + 1)/\(z1Grid.count): z0=\(bestZ0)% z1=\(z1)%"
                do {
                    let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: bestZ0, z1: z1)
                    if (tel.gpuC ?? 0) >= 84.0 || (tel.cpuC ?? 0) >= 89.0 || (tel.ttC ?? 0) >= 87.0 { break }
                    if tel.stalled { continue }
                    try? await Task.sleep(nanoseconds: 2_800_000_000)
                    let samples = mic.latestSamples(seconds: 3.0)
                    guard samples.count >= 48_000 else { continue }
                    let engine = self.dsp
                    let aRpm = alphaState.cpuRpm
                    let bRpm = betaState.cpuRpm
                    let stepTT = tel.bhRpms.isEmpty ? deltaState.blackholeRpms : tel.bhRpms
                    var hints = buildExtraFanHints(overrideBlackholeRpms: stepTT)
                    for (fn, rpm) in tel.fans.sorted(by: { $0.key < $1.key }) where rpm > 400 {
                        hints.append(FanRpmHint(label: "Delta \(fn)", rpm: rpm, blades: [7, 9, 5]))
                    }
                    let snap = await Task.detached(priority: .userInitiated) {
                        engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: hints)
                    }.value
                    let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap)
                    z1Rows.append((bestZ0, z1, wh.score, wh.maxWarbleHz, wh.maxWarbleSwing, snap.splDba))
                    log(String(format: "Hunter Noctua z1=%3d%%: score=%.1f | warble=%.2fHz swing=%.1fdB | %.1f dBA",
                               z1, wh.score, wh.maxWarbleHz, wh.maxWarbleSwing, snap.splDba))
                } catch {
                    log("Hunter z1=\(z1)% error: \(error.localizedDescription)")
                }
            }

            if !z0Rows.isEmpty && !Task.isCancelled {
                let minZ0Score = z0Rows.map { $0.score }.min() ?? 0.0
                var z0PenMap: [String: Double] = ["15": 20.0, "16": 22.0, "20": 26.0, "22": 30.0]
                for r in z0Rows {
                    let excess = max(0.0, (r.score - minZ0Score) * 1.4)
                    z0PenMap["\(r.z0)"] = (min(35.0, excess) * 10.0).rounded() / 10.0
                }
                var z1PenMap: [String: Double] = ["75": 8.0]
                let minZ1Score = z1Rows.map { $0.score }.min() ?? 0.0
                for r in z1Rows {
                    let excess = max(0.0, (r.score - minZ1Score) * 1.2)
                    z1PenMap["\(r.z1)"] = (min(25.0, excess) * 10.0).rounded() / 10.0
                }
                let profileObj: [String: Any] = [
                    "schema": "gpufand-acoustic-profile/v1",
                    "source": "fansymphony-warble-hunter-v1",
                    "ts": Date().timeIntervalSince1970,
                    "best_z0": bestZ0,
                    "best_z1": z1Rows.min(by: { $0.score < $1.score })?.z1 ?? curZ1,
                    "z0_penalty": z0PenMap,
                    "z1_penalty": z1PenMap
                ]
                if let pData = try? JSONSerialization.data(withJSONObject: profileObj, options: [.prettyPrinted, .sortedKeys]) {
                    do {
                        try await fleet.uploadDeltaAcousticProfile(jsonData: pData)
                        let z0Cap = max(12, min(14, bestZ0 + 1))
                        try await fleet.applyDeltaPolicy(z0Max: z0Cap, z1Auto: true, z1Fixed: 75)
                        pausedHosts.remove("delta")
                        let bestZ1Val = z1Rows.min(by: { $0.score < $1.score })?.z1 ?? curZ1
                        self.warbleHunterResults = (z0Rows.map { ($0.z0, $0.z1, $0.score, $0.warbleHz, $0.swingDb, $0.splDba) } + z1Rows)
                            .sorted { $0.score < $1.score }
                        log("Warble Hunter saved 24/7 profile to delta (/etc/gpufand/acoustic_profile.json): Best Case z0=\(bestZ0)% (cap \(z0Cap)%), Noctua z1=\(bestZ1Val)%")
                    } catch {
                        log("Failed saving room profile: \(error.localizedDescription)")
                    }
                }
            }
            await restorePausedHosts()
            await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        }
    }

    // MARK: - Universal Network Discovery & Calibration

    private func persistDiscoveryState() {
        var st = NetworkDiscoveryService.SavedDiscoveryState()
        st.devices = discoveredDevices
        st.customRoutes = customRoutes
        st.savedRoles = savedDeviceRoles
        NetworkDiscoveryService.saveState(st)
    }

    func setDeviceRole(deviceId: String, role: NodeAcousticRole) {
        guard let idx = discoveredDevices.firstIndex(where: { $0.id == deviceId }) else { return }
        if discoveredDevices[idx].isReadOnlyLocked { return }
        discoveredDevices[idx].role = role
        savedDeviceRoles[deviceId] = role
        persistDiscoveryState()
    }

    func toggleReadOnlyLock(deviceId: String) {
        guard let idx = discoveredDevices.firstIndex(where: { $0.id == deviceId }) else { return }
        discoveredDevices[idx].readOnlyLocked.toggle()
        if discoveredDevices[idx].readOnlyLocked {
            discoveredDevices[idx].role = .acousticPeer
            savedDeviceRoles[deviceId] = .acousticPeer
        }
        persistDiscoveryState()
    }

    func runNetworkDiscovery(gatewayHost: String, probeAfter: Bool) async {
        guard !discoveryBusy else { return }
        discoveryBusy = true
        discoveryStatus = "Scanning Tailscale, ~/.ssh/config & LAN routes..."
        let gwTrim = gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let gateways = gwTrim.isEmpty ? [] : [gwTrim]
        let found = await NetworkDiscoveryService.discoverAll(
            includeGatewayHopsFrom: gateways,
            customRoutes: customRoutes,
            savedRoles: savedDeviceRoles
        )
        discoveredDevices = found
        discoveryStatus = "Discovered \(found.count) device(s)"
        log("Autodiscovered \(found.count) network device(s)")
        persistDiscoveryState()
        discoveryBusy = false
        if probeAfter {
            await probeAllDiscoveredDevices()
        }
    }

    func probeAllDiscoveredDevices() async {
        guard !discoveryBusy else { return }
        discoveryBusy = true
        let candidates = discoveredDevices.filter { $0.online && $0.role != .ignored }
        discoveryStatus = "Probing \(candidates.count) reachable node(s)..."
        for dev in candidates {
            let updated = await NetworkDiscoveryService.probeDeviceReadOnly(dev)
            if let idx = discoveredDevices.firstIndex(where: { $0.id == updated.id }) {
                var merged = updated
                if let saved = savedDeviceRoles[merged.id], !merged.isReadOnlyLocked {
                    merged.role = saved
                }
                discoveredDevices[idx] = merged
            }
        }
        let okCount = discoveredDevices.filter { $0.reachable == true }.count
        discoveryStatus = "Probed \(candidates.count) host(s): \(okCount) reachable"
        log("Hardware autodetect complete: \(okCount)/\(candidates.count) reachable")
        persistDiscoveryState()
        discoveryBusy = false
    }

    func probeSingleDevice(deviceId: String) async {
        guard !discoveryBusy, let dev = discoveredDevices.first(where: { $0.id == deviceId }) else { return }
        discoveryBusy = true
        discoveryStatus = "Probing \(dev.displayName)..."
        let updated = await NetworkDiscoveryService.probeDeviceReadOnly(dev)
        if let idx = discoveredDevices.firstIndex(where: { $0.id == updated.id }) {
            discoveredDevices[idx] = updated
        }
        discoveryStatus = updated.controlSummary
        log("Probe \(updated.displayName): \(updated.controlSummary)")
        persistDiscoveryState()
        discoveryBusy = false
    }

    func addCustomRouteAndProbe(_ entry: CustomRouteEntry, gatewayHost: String = "") async {
        if !customRoutes.contains(entry) {
            customRoutes.append(entry)
            persistDiscoveryState()
        }
        await runNetworkDiscovery(gatewayHost: gatewayHost, probeAfter: true)
    }

    func calibrateDevice(deviceId: String) async {
        guard !discoveryBusy, let dev = discoveredDevices.first(where: { $0.id == deviceId }) else { return }
        discoveryBusy = true
        discoveryStatus = "Calibrating \(dev.displayName)..."
        do {
            let prof = try await NetworkDiscoveryService.calibrateHwmonNode(dev) { msg in
                self.discoveryStatus = msg
                self.log(msg)
            }
            calibrationProfiles[dev.id] = prof
        } catch {
            discoveryStatus = error.localizedDescription
            log("Calibration error (\(dev.displayName)): \(error.localizedDescription)")
        }
        discoveryBusy = false
    }
}

final class FanSymphonyAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: FanSymphonyModel?
    func applicationWillTerminate(_ notification: Notification) {
        if let m = model {
            m.stopSolo()
            m.rawStreamer.stop()
            m.mic.stop()
            let sem = DispatchSemaphore(value: 0)
            Task {
                await m.restorePausedHosts()
                await m.fleet.ssh.closeControlMaster()
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 3.0)
        }
    }
}

@main
struct FanSymphonyApp: App {
    @NSApplicationDelegateAdaptor(FanSymphonyAppDelegate.self) var appDelegate
    @StateObject private var model = FanSymphonyModel()

    var body: some Scene {
        WindowGroup("FanSymphony — Harmonic Server Fan Tuner") {
            ContentView(model: model)
                .frame(minWidth: 1180, minHeight: 780)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.model = model
                    model.startup()
                }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: FanSymphonyModel

    var body: some View {
        VStack(spacing: 12) {
            topToolbar
            kpiStrip
            HStack(spacing: 12) {
                leftChartsColumn
                rightControlColumn
                    .frame(width: 430)
            }
            footerStatusBar
        }
        .padding(14)
        .background(Color(red: 0.07, green: 0.08, blue: 0.10))
        .sheet(isPresented: $model.showDevicesSheet) {
            DeviceDiscoverySheet(model: model)
        }
    }

    private var topToolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .font(.title2)
                    .foregroundColor(.cyan)
                VStack(alignment: .leading, spacing: 1) {
                    Text("FanSymphony v1.0").font(.headline).bold()
                    Text("Harmonic Acoustic Server Fan Coordinator").font(.caption).foregroundColor(.secondary)
                }
            }

            Button {
                model.showDevicesSheet = true
            } label: {
                Label("Devices & Calibrate (\(model.discoveredDevices.filter { $0.reachable == true }.count))", systemImage: "network")
            }
            .buttonStyle(.bordered)

            Picker("Target", selection: $model.target) {
                ForEach(TargetSelection.allCases) { sel in
                    Text(sel.rawValue).tag(sel)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 155)
            .onChange(of: model.target) { _, newTarget in
                if newTarget == .deltaTT || newTarget == .delta {
                    model.chordTabIsDeltaTT = true
                    model.recomputeDeltaTTCandidates()
                } else if newTarget == .both || newTarget == .alpha || newTarget == .beta {
                    model.chordTabIsDeltaTT = false
                }
            }

            Spacer()

            Toggle(isOn: $model.streamToAlpha) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.rawStreamConnected ? Color.green : (model.streamToAlpha && model.sshConnected ? Color.yellow : Color.gray))
                        .frame(width: 8, height: 8)
                    Text(model.rawStreamConnected
                         ? String(format: "LIVE PCM (%.1f MB)", Double(model.rawBytesSent) / 1_048_576.0)
                         : "Stream → Alpha")
                        .font(.subheadline)
                }
            }
            .toggleStyle(.switch)
            .onChange(of: model.streamToAlpha) { _, newVal in
                model.updateStreamingToggle(newVal)
            }

            Button(action: {
                Task {
                    if model.micActive { model.stopMic() } else { await model.startMic() }
                }
            }) {
                Label(model.micActive ? "Stop Recording" : "Record & Stream Live",
                      systemImage: model.micActive ? "stop.circle.fill" : "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(model.micActive ? .red : .teal)
        }
        .padding(10)
        .background(Color(white: 0.12))
        .cornerRadius(10)
    }

    private var kpiStrip: some View {
        let s = model.snapshot
        return HStack(spacing: 10) {
            kpiCard(
                title: "A-WEIGHTED SPL",
                value: s.map { String(format: "%.1f dBA", $0.splDba) } ?? "-- dBA",
                sub: s.map { String(format: "RMS %.4f  •  %.1fs win", $0.rmsLinear, $0.durationSec) } ?? "Waiting for mic",
                accent: .cyan
            )
            kpiCard(
                title: "DOMINANT BEAT / FLOP",
                value: s.map { String(format: "%.2f Hz", $0.dominantBeatHz) } ?? "-- Hz",
                sub: s.map { String(format: "T=%.2fs • Swing %.1f dB • Mod %.0f%%", $0.dominantBeatPeriodSec, max($0.beatSwingDb, $0.narrowbandSwingDb), $0.dominantBeatDepthPct) } ?? "--",
                accent: (s?.dominantBeatHz ?? 0) > 0.5 && (s?.narrowbandSwingDb ?? 0) > 6.0 ? .orange : .green
            )
            kpiCard(
                title: "DISSONANCE & INTERVAL",
                value: s.map { String(format: "%.0f / 100", $0.dissonanceScore) } ?? "--",
                sub: s?.intervalLabel ?? "--",
                accent: (s?.dissonanceScore ?? 0) > 45 ? .red : ((s?.dissonanceScore ?? 0) > 25 ? .yellow : .green)
            )
            kpiCard(
                title: "COMPOSITE COST",
                value: s.map { String(format: "%.1f", $0.compositeCost) } ?? "--",
                sub: model.lastStreamTime.map { "Synced \($0.formatted(date: .omitted, time: .standard))" } ?? (model.sshConnected ? "SSH Ready" : "Offline"),
                accent: .purple
            )
        }
    }

    private func kpiCard(title: String, value: String, sub: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundColor(.secondary)
            Text(value).font(.title2).bold().foregroundColor(accent)
            Text(sub).font(.caption2).foregroundColor(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(white: 0.12))
        .cornerRadius(10)
    }

    private var leftChartsColumn: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Live Acoustic Spectrum & Waterfall")
                        .font(.subheadline).bold()
                    Picker("View", selection: $model.spectrumViewMode) {
                        Text("Spectrum").tag(0)
                        Text("Waterfall").tag(1)
                        Text("Split").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)

                    if let base = model.baselineSnapshot, let cur = model.snapshot {
                        let dSpl = cur.splDba - base.splDba
                        let dSw = cur.narrowbandSwingDb - base.narrowbandSwingDb
                        Text(String(format: "Δ %.1f dBA • Δswing %.1f dB", dSpl, dSw))
                            .font(.system(size: 10, design: .monospaced).bold())
                            .foregroundColor(dSpl <= 0 && dSw <= 0 ? .green : .orange)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background((dSpl <= 0 && dSw <= 0 ? Color.green : Color.orange).opacity(0.15))
                            .cornerRadius(4)
                        Button("Clear A/B") { model.clearBaseline() }
                            .buttonStyle(.bordered).controlSize(.mini)
                    } else {
                        Button("Pin A/B") { model.pinBaseline() }
                            .buttonStyle(.bordered).controlSize(.mini)
                            .disabled(model.snapshot == nil)
                    }
                    Spacer()
                    if let pk = model.snapshot?.topPeaks.first {
                        Text(String(format: "%.1f Hz (%@) [%@]", pk.freqHz, AcousticEngine.musicalNote(forHz: pk.freqHz), pk.sourceHint))
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.18))
                            .cornerRadius(4)
                            .lineLimit(1)
                    }
                }
                let guides = currentFanGuides()
                if model.spectrumViewMode == 0 {
                    SpectrumCanvas(snapshot: model.snapshot, baseline: model.baselineSnapshot, fanGuides: guides)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.spectrumViewMode == 1 {
                    WaterfallCanvas(rows: model.waterfallHistory, binsHz: model.snapshot?.spectrumBinsHz ?? [], fanGuides: guides)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 4) {
                        SpectrumCanvas(snapshot: model.snapshot, baseline: model.baselineSnapshot, fanGuides: guides)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        WaterfallCanvas(rows: model.waterfallHistory, binsHz: model.snapshot?.spectrumBinsHz ?? [], fanGuides: guides)
                            .frame(height: 120)
                    }
                }
            }
            .padding(10)
            .background(Color(white: 0.11))
            .cornerRadius(10)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("BeatMode", selection: $model.beatViewMode) {
                            Text("5-Band Warble Radar").tag(0)
                            Text("Beat Graph").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                        Spacer()
                        if model.soloingBandLabel != nil {
                            Button("Stop Solo") { model.stopSolo() }
                                .buttonStyle(.borderedProminent).tint(.red).controlSize(.mini)
                        }
                    }
                    if model.beatViewMode == 0 {
                        ScrollView {
                            VStack(spacing: 5) {
                                ForEach(model.snapshot?.warbleBands ?? []) { wb in
                                    let hotColor: Color = wb.swingDb >= 10.0 ? .red : (wb.swingDb >= 5.5 ? .orange : .green)
                                    let isSolo = (model.soloingBandLabel == wb.label)
                                    HStack(spacing: 6) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(wb.label).font(.caption2).bold().lineLimit(1)
                                            Text(String(format: "%.2f Hz • mod %.0f%% • %.0f Hz (%@)", wb.warbleHz, wb.modDepthPct, wb.carrierHz, AcousticEngine.musicalNote(forHz: wb.carrierHz)))
                                                .font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Text(String(format: "%.1fdB", wb.swingDb))
                                            .font(.system(size: 10.5, design: .monospaced).bold())
                                            .foregroundColor(hotColor)
                                        Button(isSolo ? "■" : "🔊") {
                                            model.soloBand(label: wb.label, lowHz: wb.lowHz, highHz: wb.highHz)
                                        }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .tint(isSolo ? .red : .cyan)
                                        .disabled(!model.micActive)
                                    }
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(hotColor.opacity(0.11))
                                    .cornerRadius(6)
                                }
                            }
                        }
                    } else {
                        BeatCanvas(snapshot: model.snapshot)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(10)
                .background(Color(white: 0.11))
                .cornerRadius(10)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Top Acoustic Tones & Musical Notes")
                        .font(.subheadline).bold()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.snapshot?.topPeaks.prefix(8) ?? []) { pk in
                                let note = AcousticEngine.musicalNote(forHz: pk.freqHz)
                                let soloKey = String(format: "%.0fHz", pk.freqHz)
                                let isSolo = (model.soloingBandLabel == soloKey)
                                HStack(spacing: 5) {
                                    Text(String(format: "%5.0fHz", pk.freqHz))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundColor(.cyan)
                                        .fixedSize(horizontal: true, vertical: false)
                                    Text(note)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundColor(.mint)
                                        .frame(width: 58, alignment: .leading)
                                    Text(String(format: "%4.0fdBA", pk.levelDba))
                                        .font(.system(size: 10, design: .monospaced))
                                        .fixedSize(horizontal: true, vertical: false)
                                    Spacer(minLength: 2)
                                    Text(pk.sourceHint)
                                        .font(.caption2)
                                        .foregroundColor(pk.sourceHint.hasPrefix("Delta") ? .orange : (pk.sourceHint.hasPrefix("Zeta") ? .purple : .secondary))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(width: 84, alignment: .trailing)
                                    Button(isSolo ? "■" : "🔊") {
                                        model.soloBand(label: soloKey, lowHz: max(40.0, pk.freqHz - 22.0), highHz: min(2800.0, pk.freqHz + 22.0))
                                    }
                                    .buttonStyle(.bordered).controlSize(.mini)
                                    .tint(isSolo ? .red : .secondary)
                                    .disabled(!model.micActive)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color(white: 0.11))
                .cornerRadius(10)
            }
            .frame(height: 235)
        }
    }

    private func currentFanGuides() -> [(hz: Double, label: String, color: Color)] {
        var out: [(Double, String, Color)] = []
        if let rA = model.alphaState.cpuRpm, rA > 500 {
            out.append((rA * 7.0 / 60.0, "αCPU", .cyan))
        }
        if let rB = model.betaState.cpuRpm, rB > 500 {
            out.append((rB * 7.0 / 60.0, "βCPU", .green))
        }
        if let f3 = model.deltaState.caseFanRpms["FAN3"], f3 > 400 {
            out.append((f3 * 7.0 / 60.0, "ΔF3", .orange))
        }
        if let fb = model.deltaState.caseFanRpms["FANB"], fb > 400 {
            out.append((fb * 7.0 / 60.0, "ΔNoctua", .mint))
        }
        for (idx, bh) in model.deltaState.blackholeRpms.enumerated() where bh > 400 {
            out.append((bh * 11.0 / 60.0, "BH\(idx)", .purple))
        }
        return out
    }

    private var rightControlColumn: some View {
        VStack(spacing: 10) {
            // Fleet live telemetry + Duo controls
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Fleet Fans & Duo Sudo").font(.subheadline).bold()
                    Spacer()
                    Button("Lock All Duo") { model.lockAllDuo() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(model.isBusy)
                }
                HStack(spacing: 8) {
                    nodeCard(title: "Alpha", st: model.alphaState, hostKey: "alpha")
                    nodeCard(title: "Beta", st: model.betaState, hostKey: "beta")
                }
                HStack(spacing: 8) {
                    deltaControlCard(model.deltaState)
                    zetaReadOnlyBadge(model.zetaState)
                }
            }
            .padding(10)
            .background(Color(white: 0.12))
            .cornerRadius(10)

            // 1-click Auto-Tune + Collapsible Advanced Controls
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Automatic Acoustic Tuning").font(.subheadline).bold()
                    Spacer()
                    Text("48 kHz + 4-Host Match")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if !model.dominantSourceBanner.isEmpty {
                    Text(model.dominantSourceBanner)
                        .font(.caption2)
                        .foregroundColor(model.dominantSourceBanner.contains("Delta") ? .orange : .cyan)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((model.dominantSourceBanner.contains("Delta") ? Color.orange : Color.cyan).opacity(0.14))
                        .cornerRadius(6)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    let isDeltaOnly = (model.target == .deltaTT || model.target == .delta)
                    Button(action: { model.autoTuneOneClick() }) {
                        Label(isDeltaOnly ? "✨ Optimize Delta ↔ TT" : "✨ Auto-Tune Fans",
                              systemImage: "wand.and.stars")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(isDeltaOnly ? .orange : .mint)
                    .disabled(model.isBusy || model.target == .listenOnly)

                    if model.target == .all && !model.isBusy {
                        Button("Delta ↔ TT") { model.runDeltaTTOptimizer() }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.large)
                    }

                    if model.isBusy {
                        Button("Abort & Restore") { model.cancelActiveOperation() }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.large)
                    }
                }

                if !model.isBusy {
                    Button(action: { model.runDeltaWarbleHunter() }) {
                        Label("🎯 Hunt Delta Warble (1% Mic Sweep → Save 24/7)", systemImage: "scope")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.yellow)
                    .controlSize(.small)
                }

                DisclosureGroup("Advanced & Manual Controls", isExpanded: $model.showAdvanced) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            let calTitle: String = {
                                switch model.target {
                                case .deltaTT, .delta: return "1. Calibrate Delta"
                                case .both: return "1. Calibrate α+β"
                                case .alpha: return "1. Calibrate Alpha"
                                case .beta: return "1. Calibrate Beta"
                                default: return "1. Calibrate All"
                                }
                            }()
                            Button(action: { model.autoCalibrate() }) {
                                Label(calTitle, systemImage: "tuningfork")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(model.isBusy || (!model.micActive && model.target != .deltaTT && model.target != .delta) || model.target == .listenOnly)

                            Button(action: { model.optimizeLive() }) {
                                Label("2. Minimize Sound", systemImage: "sparkles")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(model.isBusy || !model.micActive || model.target == .listenOnly)
                        }
                        HStack(spacing: 6) {
                            Button("Compute Analytical Top-6") { model.recomputeCandidatesFromFingerprints() }
                                .buttonStyle(.bordered).controlSize(.small)
                            Spacer()
                            Button(action: { model.sendSnapshot10s() }) {
                                Label("Send 10s WAV", systemImage: "paperplane.fill")
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(!model.micActive || model.isBusy)
                        }

                        VStack(spacing: 4) {
                            HStack {
                                Text("Audition Alpha: \(Int(model.manualAlphaPwm))%").font(.caption2).frame(width: 118, alignment: .leading)
                                Slider(value: $model.manualAlphaPwm, in: 55...95, step: 1)
                            }
                            HStack {
                                Text("Audition Beta: \(Int(model.manualBetaPwm))%").font(.caption2).frame(width: 118, alignment: .leading)
                                Slider(value: $model.manualBetaPwm, in: 52...95, step: 1)
                                Button("Preview 10s") {
                                    model.previewChord(alphaPwm: Int(model.manualAlphaPwm), betaPwm: Int(model.manualBetaPwm))
                                }
                                .buttonStyle(.bordered).controlSize(.mini)
                                .disabled(model.isBusy || model.target == .listenOnly)
                            }
                            HStack {
                                Text("Case Fans (z0): \(Int(model.manualDeltaZ0))%").font(.caption2).frame(width: 112, alignment: .leading)
                                Slider(value: $model.manualDeltaZ0, in: 8...65, step: 1)
                            }
                            HStack {
                                Text("Noctua CPU (z1): \(Int(model.manualDeltaZ1))%").font(.caption2).frame(width: 112, alignment: .leading)
                                Slider(value: $model.manualDeltaZ1, in: 35...100, step: 1)
                                Button("Preview δ 10s") {
                                    model.previewDelta(z0: Int(model.manualDeltaZ0), z1: Int(model.manualDeltaZ1))
                                }
                                .buttonStyle(.bordered).controlSize(.mini)
                                .disabled(model.isBusy)
                                Button("Apply δ") {
                                    model.applyManualDeltaSliders()
                                }
                                .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)
                                .disabled(model.isBusy)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
            }
            .padding(10)
            .background(Color(white: 0.12))
            .cornerRadius(10)

            // Ranked candidate chords + Synthesized 7-rung scaling curves OR Delta ↔ TT Harmonic Chords
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Picker("Mode", selection: $model.chordTabIsDeltaTT) {
                        Text("α+β Chords").tag(false)
                        Text("Delta ↔ TT").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)

                    Spacer()
                    if model.chordTabIsDeltaTT {
                        Button("Recompute") { model.recomputeDeltaTTCandidates() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(model.isBusy)
                        if let bestD = model.deltaTTCandidates.first {
                            Button("Apply \(bestD.z0)/\(bestD.z1)") {
                                model.applyDeltaTTCandidate(bestD)
                            }
                            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                            .disabled(model.isBusy)
                        }
                    } else if let best = model.candidates.first {
                        Button("Apply Winner (\(best.alphaPwm)/\(best.betaPwm))") {
                            model.applyWinner(best)
                        }
                        .buttonStyle(.borderedProminent).tint(.green).controlSize(.small)
                        .disabled(model.isBusy || model.target == .listenOnly || model.target == .delta || model.target == .deltaTT)
                    }
                }
                if model.chordTabIsDeltaTT {
                    if let st = model.liveDeltaTTStatus {
                        HStack {
                            Text("Live TT-Diss: \(Int(round(st.ttDiss))) • Case: \(Int(round(st.internalDiss)))")
                                .font(.caption2).bold()
                                .foregroundColor(st.ttDiss >= 20 ? .orange : .green)
                            Spacer()
                            Text(st.summary)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(.secondary).lineLimit(1)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(Color.orange.opacity(0.10))
                        .cornerRadius(6)
                    }
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(model.deltaTTCandidates) { dc in
                                let f2 = dc.predictedFans["FAN2"].map { "\(Int(round($0)))" } ?? "--"
                                let f3 = dc.predictedFans["FAN3"].map { "\(Int(round($0)))" } ?? "--"
                                let f5 = dc.predictedFans["FAN5"].map { "\(Int(round($0)))" } ?? "--"
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Case/Rear z0=\(dc.z0)%")
                                            .font(.caption).bold()
                                        if let dba = dc.measuredDba, let cost = dc.measuredCost {
                                            Text(String(format: "LIVE %.1f dBA • TT-diss %.0f • cost %.1f • %@", dba, dc.measuredTTDiss ?? dc.ttDissonance, cost, dc.intervalSummary))
                                                .font(.caption2).foregroundColor(.green).lineLimit(1)
                                        } else {
                                            Text("F2/3/5:\(f2)/\(f3)/\(f5) • TT-diss \(Int(round(dc.ttDissonance))) • \(dc.intervalSummary)")
                                                .font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Button("Try") { model.previewDelta(z0: dc.z0, z1: dc.z1) }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .disabled(model.isBusy)
                                    Button("Apply") { model.applyDeltaTTCandidate(dc) }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .disabled(model.isBusy)
                                }
                                .padding(6)
                                .background(Color(white: 0.16))
                                .cornerRadius(6)
                            }
                        }
                    }
                } else {
                    if let curves = model.synthesizedCurves {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("Synthesized Scaling Curves (55→94°C)").font(.caption2).bold().foregroundColor(.cyan)
                                Spacer()
                                Button("Apply Curves") { model.applySynthesizedCurves(curves) }
                                    .buttonStyle(.bordered).controlSize(.mini)
                                    .disabled(model.isBusy || model.target == .listenOnly || model.target == .delta || model.target == .deltaTT)
                            }
                            Text("α: \(curves.alphaCurve)")
                                .font(.system(size: 9.5, design: .monospaced)).lineLimit(1)
                            Text("β: \(curves.betaCurve)")
                                .font(.system(size: 9.5, design: .monospaced)).lineLimit(1)
                            let staticTxt = curves.avoidedStaticHz.isEmpty
                                ? "none"
                                : curves.avoidedStaticHz.prefix(5).map { "\(Int($0))Hz" }.joined(separator: ",")
                            Text("Ratios [\(curves.harmonicRatios)] • Static floor: \(staticTxt)")
                                .font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                            let avoidAlphaTxt = curves.avoidRpmBandsAlpha.isEmpty ? "none" : curves.avoidRpmBandsAlpha
                            Text("Avoid RPM (α): \(avoidAlphaTxt) • Case: \(curves.caseCurve)")
                                .font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                        }
                        .padding(6)
                        .background(Color.cyan.opacity(0.10))
                        .cornerRadius(6)
                    }
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(model.candidates) { c in
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("α \(c.alphaPwm)% / β \(c.betaPwm)% [\(c.ratioLabel)]")
                                            .font(.caption).bold()
                                        if let d = c.measuredDba, let b = c.measuredBeatHz, let diss = c.measuredDissonance {
                                            Text(String(format: "LIVE %.1f dBA • beat %.1f Hz • diss %.0f", d, b, diss))
                                                .font(.caption2).foregroundColor(.green)
                                        } else {
                                            Text(String(format: "Est %.0f/%.0f RPM • pred cost %.1f", c.alphaEstRpm, c.betaEstRpm, c.predictedCost))
                                                .font(.caption2).foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button("Try") { model.previewChord(alphaPwm: c.alphaPwm, betaPwm: c.betaPwm) }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .disabled(model.isBusy || model.target == .listenOnly)
                                    Button("Apply") { model.applyWinner(c) }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .disabled(model.isBusy || model.target == .listenOnly)
                                }
                                .padding(6)
                                .background(Color(white: 0.16))
                                .cornerRadius(6)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .background(Color(white: 0.12))
            .cornerRadius(10)

            // Log tail
            VStack(alignment: .leading, spacing: 4) {
                Text("Activity Log").font(.caption).bold().foregroundColor(.secondary)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(model.logs.enumerated()), id: \.offset) { idx, line in
                                Text(line)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.gray)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(idx)
                            }
                        }
                    }
                    .onChange(of: model.logs.count) { _, newCount in
                        if newCount > 0 { proxy.scrollTo(newCount - 1, anchor: .bottom) }
                    }
                }
            }
            .frame(height: 120)
            .padding(8)
            .background(Color(white: 0.09))
            .cornerRadius(8)
        }
    }

    private func deltaControlCard(_ d: DeltaLiveState) -> some View {
        let z0Str = d.zone0Duty.map { "\($0)%" } ?? "--"
        let z1Str = d.zone1Duty.map { "\($0)%" } ?? "--"
        let fan3Str = d.caseFanRpms["FAN3"].map { "\(Int($0))" } ?? "--"
        let fan5Str = d.caseFanRpms["FAN5"].map { "\(Int($0))" } ?? "--"
        let fanbStr = d.caseFanRpms["FANB"].map { "\(Int($0))" } ?? "--"
        let bhText = d.blackholeRpms.isEmpty
            ? "--"
            : d.blackholeRpms.map { String(format: "%.0f", $0) }.joined(separator: "/")
        let badgeText: String
        let badgeColor: Color
        if d.duoUnlocked == true {
            badgeText = "DUO OPEN"
            badgeColor = .green
        } else if d.sudoReady {
            badgeText = "NOPASSWD"
            badgeColor = .teal
        } else {
            badgeText = "LOCKED"
            badgeColor = .orange
        }
        let rtxPct = d.gpuFanPct.map { "RTX \($0)%" } ?? "RTX --"
        let rtxStr = d.gpuFanRpm.map { "\(rtxPct) (\(Int($0))rpm)" } ?? rtxPct
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(d.reachable ? Color.green : Color.red).frame(width: 6, height: 6)
                Text("Delta").font(.caption).bold()
                Spacer()
                Text(badgeText)
                    .font(.system(size: 8.5, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(badgeColor.opacity(0.22))
                    .foregroundColor(badgeColor)
                    .cornerRadius(4)
            }
            Text("Case(z0)/Noctua(z1): \(z0Str)/\(z1Str) • F3/5/B: \(fan3Str)/\(fan5Str)/\(fanbStr)")
                .font(.system(size: 10, design: .monospaced))
                .lineLimit(1)
            Text("BH: \(bhText) • \(rtxStr) • \(d.gpuTempC.map { "\(Int($0))°C" } ?? "--")")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
            let capVal = d.z0MaxCap ?? 12
            let z1AutoOn = d.z1AutoEnabled ?? true
            let profOn = d.acousticProfileLoaded ?? false
            HStack(spacing: 4) {
                Text("Cap 8–\(capVal)% • Noctua \(d.ttHarmonicZ1.map { "\($0)%" } ?? z1Str)\(z1AutoOn ? "(A)" : "")")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.mint)
                    .lineLimit(1)
                if profOn {
                    Text("MicProf")
                        .font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.green.opacity(0.22))
                        .foregroundColor(.green)
                        .cornerRadius(3)
                }
            }
            if let st = model.liveDeltaTTStatus {
                let autoTxt = d.ttHarmonicZ0.map { "24/7 z0=\($0)% • " } ?? ""
                Text("\(autoTxt)TT:\(Int(round(st.ttDiss))) • \(st.summary)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(st.ttDiss >= 20 ? .orange : .green)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                Button(capVal <= 12 ? "Auto 8–16%" : "Cap 8–12%") {
                    model.setDeltaQuietCap(maxZ0: capVal <= 12 ? 16 : 12)
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .tint(capVal <= 12 ? .secondary : .green)
                .disabled(model.isBusy)

                Button(z1AutoOn ? "z1 Auto ✓" : "z1 Auto") {
                    model.toggleDeltaNoctuaAuto(!z1AutoOn)
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .tint(z1AutoOn ? .mint : .secondary)
                .disabled(model.isBusy)

                Button("Unlock") { model.unlockDuo("delta") }
                    .buttonStyle(.bordered).controlSize(.mini)
                    .disabled(model.isBusy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background(Color(white: 0.16))
        .cornerRadius(8)
    }

    private func zetaReadOnlyBadge(_ z: ZetaLiveState) -> some View {
        let rpmText = z.gpuFanRpms.isEmpty
            ? "--"
            : z.gpuFanRpms.map { "\(Int($0))" }.joined(separator: "/") + " RPM"
        let pctText = z.gpuFanPcts.isEmpty
            ? "--"
            : z.gpuFanPcts.map { "\($0)%" }.joined(separator: "/")
        let maxT = z.gpuMaxTempC.map { " • \(Int($0))°C" } ?? ""
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(z.reachable ? Color.green : Color.gray).frame(width: 6, height: 6)
                Text("Zeta").font(.caption2).bold()
                Spacer()
                Text("Read-Only").font(.system(size: 8, weight: .semibold)).foregroundColor(.secondary)
            }
            Text("RPM: \(rpmText)")
                .font(.system(size: 10, design: .monospaced))
                .lineLimit(1)
            Text("GPU: \(pctText)\(maxT)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
            if !z.caseDutyText.isEmpty {
                Text(z.caseDutyText)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(Color(white: 0.15))
        .cornerRadius(6)
    }

    private func nodeCard(title: String, st: NodeLiveState, hostKey: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(st.reachable ? Color.green : Color.red).frame(width: 7, height: 7)
                Text(title).font(.caption).bold()
                Spacer()
                if let unlocked = st.duoUnlocked {
                    Text(unlocked ? "DUO OPEN" : "LOCKED")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(unlocked ? Color.green.opacity(0.25) : Color.orange.opacity(0.25))
                        .foregroundColor(unlocked ? .green : .orange)
                        .cornerRadius(4)
                }
            }
            Text("CPU: \(st.cpuDuty)% (\(st.cpuRpm.map { "\(Int($0)) RPM" } ?? "--")) [\(st.cpuHarmonicMode)]")
                .font(.system(size: 11, design: .monospaced))
            Text("Tctl: \(st.tctl.map { String(format: "%.1f°C", $0) } ?? "--")  •  Case: \(st.caseDuty)%")
                .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
            if let p0 = st.psu0Rpm, let p1 = st.psu1Rpm {
                Text("PSU: \(Int(p0)) / \(Int(p1)) RPM")
                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                Button("Unlock \(title) 30m") { model.unlockDuo(hostKey) }
                    .buttonStyle(.bordered).controlSize(.mini)
                    .disabled(model.isBusy)
                if hostKey == "alpha" {
                    Button("Cool α (<85°C)") { model.applyCoolAlphaCurve() }
                        .buttonStyle(.bordered).controlSize(.mini)
                        .tint(.cyan)
                        .disabled(model.isBusy)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(white: 0.16))
        .cornerRadius(8)
    }

    private var footerStatusBar: some View {
        HStack {
            if model.isBusy {
                ProgressView().controlSize(.small)
                Text(model.busyLabel).font(.caption).foregroundColor(.cyan)
            } else {
                Text(model.statusText).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Text("alpha live PCM API: http://127.0.0.1:19110/live  •  latest.json")
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(.horizontal, 4)
    }
}

struct SpectrumCanvas: View {
    let snapshot: AcousticSnapshot?
    let baseline: AcousticSnapshot?
    let fanGuides: [(hz: Double, label: String, color: Color)]

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let minDb: Double = -95.0
            let maxDb: Double = -25.0
            let fMin: Double = 50.0
            let fMax: Double = 2500.0

            // Grid lines
            for fGrid in [100.0, 250.0, 500.0, 750.0, 1000.0, 1500.0, 2000.0] {
                let x = CGFloat((fGrid - fMin) / (fMax - fMin)) * w
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: h - 18))
                ctx.stroke(p, with: .color(.white.opacity(0.08)), lineWidth: 1)
                ctx.draw(Text("\(Int(fGrid))").font(.system(size: 9)).foregroundColor(.gray),
                         at: CGPoint(x: x, y: h - 9))
            }

            // Live fan frequency markers
            for g in fanGuides where g.hz >= fMin && g.hz <= fMax {
                let x = CGFloat((g.hz - fMin) / (fMax - fMin)) * w
                var gp = Path()
                gp.move(to: CGPoint(x: x, y: 12))
                gp.addLine(to: CGPoint(x: x, y: h - 22))
                ctx.stroke(gp, with: .color(g.color.opacity(0.32)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ctx.draw(Text(g.label).font(.system(size: 8, weight: .bold)).foregroundColor(g.color.opacity(0.8)),
                         at: CGPoint(x: min(w - 18, max(18, x)), y: 6))
            }

            // Ghost A/B baseline curve (dashed yellow)
            if let base = baseline, base.spectrumBinsHz.count > 2 {
                var basePath = Path()
                for i in 0..<base.spectrumBinsHz.count {
                    let x = CGFloat((base.spectrumBinsHz[i] - fMin) / (fMax - fMin)) * w
                    let normY = max(0.0, min(1.0, (base.spectrumBinsDba[i] - minDb) / (maxDb - minDb)))
                    let y = CGFloat(1.0 - normY) * (h - 22)
                    if i == 0 { basePath.move(to: CGPoint(x: x, y: y)) }
                    else { basePath.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(basePath, with: .color(.yellow.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
            }

            guard let snap = snapshot, snap.spectrumBinsHz.count > 2 else { return }
            let hz = snap.spectrumBinsHz
            let db = snap.spectrumBinsDba
            var linePath = Path()
            var fillPath = Path()
            for i in 0..<hz.count {
                let x = CGFloat((hz[i] - fMin) / (fMax - fMin)) * w
                let normY = max(0.0, min(1.0, (db[i] - minDb) / (maxDb - minDb)))
                let y = CGFloat(1.0 - normY) * (h - 22)
                if i == 0 {
                    linePath.move(to: CGPoint(x: x, y: y))
                    fillPath.move(to: CGPoint(x: x, y: h - 22))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                } else {
                    linePath.addLine(to: CGPoint(x: x, y: y))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
            }
            if let lastHz = hz.last {
                let lx = CGFloat((lastHz - fMin) / (fMax - fMin)) * w
                fillPath.addLine(to: CGPoint(x: lx, y: h - 22))
                fillPath.closeSubpath()
            }
            ctx.fill(fillPath, with: .color(.cyan.opacity(0.16)))
            ctx.stroke(linePath, with: .color(.cyan), lineWidth: 1.5)

            // Peak callouts (staggered vertically when clustered within 72 px) with musical notes
            let visiblePeaks = snap.topPeaks.prefix(6)
                .filter { $0.freqHz >= fMin && $0.freqHz <= fMax }
                .map { pk -> (x: CGFloat, y: CGFloat, freq: Double) in
                    let x = CGFloat((pk.freqHz - fMin) / (fMax - fMin)) * w
                    let normY = max(0.0, min(1.0, (pk.levelDba - minDb) / (maxDb - minDb)))
                    let y = CGFloat(1.0 - normY) * (h - 22)
                    return (x, y, pk.freqHz)
                }
                .sorted { $0.x < $1.x }

            var placed: [(x: CGFloat, lane: Int)] = []
            for pk in visiblePeaks {
                ctx.fill(Path(ellipseIn: CGRect(x: pk.x - 3, y: pk.y - 3, width: 6, height: 6)), with: .color(.orange))
                var lane = 0
                if let prev = placed.last, abs(pk.x - prev.x) < 72.0 {
                    lane = (prev.lane + 1) % 3
                }
                placed.append((pk.x, lane))
                let xLabel = min(w - 36, max(36, pk.x))
                let yLabel = max(14, pk.y - 10 - CGFloat(lane) * 14.0)
                if lane > 0 {
                    var guide = Path()
                    guide.move(to: CGPoint(x: pk.x, y: pk.y - 4))
                    guide.addLine(to: CGPoint(x: xLabel, y: yLabel + 6))
                    ctx.stroke(guide, with: .color(.orange.opacity(0.45)), lineWidth: 0.8)
                }
                let noteShort = AcousticEngine.musicalNote(forHz: pk.freq).split(separator: " ").first.map(String.init) ?? ""
                ctx.draw(
                    Text(String(format: "%.0fHz %@", pk.freq, noteShort)).font(.system(size: 8.5, weight: .semibold)).foregroundColor(.orange),
                    at: CGPoint(x: xLabel, y: yLabel)
                )
            }
        }
    }
}

struct WaterfallCanvas: View {
    let rows: [[Double]]
    let binsHz: [Double]
    let fanGuides: [(hz: Double, label: String, color: Color)]

    private static func thermalColor(norm t: Double) -> Color {
        let u = max(0.0, min(1.0, t))
        if u < 0.30 {
            let k = u / 0.30
            return Color(red: 0.04, green: 0.08 + 0.32 * k, blue: 0.16 + 0.45 * k)
        } else if u < 0.62 {
            let k = (u - 0.30) / 0.32
            return Color(red: 0.05 + 0.20 * k, green: 0.40 + 0.48 * k, blue: 0.61 + 0.25 * k)
        } else if u < 0.84 {
            let k = (u - 0.62) / 0.22
            return Color(red: 0.25 + 0.72 * k, green: 0.88 - 0.20 * k, blue: 0.86 - 0.72 * k)
        } else {
            let k = (u - 0.84) / 0.16
            return Color(red: 0.97, green: 0.68 - 0.48 * k, blue: 0.14 - 0.10 * k)
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let fMin: Double = 50.0
            let fMax: Double = 2500.0
            let minDb: Double = -95.0
            let maxDb: Double = -32.0

            ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(Color(red: 0.03, green: 0.05, blue: 0.09)))
            let nRows = rows.count
            if nRows > 0, let first = rows.first, !first.isEmpty {
                let nCols = min(210, first.count)
                let strideCols = max(1, first.count / nCols)
                let rowH = h / CGFloat(max(nRows, 1))
                for rIdx in 0..<nRows {
                    let row = rows[nRows - 1 - rIdx]
                    let y = CGFloat(rIdx) * rowH
                    var c = 0
                    while c < row.count {
                        let cEnd = min(row.count - 1, c + strideCols - 1)
                        var pk = -120.0
                        for j in c...cEnd { if row[j] > pk { pk = row[j] } }
                        let f0 = c < binsHz.count ? binsHz[c] : (fMin + (Double(c) / Double(max(row.count - 1, 1))) * (fMax - fMin))
                        let f1 = (cEnd + 1) < binsHz.count ? binsHz[cEnd + 1] : (fMin + (Double(cEnd + 1) / Double(max(row.count - 1, 1))) * (fMax - fMin))
                        let x0 = CGFloat((f0 - fMin) / (fMax - fMin)) * w
                        let x1 = max(x0 + 1.5, CGFloat((f1 - fMin) / (fMax - fMin)) * w)
                        let norm = (pk - minDb) / (maxDb - minDb)
                        ctx.fill(Path(CGRect(x: x0, y: y, width: x1 - x0, height: ceil(rowH))),
                                 with: .color(Self.thermalColor(norm: norm)))
                        c += strideCols
                    }
                }
            }
            for g in fanGuides where g.hz >= fMin && g.hz <= fMax {
                let x = CGFloat((g.hz - fMin) / (fMax - fMin)) * w
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: h))
                ctx.stroke(p, with: .color(g.color.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct BeatCanvas: View {
    let snapshot: AcousticSnapshot?

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let fMin: Double = 0.4
            let fMax: Double = 25.0
            let maxMod: Double = 35.0

            for fGrid in [2.0, 5.0, 8.0, 12.0, 16.0, 20.0] {
                let x = CGFloat((fGrid - fMin) / (fMax - fMin)) * w
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: h - 18))
                ctx.stroke(p, with: .color(.white.opacity(0.08)), lineWidth: 1)
                ctx.draw(Text("\(Int(fGrid))Hz").font(.system(size: 9)).foregroundColor(.gray),
                         at: CGPoint(x: x, y: h - 9))
            }

            guard let snap = snapshot, snap.beatBinsHz.count > 2 else { return }
            let hz = snap.beatBinsHz
            let md = snap.beatBinsDepthPct
            var path = Path()
            for i in 0..<hz.count where hz[i] <= fMax {
                let x = CGFloat((hz[i] - fMin) / (fMax - fMin)) * w
                let normY = max(0.0, min(1.0, md[i] / maxMod))
                let y = CGFloat(1.0 - normY) * (h - 22)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(.orange), lineWidth: 1.8)
        }
    }
}
