import AppKit
import Combine
import Foundation
import SwiftUI

public struct ExperimentRecord: Identifiable, Codable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let phase: String
    public let hypothesis: String
    public let target: String
    public let setting: String
    public let beforeScore: Double
    public let afterScore: Double
    public let deltaDba: Double
    public let deltaSwingDb: Double
    public let deltaHfWhine: Double
    public let verdict: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        phase: String,
        hypothesis: String,
        target: String,
        setting: String,
        beforeScore: Double,
        afterScore: Double,
        deltaDba: Double,
        deltaSwingDb: Double,
        deltaHfWhine: Double,
        verdict: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.phase = phase
        self.hypothesis = hypothesis
        self.target = target
        self.setting = setting
        self.beforeScore = beforeScore
        self.afterScore = afterScore
        self.deltaDba = deltaDba
        self.deltaSwingDb = deltaSwingDb
        self.deltaHfWhine = deltaHfWhine
        self.verdict = verdict
    }
}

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
    @Published var spectrumFullRange: Bool = true
    @Published var beatViewMode: Int = 0       // 0=7-Band Warble Radar, 1=Envelope Beat Graph
    @Published var soloingBandLabel: String? = nil
    @Published var warbleHunterResults: [(z0: Int, z1: Int, score: Double, warbleHz: Double, swingDb: Double, splDba: Double)] = []
    @Published var alphaBetaHunterResults: [(alphaPwm: Int, betaPwm: Int, caseSpread: Bool, score: Double, warbleHz: Double, swingDb: Double, hfWhine: Double, splDba: Double)] = []
    @Published var roomDiagnosis: RoomClashDiagnosis? = nil
    @Published var autoHuntWatch: Bool = false
    @Published var autoHuntAutoNudge: Bool = false
    @Published var majorHarmonyMode: Bool = true
    @Published var chordHarmony: ChordHarmonySummary? = nil
    @Published var experimentLog: [ExperimentRecord] = []
    @Published var continuousExperiments: Bool = false
    @Published var experimentCycleCount: Int = 0
    @Published var rightTabMode: Int = 0   // 0=α+β, 1=Delta, 2=Zeta, 3=Experiments
    @Published var zetaChordCandidates: [ZetaChordCandidate] = []
    @Published var liveZetaClashSummary: String = ""
    @Published var historyBeatHz: [Double] = []
    @Published var historyDissonance: [Double] = []
    private var consecutiveAlertTicks: Int = 0
    private var lastAutoNudgeDate: Date? = nil
    private var lastExperimentCycleDate: Date? = nil
    private var exploredExperimentKeys: Set<String> = []
    private var micStartDate: Date? = nil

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
    @Published var manualDeltaZ1: Double = 100
    @Published var deltaNoctuaAssessment: ZoneAcousticAssessment? = nil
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
            micStartDate = Date()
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
        if let resZ = res.zeta {
            var z = resZ
            if !checkDuo && self.zetaState.duoUnlocked != nil { z.duoUnlocked = self.zetaState.duoUnlocked }
            if !checkDuo && self.zetaState.sudoReady { z.sudoReady = true }
            self.zetaState = z
            self.recomputeZetaCandidates()
        }
    }

    private func buildExtraFanHints(alphaRpm: Double? = nil, betaRpm: Double? = nil, overrideBlackholeRpms: [Double]? = nil) -> [FanRpmHint] {
        var hints: [FanRpmHint] = []
        let aBlades = Array(Set([alphaState.cpuBlades, 7])).sorted(by: >)
        let bBlades = Array(Set([betaState.cpuBlades, 7])).sorted(by: >)
        if let ar = alphaRpm ?? alphaState.cpuRpm {
            hints.append(FanRpmHint(label: "Alpha CPU", rpm: ar, blades: aBlades))
        }
        if let br = betaRpm ?? betaState.cpuRpm {
            hints.append(FanRpmHint(label: "Beta CPU", rpm: br, blades: bBlades))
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
            hints.append(FanRpmHint(label: "Delta GPU0", rpm: drpm, blades: [22, 23, 35, 15, 1], toleranceHz: 14.0, toleranceRatio: 0.012, priority: 0))
        }
        for (i, zrpm) in zetaState.gpuFanRpms.enumerated() where zrpm > 400 {
            hints.append(FanRpmHint(label: "Zeta GPU\(i)", rpm: zrpm, blades: [35, 36, 15, 1], toleranceHz: 14.0, toleranceRatio: 0.012, priority: 0))
        }
        return hints
    }

    private func currentStaticBackgroundHz() -> [Double] {
        var bg = staticRoomPeaksHz
        func addBg(_ f: Double) {
            guard f >= 100.0 && f <= 6500.0 else { return }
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
        // Inject explicit live obstacle harmonics (1x..3x) from TT/Delta/Zeta/PSU RPM telemetry
        for rpm in deltaState.blackholeRpms where rpm > 400 {
            addBg(rpm * 11.0 / 60.0)
            addBg(rpm * 22.0 / 60.0)
            addBg(rpm * 33.0 / 60.0)
        }
        for (name, rpm) in deltaState.caseFanRpms where rpm > 400 && name != "FANB" {
            addBg(rpm * 7.0 / 60.0)
            addBg(rpm * 14.0 / 60.0)
            addBg(rpm * 9.0 / 60.0)
        }
        for rpm in zetaState.gpuFanRpms where rpm > 400 {
            addBg(rpm * 35.0 / 60.0)
            addBg(rpm * 15.0 / 60.0)
            addBg(rpm * 30.0 / 60.0)
            addBg(rpm * 45.0 / 60.0)
        }
        if let drpm = deltaState.gpuFanRpm, drpm > 400 {
            addBg(drpm * 22.0 / 60.0)
            addBg(drpm * 15.0 / 60.0)
        }
        for prpm in [alphaState.psu0Rpm, alphaState.psu1Rpm].compactMap({ $0 }) where prpm > 3000 {
            addBg(prpm * 5.0 / 60.0)
            addBg(prpm * 7.0 / 60.0)
            addBg(prpm * 10.0 / 60.0)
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
        let diag = AcousticEngine.diagnoseRoomClashes(snapshot: snap)
        self.roomDiagnosis = diag
        self.chordHarmony = AcousticEngine.evaluateRoomChordHarmony(peaks: snap.topPeaks)
        let activeBins = spectrumFullRange ? snap.spectrumFullBinsDba : snap.spectrumBinsDba
        if !activeBins.isEmpty {
            self.waterfallHistory.append(activeBins)
            if self.waterfallHistory.count > 72 {
                self.waterfallHistory.removeFirst(self.waterfallHistory.count - 72)
            }
        }
        self.updateSourceBanner(from: snap)
        self.historyBeatHz.append(snap.dominantBeatHz)
        if self.historyBeatHz.count > 40 { self.historyBeatHz.removeFirst() }
        self.historyDissonance.append(snap.dissonanceScore)
        if self.historyDissonance.count > 40 { self.historyDissonance.removeFirst() }

        if continuousExperiments && !isBusy {
            let warmedUp = micStartDate.map { Date().timeIntervalSince($0) >= 8.0 } ?? true
            let cooledDown = lastExperimentCycleDate.map { Date().timeIntervalSince($0) >= 180.0 } ?? true
            if warmedUp && cooledDown && (experimentCycleCount == 0 || diag.severity == "alert") {
                lastExperimentCycleDate = Date()
                runActiveExperimentCycle()
            }
        } else if autoHuntWatch && !isBusy {
            if diag.severity == "alert" {
                consecutiveAlertTicks += 1
                if consecutiveAlertTicks == 20 {
                    log("⚠️ Watch Alert: \(diag.headline) — \(diag.detail)")
                    let canNudge = lastAutoNudgeDate.map { Date().timeIntervalSince($0) >= 600.0 } ?? true
                    if autoHuntAutoNudge && canNudge {
                        if diag.recommendedTarget == "delta" && deltaState.sudoReady {
                            lastAutoNudgeDate = Date()
                            consecutiveAlertTicks = 0
                            log("🤖 Auto-Nudge: launching Delta Full-Spectrum Warble Hunt...")
                            runDeltaWarbleHunter()
                        } else if (diag.recommendedTarget == "alphaBeta" || diag.recommendedTarget == "fleet")
                                    && (alphaState.duoUnlocked == true || betaState.duoUnlocked == true)
                                    && (alphaState.tctl ?? 99.0) < 88.0
                                    && (betaState.tctl ?? 99.0) < 88.0 {
                            lastAutoNudgeDate = Date()
                            consecutiveAlertTicks = 0
                            log("🤖 Auto-Nudge: launching α+β Warble & HF Hunt...")
                            runAlphaBetaWarbleHunter()
                        }
                    }
                }
            } else if diag.severity == "ok" {
                consecutiveAlertTicks = 0
            }
        } else if !autoHuntWatch {
            consecutiveAlertTicks = 0
        }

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
            _ = await fleet.lockDuo("zeta")
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            log("Duo LOCKED on alpha, beta, delta & zeta")
            isBusy = false
            busyLabel = ""
        }
    }

    private func selectedHosts() -> [String] {
        switch target {
        case .all: return ["alpha", "beta", "delta", "zeta"]
        case .both: return ["alpha", "beta"]
        case .deltaTT, .delta: return ["delta"]
        case .zeta: return ["zeta"]
        case .alpha: return ["alpha"]
        case .beta: return ["beta"]
        case .listenOnly: return []
        }
    }

    func recomputeZetaCandidates() {
        guard !zetaState.gpuTempsC.isEmpty, !zetaState.gpuFanPcts.isEmpty else {
            zetaChordCandidates = []
            liveZetaClashSummary = ""
            return
        }
        let nonZetaObstacles: [Double] = snapshot?.topPeaks
            .filter { !$0.sourceHint.contains("Zeta") && $0.freqHz > 120.0 && $0.freqHz <= 6500.0 }
            .map(\.freqHz) ?? []
        let cands = AcousticOptimizer.suggestZetaMajorChords(
            tempsC: zetaState.gpuTempsC,
            livePcts: zetaState.gpuFanPcts,
            liveRpms: zetaState.gpuFanRpms,
            roomObstacleHz: nonZetaObstacles,
            majorHarmony: majorHarmonyMode,
            maxCandidates: 6
        )
        zetaChordCandidates = cands

        let bpfs: [Double] = zetaState.gpuFanRpms.filter { $0 > 400.0 }.map { $0 * 35.0 / 60.0 }
        if bpfs.count >= 2 {
            var minDf = Double.infinity
            var bi = 0
            var bj = 1
            for i in 0..<bpfs.count {
                for j in (i + 1)..<bpfs.count {
                    let df = abs(bpfs[i] - bpfs[j])
                    if df < minDf {
                        minDf = df
                        bi = i
                        bj = j
                    }
                }
            }
            if minDf < 35.0 {
                liveZetaClashSummary = String(format: "Beat G%d≈G%d (%.0fHz)", bi, bj, minDf)
            } else {
                let peaks = bpfs.enumerated().map { (idx, f) in
                    TonalPeak(freqHz: f, levelDb: -50, levelDba: -48, snrDb: 20, inferredBladeCount: 35, inferredRpm: zetaState.gpuFanRpms[idx], sourceHint: "Zeta GPU\(idx) (35b)")
                }
                liveZetaClashSummary = AcousticEngine.evaluateRoomChordHarmony(peaks: peaks).label
            }
        } else {
            liveZetaClashSummary = ""
        }
    }

    func applyZetaCandidate(_ cand: ZetaChordCandidate) {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Applying Zeta Major Chord \(cand.duties.map(String.init).joined(separator: "/"))%..."
            defer {
                self.isBusy = false
                self.busyLabel = ""
            }
            var hasSudo = await fleet.checkSudo("zeta")
            if !hasSudo {
                busyLabel = "Approve Duo push for Zeta..."
                let unlock = await fleet.unlockDuo30m("zeta")
                guard unlock.ok else {
                    log("Zeta apply aborted — Duo locked: \(unlock.message)")
                    return
                }
                hasSudo = true
            }
            guard hasSudo else { return }
            do {
                let res = try await fleet.applyZetaBlowerDuties(cand.duties)
                log("Zeta applied \(res.applied.map(String.init).joined(separator: "/"))% (\(cand.chordSummary)) -> \(res.rpms.map { "\(Int($0))" }.joined(separator: "/")) RPM")
                await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            } catch {
                log("Zeta apply failed: \(error.localizedDescription)")
            }
        }
    }

    func restoreZetaAuto() {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Restoring Zeta GPUs (<80°C) to Auto..."
            defer {
                self.isBusy = false
                self.busyLabel = ""
            }
            let hasSudo = await fleet.checkSudo("zeta")
            guard hasSudo else {
                log("Unlock Zeta Duo 30m first to restore Auto")
                return
            }
            let ok = await fleet.restoreZetaAuto()
            log(ok ? "Zeta sub-80°C blowers restored to driver AUTO (gpu-blower active)" : "Zeta restore Auto failed")
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
        }
    }

    func installZetaMajorDaemon(rollback: Bool = false) {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = rollback ? "Rolling back Zeta gpu-blower..." : "Installing Zeta 24/7 Major-Chord daemon..."
            defer {
                self.isBusy = false
                self.busyLabel = ""
            }
            var hasSudo = await fleet.checkSudo("zeta")
            if !hasSudo {
                let res = await fleet.unlockDuo30m("zeta")
                guard res.ok else {
                    log("Zeta daemon update aborted — Duo unlock failed: \(res.message)")
                    return
                }
                hasSudo = true
            }
            guard hasSudo else { return }
            let out = await fleet.installZetaMajorDaemon(rollback: rollback)
            log("Zeta daemon \(rollback ? "rollback" : "install"): \(out.ok ? "OK" : "FAILED") (\(out.message))")
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
        }
    }

    func runZetaMajorChordHunt() {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            rightTabMode = 2
            busyLabel = "Preparing Zeta 35-blade Major-Chord Hunt..."
            defer {
                self.isBusy = false
                self.busyLabel = ""
            }
            if !micActive {
                await startMic()
                guard micActive else {
                    log("Zeta Hunt aborted — microphone unavailable")
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            let hasSudo = await fleet.checkSudo("zeta")
            if !hasSudo {
                busyLabel = "Approve Duo push on phone for Zeta..."
                log("Requesting Duo push for zeta (30m) — approve on phone...")
                let res = await fleet.unlockDuo30m("zeta")
                guard res.ok else {
                    log("Zeta Hunt aborted — Duo unlock failed: \(res.message)")
                    return
                }
                log("zeta Duo UNLOCKED (30m)")
                await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            }
            _ = await executeZetaMajorChordHunt(autoApply: true)
        }
    }

    @discardableResult
    private func executeZetaMajorChordHunt(autoApply: Bool) async -> ZetaChordCandidate? {
        await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        let nonZetaObs = snapshot?.topPeaks.filter { !$0.sourceHint.contains("Zeta") && $0.freqHz > 120.0 && $0.freqHz <= 6500.0 }.map(\.freqHz) ?? []
        let cands = AcousticOptimizer.suggestZetaMajorChords(
            tempsC: zetaState.gpuTempsC,
            livePcts: zetaState.gpuFanPcts,
            liveRpms: zetaState.gpuFanRpms,
            roomObstacleHz: nonZetaObs,
            majorHarmony: majorHarmonyMode,
            maxCandidates: 6
        )
        self.zetaChordCandidates = cands
        guard !cands.isEmpty else {
            log("Zeta Hunt skipped — no Zeta GPU telemetry")
            return nil
        }

        let engine = self.dsp
        let baseSamples = mic.latestSamples(seconds: 3.5)
        guard baseSamples.count >= 48_000 else { return nil }
        let baseHints = buildExtraFanHints()
        let aR0 = alphaState.cpuRpm
        let bR0 = betaState.cpuRpm
        let baseSnap = await Task.detached(priority: .userInitiated) {
            engine.analyze(samples: baseSamples, sampleRate: 48_000.0, alphaRpmHint: aR0, betaRpmHint: bR0, extraFanHints: baseHints)
        }.value
        self.snapshot = baseSnap
        self.chordHarmony = AcousticEngine.evaluateRoomChordHarmony(peaks: baseSnap.topPeaks)
        let baseFull = AcousticEngine.computeWarbleHunterScore(snapshot: baseSnap, mode: .fullSpectrum)
        let baseSwing = max(baseSnap.beatSwingDb, baseSnap.narrowbandSwingDb)

        let baseDuties = cands[0].baseDuties
        let trials = Array(cands.filter { $0.duties != baseDuties }.prefix(3))
        if trials.isEmpty {
            log("Zeta blowers already optimal/pinned — no upward chord moves needed")
            return cands.first
        }

        var scoredList: [ZetaChordCandidate] = []
        for (idx, cand) in trials.enumerated() {
            if Task.isCancelled { break }
            let dStr = cand.duties.map(String.init).joined(separator: "/")
            busyLabel = "🎯 Zeta #\(idx + 1)/\(trials.count): \(dStr)% [\(cand.chordSummary)]"
            do {
                let res = try await fleet.applyZetaBlowerDuties(cand.duties)
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                let s = mic.latestSamples(seconds: 3.5)
                guard s.count >= 48_000 else { continue }
                var trialZ = zetaState
                if res.rpms.count == trialZ.gpuFanRpms.count { trialZ.gpuFanRpms = res.rpms }
                let hints = buildExtraFanHints()
                let snap = await Task.detached(priority: .userInitiated) {
                    engine.analyze(samples: s, sampleRate: 48_000.0, alphaRpmHint: aR0, betaRpmHint: bR0, extraFanHints: hints)
                }.value
                self.snapshot = snap
                self.chordHarmony = AcousticEngine.evaluateRoomChordHarmony(peaks: snap.topPeaks)
                self.roomDiagnosis = AcousticEngine.diagnoseRoomClashes(snapshot: snap)
                let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .fullSpectrum)
                var updated = cand
                updated.measuredScore = wh.score
                updated.measuredDba = snap.splDba
                updated.measuredSwingDb = max(snap.beatSwingDb, snap.narrowbandSwingDb)
                scoredList.append(updated)
                appendExperimentRecord(ExperimentRecord(
                    phase: "Zeta Chord",
                    hypothesis: "\(cand.chordSummary) (\(cand.note))",
                    target: "Zeta",
                    setting: cand.duties.map { "\($0)%" }.joined(separator: "/"),
                    beforeScore: baseFull.score,
                    afterScore: wh.score,
                    deltaDba: snap.splDba - baseSnap.splDba,
                    deltaSwingDb: max(snap.beatSwingDb, snap.narrowbandSwingDb) - baseSwing,
                    deltaHfWhine: snap.hfWhineScore - baseSnap.hfWhineScore,
                    verdict: "TRIAL"
                ))
                log(String(format: "Zeta %@%% [%@]: score %.1f (base %.1f) | swing %.1fdB | %.1f dBA",
                           dStr, cand.chordSummary, wh.score, baseFull.score,
                           max(snap.beatSwingDb, snap.narrowbandSwingDb), snap.splDba))
            } catch {
                log("Zeta trial \(dStr)% failed: \(error.localizedDescription)")
            }
        }

        let sortedMeasured = scoredList.sorted { $0.effectiveCost < $1.effectiveCost }
        var merged = sortedMeasured
        for c in cands where !merged.contains(where: { $0.id == c.id }) {
            merged.append(c)
        }
        self.zetaChordCandidates = merged

        if let best = sortedMeasured.first, (best.measuredScore ?? baseFull.score) < baseFull.score - 0.8 {
            if autoApply {
                _ = try? await fleet.applyZetaBlowerDuties(best.duties)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
            }
            appendExperimentRecord(ExperimentRecord(
                phase: "Zeta Winner",
                hypothesis: "Keep \(best.chordSummary) (\(best.note))",
                target: "Zeta",
                setting: best.duties.map { "\($0)%" }.joined(separator: "/"),
                beforeScore: baseFull.score,
                afterScore: best.measuredScore ?? baseFull.score,
                deltaDba: (best.measuredDba ?? baseSnap.splDba) - baseSnap.splDba,
                deltaSwingDb: (best.measuredSwingDb ?? baseSwing) - baseSwing,
                deltaHfWhine: 0,
                verdict: "KEPT"
            ))
            log("🎯 KEPT Zeta winner \(best.duties.map(String.init).joined(separator: "/"))% [\(best.chordSummary)]")
            return best
        } else {
            _ = await fleet.restoreZetaAuto()
            await refreshFleet(checkDuo: false, includeDeltaZeta: true)
            if let bestTried = sortedMeasured.first {
                appendExperimentRecord(ExperimentRecord(
                    phase: "Zeta Result",
                    hypothesis: "Restore Auto (trials did not beat baseline)",
                    target: "Zeta",
                    setting: bestTried.duties.map { "\($0)%" }.joined(separator: "/"),
                    beforeScore: baseFull.score,
                    afterScore: bestTried.measuredScore ?? baseFull.score,
                    deltaDba: (bestTried.measuredDba ?? baseSnap.splDba) - baseSnap.splDba,
                    deltaSwingDb: (bestTried.measuredSwingDb ?? baseSwing) - baseSwing,
                    deltaHfWhine: 0,
                    verdict: "REVERTED"
                ))
            }
            log(String(format: "Zeta hunt kept baseline AUTO (trials did not beat baseline %.1f)", baseFull.score))
            return nil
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
            inferredBladeCount: alphaState.cpuBlades,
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
            inferredBladeCount: betaState.cpuBlades,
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
        let ranked = AcousticOptimizer.suggestTopChords(alpha: aFp, beta: bFp, maxCandidates: 6, majorHarmony: majorHarmonyMode)
        self.candidates = ranked
        let curves = AcousticOptimizer.synthesizeScalingCurves(
            alpha: aFp,
            beta: bFp,
            staticBgHz: bgHz,
            liveWinner: ranked.first,
            currentAlphaTctl: alphaState.tctl,
            currentBetaTctl: betaState.tctl,
            majorHarmony: majorHarmonyMode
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
        let ranked = AcousticOptimizer.suggestDeltaTTChords(ttRpms: tt, liveFanaRpm: fana, fixedZ1: fixedZ1, maxCandidates: 8, roomObstacleHz: currentStaticBackgroundHz(), majorHarmony: majorHarmonyMode)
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

        for (idx, cand) in analytical.enumerated() {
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
        let hold100 = deltaNoctuaAssessment?.isQuietMaxCool ?? !z1Auto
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
                let z1Target = hold100 ? 100 : (z1Auto ? 90 : Int(round(manualDeltaZ1)))
                try await fleet.applyDeltaPolicy(z0Max: maxZ0, z1Auto: z1Auto && !hold100, z1Fixed: z1Target, z1Min: hold100 ? 100 : 85)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
                log("Updated Delta 24/7 Case ceiling: 8–\(maxZ0)% (Noctua=\(hold100 ? "100% MAX" : (z1Auto ? "Auto" : "\(z1Target)%")))")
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
            busyLabel = enabled ? "Setting Delta Noctua z1 → Auto (85–100%)..." : "Pinning Delta Noctua z1 → 100% Max Cool..."
            defer { isBusy = false; busyLabel = "" }
            guard await fleet.checkSudo("delta") else {
                log("Delta sudo LOCKED")
                return
            }
            do {
                if !enabled { manualDeltaZ1 = 100 }
                try await fleet.applyDeltaPolicy(z0Max: z0Max, z1Auto: enabled, z1Fixed: enabled ? 90 : 100, z1Min: enabled ? 85 : 100)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await refreshFleet(checkDuo: false, includeDeltaZeta: true)
                log(enabled ? "Delta Noctua CPU Auto ENABLED (85–100%)" : "Delta Noctua CPU PINNED at 100% Max Cool (baseline z1=100%)")
            } catch {
                log("Delta Noctua toggle error: \(error.localizedDescription)")
            }
        }
    }

    func runDeltaWarbleHunter(autoApply: Bool = true) {
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Hunting Delta warble (full-spectrum 1% sweep)..."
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
            await executeDeltaWarbleHunt(autoApply: autoApply)
            await restorePausedHosts()
            await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        }
    }

    private func executeDeltaWarbleHunt(autoApply: Bool) async {
        await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        let curZ1 = deltaState.zone1Duty ?? 90
        let z0Grid = [8, 9, 10, 11, 12, 13, 14]
        let roomObs = currentStaticBackgroundHz()
        let baseScoreRef = snapshot.map { AcousticEngine.computeWarbleHunterScore(snapshot: $0, mode: .fullSpectrum).score }
        let baseDbaRef = snapshot?.splDba
        let baseSwingRef = snapshot.map { max($0.beatSwingDb, $0.narrowbandSwingDb) }
        let baseHfRef = snapshot?.hfWhineScore
        var z0Rows: [(z0: Int, z1: Int, score: Double, warbleHz: Double, swingDb: Double, hfWhine: Double, flatness: Double, splDba: Double, fans: [String: Double], bh: [Double])] = []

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
            busyLabel = "Delta Full-Spec Hunt \(i + 1)/\(z0Grid.count): z0=\(z0)% (Noctua \(curZ1)%)"
            do {
                let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: z0, z1: curZ1)
                if (tel.gpuC ?? 0) >= 84.0 || (tel.cpuC ?? 0) >= 89.0 || (tel.ttC ?? 0) >= 87.0 {
                    log("Thermal guard reached during Delta Warble Hunter — stopping safely")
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
                let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .fullSpectrum)
                let ttSc = AcousticEngine.computeDeltaTTScore(fans: tel.fans, ttRpms: stepTT, z0: z0, z1: curZ1, snapshot: snap, roomObstacleHz: roomObs, majorHarmony: majorHarmonyMode)
                let combined = wh.score * 0.70 + ttSc.cost * 0.30
                z0Rows.append((z0, curZ1, combined, wh.maxWarbleHz, wh.maxWarbleSwing, snap.hfWhineScore, snap.spectralFlatness, snap.splDba, tel.fans, stepTT))
                appendExperimentRecord(ExperimentRecord(
                    phase: "δ Hunt",
                    hypothesis: "Sweep Delta Case z0=\(z0)% (\(wh.maxWarbleBand))",
                    target: "Delta",
                    setting: "z0=\(z0)% z1=\(curZ1)%",
                    beforeScore: baseScoreRef ?? combined,
                    afterScore: combined,
                    deltaDba: snap.splDba - (baseDbaRef ?? snap.splDba),
                    deltaSwingDb: wh.maxWarbleSwing - (baseSwingRef ?? wh.maxWarbleSwing),
                    deltaHfWhine: snap.hfWhineScore - (baseHfRef ?? snap.hfWhineScore),
                    verdict: "TRIAL"
                ))
                log(String(format: "δ Hunt z0=%2d%%: score=%.1f | warble=%.2fHz swing=%.1fdB [%@] | HF=%.0f | Flat=%.0f%% | %.1f dBA",
                           z0, combined, wh.maxWarbleHz, wh.maxWarbleSwing, wh.maxWarbleBand, snap.hfWhineScore, snap.spectralFlatness * 100.0, snap.splDba))
            } catch {
                log("δ Hunt z0=\(z0)% error: \(error.localizedDescription)")
            }
        }

        let bestZ0 = z0Rows.min(by: { $0.score < $1.score })?.z0 ?? 10
        let z0DeltaDba = (z0Rows.map(\.splDba).max() ?? 0.0) - (z0Rows.map(\.splDba).min() ?? 0.0)
        let z1Grid = [80, 90, 100]
        var z1Rows: [(z0: Int, z1: Int, score: Double, warbleHz: Double, swingDb: Double, splDba: Double)] = []
        var z1ProbePts: [(duty: Int, splDba: Double, swingDb: Double, score: Double, zonePeakDba: Double?)] = []
        for (i, z1) in z1Grid.enumerated() {
            if Task.isCancelled { break }
            busyLabel = "Delta Noctua Probe \(i + 1)/\(z1Grid.count): z0=\(bestZ0)% z1=\(z1)%"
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
                    hints.append(FanRpmHint(label: "Delta \(fn)", rpm: rpm, blades: fn == "FANB" ? [9, 7] : [7, 9, 5]))
                }
                let snap = await Task.detached(priority: .userInitiated) {
                    engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: hints)
                }.value
                let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .fullSpectrum)
                let fanbBpf = tel.fans["FANB"].map { $0 * 9.0 / 60.0 }
                let fanbPeakDba: Double? = snap.topPeaks.first(where: { pk in
                    pk.sourceHint.contains("FANB") || (fanbBpf != nil && abs(pk.freqHz - fanbBpf!) <= 15.0)
                })?.levelDba
                z1Rows.append((bestZ0, z1, wh.score, wh.maxWarbleHz, wh.maxWarbleSwing, snap.splDba))
                z1ProbePts.append((duty: z1, splDba: snap.splDba, swingDb: wh.maxWarbleSwing, score: wh.score, zonePeakDba: fanbPeakDba))
                appendExperimentRecord(ExperimentRecord(
                    phase: "δ Hunt",
                    hypothesis: "Probe Delta Noctua z1=\(z1)% @ z0=\(bestZ0)%",
                    target: "Delta",
                    setting: "z0=\(bestZ0)% z1=\(z1)%",
                    beforeScore: baseScoreRef ?? wh.score,
                    afterScore: wh.score,
                    deltaDba: snap.splDba - (baseDbaRef ?? snap.splDba),
                    deltaSwingDb: wh.maxWarbleSwing - (baseSwingRef ?? wh.maxWarbleSwing),
                    deltaHfWhine: snap.hfWhineScore - (baseHfRef ?? snap.hfWhineScore),
                    verdict: "TRIAL"
                ))
                log(String(format: "δ Hunt Noctua z1=%3d%%: score=%.1f | warble=%.2fHz swing=%.1fdB | HF=%.0f | %.1f dBA",
                           z1, wh.score, wh.maxWarbleHz, wh.maxWarbleSwing, snap.hfWhineScore, snap.splDba))
            } catch {
                log("δ Hunt z1=\(z1)% error: \(error.localizedDescription)")
            }
        }

        let noctuaAssessment = AcousticEngine.classifyCoolingZoneAcousticImpact(
            zoneName: "Delta Noctua (z1)",
            sweepPoints: z1ProbePts,
            referenceLoudZoneDeltaDba: z0Rows.count >= 2 ? z0DeltaDba : nil
        )
        self.deltaNoctuaAssessment = noctuaAssessment
        appendExperimentRecord(ExperimentRecord(
            phase: "Zone Autodetect",
            hypothesis: noctuaAssessment.reason,
            target: "Delta Noctua",
            setting: noctuaAssessment.isQuietMaxCool ? "z1=100% MAX COOL" : "z1=\(noctuaAssessment.recommendedTargetDuty)%",
            beforeScore: baseScoreRef ?? (z1Rows.first?.score ?? 0),
            afterScore: z1Rows.last?.score ?? 0,
            deltaDba: noctuaAssessment.deltaDbaAcrossSweep,
            deltaSwingDb: 0,
            deltaHfWhine: 0,
            verdict: noctuaAssessment.isQuietMaxCool ? "MAX_COOL" : "TUNED"
        ))
        log("Autodetected: \(noctuaAssessment.reason)")

        if !z0Rows.isEmpty && !Task.isCancelled && autoApply {
            let bestZ0Row = z0Rows.min(by: { $0.score < $1.score })
            let minZ0Score = bestZ0Row?.score ?? 0.0
            var z0PenMap: [String: Double] = ["15": 20.0, "16": 22.0, "20": 26.0, "22": 30.0]
            for r in z0Rows {
                let excess = max(0.0, (r.score - minZ0Score) * 1.4)
                z0PenMap["\(r.z0)"] = (min(35.0, excess) * 10.0).rounded() / 10.0
            }
            var z1PenMap: [String: Double] = noctuaAssessment.isQuietMaxCool ? ["100": 0.0] : ["75": 8.0]
            if !noctuaAssessment.isQuietMaxCool {
                let minZ1Score = z1Rows.map { $0.score }.min() ?? 0.0
                for r in z1Rows {
                    let excess = max(0.0, (r.score - minZ1Score) * 1.2)
                    z1PenMap["\(r.z1)"] = (min(25.0, excess) * 10.0).rounded() / 10.0
                }
            }
            let bestZ1Val = noctuaAssessment.isQuietMaxCool ? 100 : noctuaAssessment.recommendedTargetDuty
            let profileObj: [String: Any] = [
                "schema": "gpufand-acoustic-profile/v1",
                "source": "fansymphony-warble-hunter-v2",
                "mode": "fullSpectrum",
                "ts": Date().timeIntervalSince1970,
                "best_z0": bestZ0,
                "best_z1": bestZ1Val,
                "z1_silent_max_cool": noctuaAssessment.isQuietMaxCool,
                "hf_whine_score": bestZ0Row?.hfWhine ?? 0.0,
                "spectral_flatness": bestZ0Row?.flatness ?? 0.0,
                "z0_penalty": z0PenMap,
                "z1_penalty": z1PenMap
            ]
            if let pData = try? JSONSerialization.data(withJSONObject: profileObj, options: [.prettyPrinted, .sortedKeys]) {
                do {
                    try await fleet.uploadDeltaAcousticProfile(jsonData: pData)
                    let z0Cap = max(12, min(14, bestZ0 + 1))
                    if noctuaAssessment.isQuietMaxCool {
                        self.manualDeltaZ1 = 100
                        try await fleet.applyDeltaPolicy(z0Max: z0Cap, z1Auto: false, z1Fixed: 100, z1Min: 100)
                    } else {
                        try await fleet.applyDeltaPolicy(z0Max: z0Cap, z1Auto: true, z1Fixed: bestZ1Val, z1Min: noctuaAssessment.recommendedMinDuty)
                    }
                    pausedHosts.remove("delta")
                    self.warbleHunterResults = (z0Rows.map { ($0.z0, $0.z1, $0.score, $0.warbleHz, $0.swingDb, $0.splDba) } + z1Rows)
                        .sorted { $0.score < $1.score }
                    appendExperimentRecord(ExperimentRecord(
                        phase: "δ Winner",
                        hypothesis: "Saved Delta profile (cap z0≤\(z0Cap)%, z1=\(bestZ1Val)%)",
                        target: "Delta",
                        setting: "z0=\(bestZ0)% z1=\(bestZ1Val)%",
                        beforeScore: baseScoreRef ?? minZ0Score,
                        afterScore: bestZ0Row?.score ?? minZ0Score,
                        deltaDba: (bestZ0Row?.splDba ?? (baseDbaRef ?? 0.0)) - (baseDbaRef ?? (bestZ0Row?.splDba ?? 0.0)),
                        deltaSwingDb: (bestZ0Row?.swingDb ?? (baseSwingRef ?? 0.0)) - (baseSwingRef ?? (bestZ0Row?.swingDb ?? 0.0)),
                        deltaHfWhine: (bestZ0Row?.hfWhine ?? (baseHfRef ?? 0.0)) - (baseHfRef ?? (bestZ0Row?.hfWhine ?? 0.0)),
                        verdict: "KEPT"
                    ))
                    log("Delta profile saved: Case z0=\(bestZ0)% (cap \(z0Cap)%), Noctua z1=\(bestZ1Val)%\(noctuaAssessment.isQuietMaxCool ? " [MAX COOL]" : "")")
                } catch {
                    log("Failed saving room profile: \(error.localizedDescription)")
                }
            }
        }
        await restorePausedHosts()
    }

    func runAlphaBetaWarbleHunter(autoApply: Bool = true) {
        let rawCpu = selectedCpuHosts()
        let hosts = rawCpu.isEmpty ? (target == .all ? ["alpha", "beta"] : []) : rawCpu
        guard !hosts.isEmpty else {
            log("Switch Target to All or Alpha + Beta to hunt α+β warbles & HF whine")
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Hunting α+β warbles & HF whine (50–8000 Hz)..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            if !micActive {
                await startMic()
                guard micActive else {
                    log("α+β Warble Hunter aborted — microphone unavailable")
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            for h in hosts {
                var ok = await fleet.checkSudo(h)
                if !ok {
                    busyLabel = "Approve Duo push for \(h.capitalized)..."
                    log("Requesting Duo push for \(h) (30m) — approve on phone...")
                    let res = await fleet.unlockDuo30m(h)
                    ok = res.ok
                    if !ok {
                        log("\(h) Duo unlock failed: \(res.message)")
                        return
                    }
                    log("\(h) Duo UNLOCKED (30m)")
                    await refreshFleet(checkDuo: true, includeDeltaZeta: true)
                }
            }
            let baseSnap = snapshot
            await executeAlphaBetaWarbleHunt(hosts: hosts, autoApply: autoApply)
            await restorePausedHosts()
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            let postSamples = mic.latestSamples(seconds: 3.5)
            if postSamples.count >= 48_000 {
                let engine = self.dsp
                let aRpm = alphaState.cpuRpm
                let bRpm = betaState.cpuRpm
                let hints = buildExtraFanHints()
                let postSnap = await Task.detached(priority: .userInitiated) {
                    engine.analyze(samples: postSamples, sampleRate: 48_000.0, alphaRpmHint: aRpm, betaRpmHint: bRpm, extraFanHints: hints)
                }.value
                let bSw = baseSnap.map { String(format: "%.1f", AcousticEngine.computeWarbleHunterScore(snapshot: $0, mode: .alphaBetaHF).maxWarbleSwing) } ?? "--"
                let pSw = String(format: "%.1f", AcousticEngine.computeWarbleHunterScore(snapshot: postSnap, mode: .alphaBetaHF).maxWarbleSwing)
                let bHf = baseSnap.map { String(format: "%.0f", $0.hfWhineScore) } ?? "--"
                log(String(format: "α+β Hunt complete! Swing %@→%@ dB • HF Whine %@→%.0f/100 • Flat %.0f%% • %.1f dBA",
                           bSw, pSw, bHf, postSnap.hfWhineScore, postSnap.spectralFlatness * 100.0, postSnap.splDba))
            }
        }
    }

    private func executeAlphaBetaWarbleHunt(hosts: [String], autoApply: Bool) async {
        await refreshFleet(checkDuo: false, includeDeltaZeta: true)
        let aFp = alphaFingerprint ?? defaultAlphaFingerprint()
        let bFp = betaFingerprint ?? defaultBetaFingerprint()
        let bgHz = currentStaticBackgroundHz()
        let baseScoreRef = snapshot.map { AcousticEngine.computeWarbleHunterScore(snapshot: $0, mode: .fullSpectrum).score }
        let baseDbaRef = snapshot?.splDba
        let baseSwingRef = snapshot.map { max($0.beatSwingDb, $0.narrowbandSwingDb) }
        let baseHfRef = snapshot?.hfWhineScore

        let aTctl = alphaState.tctl ?? 82.0
        let bTctl = betaState.tctl ?? 80.0
        let curA = max(60, min(98, alphaState.cpuDuty > 35 ? alphaState.cpuDuty : 80))
        let curB = max(48, min(95, betaState.cpuDuty > 35 ? betaState.cpuDuty : 64))
        let minSafeA = aTctl >= 88.0 ? 82 : (aTctl >= 84.0 ? 74 : 64)
        let minSafeB = bTctl >= 88.0 ? 72 : (bTctl >= 84.0 ? 60 : 50)

        let topHarmonic = AcousticOptimizer.suggestTopChords(
            alpha: aFp,
            beta: bFp,
            alphaMinPwm: minSafeA,
            alphaMaxPwm: 95,
            betaMinPwm: minSafeB,
            betaMaxPwm: 88,
            maxCandidates: 4,
            majorHarmony: majorHarmonyMode
        )

        var trialPlan: [(pa: Int, pb: Int, spread: Bool)] = [(curA, curB, false)]
        for c in topHarmonic {
            let entry = (c.alphaPwm, c.betaPwm, false)
            if !trialPlan.contains(where: { $0.pa == entry.0 && $0.pb == entry.1 && $0.spread == entry.2 }) {
                trialPlan.append(entry)
            }
        }
        // Add fine Beta detuning nudges off current operating duty (never 1:1 unison)
        for deltaB in [-4, 4, -7] {
            let candB = max(minSafeB, min(90, curB + deltaB))
            let rpmA = AcousticEngine.interpolateTable(aFp.pwmToRpm, x: Double(curA))
            let rpmB = AcousticEngine.interpolateTable(bFp.pwmToRpm, x: Double(candB))
            if abs(rpmA - rpmB) >= 420.0 && !trialPlan.contains(where: { $0.pa == curA && $0.pb == candB && !$0.spread }) {
                trialPlan.append((curA, candB, false))
            }
        }
        // Test staggered case fan offsets (0/+3/+6/+9 on CASE_PWMS) on the top predicted chord
        let topPair = topHarmonic.first.map { ($0.alphaPwm, $0.betaPwm) } ?? (curA, curB)
        trialPlan.append((topPair.0, topPair.1, true))
        if trialPlan.count > 8 {
            trialPlan = Array(trialPlan.prefix(8))
        }

        for h in hosts {
            do {
                pausedHosts.insert(h)
                try await fleet.pauseDaemonForControl(h)
            } catch {
                log("α+β Hunt pause failed on \(h): \(error.localizedDescription)")
                await restorePausedHosts()
                return
            }
        }

        struct AlphaBetaHuntRow {
            let pa: Int
            let pb: Int
            let spread: Bool
            let score: Double
            let whScore: Double
            let ctrlCost: Double
            let warbleHz: Double
            let swingDb: Double
            let hfWhine: Double
            let flatness: Double
            let splDba: Double
            let alphaRpm: Double
            let betaRpm: Double
        }

        var rows: [AlphaBetaHuntRow] = []
        var avoidBandsA: [(Int, Int)] = []
        var avoidBandsB: [(Int, Int)] = []

        for (idx, tr) in trialPlan.enumerated() {
            if Task.isCancelled { break }
            let tag = tr.spread ? " [CaseSpread]" : ""
            busyLabel = "α+β Hunt \(idx + 1)/\(trialPlan.count): α=\(tr.pa)% β=\(tr.pb)%\(tag)"

            var skipThermally = false
            if hosts.contains("alpha"), let tc = await fleet.readTctlOnly("alpha"), tc >= 92.0 && tr.pa < 94 {
                log("α Tctl=\(String(format: "%.1f", tc))°C >= 92°C — skipping α=\(tr.pa)%")
                skipThermally = true
            }
            if hosts.contains("beta"), let tc = await fleet.readTctlOnly("beta"), tc >= 92.0 && tr.pb < 94 {
                log("β Tctl=\(String(format: "%.1f", tc))°C >= 92°C — skipping β=\(tr.pb)%")
                skipThermally = true
            }
            if skipThermally { continue }

            let baseCase = max(45, min(91, (max(alphaState.caseDuty, betaState.caseDuty) > 40 ? max(alphaState.caseDuty, betaState.caseDuty) : 88) - 9))
            let spreadMap: [Int: Int]? = tr.spread ? [0: baseCase, 1: min(100, baseCase + 3), 2: min(100, baseCase + 6), 4: min(100, baseCase + 9)] : nil

            var rpmA = AcousticEngine.interpolateTable(aFp.pwmToRpm, x: Double(tr.pa))
            var rpmB = AcousticEngine.interpolateTable(bFp.pwmToRpm, x: Double(tr.pb))
            if hosts.contains("alpha") {
                if let tA = try? await fleet.setHostFanDuties("alpha", cpuDuty: tr.pa, caseDuties: spreadMap), let sr = tA.sysFan3 {
                    rpmA = sr
                }
            }
            if hosts.contains("beta") {
                if let tB = try? await fleet.setHostFanDuties("beta", cpuDuty: tr.pb, caseDuties: spreadMap), let sr = tB.sysFan3 {
                    rpmB = sr
                }
            }

            try? await Task.sleep(nanoseconds: 3_500_000_000)
            let samples = mic.latestSamples(seconds: 3.5)
            guard samples.count >= 48_000 else { continue }
            let engine = self.dsp
            let extraHints = buildExtraFanHints(alphaRpm: rpmA, betaRpm: rpmB)
            let snap = await Task.detached(priority: .userInitiated) {
                engine.analyze(samples: samples, sampleRate: 48_000.0, alphaRpmHint: rpmA, betaRpmHint: rpmB, extraFanHints: extraHints)
            }.value

            let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .alphaBetaHF)
            let aBpf = rpmA / 60.0 * Double(aFp.inferredBladeCount)
            let bBpf = rpmB / 60.0 * Double(bFp.inferredBladeCount)
            let ctrl = AcousticEngine.computeControllableScore(snapshot: snap, alphaBpfHz: aBpf, betaBpfHz: bBpf, staticBgHz: bgHz, majorHarmony: majorHarmonyMode)
            let combined = wh.score * 0.65 + ctrl.cost * 0.35

            if wh.maxWarbleSwing >= 8.5 || snap.hfWhineScore >= 48.0 {
                let rAi = Int(round(rpmA))
                let rBi = Int(round(rpmB))
                if rAi >= 3200 && rAi <= 9200 { avoidBandsA.append((rAi - 110, rAi + 110)) }
                if rBi >= 3200 && rBi <= 9200 { avoidBandsB.append((rBi - 110, rBi + 110)) }
            }

            rows.append(AlphaBetaHuntRow(
                pa: tr.pa, pb: tr.pb, spread: tr.spread,
                score: combined, whScore: wh.score, ctrlCost: ctrl.cost,
                warbleHz: wh.maxWarbleHz, swingDb: wh.maxWarbleSwing,
                hfWhine: snap.hfWhineScore, flatness: snap.spectralFlatness,
                splDba: snap.splDba, alphaRpm: rpmA, betaRpm: rpmB
            ))
            appendExperimentRecord(ExperimentRecord(
                phase: "α+β Hunt",
                hypothesis: "Test α=\(tr.pa)% β=\(tr.pb)%\(tag) (\(wh.maxWarbleBand))",
                target: "α+β",
                setting: "α=\(tr.pa)% β=\(tr.pb)%",
                beforeScore: baseScoreRef ?? combined,
                afterScore: combined,
                deltaDba: snap.splDba - (baseDbaRef ?? snap.splDba),
                deltaSwingDb: wh.maxWarbleSwing - (baseSwingRef ?? wh.maxWarbleSwing),
                deltaHfWhine: snap.hfWhineScore - (baseHfRef ?? snap.hfWhineScore),
                verdict: "TRIAL"
            ))
            log(String(format: "α+β Hunt %d/%d (%d%%/%d%%%@): score=%.1f | warble=%.2fHz %.1fdB [%@] | HF=%.0f | Flat=%.0f%%",
                       idx + 1, trialPlan.count, tr.pa, tr.pb, tag, combined, wh.maxWarbleHz, wh.maxWarbleSwing, wh.maxWarbleBand, snap.hfWhineScore, snap.spectralFlatness * 100.0))
        }

        guard !rows.isEmpty, !Task.isCancelled else {
            await restorePausedHosts()
            return
        }
        rows.sort { $0.score < $1.score }
        self.alphaBetaHunterResults = rows.map { ($0.pa, $0.pb, $0.spread, $0.score, $0.warbleHz, $0.swingDb, $0.hfWhine, $0.splDba) }

        if let win = rows.first {
            let winCand = ChordCandidate(
                alphaPwm: win.pa, betaPwm: win.pb,
                alphaEstRpm: win.alphaRpm, betaEstRpm: win.betaRpm,
                ratioLabel: String(format: "%.2f", min(win.alphaRpm, win.betaRpm) / max(win.alphaRpm, win.betaRpm, 1.0)),
                predictedCost: win.score, predictedDissonance: win.hfWhine, predictedBeatHz: win.warbleHz,
                measuredDba: win.splDba, measuredDissonance: win.hfWhine, measuredBeatHz: win.warbleHz,
                measuredSwingDb: win.swingDb, measuredCost: win.score,
                note: win.spread ? "HF Hunt Winner (CaseSpread)" : "HF Hunt Winner"
            )
            var mergedCands = candidates.filter { !($0.alphaPwm == win.pa && $0.betaPwm == win.pb) }
            mergedCands.insert(winCand, at: 0)
            self.candidates = Array(mergedCands.prefix(6))

            let curves = AcousticOptimizer.synthesizeScalingCurves(
                alpha: aFp,
                beta: bFp,
                staticBgHz: bgHz,
                liveWinner: winCand,
                currentAlphaTctl: alphaState.tctl,
                currentBetaTctl: betaState.tctl
            )
            self.synthesizedCurves = curves

            if autoApply {
                func mergeBands(existing: String, extra: [(Int, Int)]) -> String {
                    var parsed: [(Int, Int)] = existing.split(separator: ",").compactMap { seg in
                        let p = seg.split(separator: ":")
                        guard p.count == 2, let lo = Int(p[0]), let hi = Int(p[1]) else { return nil }
                        return (lo, hi)
                    }
                    parsed.append(contentsOf: extra)
                    guard !parsed.isEmpty else { return "" }
                    parsed.sort { $0.0 < $1.0 }
                    var out: [(Int, Int)] = []
                    for iv in parsed {
                        if let last = out.last, iv.0 <= last.1 + 40 {
                            out[out.count - 1] = (last.0, max(last.1, iv.1))
                        } else {
                            out.append(iv)
                        }
                    }
                    return out.prefix(6).map { "\($0.0):\($0.1)" }.joined(separator: ",")
                }
                let finalAvoidA = mergeBands(existing: curves.avoidRpmBandsAlpha, extra: avoidBandsA)
                let finalAvoidB = mergeBands(existing: curves.avoidRpmBandsBeta, extra: avoidBandsB)
                busyLabel = "Applying α+β winner (α=\(win.pa)% β=\(win.pb)% + v3 noise-shaping)..."
                do {
                    if hosts.contains("alpha") {
                        try await fleet.applyConfig(
                            host: "alpha",
                            rpmTable: alphaFingerprint?.pwmToRpm,
                            harmonicRatios: curves.harmonicRatios,
                            cpuCurve: curves.alphaCurve,
                            avoidRpmBands: finalAvoidA,
                            caseCurve: curves.caseCurve,
                            emergencyC: curves.alphaEmergencyC,
                            caseSpreadOffsets: "0,3,6,9",
                            syncDaemon: true
                        )
                        pausedHosts.remove("alpha")
                    }
                    if hosts.contains("beta") {
                        try await fleet.applyConfig(
                            host: "beta",
                            rpmTable: betaFingerprint?.pwmToRpm,
                            harmonicRatios: curves.harmonicRatios,
                            cpuCurve: curves.betaCurve,
                            avoidRpmBands: finalAvoidB,
                            caseCurve: curves.caseCurve,
                            caseSpreadOffsets: "0,3,6,9",
                            syncDaemon: true
                        )
                        pausedHosts.remove("beta")
                    }
                    log("Applied α+β HF Hunt curves + CaseSpread(0,3,6,9) + v3 broadband daemon (α=\(curves.alphaCurve) | β=\(curves.betaCurve))")
                    appendExperimentRecord(ExperimentRecord(
                        phase: "α+β Winner",
                        hypothesis: "Applied α=\(win.pa)% β=\(win.pb)% + CaseSpread",
                        target: "α+β",
                        setting: "α=\(win.pa)% β=\(win.pb)%",
                        beforeScore: baseScoreRef ?? win.score,
                        afterScore: win.score,
                        deltaDba: win.splDba - (baseDbaRef ?? win.splDba),
                        deltaSwingDb: win.swingDb - (baseSwingRef ?? win.swingDb),
                        deltaHfWhine: win.hfWhine - (baseHfRef ?? win.hfWhine),
                        verdict: "KEPT"
                    ))
                } catch {
                    log("α+β Hunt apply error: \(error.localizedDescription)")
                }
            }
        }
        await restorePausedHosts()
    }

    func runFullFleetHuntAndCalibrate() {
        let hosts = selectedHosts()
        let cpuHosts = selectedCpuHosts()
        let huntDelta = hosts.contains("delta")
        guard !hosts.isEmpty else {
            log("Switch Target off 'Listen Only' before running Full-Fleet Hunt")
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            busyLabel = "Starting Full-Fleet Acoustic Hunt (50–8000 Hz)..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            if !micActive {
                busyLabel = "Starting microphone..."
                await startMic()
                guard micActive else {
                    log("Full-Fleet Hunt aborted — microphone unavailable")
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            let baseSnap = snapshot

            var zetaUnlockedForFleet = false
            for h in hosts {
                if Task.isCancelled { return }
                let hasSudo = await fleet.checkSudo(h)
                if h == "zeta" {
                    if hasSudo {
                        zetaUnlockedForFleet = true
                    } else {
                        busyLabel = "Approve Duo push on phone for Zeta..."
                        log("Requesting Duo push for zeta (30m) — approve on phone...")
                        let res = await fleet.unlockDuo30m("zeta")
                        if res.ok {
                            zetaUnlockedForFleet = true
                            log("zeta Duo UNLOCKED (30m)")
                            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
                        } else if hosts.count == 1 {
                            log("Full-Fleet Hunt aborted — zeta Duo unlock failed: \(res.message)")
                            return
                        } else {
                            log("Zeta skipped (Duo locked) — continuing α+β+δ hunt")
                        }
                    }
                    continue
                }
                if !hasSudo {
                    busyLabel = "Approve Duo push on phone for \(h.capitalized)..."
                    log("Requesting Duo push for \(h) (30m) — approve on phone...")
                    let res = await fleet.unlockDuo30m(h)
                    guard res.ok else {
                        log("Full-Fleet Hunt aborted — \(h) Duo unlock failed: \(res.message)")
                        return
                    }
                    log("\(h) Duo UNLOCKED (30m)")
                    await refreshFleet(checkDuo: true, includeDeltaZeta: true)
                }
            }

            if !cpuHosts.isEmpty && !Task.isCancelled {
                await executeAlphaBetaWarbleHunt(hosts: cpuHosts, autoApply: true)
            }
            if huntDelta && !Task.isCancelled {
                await executeDeltaWarbleHunt(autoApply: true)
            }
            if hosts.contains("zeta") && zetaUnlockedForFleet && !Task.isCancelled {
                _ = await executeZetaMajorChordHunt(autoApply: true)
            }

            await restorePausedHosts()
            busyLabel = "Verifying settled fleet acoustics (4s)..."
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
                self.roomDiagnosis = AcousticEngine.diagnoseRoomClashes(snapshot: postSnap)
                let bCost = baseSnap.map { String(format: "%.1f", $0.compositeCost) } ?? "--"
                let bHf = baseSnap.map { String(format: "%.0f", $0.hfWhineScore) } ?? "--"
                let bSwing = baseSnap.map { String(format: "%.1f", max($0.beatSwingDb, $0.narrowbandSwingDb)) } ?? "--"
                log(String(format: "Full-Fleet Hunt complete! Cost %@→%.1f | Swing %@→%.1f dB | HF Whine %@→%.0f | Flat %.0f%%",
                           bCost, postSnap.compositeCost,
                           bSwing, max(postSnap.beatSwingDb, postSnap.narrowbandSwingDb),
                           bHf, postSnap.hfWhineScore,
                           postSnap.spectralFlatness * 100.0))
            }
        }
    }

    func appendExperimentRecord(_ rec: ExperimentRecord) {
        experimentLog.insert(rec, at: 0)
        if experimentLog.count > 60 {
            experimentLog.removeLast(experimentLog.count - 60)
        }
    }

    func clearExperimentLog() {
        experimentLog.removeAll()
        exploredExperimentKeys.removeAll()
        log("Cleared active experiment ledger")
    }

    func runActiveExperimentCycle() {
        let hosts = selectedHosts()
        let cpuHosts = selectedCpuHosts()
        let allowDelta = hosts.contains("delta")
        let allowZeta = hosts.contains("zeta")
        guard !hosts.isEmpty else {
            log("Switch Target off 'Listen Only' before running experiments")
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            isBusy = true
            rightTabMode = 3
            busyLabel = "Starting closed-loop experiment cycle..."
            defer {
                Task { await self.restorePausedHosts() }
                self.isBusy = false
                self.busyLabel = ""
            }
            if !micActive {
                await startMic()
                guard micActive else {
                    log("Experiments aborted — microphone unavailable")
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }

            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            let baseSamples = mic.latestSamples(seconds: 4.0)
            guard baseSamples.count >= 48_000 else {
                log("Waiting for 4s mic buffer before running experiments")
                return
            }
            let engine = self.dsp
            let aRpm0 = alphaState.cpuRpm
            let bRpm0 = betaState.cpuRpm
            let baseHints = buildExtraFanHints()
            let baseSnap = await Task.detached(priority: .userInitiated) {
                engine.analyze(samples: baseSamples, sampleRate: 48_000.0, alphaRpmHint: aRpm0, betaRpmHint: bRpm0, extraFanHints: baseHints)
            }.value
            self.snapshot = baseSnap
            self.roomDiagnosis = AcousticEngine.diagnoseRoomClashes(snapshot: baseSnap)

            let baseFull = AcousticEngine.computeWarbleHunterScore(snapshot: baseSnap, mode: .fullSpectrum)
            let baseSwing = max(baseSnap.beatSwingDb, baseSnap.narrowbandSwingDb)
            let deltaSudo = await fleet.checkSudo("delta")
            let deltaReady = allowDelta && deltaSudo
            let alphaSudo = await fleet.checkSudo("alpha")
            let alphaReady = cpuHosts.contains("alpha") && alphaSudo
            let betaSudo = await fleet.checkSudo("beta")
            let betaReady = cpuHosts.contains("beta") && betaSudo
            let zetaSudo = allowZeta ? await fleet.checkSudo("zeta") : false
            let zetaReady = allowZeta && zetaState.reachable && (zetaSudo || zetaState.duoUnlocked == true)

            if !cpuHosts.isEmpty && !alphaReady && !betaReady {
                appendExperimentRecord(ExperimentRecord(
                    phase: "Gate",
                    hypothesis: "α+β CPU/Case spread trials need Duo sudo",
                    target: "Alpha+Beta",
                    setting: deltaReady ? "Running Delta trials only" : "Unlock Duo 30m",
                    beforeScore: baseFull.score,
                    afterScore: baseFull.score,
                    deltaDba: 0,
                    deltaSwingDb: 0,
                    deltaHfWhine: 0,
                    verdict: "OBSERVED"
                ))
            }

            var anyDeltaMoved = false
            var bestOverallSwingDrop = 0.0

            // --- Part 1: Delta Full-Spectrum Keep/Revert Micro-Experiments ---
            if deltaReady && !Task.isCancelled {
                let curZ0 = max(8, min(14, deltaState.zone0Duty ?? 10))
                let curZ1 = max(75, min(100, deltaState.zone1Duty ?? 100))
                let holdZ1 = (deltaNoctuaAssessment?.isQuietMaxCool ?? true) ? 100 : curZ1
                let roomObs = currentStaticBackgroundHz()
                var z0Trials = [curZ0 - 2, curZ0 - 1, curZ0 + 1, curZ0 + 2].filter { $0 >= 8 && $0 <= 14 && $0 != curZ0 }
                z0Trials = z0Trials.filter { !exploredExperimentKeys.contains("d:\($0):\(holdZ1)") }
                if z0Trials.isEmpty {
                    exploredExperimentKeys = exploredExperimentKeys.filter { !$0.hasPrefix("d:") }
                    z0Trials = [curZ0 - 1, curZ0 + 1, curZ0 == 10 ? 12 : 10].filter { $0 >= 8 && $0 <= 14 && $0 != curZ0 }
                }
                var deltaTrials: [(z0: Int, z1: Int, hyp: String)] = z0Trials.prefix(3).map {
                    ($0, holdZ1, "Test Delta Case z0=\($0)% (Noctua \(holdZ1)% held)")
                }
                if deltaNoctuaAssessment == nil {
                    deltaTrials.append((curZ0, 80, "Autodetect Noctua z1=80% acoustic delta vs 100%"))
                    deltaTrials.append((curZ0, 100, "Autodetect Noctua z1=100% max-cool check"))
                } else if deltaNoctuaAssessment?.isQuietMaxCool == false {
                    let altZ1 = curZ1 >= 95 ? 85 : 100
                    deltaTrials.append((curZ0, altZ1, "Test Delta Noctua z1=\(altZ1)% vs 2x/HF smoothness"))
                }

                do {
                    pausedHosts.insert("delta")
                    try await fleet.pauseDeltaDaemon()
                    var dResults: [(z0: Int, z1: Int, score: Double, snap: AcousticSnapshot, hyp: String, peakDba: Double?)] = []
                    for (idx, tr) in deltaTrials.enumerated() {
                        if Task.isCancelled { break }
                        exploredExperimentKeys.insert("d:\(tr.z0):\(tr.z1)")
                        busyLabel = "🧪 Exp δ \(idx + 1)/\(deltaTrials.count): z0=\(tr.z0)% z1=\(tr.z1)%"
                        let tel = try await fleet.setDeltaZonesAndReadTelemetry(z0: tr.z0, z1: tr.z1)
                        if (tel.gpuC ?? 0) >= 84.0 || (tel.cpuC ?? 0) >= 89.0 || (tel.ttC ?? 0) >= 87.0 {
                            appendExperimentRecord(ExperimentRecord(
                                phase: "Optimize", hypothesis: tr.hyp, target: "Delta",
                                setting: "z0=\(tr.z0)% z1=\(tr.z1)%",
                                beforeScore: baseFull.score, afterScore: baseFull.score,
                                deltaDba: 0, deltaSwingDb: 0, deltaHfWhine: 0, verdict: "THERMAL_SKIP"
                            ))
                            break
                        }
                        if tel.stalled { continue }
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        let s = mic.latestSamples(seconds: 3.5)
                        guard s.count >= 48_000 else { continue }
                        let stepTT = tel.bhRpms.isEmpty ? deltaState.blackholeRpms : tel.bhRpms
                        var hints = buildExtraFanHints(overrideBlackholeRpms: stepTT)
                        for (fn, rpm) in tel.fans.sorted(by: { $0.key < $1.key }) where rpm > 400 {
                            hints.append(FanRpmHint(label: "Delta \(fn)", rpm: rpm, blades: fn == "FANB" ? [9, 7] : [7, 9, 5]))
                        }
                        let aR = alphaState.cpuRpm
                        let bR = betaState.cpuRpm
                        let snap = await Task.detached(priority: .userInitiated) {
                            engine.analyze(samples: s, sampleRate: 48_000.0, alphaRpmHint: aR, betaRpmHint: bR, extraFanHints: hints)
                        }.value
                        let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .fullSpectrum)
                        let ttSc = AcousticEngine.computeDeltaTTScore(fans: tel.fans, ttRpms: stepTT, z0: tr.z0, z1: tr.z1, snapshot: snap, roomObstacleHz: roomObs, majorHarmony: majorHarmonyMode)
                        let trialScore = wh.score * 0.75 + ttSc.cost * 0.25
                        let swingDrop = baseSwing - max(snap.beatSwingDb, snap.narrowbandSwingDb)
                        bestOverallSwingDrop = max(bestOverallSwingDrop, swingDrop)
                        let fanbBpf = tel.fans["FANB"].map { $0 * 9.0 / 60.0 }
                        let fanbPeak: Double? = snap.topPeaks.first(where: { pk in
                            pk.sourceHint.contains("FANB") || (fanbBpf != nil && abs(pk.freqHz - fanbBpf!) <= 15.0)
                        })?.levelDba
                        dResults.append((tr.z0, tr.z1, wh.score, snap, tr.hyp, fanbPeak))
                        appendExperimentRecord(ExperimentRecord(
                            phase: "Optimize",
                            hypothesis: tr.hyp,
                            target: "Delta",
                            setting: "z0=\(tr.z0)% z1=\(tr.z1)%",
                            beforeScore: baseFull.score,
                            afterScore: wh.score,
                            deltaDba: snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(snap.beatSwingDb, snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "TRIAL"
                        ))
                        log(String(format: "🧪 δ Exp z0=%d%% z1=%d%%: score %.1f→%.1f | Δ%.1f dBA | ΔHF %.0f",
                                   tr.z0, tr.z1, baseFull.score, trialScore, snap.splDba - baseSnap.splDba, snap.hfWhineScore - baseSnap.hfWhineScore))
                    }

                    if deltaNoctuaAssessment == nil {
                        let z1Samples = dResults.filter { $0.z0 == curZ0 && ($0.z1 == 80 || $0.z1 == 100) }
                        if z1Samples.count >= 2 {
                            let z0OnlyRows = dResults.filter { $0.z1 == holdZ1 }
                            let z0RefDba: Double? = z0OnlyRows.count >= 2
                                ? ((z0OnlyRows.map(\.snap.splDba).max() ?? 0) - (z0OnlyRows.map(\.snap.splDba).min() ?? 0))
                                : nil
                            let pts = z1Samples.map {
                                (duty: $0.z1, splDba: $0.snap.splDba, swingDb: max($0.snap.beatSwingDb, $0.snap.narrowbandSwingDb), score: $0.score, zonePeakDba: $0.peakDba)
                            }
                            let assessed = AcousticEngine.classifyCoolingZoneAcousticImpact(
                                zoneName: "Delta Noctua (z1)",
                                sweepPoints: pts,
                                referenceLoudZoneDeltaDba: z0RefDba
                            )
                            self.deltaNoctuaAssessment = assessed
                            appendExperimentRecord(ExperimentRecord(
                                phase: "Zone Autodetect",
                                hypothesis: assessed.reason,
                                target: "Delta Noctua",
                                setting: assessed.isQuietMaxCool ? "z1=100% MAX COOL" : "z1=\(assessed.recommendedTargetDuty)%",
                                beforeScore: baseFull.score,
                                afterScore: z1Samples.last?.score ?? baseFull.score,
                                deltaDba: assessed.deltaDbaAcrossSweep,
                                deltaSwingDb: 0,
                                deltaHfWhine: 0,
                                verdict: assessed.isQuietMaxCool ? "MAX_COOL" : "TUNED"
                            ))
                            log("Autodetected: \(assessed.reason)")
                        }
                    }

                    let quietZ1Max = deltaNoctuaAssessment?.isQuietMaxCool ?? true
                    let eligibleD = quietZ1Max ? dResults.filter { $0.z1 == 100 } : dResults
                    let bestD = (eligibleD.isEmpty ? dResults : eligibleD).min(by: { $0.score < $1.score })
                    let keepDelta = (bestD != nil) && (bestD!.score < baseFull.score - 0.8)
                    if keepDelta, let win = bestD {
                        anyDeltaMoved = true
                        let z0Cap = max(12, min(14, win.z0 + 1))
                        let winZ1 = quietZ1Max ? 100 : win.z1
                        let profObj: [String: Any] = [
                            "schema": "gpufand-acoustic-profile/v1",
                            "source": "fansymphony-experiment-v2",
                            "ts": Date().timeIntervalSince1970,
                            "best_z0": win.z0,
                            "best_z1": winZ1,
                            "z1_silent_max_cool": quietZ1Max,
                            "hf_whine_score": win.snap.hfWhineScore,
                            "spectral_flatness": win.snap.spectralFlatness,
                            "z0_penalty": ["\(win.z0)": 0.0],
                            "z1_penalty": ["\(winZ1)": 0.0]
                        ]
                        if let pData = try? JSONSerialization.data(withJSONObject: profObj, options: [.prettyPrinted, .sortedKeys]) {
                            try await fleet.uploadDeltaAcousticProfile(jsonData: pData)
                        }
                        try await fleet.applyDeltaPolicy(z0Max: z0Cap, z1Auto: !quietZ1Max, z1Fixed: winZ1, z1Min: quietZ1Max ? 100 : 85)
                        pausedHosts.remove("delta")
                        appendExperimentRecord(ExperimentRecord(
                            phase: "Delta Winner",
                            hypothesis: "Kept \(win.hyp)",
                            target: "Delta",
                            setting: "z0=\(win.z0)% z1=\(winZ1)%",
                            beforeScore: baseFull.score,
                            afterScore: win.score,
                            deltaDba: win.snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(win.snap.beatSwingDb, win.snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: win.snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "KEPT"
                        ))
                        log("🧪 KEPT Delta winner z0=\(win.z0)% z1=\(winZ1)% (score \(String(format: "%.1f → %.1f", baseFull.score, win.score)))")
                    } else {
                        if let bestTried = bestD {
                            appendExperimentRecord(ExperimentRecord(
                                phase: "Delta Result",
                                hypothesis: "Kept baseline (trials did not beat baseline)",
                                target: "Delta",
                                setting: "z0=\(bestTried.z0)% z1=\(quietZ1Max ? 100 : bestTried.z1)%",
                                beforeScore: baseFull.score,
                                afterScore: bestTried.score,
                                deltaDba: bestTried.snap.splDba - baseSnap.splDba,
                                deltaSwingDb: max(bestTried.snap.beatSwingDb, bestTried.snap.narrowbandSwingDb) - baseSwing,
                                deltaHfWhine: bestTried.snap.hfWhineScore - baseSnap.hfWhineScore,
                                verdict: "REVERTED"
                            ))
                        }
                        await restorePausedHosts()
                    }
                } catch {
                    log("🧪 Delta experiment error: \(error.localizedDescription)")
                    await restorePausedHosts()
                }
            }

            // --- Part 2: Alpha + Beta CaseSpread & Detune Micro-Experiments ---
            let activeCpu = [alphaReady ? "alpha" : nil, betaReady ? "beta" : nil].compactMap { $0 }
            if !activeCpu.isEmpty && !Task.isCancelled {
                let aFp = alphaFingerprint ?? defaultAlphaFingerprint()
                let bFp = betaFingerprint ?? defaultBetaFingerprint()
                let bgHz = currentStaticBackgroundHz()
                let curA = max(60, min(98, alphaState.cpuDuty > 35 ? alphaState.cpuDuty : 84))
                let curB = max(48, min(95, betaState.cpuDuty > 35 ? betaState.cpuDuty : 64))
                let aTctl = alphaState.tctl ?? 85.0
                let bTctl = betaState.tctl ?? 85.0
                let minSafeA = aTctl >= 88.0 ? 84 : (aTctl >= 84.0 ? 76 : 66)
                let minSafeB = bTctl >= 88.0 ? 72 : (bTctl >= 84.0 ? 60 : 52)
                let baseAbWh = AcousticEngine.computeWarbleHunterScore(snapshot: baseSnap, mode: .alphaBetaHF)

                let topH = AcousticOptimizer.suggestTopChords(
                    alpha: aFp, beta: bFp,
                    alphaMinPwm: minSafeA, alphaMaxPwm: 96,
                    betaMinPwm: minSafeB, betaMaxPwm: 88,
                    maxCandidates: 2,
                    majorHarmony: majorHarmonyMode
                )
                let altB = max(minSafeB, min(88, curB >= 68 ? curB - 5 : curB + 5))
                var cpuTrials: [(pa: Int, pb: Int, spread: Bool, hyp: String)] = [
                    (curA, curB, true, "Stagger α/β case fans (0/+3/+6/+9) off 100% unison"),
                    (curA, altB, true, "Detune β CPU → \(altB)% + CaseSpread vs HF/2x-4x clash")
                ]
                if let top = topH.first, !(top.alphaPwm == curA && top.betaPwm == altB) {
                    cpuTrials.append((top.alphaPwm, top.betaPwm, true, "Test \(top.ratioLabel) chord α=\(top.alphaPwm)% β=\(top.betaPwm)% + CaseSpread"))
                }

                var pausedOk = true
                for h in activeCpu {
                    do {
                        pausedHosts.insert(h)
                        try await fleet.pauseDaemonForControl(h)
                    } catch {
                        log("🧪 α+β pause error on \(h): \(error.localizedDescription)")
                        pausedOk = false
                    }
                }
                if pausedOk {
                    struct AbTrialRes {
                        let pa: Int
                        let pb: Int
                        let spread: Bool
                        let score: Double
                        let snap: AcousticSnapshot
                        let rpmA: Double
                        let rpmB: Double
                        let hyp: String
                    }
                    var abResults: [AbTrialRes] = []
                    for (idx, tr) in cpuTrials.enumerated() {
                        if Task.isCancelled { break }
                        busyLabel = "🧪 Exp α+β \(idx + 1)/\(cpuTrials.count): α=\(tr.pa)% β=\(tr.pb)%"
                        if activeCpu.contains("alpha"), let tc = await fleet.readTctlOnly("alpha"), tc >= 92.0 && tr.pa < 94 {
                            appendExperimentRecord(ExperimentRecord(
                                phase: "Optimize", hypothesis: tr.hyp, target: "α+β",
                                setting: "α=\(tr.pa)% β=\(tr.pb)%", beforeScore: baseAbWh.score, afterScore: baseAbWh.score,
                                deltaDba: 0, deltaSwingDb: 0, deltaHfWhine: 0, verdict: "THERMAL_SKIP"
                            ))
                            continue
                        }
                        if activeCpu.contains("beta"), let tc = await fleet.readTctlOnly("beta"), tc >= 92.0 && tr.pb < 94 {
                            appendExperimentRecord(ExperimentRecord(
                                phase: "Optimize", hypothesis: tr.hyp, target: "α+β",
                                setting: "α=\(tr.pa)% β=\(tr.pb)%", beforeScore: baseAbWh.score, afterScore: baseAbWh.score,
                                deltaDba: 0, deltaSwingDb: 0, deltaHfWhine: 0, verdict: "THERMAL_SKIP"
                            ))
                            continue
                        }
                        let baseCase = max(60, min(91, (max(alphaState.caseDuty, betaState.caseDuty) > 40 ? max(alphaState.caseDuty, betaState.caseDuty) : 90) - 9))
                        let cMap: [Int: Int]? = tr.spread ? [0: baseCase, 1: min(100, baseCase + 3), 2: min(100, baseCase + 6), 4: min(100, baseCase + 9)] : nil
                        var rA = AcousticEngine.interpolateTable(aFp.pwmToRpm, x: Double(tr.pa))
                        var rB = AcousticEngine.interpolateTable(bFp.pwmToRpm, x: Double(tr.pb))
                        if activeCpu.contains("alpha") {
                            if let tA = try? await fleet.setHostFanDuties("alpha", cpuDuty: tr.pa, caseDuties: cMap), let sr = tA.sysFan3 { rA = sr }
                        }
                        if activeCpu.contains("beta") {
                            if let tB = try? await fleet.setHostFanDuties("beta", cpuDuty: tr.pb, caseDuties: cMap), let sr = tB.sysFan3 { rB = sr }
                        }
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        let s = mic.latestSamples(seconds: 3.5)
                        guard s.count >= 48_000 else { continue }
                        let hints = buildExtraFanHints(alphaRpm: rA, betaRpm: rB)
                        let snap = await Task.detached(priority: .userInitiated) {
                            engine.analyze(samples: s, sampleRate: 48_000.0, alphaRpmHint: rA, betaRpmHint: rB, extraFanHints: hints)
                        }.value
                        let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .alphaBetaHF)
                        let swingDrop = baseSwing - max(snap.beatSwingDb, snap.narrowbandSwingDb)
                        bestOverallSwingDrop = max(bestOverallSwingDrop, swingDrop)
                        abResults.append(AbTrialRes(pa: tr.pa, pb: tr.pb, spread: tr.spread, score: wh.score, snap: snap, rpmA: rA, rpmB: rB, hyp: tr.hyp))
                        appendExperimentRecord(ExperimentRecord(
                            phase: "Optimize",
                            hypothesis: tr.hyp,
                            target: "α+β",
                            setting: "α=\(tr.pa)% β=\(tr.pb)%\(tr.spread ? " Spread" : "")",
                            beforeScore: baseAbWh.score,
                            afterScore: wh.score,
                            deltaDba: snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(snap.beatSwingDb, snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "TRIAL"
                        ))
                        log(String(format: "🧪 α+β Exp α=%d%% β=%d%%: score %.1f→%.1f | Δ%.1f dBA | ΔHF %.0f",
                                   tr.pa, tr.pb, baseAbWh.score, wh.score, snap.splDba - baseSnap.splDba, snap.hfWhineScore - baseSnap.hfWhineScore))
                    }
                    let bestAb = abResults.min(by: { $0.score < $1.score })
                    let keepAb = (bestAb != nil) && (bestAb!.score < baseAbWh.score - 1.0)
                    if keepAb, let win = bestAb {
                        appendExperimentRecord(ExperimentRecord(
                            phase: "α+β Winner",
                            hypothesis: "Kept \(win.hyp)",
                            target: "α+β",
                            setting: "α=\(win.pa)% β=\(win.pb)%\(win.spread ? " Spread" : "")",
                            beforeScore: baseAbWh.score,
                            afterScore: win.score,
                            deltaDba: win.snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(win.snap.beatSwingDb, win.snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: win.snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "KEPT"
                        ))
                    } else if let bestTried = bestAb {
                        appendExperimentRecord(ExperimentRecord(
                            phase: "α+β Result",
                            hypothesis: "Kept baseline (trials did not beat baseline)",
                            target: "α+β",
                            setting: "α=\(bestTried.pa)% β=\(bestTried.pb)%",
                            beforeScore: baseAbWh.score,
                            afterScore: bestTried.score,
                            deltaDba: bestTried.snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(bestTried.snap.beatSwingDb, bestTried.snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: bestTried.snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "REVERTED"
                        ))
                    }
                    if keepAb, let win = bestAb {
                        let winCand = ChordCandidate(
                            alphaPwm: win.pa, betaPwm: win.pb,
                            alphaEstRpm: win.rpmA, betaEstRpm: win.rpmB,
                            ratioLabel: String(format: "%.2f", min(win.rpmA, win.rpmB) / max(win.rpmA, win.rpmB, 1.0)),
                            predictedCost: win.score, predictedDissonance: win.snap.hfWhineScore, predictedBeatHz: win.snap.dominantBeatHz,
                            measuredDba: win.snap.splDba, measuredDissonance: win.snap.hfWhineScore, measuredBeatHz: win.snap.dominantBeatHz,
                            measuredSwingDb: max(win.snap.beatSwingDb, win.snap.narrowbandSwingDb), measuredCost: win.score,
                            note: "Experiment KEPT"
                        )
                        let curves = AcousticOptimizer.synthesizeScalingCurves(
                            alpha: aFp, beta: bFp, staticBgHz: bgHz, liveWinner: winCand,
                            currentAlphaTctl: alphaState.tctl, currentBetaTctl: betaState.tctl,
                            majorHarmony: majorHarmonyMode
                        )
                        self.synthesizedCurves = curves
                        do {
                            if activeCpu.contains("alpha") {
                                try await fleet.applyConfig(
                                    host: "alpha", rpmTable: alphaFingerprint?.pwmToRpm,
                                    harmonicRatios: curves.harmonicRatios, cpuCurve: curves.alphaCurve,
                                    avoidRpmBands: curves.avoidRpmBandsAlpha, caseCurve: curves.caseCurve,
                                    emergencyC: curves.alphaEmergencyC, caseSpreadOffsets: "0,3,6,9", syncDaemon: true
                                )
                                pausedHosts.remove("alpha")
                            }
                            if activeCpu.contains("beta") {
                                try await fleet.applyConfig(
                                    host: "beta", rpmTable: betaFingerprint?.pwmToRpm,
                                    harmonicRatios: curves.harmonicRatios, cpuCurve: curves.betaCurve,
                                    avoidRpmBands: curves.avoidRpmBandsBeta, caseCurve: curves.caseCurve,
                                    caseSpreadOffsets: "0,3,6,9", syncDaemon: true
                                )
                                pausedHosts.remove("beta")
                            }
                            log("🧪 KEPT α+β curves + CaseSpread(0,3,6,9) + v3 daemon")
                        } catch {
                            log("🧪 α+β apply failed: \(error.localizedDescription)")
                        }
                    }
                }
                await restorePausedHosts()
            }

            // --- Part 2b: Zeta 35b Blower Upward-Only Major-Chord Experiments ---
            if zetaReady && !Task.isCancelled {
                let nonZetaObs = baseSnap.topPeaks
                    .filter { !$0.sourceHint.contains("Zeta") && $0.freqHz > 120.0 && $0.freqHz <= 6500.0 }
                    .map(\.freqHz)
                let zCands = AcousticOptimizer.suggestZetaMajorChords(
                    tempsC: zetaState.gpuTempsC,
                    livePcts: zetaState.gpuFanPcts,
                    liveRpms: zetaState.gpuFanRpms,
                    roomObstacleHz: nonZetaObs,
                    majorHarmony: majorHarmonyMode,
                    maxCandidates: 5
                )
                let baseDuties = zCands.first?.baseDuties ?? zetaState.gpuFanPcts
                let zTrials = Array(zCands.filter { $0.duties != baseDuties }.prefix(2))
                struct ZTrialRes {
                    let cand: ZetaChordCandidate
                    let score: Double
                    let snap: AcousticSnapshot
                }
                var zResults: [ZTrialRes] = []
                for (idx, zc) in zTrials.enumerated() {
                    if Task.isCancelled { break }
                    let dStr = zc.duties.map(String.init).joined(separator: "/")
                    busyLabel = "🧪 Exp Zeta \(idx + 1)/\(zTrials.count): \(dStr)% [\(zc.chordSummary)]"
                    do {
                        _ = try await fleet.applyZetaBlowerDuties(zc.duties)
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        let s = mic.latestSamples(seconds: 3.5)
                        guard s.count >= 48_000 else { continue }
                        let hints = buildExtraFanHints()
                        let snap = await Task.detached(priority: .userInitiated) {
                            engine.analyze(samples: s, sampleRate: 48_000.0, alphaRpmHint: aRpm0, betaRpmHint: bRpm0, extraFanHints: hints)
                        }.value
                        let wh = AcousticEngine.computeWarbleHunterScore(snapshot: snap, mode: .fullSpectrum)
                        let swingDrop = baseSwing - max(snap.beatSwingDb, snap.narrowbandSwingDb)
                        bestOverallSwingDrop = max(bestOverallSwingDrop, swingDrop)
                        zResults.append(ZTrialRes(cand: zc, score: wh.score, snap: snap))
                        appendExperimentRecord(ExperimentRecord(
                            phase: "Zeta Chord",
                            hypothesis: "\(zc.chordSummary) (\(zc.note))",
                            target: "Zeta",
                            setting: zc.duties.map { "\($0)%" }.joined(separator: "/"),
                            beforeScore: baseFull.score,
                            afterScore: wh.score,
                            deltaDba: snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(snap.beatSwingDb, snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "TRIAL"
                        ))
                    } catch {
                        log("🧪 Zeta trial \(dStr)% error: \(error.localizedDescription)")
                    }
                }
                let bestZ = zResults.min(by: { $0.score < $1.score })
                let keepZ = (bestZ != nil) && (bestZ!.score < baseFull.score - 0.8)
                if keepZ, let winZ = bestZ {
                    _ = try? await fleet.applyZetaBlowerDuties(winZ.cand.duties)
                    appendExperimentRecord(ExperimentRecord(
                        phase: "Zeta Winner",
                        hypothesis: "Kept \(winZ.cand.chordSummary) (\(winZ.cand.note))",
                        target: "Zeta",
                        setting: winZ.cand.duties.map { "\($0)%" }.joined(separator: "/"),
                        beforeScore: baseFull.score,
                        afterScore: winZ.score,
                        deltaDba: winZ.snap.splDba - baseSnap.splDba,
                        deltaSwingDb: max(winZ.snap.beatSwingDb, winZ.snap.narrowbandSwingDb) - baseSwing,
                        deltaHfWhine: winZ.snap.hfWhineScore - baseSnap.hfWhineScore,
                        verdict: "KEPT"
                    ))
                    log("🧪 KEPT Zeta chord \(winZ.cand.duties.map(String.init).joined(separator: "/"))% (score \(String(format: "%.1f → %.1f", baseFull.score, winZ.score)))")
                } else if !zResults.isEmpty {
                    _ = await fleet.restoreZetaAuto()
                    if let bestTried = bestZ {
                        appendExperimentRecord(ExperimentRecord(
                            phase: "Zeta Result",
                            hypothesis: "Restored Auto (trials did not beat baseline)",
                            target: "Zeta",
                            setting: bestTried.cand.duties.map { "\($0)%" }.joined(separator: "/"),
                            beforeScore: baseFull.score,
                            afterScore: bestTried.score,
                            deltaDba: bestTried.snap.splDba - baseSnap.splDba,
                            deltaSwingDb: max(bestTried.snap.beatSwingDb, bestTried.snap.narrowbandSwingDb) - baseSwing,
                            deltaHfWhine: bestTried.snap.hfWhineScore - baseSnap.hfWhineScore,
                            verdict: "REVERTED"
                        ))
                    }
                }
            }

            // --- Part 3: Unmovable / Locked Hardware Causal Attribution ---
            if let inter = baseSnap.dominantInterference, bestOverallSwingDrop < 2.0 {
                let sText = "\(inter.source1) \(inter.source2)"
                if (!zetaReady && sText.contains("Zeta")) || sText.contains("PSU") {
                    appendExperimentRecord(ExperimentRecord(
                        phase: "Causal Probe",
                        hypothesis: String(format: "%.2f Hz beat (%.1f dB @ %.0fHz) tracks %@", inter.beatHz, inter.swingDb, inter.carrierHz, sText.trimmingCharacters(in: .whitespaces)),
                        target: sText.contains("Zeta") ? "Zeta (Locked)" : "PSU (Fixed)",
                        setting: sText.contains("Zeta") ? "Unlock Zeta Duo 30m to tune" : "Not movable by α/β/δ sweeps",
                        beforeScore: baseFull.score,
                        afterScore: baseFull.score,
                        deltaDba: 0,
                        deltaSwingDb: 0,
                        deltaHfWhine: 0,
                        verdict: "UNMOVABLE"
                    ))
                }
            }

            await restorePausedHosts()
            experimentCycleCount += 1
            if anyDeltaMoved { recomputeDeltaTTCandidates() }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await refreshFleet(checkDuo: true, includeDeltaZeta: true)
            let postS = mic.latestSamples(seconds: 4.0)
            if postS.count >= 48_000 {
                let postHints = buildExtraFanHints()
                let aR = alphaState.cpuRpm
                let bR = betaState.cpuRpm
                let postSnap = await Task.detached(priority: .userInitiated) {
                    engine.analyze(samples: postS, sampleRate: 48_000.0, alphaRpmHint: aR, betaRpmHint: bR, extraFanHints: postHints)
                }.value
                self.snapshot = postSnap
                self.roomDiagnosis = AcousticEngine.diagnoseRoomClashes(snapshot: postSnap)
                let postFull = AcousticEngine.computeWarbleHunterScore(snapshot: postSnap, mode: .fullSpectrum)
                log(String(format: "🧪 Cycle #%d done: FullScore %.1f→%.1f | %.1f→%.1f dBA | HF %.0f→%.0f",
                           experimentCycleCount, baseFull.score, postFull.score,
                           baseSnap.splDba, postSnap.splDba,
                           baseSnap.hfWhineScore, postSnap.hfWhineScore))
            }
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
                .frame(minWidth: 1220, minHeight: 820)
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
        VStack(spacing: 8) {
            topToolbar
            kpiStrip
            HStack(spacing: 10) {
                leftChartsColumn
                rightControlColumn
                    .frame(width: 440)
            }
            footerStatusBar
        }
        .padding(10)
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
                    Text("FanSymphony v2.3").font(.headline).bold()
                    Text("Full-Spectrum Major-Chord Hunter & Fleet Coordinator").font(.caption).foregroundColor(.secondary)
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
                    if model.rightTabMode != 3 { model.rightTabMode = 1 }
                    model.recomputeDeltaTTCandidates()
                } else if newTarget == .zeta {
                    model.chordTabIsDeltaTT = false
                    if model.rightTabMode != 3 { model.rightTabMode = 2 }
                    model.recomputeZetaCandidates()
                } else if newTarget == .both || newTarget == .alpha || newTarget == .beta {
                    model.chordTabIsDeltaTT = false
                    if model.rightTabMode != 3 { model.rightTabMode = 0 }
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
                sub: model.chordHarmony.map { String(format: "%@ • Harmony %.0f%%", $0.label, $0.score) } ?? (s?.intervalLabel ?? "--"),
                accent: (s?.dissonanceScore ?? 0) > 45 ? .red : ((model.chordHarmony?.isMajorConsonant == true) ? .green : ((s?.dissonanceScore ?? 0) > 25 ? .yellow : .green))
            )
            kpiCard(
                title: "HF WHINE / SMOOTH",
                value: s.map { String(format: "%.0f / 100", $0.hfWhineScore) } ?? "--",
                sub: s.map { snap in
                    let hfTxt = snap.hfPeakHz.map { String(format: "Peak %.0fHz", $0) } ?? "No HF spikes"
                    return String(format: "%@ • Flat %.0f%%", hfTxt, snap.spectralFlatness * 100.0)
                } ?? "--",
                accent: (s?.hfWhineScore ?? 0) >= 42 ? .red : ((s?.hfWhineScore ?? 0) >= 24 ? .orange : .mint)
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
                    .frame(width: 195)

                    Picker("Range", selection: $model.spectrumFullRange) {
                        Text("2.5 kHz").tag(false)
                        Text("8 kHz Full").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 145)
                    .onChange(of: model.spectrumFullRange) { _, _ in
                        model.waterfallHistory.removeAll()
                    }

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
                let fMax = model.spectrumFullRange ? 8000.0 : 2500.0
                let wfBins = (model.spectrumFullRange ? model.snapshot?.spectrumFullBinsHz : model.snapshot?.spectrumBinsHz) ?? []
                if model.spectrumViewMode == 0 {
                    SpectrumCanvas(snapshot: model.snapshot, baseline: model.baselineSnapshot, fanGuides: guides, fMax: fMax)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.spectrumViewMode == 1 {
                    WaterfallCanvas(rows: model.waterfallHistory, binsHz: wfBins, fanGuides: guides, fMax: fMax)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 4) {
                        SpectrumCanvas(snapshot: model.snapshot, baseline: model.baselineSnapshot, fanGuides: guides, fMax: fMax)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        WaterfallCanvas(rows: model.waterfallHistory, binsHz: wfBins, fanGuides: guides, fMax: fMax)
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
                            Text("7-Band Warble Radar").tag(0)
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
                            VStack(spacing: 2.5) {
                                ForEach(model.snapshot?.warbleBands ?? []) { wb in
                                    let hotColor: Color = wb.swingDb >= 10.0 ? .red : (wb.swingDb >= 5.5 ? .orange : .green)
                                    let isSolo = (model.soloingBandLabel == wb.label)
                                    HStack(spacing: 4) {
                                        Text(wb.label)
                                            .font(.system(size: 10, weight: .bold))
                                            .lineLimit(1)
                                        Text(String(format: "%.1fHz·%.0f%%·%.0fHz", wb.warbleHz, wb.modDepthPct, wb.carrierHz))
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        Text(String(format: "%.1fdB", wb.swingDb))
                                            .font(.system(size: 10, design: .monospaced).bold())
                                            .foregroundColor(hotColor)
                                        Button(isSolo ? "■" : "🔊") {
                                            model.soloBand(label: wb.label, lowHz: wb.lowHz, highHz: wb.highHz)
                                        }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .tint(isSolo ? .red : .cyan)
                                        .disabled(!model.micActive)
                                    }
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(hotColor.opacity(0.11))
                                    .cornerRadius(5)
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
                            ForEach(model.snapshot?.topPeaks.prefix(12) ?? []) { pk in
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
                                        model.soloBand(label: soloKey, lowHz: max(40.0, pk.freqHz - 22.0), highHz: min(8500.0, pk.freqHz + 22.0))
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
            .frame(height: 218)
        }
    }

    private func currentFanGuides() -> [(hz: Double, label: String, color: Color)] {
        var out: [(Double, String, Color)] = []
        let alphaB = Double(max(1, model.alphaState.cpuBlades))
        if let rA = model.alphaState.cpuRpm, rA > 500 {
            out.append((rA * alphaB / 60.0, "αCPU", .cyan))
            if model.spectrumFullRange {
                out.append((rA * (alphaB * 2.0) / 60.0, "α2×", .cyan.opacity(0.75)))
            }
        }
        let betaB = Double(max(1, model.betaState.cpuBlades))
        if let rB = model.betaState.cpuRpm, rB > 500 {
            out.append((rB * betaB / 60.0, "βCPU", .green))
            if model.spectrumFullRange {
                out.append((rB * (betaB * 2.0) / 60.0, "β2×", .green.opacity(0.75)))
            }
        }
        if let f3 = model.deltaState.caseFanRpms["FAN3"], f3 > 400 {
            out.append((f3 * 7.0 / 60.0, "ΔF3", .orange))
        }
        if let fb = model.deltaState.caseFanRpms["FANB"], fb > 400 {
            out.append((fb * 9.0 / 60.0, "ΔNoctua", .mint))
        }
        for (idx, bh) in model.deltaState.blackholeRpms.enumerated() where bh > 400 {
            out.append((bh * 11.0 / 60.0, "BH\(idx)", .purple))
            if model.spectrumFullRange {
                out.append((bh * 22.0 / 60.0, "BH\(idx)2×", .purple.opacity(0.75)))
            }
        }
        for (idx, zr) in model.zetaState.gpuFanRpms.enumerated() where zr > 400 {
            out.append((zr * 35.0 / 60.0, "ζG\(idx)", .pink.opacity(0.85)))
            if model.spectrumFullRange {
                out.append((zr * 15.0 / 60.0, "ζG\(idx)15", .pink.opacity(0.55)))
            }
        }
        return out
    }

    private var rightControlColumn: some View {
        VStack(spacing: 6) {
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
                    zetaControlCard(model.zetaState)
                }
            }
            .padding(8)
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

                if let diag = model.roomDiagnosis {
                    let diagColor: Color = diag.severity == "alert" ? .red : (diag.severity == "watch" ? .orange : .mint)
                    HStack(spacing: 6) {
                        Circle().fill(diagColor).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(diag.headline).font(.caption2).bold().foregroundColor(diagColor).lineLimit(1)
                            Text(diag.detail).font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(diagColor.opacity(0.12))
                    .cornerRadius(6)
                }

                HStack(spacing: 8) {
                    let isDeltaOnly = (model.target == .deltaTT || model.target == .delta)
                    let isZetaOnly = (model.target == .zeta)
                    let isCpuTarget = (model.target == .both || model.target == .alpha || model.target == .beta)
                    let primaryLabel = isDeltaOnly ? "✨ Hunt Delta ↔ TT" : (isZetaOnly ? "✨ Hunt Zeta Chord (35b)" : (isCpuTarget ? "✨ Hunt α+β Warble & HF" : "✨ Full-Fleet Hunt (α+β+δ+ζ)"))
                    Button(action: {
                        if isDeltaOnly {
                            model.runDeltaWarbleHunter()
                        } else if isZetaOnly {
                            model.runZetaMajorChordHunt()
                        } else if isCpuTarget {
                            model.runAlphaBetaWarbleHunter()
                        } else {
                            model.runFullFleetHuntAndCalibrate()
                        }
                    }) {
                        Label(primaryLabel, systemImage: "wand.and.stars")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(isDeltaOnly ? .orange : (isZetaOnly ? .pink : .mint))
                    .disabled(model.isBusy || model.target == .listenOnly)

                    if model.isBusy {
                        Button("Abort & Restore") { model.cancelActiveOperation() }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.large)
                    }
                }

                if !model.isBusy {
                    HStack(spacing: 5) {
                        Button(action: { model.runActiveExperimentCycle() }) {
                            Label("🧪 Exp", systemImage: "flask.fill")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                        .disabled(model.target == .listenOnly)

                        Button(action: { model.runAlphaBetaWarbleHunter() }) {
                            Label("🎯 α+β", systemImage: "waveform.and.magnifyingglass")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.bordered)
                        .tint(.cyan)
                        .controlSize(.small)
                        .disabled(model.target == .listenOnly || model.target == .delta || model.target == .deltaTT || model.target == .zeta)

                        Button(action: { model.runDeltaWarbleHunter() }) {
                            Label("🎯 δ", systemImage: "scope")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.bordered)
                        .tint(.yellow)
                        .controlSize(.small)

                        Button(action: { model.runZetaMajorChordHunt() }) {
                            Label("🎯 ζ", systemImage: "dial.high.fill")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.bordered)
                        .tint(.pink)
                        .controlSize(.small)
                        .disabled(model.target == .listenOnly)
                    }
                }

                HStack(spacing: 8) {
                    Toggle("Auto-Experiment", isOn: $model.continuousExperiments)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                        .tint(.purple)
                    Toggle("Watch", isOn: $model.autoHuntWatch)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                    Toggle("Major Harmony", isOn: $model.majorHarmonyMode)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                        .tint(.green)
                    if model.autoHuntWatch && !model.continuousExperiments {
                        Toggle("Nudge", isOn: $model.autoHuntAutoNudge)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.caption2)
                            .tint(.orange)
                    }
                    Spacer()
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

            // Ranked candidate chords + Synthesized 7-rung scaling curves OR Delta ↔ TT OR Zeta OR Experiments
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Picker("Mode", selection: $model.rightTabMode) {
                        Text("α+β").tag(0)
                        Text("δ").tag(1)
                        Text("ζ").tag(2)
                        Text("🧪 \(model.experimentLog.count)").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 215)
                    .onChange(of: model.rightTabMode) { _, newMode in
                        if newMode == 0 { model.chordTabIsDeltaTT = false }
                        else if newMode == 1 { model.chordTabIsDeltaTT = true }
                    }
                    .onChange(of: model.chordTabIsDeltaTT) { _, isDelta in
                        if model.rightTabMode == 0 || model.rightTabMode == 1 {
                            model.rightTabMode = isDelta ? 1 : 0
                        }
                    }

                    Spacer()
                    if model.rightTabMode == 3 {
                        Button("Clear") { model.clearExperimentLog() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(model.experimentLog.isEmpty)
                    } else if model.rightTabMode == 2 {
                        Button("Recompute") { model.recomputeZetaCandidates() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(model.isBusy)
                        if let bestZ = model.zetaChordCandidates.first, bestZ.duties != bestZ.baseDuties {
                            Button("Apply \(bestZ.duties.map(String.init).joined(separator: "/"))%") {
                                model.applyZetaCandidate(bestZ)
                            }
                            .buttonStyle(.borderedProminent).tint(.pink).controlSize(.small)
                            .disabled(model.isBusy || !(model.zetaState.duoUnlocked == true || model.zetaState.sudoReady))
                        }
                    } else if model.rightTabMode == 1 {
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
                        .disabled(model.isBusy || model.target == .listenOnly || model.target == .delta || model.target == .deltaTT || model.target == .zeta)
                    }
                }
                if model.rightTabMode == 3 {
                    if model.isBusy && !model.busyLabel.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(model.busyLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.purple)
                                .lineLimit(1)
                            Spacer()
                            Text("LIVE")
                                .font(.system(size: 8.5, weight: .bold))
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(Color.purple.opacity(0.22))
                                .foregroundColor(.purple)
                                .cornerRadius(4)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(Color.purple.opacity(0.10))
                        .cornerRadius(6)
                    }
                    if model.experimentLog.isEmpty && !model.isBusy {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No active experiments yet.")
                                .font(.caption).bold()
                            Text("Click 🧪 Exp (or flip Auto-Experiment ON) to test Delta, α/β CaseSpread, and Zeta upward-only Major chords with Keep/Revert.")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8)
                    } else if !model.experimentLog.isEmpty {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(model.experimentLog) { rec in
                                    let vColor: Color = rec.verdict == "KEPT" ? .green : ((rec.verdict == "MAX_COOL" || rec.verdict == "TUNED") ? .mint : (rec.verdict == "TRIAL" ? .cyan : (rec.verdict == "UNMOVABLE" ? .orange : (rec.verdict == "THERMAL_SKIP" ? .red : .secondary))))
                                    HStack(spacing: 6) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(rec.hypothesis).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                                            Text(String(format: "%@ • %@ • %.1f→%.1f • Δ%.1fdBA • ΔHF %.0f",
                                                        rec.target, rec.setting, rec.beforeScore, rec.afterScore, rec.deltaDba, rec.deltaHfWhine))
                                                .font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Text(rec.verdict)
                                            .font(.system(size: 8.5, weight: .bold))
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(vColor.opacity(0.20))
                                            .foregroundColor(vColor)
                                            .cornerRadius(4)
                                    }
                                    .padding(5)
                                    .background(Color(white: 0.16))
                                    .cornerRadius(6)
                                }
                            }
                        }
                    }
                } else if model.rightTabMode == 2 {
                    let zUnlocked = (model.zetaState.duoUnlocked == true || model.zetaState.sudoReady)
                    HStack(spacing: 6) {
                        Button("🎯 Hunt Zeta") { model.runZetaMajorChordHunt() }
                            .buttonStyle(.borderedProminent).tint(.pink).controlSize(.mini)
                            .disabled(model.isBusy)
                        Button("Restore Auto") { model.restoreZetaAuto() }
                            .buttonStyle(.bordered).controlSize(.mini)
                            .disabled(model.isBusy || !zUnlocked)
                        if !FleetRuntimeConfig.shared.zetaBlowerKitDir.isEmpty {
                            Button(model.zetaState.majorDaemonInstalled ? "Rollback 24/7" : "Install 24/7") {
                                model.installZetaMajorDaemon(rollback: model.zetaState.majorDaemonInstalled)
                            }
                            .buttonStyle(.bordered).controlSize(.mini)
                            .tint(model.zetaState.majorDaemonInstalled ? .orange : .mint)
                            .disabled(model.isBusy)
                        }
                        Spacer()
                        if !zUnlocked {
                            Text("Unlock Zeta 30m to apply").font(.system(size: 9)).foregroundColor(.orange)
                        }
                    }
                    if !model.zetaState.gpuTempsC.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(0..<min(4, model.zetaState.gpuTempsC.count), id: \.self) { idx in
                                let t = Int(model.zetaState.gpuTempsC[idx])
                                let p = idx < model.zetaState.gpuFanPcts.count ? model.zetaState.gpuFanPcts[idx] : 0
                                let r = idx < model.zetaState.gpuFanRpms.count ? model.zetaState.gpuFanRpms[idx] : 0
                                let bpf = r * 35.0 / 60.0
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("G\(idx): \(t)°C \(p)%").font(.system(size: 9.5, design: .monospaced)).bold()
                                    Text(r > 400 ? String(format: "%.0fHz %@", bpf, AcousticEngine.musicalNote(forHz: bpf)) : "--")
                                        .font(.system(size: 8.5, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                                }
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background(Color(white: 0.16)).cornerRadius(5)
                            }
                        }
                    }
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(model.zetaChordCandidates) { zc in
                                let dStr = zc.duties.map { "\($0)%" }.joined(separator: "/")
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(dStr)  [\(zc.chordSummary)]")
                                            .font(.caption).bold()
                                        if let mScore = zc.measuredScore {
                                            Text(String(format: "LIVE score %.1f • swing %.1f dB • %.1f dBA",
                                                        mScore, zc.measuredSwingDb ?? 0, zc.measuredDba ?? 0))
                                                .font(.caption2).foregroundColor(.green).lineLimit(1)
                                        } else {
                                            Text(String(format: "Harmony %.0f%% • %@", zc.harmonyScore, zc.note))
                                                .font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Button("Apply") { model.applyZetaCandidate(zc) }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                        .disabled(model.isBusy || !zUnlocked)
                                }
                                .padding(6)
                                .background(Color(white: 0.16))
                                .cornerRadius(6)
                            }
                        }
                    }
                } else if model.rightTabMode == 1 {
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
            .frame(minHeight: 165)
            .padding(8)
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
            .frame(height: 76)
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
            let z1IsMax = !z1AutoOn && ((d.zone1Duty ?? 100) >= 98 || (model.deltaNoctuaAssessment?.isQuietMaxCool ?? false))
            let profOn = d.acousticProfileLoaded ?? false
            HStack(spacing: 4) {
                Text(z1IsMax ? "Cap 8–\(capVal)% • Noctua 100% Max" : "Cap 8–\(capVal)% • Noctua \(d.ttHarmonicZ1.map { "\($0)%" } ?? z1Str)\(z1AutoOn ? "(A)" : "")")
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

                Button(z1AutoOn ? "z1 Auto ✓" : "z1 Max 100% ✓") {
                    model.toggleDeltaNoctuaAuto(!z1AutoOn)
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .tint(.mint)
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

    private func zetaControlCard(_ z: ZetaLiveState) -> some View {
        let rpmText = z.gpuFanRpms.isEmpty
            ? "--"
            : z.gpuFanRpms.map { "\(Int($0))" }.joined(separator: "/") + " RPM"
        let pctText = z.gpuFanPcts.isEmpty
            ? "--"
            : z.gpuFanPcts.map { "\($0)%" }.joined(separator: "/")
        let maxT = z.gpuMaxTempC.map { " • \(Int($0))°C" } ?? ""
        let unlocked = (z.duoUnlocked == true || z.sudoReady)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(z.reachable ? Color.green : Color.gray).frame(width: 6, height: 6)
                Text("Zeta").font(.caption2).bold()
                if z.majorDaemonInstalled {
                    Text("24/7")
                        .font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.mint.opacity(0.22))
                        .foregroundColor(.mint)
                        .cornerRadius(3)
                }
                Spacer()
                if z.duoUnlocked != nil || z.sudoReady {
                    Text(unlocked ? "DUO OPEN" : "LOCKED")
                        .font(.system(size: 8.5, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(unlocked ? Color.green.opacity(0.25) : Color.orange.opacity(0.25))
                        .foregroundColor(unlocked ? .green : .orange)
                        .cornerRadius(4)
                }
            }
            Text("RPM: \(rpmText)")
                .font(.system(size: 10, design: .monospaced))
                .lineLimit(1)
            Text("GPU: \(pctText)\(maxT)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
            if !model.liveZetaClashSummary.isEmpty {
                let isBeat = model.liveZetaClashSummary.contains("Beat") || model.liveZetaClashSummary.contains("Chromatic")
                Text(model.liveZetaClashSummary)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(isBeat ? .orange : .green)
                    .lineLimit(1)
            } else if !z.caseDutyText.isEmpty {
                Text(z.caseDutyText)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                if !unlocked {
                    Button("Unlock Zeta 30m") { model.unlockDuo("zeta") }
                        .buttonStyle(.bordered).controlSize(.mini)
                        .disabled(model.isBusy)
                } else {
                    Button("🎯 Chord") { model.runZetaMajorChordHunt() }
                        .buttonStyle(.bordered).controlSize(.mini).tint(.pink)
                        .disabled(model.isBusy)
                    Button("Auto") { model.restoreZetaAuto() }
                        .buttonStyle(.bordered).controlSize(.mini)
                        .disabled(model.isBusy)
                }
                Spacer()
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
    var fMax: Double = 8000.0

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let minDb: Double = -95.0
            let maxDb: Double = -25.0
            let fMin: Double = 50.0
            let isFull = fMax > 3000.0

            // Grid lines
            let grids = isFull
                ? [100.0, 500.0, 1000.0, 2000.0, 3500.0, 5000.0, 6500.0, 8000.0]
                : [100.0, 250.0, 500.0, 750.0, 1000.0, 1500.0, 2000.0]
            for fGrid in grids where fGrid <= fMax {
                let x = CGFloat((fGrid - fMin) / (fMax - fMin)) * w
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: h - 18))
                ctx.stroke(p, with: .color(.white.opacity(0.08)), lineWidth: 1)
                let lbl = fGrid >= 1000.0 && isFull ? String(format: "%.1fk", fGrid / 1000.0).replacingOccurrences(of: ".0k", with: "k") : "\(Int(fGrid))"
                ctx.draw(Text(lbl).font(.system(size: 9)).foregroundColor(.gray),
                         at: CGPoint(x: min(w - 14, max(12, x)), y: h - 9))
            }

            // Live fan frequency markers (staggered across 2 y-lanes when clustered within 46 px)
            let sortedGuides = fanGuides.filter { $0.hz >= fMin && $0.hz <= fMax }.sorted { $0.hz < $1.hz }
            var lastGuideX: CGFloat = -999.0
            var guideLane = 0
            for g in sortedGuides {
                let x = CGFloat((g.hz - fMin) / (fMax - fMin)) * w
                if abs(x - lastGuideX) < 46.0 {
                    guideLane = (guideLane + 1) % 2
                } else {
                    guideLane = 0
                }
                lastGuideX = x
                let yLbl: CGFloat = guideLane == 0 ? 6.0 : 16.0
                var gp = Path()
                gp.move(to: CGPoint(x: x, y: yLbl + 6.0))
                gp.addLine(to: CGPoint(x: x, y: h - 22))
                ctx.stroke(gp, with: .color(g.color.opacity(0.32)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ctx.draw(Text(g.label).font(.system(size: 8, weight: .bold)).foregroundColor(g.color.opacity(0.85)),
                         at: CGPoint(x: min(w - 18, max(18, x)), y: yLbl))
            }

            // Ghost A/B baseline curve (dashed yellow)
            if let base = baseline {
                let bHz = isFull && !base.spectrumFullBinsHz.isEmpty ? base.spectrumFullBinsHz : base.spectrumBinsHz
                let bDb = isFull && !base.spectrumFullBinsDba.isEmpty ? base.spectrumFullBinsDba : base.spectrumBinsDba
                if bHz.count > 2 {
                    var basePath = Path()
                    for i in 0..<bHz.count {
                        let x = CGFloat((bHz[i] - fMin) / (fMax - fMin)) * w
                        let normY = max(0.0, min(1.0, (bDb[i] - minDb) / (maxDb - minDb)))
                        let y = CGFloat(1.0 - normY) * (h - 22)
                        if i == 0 { basePath.move(to: CGPoint(x: x, y: y)) }
                        else { basePath.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    ctx.stroke(basePath, with: .color(.yellow.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                }
            }

            guard let snap = snapshot else { return }
            let hz = isFull && !snap.spectrumFullBinsHz.isEmpty ? snap.spectrumFullBinsHz : snap.spectrumBinsHz
            let db = isFull && !snap.spectrumFullBinsDba.isEmpty ? snap.spectrumFullBinsDba : snap.spectrumBinsDba
            guard hz.count > 2 else { return }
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
            let visiblePeaks = snap.topPeaks.prefix(8)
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
    var fMax: Double = 8000.0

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
