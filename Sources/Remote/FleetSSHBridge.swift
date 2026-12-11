import Darwin
import Foundation

public enum TargetSelection: String, CaseIterable, Identifiable {
    case all = "All (α+β+δ+ζ)"
    case both = "Alpha + Beta"
    case deltaTT = "Delta ↔ TT"
    case delta = "Delta Only"
    case zeta = "Zeta Only"
    case alpha = "Alpha Only"
    case beta = "Beta Only"
    case listenOnly = "Listen Only"
    public var id: String { rawValue }
}

public struct NodeLiveState: Codable {
    public var host: String = ""
    public var reachable: Bool = false
    public var tctl: Double? = nil
    public var cpuTma: Double? = nil
    public var cpuDuty: Int = 0
    public var localCpuDuty: Int = 0
    public var cpuRpm: Double? = nil
    public var cpuBlades: Int = 9
    public var cpuTargetRpm: Double? = nil
    public var cpuHarmonicMode: String = "-"
    public var cpuTrim: Int = 0
    public var caseDuty: Int = 0
    public var psu0Rpm: Double? = nil
    public var psu1Rpm: Double? = nil
    public var duoUnlocked: Bool? = nil
    public var serviceActive: Bool = true
}

public struct DeltaLiveState: Codable {
    public var reachable: Bool = false
    public var blackholeRpms: [Double] = []
    public var caseFanRpms: [String: Double] = [:]
    public var gpuTempC: Double? = nil
    public var gpuFanPct: Int? = nil
    public var gpuFanRpm: Double? = nil
    public var tctl: Double? = nil
    public var cpuTempC: Double? = nil
    public var ttTempC: Double? = nil
    public var zone0Duty: Int? = nil
    public var zone1Duty: Int? = nil
    public var gpufandEngaged: Bool = false
    public var gpufandLine: String = ""
    public var ttHarmonicZ0: Int? = nil
    public var ttHarmonicSummary: String? = nil
    public var ttHarmonicZ1: Int? = nil
    public var z1Summary: String? = nil
    public var z0MaxCap: Int? = nil
    public var z1AutoEnabled: Bool? = nil
    public var acousticProfileLoaded: Bool? = nil
    public var duoUnlocked: Bool? = nil
    public var sudoReady: Bool = false
    public init() {}
}

public struct ZetaLiveState: Codable {
    public var reachable: Bool = false
    public var gpuFanPcts: [Int] = []
    public var gpuFanRpms: [Double] = []
    public var gpuTempsC: [Double] = []
    public var gpuMaxTempC: Double? = nil
    public var caseDutyText: String = ""
    public var duoUnlocked: Bool? = nil
    public var sudoReady: Bool = false
    public var majorDaemonInstalled: Bool = false
    public init() {}
}

public struct LiveStreamFrame: Codable {
    public let ts: Double
    public let macHost: String
    public let micDevice: String
    public let splDba: Double
    public let beatHz: Double
    public let beatPeriodSec: Double
    public let beatDepthPct: Double
    public let beatSwingDb: Double
    public let narrowbandBeatHz: Double
    public let narrowbandSwingDb: Double
    public let dissonance: Double
    public let intervalLabel: String
    public let compositeCost: Double
    public let topPeaks: [TonalPeak]
    public let beatSpectrum: [BeatPeak]
    public let alpha: NodeLiveState
    public let beta: NodeLiveState
    public let delta: DeltaLiveState?
    public let zeta: ZetaLiveState?
}

public struct FleetRuntimeConfig: Codable, Sendable {
    public var primaryHost: String = "server-a"
    public var primaryFallback: String = "server-a"
    public var secondaryHost: String = "server-b"
    public var chassisHost: String = "gpu-node"
    public var refHost: String = ""
    public var primaryStateURL: String = "http://127.0.0.1:19109/state"
    public var secondaryStateURL: String = ""
    public var remoteLiveDir: String = "$HOME/.local/share/fansymphony/live"
    public var remoteIngestScript: String = "$HOME/.local/bin/fansymphony_ingest.py"
    public var fanConfDir: String = "/etc/fansymphony"
    public var fanDaemonSource: String = ""
    public var chassisApplyCmd: String = ""
    public var zetaBlowerKitDir: String = ""

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        primaryHost = try c.decodeIfPresent(String.self, forKey: .primaryHost) ?? "server-a"
        primaryFallback = try c.decodeIfPresent(String.self, forKey: .primaryFallback) ?? "server-a"
        secondaryHost = try c.decodeIfPresent(String.self, forKey: .secondaryHost) ?? "server-b"
        chassisHost = try c.decodeIfPresent(String.self, forKey: .chassisHost) ?? "gpu-node"
        refHost = try c.decodeIfPresent(String.self, forKey: .refHost) ?? ""
        primaryStateURL = try c.decodeIfPresent(String.self, forKey: .primaryStateURL) ?? "http://127.0.0.1:19109/state"
        secondaryStateURL = try c.decodeIfPresent(String.self, forKey: .secondaryStateURL) ?? ""
        remoteLiveDir = try c.decodeIfPresent(String.self, forKey: .remoteLiveDir) ?? "$HOME/.local/share/fansymphony/live"
        remoteIngestScript = try c.decodeIfPresent(String.self, forKey: .remoteIngestScript) ?? "$HOME/.local/bin/fansymphony_ingest.py"
        fanConfDir = try c.decodeIfPresent(String.self, forKey: .fanConfDir) ?? "/etc/fansymphony"
        fanDaemonSource = try c.decodeIfPresent(String.self, forKey: .fanDaemonSource) ?? ""
        chassisApplyCmd = try c.decodeIfPresent(String.self, forKey: .chassisApplyCmd) ?? ""
        zetaBlowerKitDir = try c.decodeIfPresent(String.self, forKey: .zetaBlowerKitDir) ?? ""
    }

    public static let shared: FleetRuntimeConfig = {
        var cfg = FleetRuntimeConfig()
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let cfgURL = appSupport.appendingPathComponent("FanSymphony/fleet.json")
        if let data = try? Data(contentsOf: cfgURL),
           let loaded = try? JSONDecoder().decode(FleetRuntimeConfig.self, from: data) {
            cfg = loaded
        }
        let env = ProcessInfo.processInfo.environment
        if let v = env["FANSYMPHONY_PRIMARY_HOST"], !v.isEmpty { cfg.primaryHost = v }
        if let v = env["FANSYMPHONY_PRIMARY_FALLBACK"], !v.isEmpty { cfg.primaryFallback = v }
        if let v = env["FANSYMPHONY_SECONDARY_HOST"], !v.isEmpty { cfg.secondaryHost = v }
        if let v = env["FANSYMPHONY_CHASSIS_HOST"], !v.isEmpty { cfg.chassisHost = v }
        if let v = env["FANSYMPHONY_REF_HOST"] { cfg.refHost = v }
        if let v = env["FANSYMPHONY_PRIMARY_STATE_URL"], !v.isEmpty { cfg.primaryStateURL = v }
        if let v = env["FANSYMPHONY_SECONDARY_STATE_URL"] { cfg.secondaryStateURL = v }
        if let v = env["FANSYMPHONY_LIVE_DIR"], !v.isEmpty { cfg.remoteLiveDir = v }
        if let v = env["FANSYMPHONY_INGEST_SCRIPT"], !v.isEmpty { cfg.remoteIngestScript = v }
        if let v = env["FANSYMPHONY_FAN_CONF_DIR"], !v.isEmpty { cfg.fanConfDir = v }
        if let v = env["FANSYMPHONY_FAN_DAEMON_SRC"] { cfg.fanDaemonSource = v }
        if let v = env["FANSYMPHONY_CHASSIS_APPLY_CMD"] { cfg.chassisApplyCmd = v }
        if let v = env["FANSYMPHONY_ZETA_KIT_DIR"] { cfg.zetaBlowerKitDir = v }
        return cfg
    }()
}

public enum FleetSSHTransport {
    public static let ownControlPath = "/tmp/fansymphony-ssh-primary"
    public static let sshBin = "/usr/bin/ssh"

    private static let cacheLock = NSLock()
    private static var cachedSocket: (path: String, owned: Bool)? = nil
    private static var cacheTs: CFAbsoluteTime = 0

    public static func invalidateCache() {
        cacheLock.lock()
        cachedSocket = nil
        cacheTs = 0
        cacheLock.unlock()
    }

    public static func cachedReusableSocket() -> (path: String, owned: Bool)? {
        let now = CFAbsoluteTimeGetCurrent()
        cacheLock.lock()
        if now - cacheTs < 10.0, let s = cachedSocket, FileManager.default.fileExists(atPath: s.path) {
            cacheLock.unlock()
            return s
        }
        cacheLock.unlock()

        let found = findReusableSocket()
        cacheLock.lock()
        cachedSocket = found
        cacheTs = CFAbsoluteTimeGetCurrent()
        cacheLock.unlock()
        return found
    }

    public static func findReusableSocket() -> (path: String, owned: Bool)? {
        let fm = FileManager.default
        if fm.fileExists(atPath: ownControlPath), checkSocketAlive(ownControlPath) {
            return (ownControlPath, true)
        }
        return nil
    }

    private static func checkSocketAlive(_ path: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sshBin)
        p.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=2", "-S", path, "-O", "check", FleetRuntimeConfig.shared.primaryHost]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in sem.signal() }
        do {
            try p.run()
        } catch {
            return false
        }
        if sem.wait(timeout: .now() + 1.5) == .timedOut {
            if p.isRunning { p.terminate() }
            return false
        }
        return p.terminationStatus == 0
    }

    public static func sshArgs(hostAlias: String, socket: (path: String, owned: Bool)?, remoteCmd: String) -> [String] {
        if let sock = socket {
            return [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=8",
                "-o", "RemoteCommand=none",
                "-o", "RequestTTY=no",
                "-S", sock.path,
                "-o", "ControlMaster=no",
                FleetRuntimeConfig.shared.primaryHost,
                remoteCmd
            ]
        }
        return [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=8",
            "-o", "RemoteCommand=none",
            "-o", "RequestTTY=no",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "ControlMaster=auto",
            "-o", "ControlPath=\(ownControlPath)",
            "-o", "ControlPersist=300",
            hostAlias,
            remoteCmd
        ]
    }
}

public actor SSHRunner {
    private let sshBin = FleetSSHTransport.sshBin
    private var attemptCount: Int = 0

    public init() {}

    public func run(_ remoteCmd: String, stdinData: Data? = nil, timeoutSec: Double = 25.0) async throws -> (code: Int32, stdout: String, stderr: String) {
        let sock = FleetSSHTransport.cachedReusableSocket()
        let cfg = FleetRuntimeConfig.shared
        let hostAlias = (attemptCount % 2 == 0) ? cfg.primaryHost : cfg.primaryFallback
        attemptCount += 1

        let res: (code: Int32, stdout: String, stderr: String) = try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: sshBin)
            proc.arguments = FleetSSHTransport.sshArgs(hostAlias: hostAlias, socket: sock, remoteCmd: remoteCmd)
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            if let data = stdinData {
                let inPipe = Pipe()
                proc.standardInput = inPipe
                inPipe.fileHandleForWriting.write(data)
                try? inPipe.fileHandleForWriting.close()
            } else {
                proc.standardInput = FileHandle.nullDevice
            }

            let ioGroup = DispatchGroup()
            var outData = Data()
            var errData = Data()
            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }
            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }

            let resumeLock = NSLock()
            var didResume = false
            func finish(_ result: Result<(code: Int32, stdout: String, stderr: String), Error>) {
                resumeLock.lock()
                guard !didResume else {
                    resumeLock.unlock()
                    return
                }
                didResume = true
                resumeLock.unlock()
                cont.resume(with: result)
            }

            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSec)
            timer.setEventHandler {
                if proc.isRunning { proc.terminate() }
            }
            timer.resume()

            proc.terminationHandler = { p in
                timer.cancel()
                ioGroup.notify(queue: .global()) {
                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    finish(.success((p.terminationStatus, outStr, errStr)))
                }
            }

            do {
                try proc.run()
            } catch {
                timer.cancel()
                finish(.failure(error))
            }
        }
        if res.code == 255 {
            FleetSSHTransport.invalidateCache()
        }
        return res
    }

    public func closeControlMaster() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: sshBin)
        proc.arguments = ["-S", FleetSSHTransport.ownControlPath, "-O", "exit", FleetRuntimeConfig.shared.primaryHost]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }
}

public final class FleetController {
    public let ssh = SSHRunner()
    private let validHosts: Set<String> = ["alpha", "beta", "delta"]
    private let validPwms: Set<Int> = [0, 1, 2, 3, 4]

    public init() {}

    private func resolveHostAlias(_ roleHost: String) throws -> String {
        let cfg = FleetRuntimeConfig.shared
        switch roleHost {
        case "alpha": return cfg.primaryHost
        case "beta": return cfg.secondaryHost
        case "delta": return cfg.chassisHost
        case "zeta":
            guard !cfg.refHost.isEmpty else {
                throw NSError(domain: "FanSymphony.SSH", code: 11, userInfo: [NSLocalizedDescriptionKey: "Zeta refHost not configured in fleet.json"])
            }
            return cfg.refHost
        default:
            throw NSError(domain: "FanSymphony.SSH", code: 10, userInfo: [NSLocalizedDescriptionKey: "Invalid host \(roleHost)"])
        }
    }

    private func runOnHost(_ host: String, script: String, timeoutSec: Double = 30.0) async throws -> (code: Int32, stdout: String, stderr: String) {
        let target = try resolveHostAlias(host)
        if host == "alpha" {
            return try await ssh.run(script, timeoutSec: timeoutSec)
        } else if host == "zeta" {
            return try await ssh.run("ssh -o ControlMaster=no -o BatchMode=yes -o ConnectTimeout=6 \(target) bash -s", stdinData: Data(script.utf8), timeoutSec: timeoutSec)
        } else {
            return try await ssh.run("ssh -o BatchMode=yes -o ConnectTimeout=6 \(target) bash -s", stdinData: Data(script.utf8), timeoutSec: timeoutSec)
        }
    }

    public func fetchFleetState(checkDuo: Bool, includeDeltaZeta: Bool = false) async -> (alpha: NodeLiveState, beta: NodeLiveState, delta: DeltaLiveState?, zeta: ZetaLiveState?, sshOk: Bool) {
        let cfg = FleetRuntimeConfig.shared
        let duoZetaLine = cfg.refHost.isEmpty
            ? ""
            : """
            echo '---DUOZ---'
            ssh -o ControlMaster=no -o BatchMode=yes -o ConnectTimeout=3 \(cfg.refHost) 'sudo -n /usr/local/sbin/duo-window status 2>/dev/null | head -n 1 || echo LOCKED; sudo -n true 2>/dev/null && echo SUDO_OK || echo SUDO_NO' </dev/null 2>/dev/null || echo UNKNOWN
            """
        let duoCmd = checkDuo
            ? """
            
            echo ''
            echo '---DUOA---'
            sudo -n /usr/local/sbin/duo-window status 2>/dev/null | head -n 1 || echo LOCKED
            echo '---DUOB---'
            ssh -o BatchMode=yes -o ConnectTimeout=3 \(cfg.secondaryHost) 'sudo -n /usr/local/sbin/duo-window status 2>/dev/null | head -n 1 || echo LOCKED' </dev/null 2>/dev/null || echo UNKNOWN
            echo '---DUOD---'
            ssh -o BatchMode=yes -o ConnectTimeout=3 \(cfg.chassisHost) 'sudo -n /usr/local/sbin/duo-window status 2>/dev/null | head -n 1 || echo LOCKED; sudo -n true 2>/dev/null && echo SUDO_OK || echo SUDO_NO' </dev/null 2>/dev/null || echo UNKNOWN
            \(duoZetaLine)
            """
            : ""
        let refLine = cfg.refHost.isEmpty
            ? "true"
            : "ssh -o ControlMaster=no -o BatchMode=yes -o ConnectTimeout=3 \(cfg.refHost) 'python3 -c \"import ctypes; nv=ctypes.CDLL(\\\"libnvidia-ml.so.1\\\"); nv.nvmlInit_v2(); c=ctypes.c_uint(); nv.nvmlDeviceGetCount_v2(ctypes.byref(c)); F=type(\\\"F\\\",(ctypes.Structure,),{\\\"_fields_\\\":[(\\\"v\\\",ctypes.c_uint),(\\\"f\\\",ctypes.c_uint),(\\\"s\\\",ctypes.c_uint)]}); [((lambda k: (nv.nvmlDeviceGetHandleByIndex_v2(k,ctypes.byref(h:=ctypes.c_void_p())), nv.nvmlDeviceGetTemperature(h,0,ctypes.byref(t:=ctypes.c_uint())), nv.nvmlDeviceGetFanSpeed(h,ctypes.byref(p:=ctypes.c_uint())), rc:=nv.nvmlDeviceGetFanSpeedRPM(h,ctypes.byref(i:=F((1<<24)|ctypes.sizeof(F),0,0))), print(f\\\"GPU={t.value}:{p.value}:{i.s if rc==0 else 0}\\\")))(k)) for k in range(c.value)]; nv.nvmlShutdown()\" 2>/dev/null || nvidia-smi --query-gpu=temperature.gpu,fan.speed --format=csv,noheader 2>/dev/null | sed \"s/ %//g; s/, */:/; s/^/GPU=/\"; cs=$(journalctl -u zeta-casefan -n 6 --no-pager 2>/dev/null | grep -oE \"duty [0-9]+% -> [0-9]+%.*\" | tail -n 1); [ -n \"$cs\" ] && echo \"CASE=$cs\"; grep -q \"coordinate_major_chord\" /usr/local/sbin/gpu-blower 2>/dev/null && echo \"MAJOR=1\" || echo \"MAJOR=0\"' </dev/null 2>/dev/null || true"
        let dzCmd = includeDeltaZeta
            ? #"""

            echo ''
            echo '---DELTA---'
            ssh -o BatchMode=yes -o ConnectTimeout=3 \#(cfg.chassisHost) 'for f in /sys/class/hwmon/hwmon*/fan1_input; do [ -r "$f" ] && echo BH=$(cat "$f"); done; python3 -c "import ctypes; nv=ctypes.CDLL(\"libnvidia-ml.so.1\"); nv.nvmlInit_v2(); F=type(\"F\",(ctypes.Structure,),{\"_fields_\":[(\"v\",ctypes.c_uint),(\"f\",ctypes.c_uint),(\"s\",ctypes.c_uint)]}); h,t,p=ctypes.c_void_p(),ctypes.c_uint(),ctypes.c_uint(); nv.nvmlDeviceGetHandleByIndex_v2(0,ctypes.byref(h)); nv.nvmlDeviceGetTemperature(h,0,ctypes.byref(t)); nv.nvmlDeviceGetFanSpeed(h,ctypes.byref(p)); i=F((1<<24)|ctypes.sizeof(F),0,0); rc=nv.nvmlDeviceGetFanSpeedRPM(h,ctypes.byref(i)); print(f\"NV={t.value}, {p.value} %\"); rc==0 and print(f\"GRPM={i.s}\"); nv.nvmlShutdown()" 2>/dev/null || true; sudo -n ipmitool -S /var/lib/gpufand/sdr.cache sdr type Fan 2>/dev/null | awk -F"|" "/RPM/{gsub(/^ +| +$/,\"\",\$1); split(\$5,a,\" \"); print \"FAN=\"\$1\":\"a[1]}"; python3 -c "import json; d=json.loads(open(\"/var/lib/gpufand/state.json\").read()); print(\"Z0=\"+str(d.get(\"zone0\",\"\"))); print(\"Z1=\"+str(d.get(\"zone1\",\"\"))); print(\"CPU=\"+str(d.get(\"cpu_c\",\"\"))); print(\"TT=\"+str(d.get(\"tt_c\",\"\"))); print(\"ENG=\"+(\"1\" if d.get(\"engaged\") else \"0\")); print(\"HZ0=\"+str(d.get(\"harmonic_z0\",\"\"))); print(\"TTS=\"+str(d.get(\"tt_summary\",\"\"))); print(\"HZ1=\"+str(d.get(\"harmonic_z1\",\"\"))); print(\"Z1S=\"+str(d.get(\"z1_summary\",\"\"))); print(\"Z0MAX=\"+str(d.get(\"z0_max\",\"\"))); print(\"Z1AUTO=\"+(\"1\" if d.get(\"tt_harmonic_z1\") else \"0\")); print(\"APROF=\"+(\"1\" if d.get(\"acoustic_profile_loaded\") else \"0\"))" 2>/dev/null || true' </dev/null 2>/dev/null || true
            echo '---ZETA---'
            \#(refLine)
            """#
            : ""
        let bCurl = cfg.secondaryStateURL.isEmpty ? "echo '{}'" : "curl -s --max-time 1 '\(cfg.secondaryStateURL)' || echo '{}'"
        let cmd = """
        echo '---A---'
        curl -s --max-time 1 '\(cfg.primaryStateURL)' || echo '{}'
        echo ''
        echo '---B---'
        \(bCurl)
        echo ''
        echo '---CACHEA---'
        cat /run/bmc-fan-cache.json 2>/dev/null || echo '{}'
        \(duoCmd)\(dzCmd)
        """
        guard let res = try? await ssh.run(cmd, timeoutSec: includeDeltaZeta ? 18.0 : 10.0), res.code == 0 else {
            return (NodeLiveState(host: cfg.primaryHost), NodeLiveState(host: cfg.secondaryHost), nil, nil, false)
        }
        let secs = parseSections(res.stdout)
        var a = parseNodeState(secs["A"] ?? "", defaultHost: cfg.primaryHost)
        var b = parseNodeState(secs["B"] ?? "", defaultHost: cfg.secondaryHost)
        if let cacheData = (secs["CACHEA"] ?? "").data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: cacheData) as? [String: Any],
           let fans = obj["fans"] as? [String: Any] {
            if let p0 = (fans["PSU0_FAN"] as? [String: Any])?["rpm"] as? Double { a.psu0Rpm = p0 }
            if let p1 = (fans["PSU1_FAN"] as? [String: Any])?["rpm"] as? Double { a.psu1Rpm = p1 }
            if a.cpuRpm == nil, let c = (fans["SYS_FAN_3"] as? [String: Any])?["rpm"] as? Double { a.cpuRpm = c }
        }
        var dDuoUnlocked: Bool? = nil
        var dSudoReady: Bool? = nil
        var zDuoUnlocked: Bool? = nil
        var zSudoReady: Bool? = nil
        if checkDuo {
            let da = secs["DUOA"] ?? ""
            let db = secs["DUOB"] ?? ""
            let dd = secs["DUOD"] ?? ""
            let dz = secs["DUOZ"] ?? ""
            a.duoUnlocked = da.contains("UNLOCKED")
            if db.contains("UNLOCKED") { b.duoUnlocked = true }
            else if db.contains("LOCKED") { b.duoUnlocked = false }
            if dd.contains("UNLOCKED") { dDuoUnlocked = true }
            else if dd.contains("LOCKED") { dDuoUnlocked = false }
            if dd.contains("SUDO_OK") { dSudoReady = true }
            else if dd.contains("SUDO_NO") { dSudoReady = false }
            if dz.contains("UNLOCKED") { zDuoUnlocked = true }
            else if dz.contains("LOCKED") { zDuoUnlocked = false }
            if dz.contains("SUDO_OK") { zSudoReady = true }
            else if dz.contains("SUDO_NO") { zSudoReady = false }
        }
        var dOut: DeltaLiveState? = nil
        var zOut: ZetaLiveState? = nil
        if includeDeltaZeta {
            var parsedD = parseDeltaSection(secs["DELTA"] ?? "")
            parsedD.duoUnlocked = dDuoUnlocked
            if let sReady = dSudoReady { parsedD.sudoReady = sReady }
            dOut = parsedD
            var parsedZ = parseZetaSection(secs["ZETA"] ?? "")
            parsedZ.duoUnlocked = zDuoUnlocked
            if let zReady = zSudoReady { parsedZ.sudoReady = zReady }
            zOut = parsedZ
        }
        return (a, b, dOut, zOut, true)
    }

    private func parseSections(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        var curKey: String? = nil
        var buf: [String] = []
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("---"), line.hasSuffix("---"), line.count > 6 {
                if let k = curKey {
                    out[k] = buf.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                curKey = String(line.dropFirst(3).dropLast(3))
                buf = []
            } else if curKey != nil {
                buf.append(line)
            }
        }
        if let k = curKey {
            out[k] = buf.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    private func parseDeltaSection(_ text: String) -> DeltaLiveState {
        var st = DeltaLiveState()
        guard !text.isEmpty else { return st }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("BH="), let rpm = Double(line.dropFirst(3).trimmingCharacters(in: .whitespaces)) {
                st.reachable = true
                st.blackholeRpms.append(rpm)
            } else if line.hasPrefix("FAN=") {
                let kv = line.dropFirst(4).split(separator: ":", maxSplits: 1)
                if kv.count == 2, let rpm = Double(kv[1].trimmingCharacters(in: .whitespaces)) {
                    st.reachable = true
                    st.caseFanRpms[String(kv[0]).trimmingCharacters(in: .whitespaces)] = rpm
                }
            } else if line.hasPrefix("NV=") {
                let body = line.dropFirst(3)
                let parts = body.split(separator: ",").map { $0.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces) }
                if parts.count >= 2 {
                    st.reachable = true
                    st.gpuTempC = Double(parts[0])
                    st.gpuFanPct = Int(Double(parts[1]) ?? 0)
                }
            } else if line.hasPrefix("GRPM="), let r = Double(line.dropFirst(5).trimmingCharacters(in: .whitespaces)), r > 0 {
                st.reachable = true
                st.gpuFanRpm = r
            } else if line.hasPrefix("TCTL="), let t = Double(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) {
                st.reachable = true
                st.tctl = t
            } else if line.hasPrefix("CPU="), let c = Double(line.dropFirst(4).trimmingCharacters(in: .whitespaces)) {
                st.reachable = true
                st.cpuTempC = c
            } else if line.hasPrefix("TT="), let t = Double(line.dropFirst(3).trimmingCharacters(in: .whitespaces)) {
                st.reachable = true
                st.ttTempC = t
            } else if line.hasPrefix("Z0="), let z = Int(line.dropFirst(3).trimmingCharacters(in: .whitespaces)) {
                st.reachable = true
                st.zone0Duty = z
            } else if line.hasPrefix("Z1="), let z = Int(line.dropFirst(3).trimmingCharacters(in: .whitespaces)) {
                st.reachable = true
                st.zone1Duty = z
            } else if line.hasPrefix("ENG=") {
                st.gpufandEngaged = line.dropFirst(4).trimmingCharacters(in: .whitespaces) == "1"
            } else if line.hasPrefix("HZ0="), let hz = Int(line.dropFirst(4).trimmingCharacters(in: .whitespaces)) {
                st.ttHarmonicZ0 = hz
            } else if line.hasPrefix("TTS=") {
                let ts = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                if !ts.isEmpty && ts != "None" { st.ttHarmonicSummary = ts }
            } else if line.hasPrefix("HZ1="), let hz1 = Int(line.dropFirst(4).trimmingCharacters(in: .whitespaces)) {
                st.ttHarmonicZ1 = hz1
            } else if line.hasPrefix("Z1S=") {
                let zs = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                if !zs.isEmpty && zs != "None" { st.z1Summary = zs }
            } else if line.hasPrefix("Z0MAX="), let zm = Int(line.dropFirst(6).trimmingCharacters(in: .whitespaces)) {
                st.z0MaxCap = zm
            } else if line.hasPrefix("Z1AUTO=") {
                st.z1AutoEnabled = line.dropFirst(7).trimmingCharacters(in: .whitespaces) == "1"
            } else if line.hasPrefix("APROF=") {
                st.acousticProfileLoaded = line.dropFirst(6).trimmingCharacters(in: .whitespaces) == "1"
            } else if line.hasPrefix("GF=") {
                let raw = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !raw.isEmpty { st.gpufandLine = raw }
            }
        }
        if st.gpufandLine.isEmpty, let z0 = st.zone0Duty, let z1 = st.zone1Duty {
            st.gpufandLine = "z0:\(z0)% z1:\(z1)%"
        }
        return st
    }

    private func parseZetaSection(_ text: String) -> ZetaLiveState {
        var st = ZetaLiveState()
        guard !text.isEmpty else { return st }
        var maxT: Double = -1.0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("GPU=") {
                let parts = line.dropFirst(4).split(separator: ":")
                if parts.count >= 2, let t = Double(parts[0]), let f = Int(parts[1]) {
                    st.reachable = true
                    maxT = max(maxT, t)
                    st.gpuTempsC.append(t)
                    st.gpuFanPcts.append(f)
                    if parts.count >= 3, let r = Double(parts[2]) {
                        st.gpuFanRpms.append(r)
                    }
                }
            } else if line.hasPrefix("CASE=") {
                let s = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !s.isEmpty {
                    st.reachable = true
                    st.caseDutyText = s
                }
            } else if line.hasPrefix("MAJOR=") {
                st.majorDaemonInstalled = line.dropFirst(6).trimmingCharacters(in: .whitespaces) == "1"
            }
        }
        if maxT > 0 { st.gpuMaxTempC = maxT }
        return st
    }

    private func parseNodeState(_ jsonText: String, defaultHost: String) -> NodeLiveState {
        var st = NodeLiveState(host: defaultHost)
        guard let data = jsonText.data(using: .utf8),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ts = d["ts"] as? Double, ts > 0 else {
            return st
        }
        st.reachable = true
        st.host = (d["host"] as? String) ?? defaultHost
        st.tctl = d["tctl"] as? Double
        st.cpuTma = d["cpu_t_ema"] as? Double
        st.cpuDuty = (d["cpu_duty"] as? Int) ?? 0
        st.localCpuDuty = (d["local_cpu_duty"] as? Int) ?? 0
        st.cpuRpm = d["cpu_rpm"] as? Double
        if let cb = d["cpu_blades"] as? Int, cb >= 4 && cb <= 20 { st.cpuBlades = cb }
        st.cpuTargetRpm = d["cpu_target_rpm"] as? Double
        st.cpuHarmonicMode = (d["cpu_harmonic_mode"] as? String) ?? "-"
        st.cpuTrim = (d["cpu_rpm_trim"] as? Int) ?? 0
        st.caseDuty = (d["case_duty"] as? Int) ?? 0
        return st
    }

    public func streamFrameToAlpha(_ frame: LiveStreamFrame) async -> Bool {
        let enc = JSONEncoder()
        guard let data = try? enc.encode(frame) else { return false }
        let summaryObj: [String: Any] = [
            "ts": frame.ts,
            "spl_dba": round(frame.splDba * 10) / 10,
            "beat_hz": round(frame.beatHz * 100) / 100,
            "swing_db": round(frame.beatSwingDb * 10) / 10,
            "nb_beat_hz": round(frame.narrowbandBeatHz * 100) / 100,
            "nb_swing_db": round(frame.narrowbandSwingDb * 10) / 10,
            "dissonance": round(frame.dissonance * 10) / 10,
            "interval": frame.intervalLabel,
            "alpha_pwm": frame.alpha.cpuDuty,
            "alpha_rpm": frame.alpha.cpuRpm as Any,
            "beta_pwm": frame.beta.cpuDuty,
            "beta_rpm": frame.beta.cpuRpm as Any
        ]
        guard let lineData = try? JSONSerialization.data(withJSONObject: summaryObj),
              let lineStr = String(data: lineData, encoding: .utf8) else { return false }
        let escapedLine = lineStr.replacingOccurrences(of: "'", with: "'\"'\"'")
        let liveDir = FleetRuntimeConfig.shared.remoteLiveDir
        let cmd = """
        LIVE_DIR="\(liveDir)"
        mkdir -p "$LIVE_DIR" && \
        cat > "$LIVE_DIR/latest.json.tmp" && \
        mv -f "$LIVE_DIR/latest.json.tmp" "$LIVE_DIR/latest.json" && \
        printf '%s\\n' '\(escapedLine)' >> "$LIVE_DIR/history.jsonl" && \
        tail -n 1200 "$LIVE_DIR/history.jsonl" > "$LIVE_DIR/history.jsonl.tmp" && \
        mv -f "$LIVE_DIR/history.jsonl.tmp" "$LIVE_DIR/history.jsonl"
        """
        guard let res = try? await ssh.run(cmd, stdinData: data, timeoutSec: 8.0) else { return false }
        return res.code == 0
    }

    public func uploadSnapshot(wavData: Data, snapshot: AcousticSnapshot) async -> Bool {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let jsonData = try? enc.encode(snapshot) else { return false }
        let liveDir = FleetRuntimeConfig.shared.remoteLiveDir
        let r1 = try? await ssh.run(
            "mkdir -p \"\(liveDir)\" && cat > \"\(liveDir)/snapshot_latest.wav.tmp\" && mv -f \"\(liveDir)/snapshot_latest.wav.tmp\" \"\(liveDir)/snapshot_latest.wav\"",
            stdinData: wavData,
            timeoutSec: 20.0
        )
        let r2 = try? await ssh.run(
            "mkdir -p \"\(liveDir)\" && cat > \"\(liveDir)/snapshot_latest.json.tmp\" && mv -f \"\(liveDir)/snapshot_latest.json.tmp\" \"\(liveDir)/snapshot_latest.json\"",
            stdinData: jsonData,
            timeoutSec: 12.0
        )
        return (r1?.code == 0) && (r2?.code == 0)
    }

    public func checkSudo(_ host: String) async -> Bool {
        guard let res = try? await runOnHost(host, script: "sudo -n true 2>/dev/null && echo OK || echo LOCKED", timeoutSec: 10.0) else {
            return false
        }
        return res.stdout.contains("OK")
    }

    public func unlockDuo30m(_ host: String) async -> (ok: Bool, message: String) {
        let cmd = "sudo /usr/local/sbin/duo-window unlock 30m push 2>&1"
        guard let res = try? await runOnHost(host, script: cmd, timeoutSec: 75.0) else {
            return (false, "SSH failed unlocking \(host)")
        }
        return (res.code == 0, res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func lockDuo(_ host: String) async -> Bool {
        guard let res = try? await runOnHost(host, script: "sudo -n /usr/local/sbin/duo-window lock 2>&1 || true", timeoutSec: 12.0) else {
            return false
        }
        return res.code == 0
    }

    public func pauseDaemonForControl(_ host: String) async throws {
        let script = """
        set -e
        restore_on_err() {
          sudo -n systemctl start cpu-fan-curve >/dev/null 2>&1 || true
        }
        trap restore_on_err ERR
        sudo -n systemctl stop cpu-fan-curve
        sudo -n nohup bash -c 'sleep 180; systemctl is-active --quiet cpu-fan-curve || systemctl start cpu-fan-curve' </dev/null >/dev/null 2>&1 &
        for p in 0 1 2 4; do
          sudo -n ipmitool raw 0x2e 0x05 0xfd 0x19 0x00 "$p" 0x64 >/dev/null
        done
        trap - ERR
        """
        let res = try await runOnHost(host, script: script, timeoutSec: 35.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Control", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Failed to pause \(host): \(res.stderr)"])
        }
    }

    public func restoreDaemon(_ host: String) async {
        let script: String
        if host == "delta" {
            script = "sudo -n systemctl start gpufand >/dev/null 2>&1 || true"
        } else {
            script = "sudo -n systemctl start cpu-fan-curve >/dev/null 2>&1 || true"
        }
        _ = try? await runOnHost(host, script: script, timeoutSec: 30.0)
    }

    public func readTctlOnly(_ host: String) async -> Double? {
        let script = """
        python3 - <<'PY'
        import pathlib
        for h in pathlib.Path("/sys/class/hwmon").glob("hwmon*"):
            try:
                if (h / "name").read_text().strip() == "k10temp":
                    for ti in sorted(h.glob("temp*_input")):
                        lbl = ti.with_name(ti.name.replace("_input", "_label"))
                        if lbl.exists() and lbl.read_text().strip() == "Tctl":
                            print(int(ti.read_text()) / 1000.0)
                            raise SystemExit(0)
            except OSError:
                pass
        PY
        """
        guard let res = try? await runOnHost(host, script: script, timeoutSec: 6.0),
              res.code == 0,
              let line = res.stdout.split(separator: "\n").last,
              let val = Double(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return val
    }

    public func setCpuPwmAndReadTelemetry(_ host: String, duty: Int) async throws -> (tctl: Double?, sysFan3: Double?, psu0: Double?, psu1: Double?) {
        let clamped = max(35, min(100, duty))
        guard validPwms.contains(3) else { throw NSError(domain: "FanSymphony", code: 1) }
        let hexDuty = String(format: "0x%02x", clamped)
        let script = """
        set -e
        sudo -n ipmitool raw 0x2e 0x05 0xfd 0x19 0x00 3 \(hexDuty) >/dev/null
        [ -s /tmp/fansymphony-sdr.cache ] || sudo -n ipmitool sdr dump /tmp/fansymphony-sdr.cache >/dev/null 2>&1 || true
        python3 - <<'PY'
        import json, pathlib, subprocess
        tctl = None
        for h in pathlib.Path("/sys/class/hwmon").glob("hwmon*"):
            try:
                if (h / "name").read_text().strip() == "k10temp":
                    for ti in sorted(h.glob("temp*_input")):
                        lbl = ti.with_name(ti.name.replace("_input", "_label"))
                        if lbl.exists() and lbl.read_text().strip() == "Tctl":
                            tctl = int(ti.read_text()) / 1000.0
                            break
            except Exception:
                pass
        cmd = ["sudo", "-n", "ipmitool"]
        if pathlib.Path("/tmp/fansymphony-sdr.cache").exists():
            cmd += ["-S", "/tmp/fansymphony-sdr.cache"]
        cmd += ["sdr", "get", "SYS_FAN_3", "PSU0_FAN", "PSU1_FAN"]
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=15).stdout
        rpms = {}
        cur = None
        for line in out.splitlines():
            if "Sensor ID" in line:
                cur = line.split(":", 1)[1].split("(")[0].strip()
            elif "Sensor Reading" in line and cur:
                try:
                    rpms[cur] = float(line.split(":", 1)[1].split()[0])
                except Exception:
                    pass
        print(json.dumps({"tctl": tctl, "sys3": rpms.get("SYS_FAN_3"), "psu0": rpms.get("PSU0_FAN"), "psu1": rpms.get("PSU1_FAN")}))
        PY
        """
        let res = try await runOnHost(host, script: script, timeoutSec: 25.0)
        guard res.code == 0,
              let line = res.stdout.split(separator: "\n").last,
              let data = String(line).data(using: .utf8),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil, nil)
        }
        return (d["tctl"] as? Double, d["sys3"] as? Double, d["psu0"] as? Double, d["psu1"] as? Double)
    }

    public func setHostFanDuties(_ host: String, cpuDuty: Int, caseDuties: [Int: Int]? = nil) async throws -> (tctl: Double?, sysFan3: Double?, psu0: Double?, psu1: Double?) {
        let clampedCpu = max(35, min(100, cpuDuty))
        let hexCpu = String(format: "0x%02x", clampedCpu)
        var caseCmds: [String] = []
        if let cMap = caseDuties {
            for pwmId in [0, 1, 2, 4] {
                if let cd = cMap[pwmId] {
                    let cClamp = max(40, min(100, cd))
                    let cHex = String(format: "0x%02x", cClamp)
                    caseCmds.append("sudo -n ipmitool raw 0x2e 0x05 0xfd 0x19 0x00 \(pwmId) \(cHex) >/dev/null")
                }
            }
        }
        let caseBlock = caseCmds.joined(separator: "\n")
        let script = """
        set -e
        sudo -n ipmitool raw 0x2e 0x05 0xfd 0x19 0x00 3 \(hexCpu) >/dev/null
        \(caseBlock)
        [ -s /tmp/fansymphony-sdr.cache ] || sudo -n ipmitool sdr dump /tmp/fansymphony-sdr.cache >/dev/null 2>&1 || true
        python3 - <<'PY'
        import json, pathlib, subprocess
        tctl = None
        for h in pathlib.Path("/sys/class/hwmon").glob("hwmon*"):
            try:
                if (h / "name").read_text().strip() == "k10temp":
                    for ti in sorted(h.glob("temp*_input")):
                        lbl = ti.with_name(ti.name.replace("_input", "_label"))
                        if lbl.exists() and lbl.read_text().strip() == "Tctl":
                            tctl = int(ti.read_text()) / 1000.0
                            break
            except Exception:
                pass
        cmd = ["sudo", "-n", "ipmitool"]
        if pathlib.Path("/tmp/fansymphony-sdr.cache").exists():
            cmd += ["-S", "/tmp/fansymphony-sdr.cache"]
        cmd += ["sdr", "get", "SYS_FAN_3", "PSU0_FAN", "PSU1_FAN"]
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=15).stdout
        rpms = {}
        cur = None
        for line in out.splitlines():
            if "Sensor ID" in line:
                cur = line.split(":", 1)[1].split("(")[0].strip()
            elif "Sensor Reading" in line and cur:
                try:
                    rpms[cur] = float(line.split(":", 1)[1].split()[0])
                except Exception:
                    pass
        print(json.dumps({"tctl": tctl, "sys3": rpms.get("SYS_FAN_3"), "psu0": rpms.get("PSU0_FAN"), "psu1": rpms.get("PSU1_FAN")}))
        PY
        """
        let res = try await runOnHost(host, script: script, timeoutSec: 25.0)
        guard res.code == 0,
              let line = res.stdout.split(separator: "\n").last,
              let data = String(line).data(using: .utf8),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil, nil)
        }
        return (d["tctl"] as? Double, d["sys3"] as? Double, d["psu0"] as? Double, d["psu1"] as? Double)
    }

    public func readTctlAndFans(_ host: String) async -> (tctl: Double?, sys3: Double?, psu0: Double?, psu1: Double?) {
        let script = """
        [ -s /tmp/fansymphony-sdr.cache ] || sudo -n ipmitool sdr dump /tmp/fansymphony-sdr.cache >/dev/null 2>&1 || true
        python3 - <<'PY'
        import json, pathlib, subprocess
        tctl = None
        for h in pathlib.Path("/sys/class/hwmon").glob("hwmon*"):
            try:
                if (h / "name").read_text().strip() == "k10temp":
                    for ti in sorted(h.glob("temp*_input")):
                        lbl = ti.with_name(ti.name.replace("_input", "_label"))
                        if lbl.exists() and lbl.read_text().strip() == "Tctl":
                            tctl = int(ti.read_text()) / 1000.0
                            break
            except Exception:
                pass
        cmd = ["sudo", "-n", "ipmitool"]
        if pathlib.Path("/tmp/fansymphony-sdr.cache").exists():
            cmd += ["-S", "/tmp/fansymphony-sdr.cache"]
        cmd += ["sdr", "get", "SYS_FAN_3", "PSU0_FAN", "PSU1_FAN"]
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=15).stdout
        rpms = {}
        cur = None
        for line in out.splitlines():
            if "Sensor ID" in line:
                cur = line.split(":", 1)[1].split("(")[0].strip()
            elif "Sensor Reading" in line and cur:
                try:
                    rpms[cur] = float(line.split(":", 1)[1].split()[0])
                except Exception:
                    pass
        print(json.dumps({"tctl": tctl, "sys3": rpms.get("SYS_FAN_3"), "psu0": rpms.get("PSU0_FAN"), "psu1": rpms.get("PSU1_FAN")}))
        PY
        """
        guard let res = try? await runOnHost(host, script: script, timeoutSec: 20.0),
              res.code == 0,
              let line = res.stdout.split(separator: "\n").last,
              let data = String(line).data(using: .utf8),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil, nil)
        }
        return (d["tctl"] as? Double, d["sys3"] as? Double, d["psu0"] as? Double, d["psu1"] as? Double)
    }

    public func pauseDeltaDaemon() async throws {
        let cmd = "sudo -n systemctl stop gpufand"
        let res = try await runOnHost("delta", script: cmd, timeoutSec: 20.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Chassis", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Failed stopping gpufand: \(res.stderr)"])
        }
    }

    public func setDeltaZonesAndReadTelemetry(z0: Int, z1: Int) async throws -> (fans: [String: Double], bhRpms: [Double], gpuC: Double?, cpuC: Double?, ttC: Double?, stalled: Bool) {
        let z0c = max(8, min(65, z0))
        let z1c = max(35, min(100, z1))
        let z0Hex = String(format: "0x%02x", z0c)
        let z1Hex = String(format: "0x%02x", z1c)
        let bumpHex = String(format: "0x%02x", max(20, min(65, z0c + 12)))
        let script = """
        set -e
        MODE=$(sudo -n ipmitool raw 0x30 0x45 0x00 | awk '{print $1}')
        if [ "$MODE" != "01" ]; then
          sudo -n ipmitool raw 0x30 0x45 0x01 0x01 >/dev/null
          sleep 4.0
        fi
        sudo -n ipmitool raw 0x30 0x70 0x66 0x01 0x00 \(z0Hex) >/dev/null
        sudo -n ipmitool raw 0x30 0x70 0x66 0x01 0x01 \(z1Hex) >/dev/null
        sleep 0.6
        python3 - '\(bumpHex)' <<'PY'
        import json, pathlib, subprocess, sys
        bump_hex = sys.argv[1]
        out_f = subprocess.run(["sudo", "-n", "ipmitool", "-S", "/var/lib/gpufand/sdr.cache", "sdr", "type", "Fan"], capture_output=True, text=True, timeout=10).stdout
        fans = {}
        for line in out_f.splitlines():
            if "RPM" in line and "|" in line:
                p = line.split("|")
                try:
                    fans[p[0].strip()] = float(p[-1].strip().split()[0])
                except ValueError:
                    pass
        stalled = any((fans.get(k) or 0.0) < 500.0 for k in ("FAN1", "FAN2", "FAN3", "FAN4", "FAN5"))
        if stalled:
            subprocess.run(["sudo", "-n", "ipmitool", "raw", "0x30", "0x70", "0x66", "0x01", "0x00", bump_hex], check=False, timeout=10)
        cpu_c = None
        tt_c = None
        bh_rpms = []
        for h in sorted(pathlib.Path("/sys/class/hwmon").glob("hwmon*")):
            nm = (h / "name").read_text().strip() if (h / "name").exists() else ""
            if nm == "k10temp":
                for ti in sorted(h.glob("temp*_input")):
                    lbl = ti.with_name(ti.name.replace("_input", "_label"))
                    if lbl.exists() and lbl.read_text().strip() == "Tctl":
                        cpu_c = float(ti.read_text().strip()) / 1000.0
                        break
            elif nm == "blackhole":
                if (h / "temp1_input").exists():
                    v = float((h / "temp1_input").read_text().strip()) / 1000.0
                    tt_c = max(tt_c, v) if tt_c is not None else v
                if (h / "fan1_input").exists():
                    try:
                        r = float((h / "fan1_input").read_text().strip())
                        if r > 400.0:
                            bh_rpms.append(r)
                    except ValueError:
                        pass
        nv = subprocess.run(["nvidia-smi", "--query-gpu=temperature.gpu", "--format=csv,noheader"], capture_output=True, text=True, timeout=8).stdout.strip()
        gpu_c = float(nv.splitlines()[0].strip()) if nv else None
        print(json.dumps({"fans": fans, "bh_rpms": bh_rpms, "gpu_c": gpu_c, "cpu_c": cpu_c, "tt_c": tt_c, "stalled": stalled}))
        PY
        """
        let res = try await runOnHost("delta", script: script, timeoutSec: 25.0)
        guard res.code == 0,
              let line = res.stdout.split(separator: "\n").last,
              let data = String(line).data(using: .utf8),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "FanSymphony.Chassis", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Chassis zone read failed: \(res.stderr)"])
        }
        let fans = (d["fans"] as? [String: Double]) ?? [:]
        let bh = (d["bh_rpms"] as? [Double]) ?? []
        return (fans, bh, d["gpu_c"] as? Double, d["cpu_c"] as? Double, d["tt_c"] as? Double, (d["stalled"] as? Bool) ?? false)
    }

    public func applyDeltaBaseline(z0: Int, z1: Int, pinManual: Bool = false) async throws {
        let z0c = max(8, min(65, z0))
        let z1c = max(35, min(100, z1))
        let baseCmd = FleetRuntimeConfig.shared.chassisApplyCmd
        if !baseCmd.isEmpty {
            let pinArg = pinManual ? " --pin" : ""
            let cmd = "\(baseCmd) --mode delta-apply --z0 \(z0c) --z1 \(z1c)\(pinArg)"
            let res = try await ssh.run(cmd, timeoutSec: 45.0)
            if res.code != 0 {
                throw NSError(domain: "FanSymphony.Chassis", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Chassis apply failed: \(res.stderr) \(res.stdout)"])
            }
            return
        }
        let harmonicVal = pinManual ? "false" : "true"
        let z0MaxVal = max(z0c, 12)
        let script = """
        set -euo pipefail
        trap 'sudo -n chattr +i /etc/gpufand/gpufand.conf >/dev/null 2>&1 || true' EXIT
        [ -e /etc/gpufand/gpufand.conf.bak-fansymphony ] || sudo -n cp /etc/gpufand/gpufand.conf /etc/gpufand/gpufand.conf.bak-fansymphony
        sudo -n chattr -i /etc/gpufand/gpufand.conf
        sudo -n python3 - \(z0c) \(z1c) \(harmonicVal) \(z0MaxVal) <<'PY'
        import pathlib, sys
        p = pathlib.Path("/etc/gpufand/gpufand.conf")
        z0, z1, harm, z0m = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], int(sys.argv[4])
        lines = p.read_text().splitlines()
        updates = {
            "baseline_duty": f"0:{z0}, 1:{z1}",
            "tt_harmonic": harm,
            "tt_harmonic_z0_min": "8",
            "tt_harmonic_z0_max": str(z0m),
            "tt_harmonic_z1": "true" if harm == "true" else "false",
        }
        out, seen = [], set()
        for line in lines:
            s = line.strip()
            if s and not s.startswith("#") and "=" in s:
                k = s.split("=", 1)[0].strip()
                if k in updates:
                    out.append(f"{k} = {updates[k]}")
                    seen.add(k)
                    continue
            out.append(line)
        for k, v in updates.items():
            if k not in seen:
                out.append(f"{k} = {v}")
        p.write_text("\\n".join(out) + "\\n")
        PY
        sudo -n chattr +i /etc/gpufand/gpufand.conf
        sudo -n systemctl restart gpufand
        """
        let res = try await runOnHost("delta", script: script, timeoutSec: 35.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Chassis", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Chassis baseline apply failed: \(res.stderr)"])
        }
    }

    public func applyDeltaPolicy(z0Max: Int, z1Auto: Bool, z1Fixed: Int? = nil, z1Min: Int? = nil) async throws {
        let z0mc = max(8, min(24, z0Max))
        let z1AutoStr = z1Auto ? "true" : "false"
        let z1Base = max(35, min(100, z1Fixed ?? (z1Auto ? 90 : 100)))
        let z1Floor = max(35, min(100, z1Min ?? (z1Auto ? 90 : z1Base)))
        let script = """
        set -euo pipefail
        trap 'sudo -n chattr +i /etc/gpufand/gpufand.conf >/dev/null 2>&1 || true' EXIT
        sudo -n chattr -i /etc/gpufand/gpufand.conf
        sudo -n cp -a /etc/gpufand/gpufand.conf /etc/gpufand/gpufand.conf.bak-fansymphony-prev
        sudo -n python3 - \(z0mc) \(z1AutoStr) \(z1Base) \(z1Floor) <<'PY'
        import pathlib, sys
        p = pathlib.Path("/etc/gpufand/gpufand.conf")
        z0m, z1a, z1b, z1f = int(sys.argv[1]), sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
        lines = p.read_text().splitlines()
        updates = {
            "baseline_duty": f"0:8, 1:{z1b}",
            "tt_harmonic": "true",
            "tt_harmonic_z0_min": "8",
            "tt_harmonic_z0_max": str(z0m),
            "tt_harmonic_step": "1",
            "tt_harmonic_z1": z1a,
            "tt_harmonic_z1_min": str(z1f),
            "tt_harmonic_z1_max": "100",
        }
        out, seen = [], set()
        for line in lines:
            s = line.strip()
            if s and not s.startswith("#") and "=" in s:
                k = s.split("=", 1)[0].strip()
                if k in updates:
                    out.append(f"{k} = {updates[k]}")
                    seen.add(k)
                    continue
            out.append(line)
        for k, v in updates.items():
            if k not in seen:
                out.append(f"{k} = {v}")
        p.write_text("\\n".join(out) + "\\n")
        PY
        sudo -n chattr +i /etc/gpufand/gpufand.conf
        sudo -n systemctl restart gpufand
        """
        let res = try await runOnHost("delta", script: script, timeoutSec: 35.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Chassis", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Chassis policy update failed: \(res.stderr)"])
        }
    }

    public func uploadDeltaAcousticProfile(jsonData: Data) async throws {
        let chHost = FleetRuntimeConfig.shared.chassisHost
        let cmd = """
        ssh -o BatchMode=yes -o ConnectTimeout=6 \(chHost) 'sudo -n tee /etc/gpufand/acoustic_profile.json.tmp >/dev/null && sudo -n mv -f /etc/gpufand/acoustic_profile.json.tmp /etc/gpufand/acoustic_profile.json'
        """
        let res = try await ssh.run(cmd, stdinData: jsonData, timeoutSec: 20.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Chassis", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Upload acoustic_profile.json failed: \(res.stderr)"])
        }
    }

    public func applyConfig(
        host: String,
        rpmTable: [[Double]]?,
        harmonicRatios: String?,
        cpuCurve: String?,
        avoidRpmBands: String? = nil,
        caseCurve: String? = nil,
        emergencyC: Int? = nil,
        caseSpreadOffsets: String? = nil,
        syncDaemon: Bool = true
    ) async throws {
        let rpmStr: String
        if let tbl = rpmTable, tbl.count >= 2 {
            rpmStr = tbl.sorted { $0[0] < $1[0] }.map { "\(Int(round($0[0]))):\(Int(round($0[1])))" }.joined(separator: ",")
        } else {
            rpmStr = ""
        }
        let ratiosVal = harmonicRatios ?? ""
        let curveVal = cpuCurve ?? ""
        let avoidVal = avoidRpmBands ?? ""
        let caseVal = caseCurve ?? ""
        let emergVal = emergencyC.map { "\($0)" } ?? ""
        let spreadVal = caseSpreadOffsets ?? ""
        let syncFlag = syncDaemon ? "1" : "0"
        let cfg = FleetRuntimeConfig.shared
        let confPath = "\(cfg.fanConfDir)/cpu-fan-curve.conf"
        let script = """
        set -euo pipefail
        SRC_DAEMON="\(cfg.fanDaemonSource)"
        if [ "\(syncFlag)" = "1" ] && [ -n "$SRC_DAEMON" ] && [ -s "$SRC_DAEMON" ]; then
          if python3 -m py_compile "$SRC_DAEMON" >/dev/null 2>&1; then
            SRC_SHA=$(sha256sum "$SRC_DAEMON" | awk '{print $1}')
            CUR_SHA=$(sha256sum /usr/local/sbin/cpu-fan-curve 2>/dev/null | awk '{print $1}' || true)
            if [ "$SRC_SHA" != "$CUR_SHA" ]; then
              [ -e /usr/local/sbin/cpu-fan-curve.bak-fansymphony ] || sudo -n cp /usr/local/sbin/cpu-fan-curve /usr/local/sbin/cpu-fan-curve.bak-fansymphony
              sudo -n install -m 0755 "$SRC_DAEMON" /usr/local/sbin/cpu-fan-curve
            fi
          fi
        fi
        CONF_PATH="\(confPath)"
        [ -e "${CONF_PATH}.bak-fansymphony" ] || sudo -n cp "$CONF_PATH" "${CONF_PATH}.bak-fansymphony"
        sudo -n python3 - "$CONF_PATH" '\(rpmStr)' '\(ratiosVal)' '\(curveVal)' '\(avoidVal)' '\(caseVal)' '\(emergVal)' '\(spreadVal)' <<'PY'
        import sys
        from pathlib import Path
        conf = Path(sys.argv[1])
        rpm_str, ratios_val, curve_val, avoid_val, case_val, emerg_val, spread_val = sys.argv[2:9]
        updates = {
            "CPU_FOLLOWER_MAX_OVERSHOOT_PCT": "18",
            "CPU_LEADER_SEPARATION_PCT": "6",
        }
        if rpm_str:
            updates["CPU_RPM_TABLE"] = f'"{rpm_str}"'
        if ratios_val:
            updates["CPU_HARMONIC_RATIOS"] = f'"{ratios_val}"'
        if curve_val:
            updates["CPU_CURVE"] = f'"{curve_val}"'
        if avoid_val:
            updates["CPU_AVOID_RPM_BANDS"] = f'"{avoid_val}"'
        if case_val:
            updates["CASE_CURVE"] = f'"{case_val}"'
        if emerg_val:
            updates["CPU_EMERGENCY_C"] = emerg_val
        if spread_val:
            updates["CASE_SPREAD_OFFSETS"] = f'"{spread_val}"'
        lines = conf.read_text().splitlines()
        out = []
        seen = set()
        for line in lines:
            s = line.strip()
            if s and not s.startswith("#") and "=" in s:
                k = s.split("=", 1)[0].strip()
                if k in updates:
                    out.append(f"{k}={updates[k]}")
                    seen.add(k)
                    continue
            out.append(line)
        for k, v in updates.items():
            if k not in seen:
                out.append(f"{k}={v}")
        conf.write_text("\\n".join(out) + "\\n")
        PY
        sudo -n systemctl restart cpu-fan-curve
        """
        let res = try await runOnHost(host, script: script, timeoutSec: 35.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Apply", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Apply failed on \(host): \(res.stderr)"])
        }
    }

    public func applyZetaBlowerDuties(_ requestedDuties: [Int], autoRevertSec: Int = 0) async throws -> (applied: [Int], rpms: [Double]) {
        let reqCsv = requestedDuties.map(String.init).joined(separator: ",")
        let script = """
        set -e
        sudo -n /opt/gpu-tools/venv/bin/python - <<'PY'
        import ctypes, time, pynvml
        req = [int(x) for x in "\(reqCsv)".split(",") if x.strip()]
        CURVE = [(80, 65), (84, 85), (87, 100), (100, 100)]
        def interp(pts, x):
            if x <= pts[0][0]: return pts[0][1]
            if x >= pts[-1][0]: return pts[-1][1]
            for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
                if x0 <= x <= x1:
                    return y0 + (y1 - y0) * (x - x0) / float(x1 - x0)
            return pts[-1][1]
        pynvml.nvmlInit()
        cnt = pynvml.nvmlDeviceGetCount()
        applied = []
        for idx in range(cnt):
            h = pynvml.nvmlDeviceGetHandleByIndex(idx)
            t = pynvml.nvmlDeviceGetTemperature(h, pynvml.NVML_TEMPERATURE_GPU)
            live_pct = pynvml.nvmlDeviceGetFanSpeed(h)
            curve_floor = 100 if t >= 87 else (int(round(interp(CURVE, t))) if t >= 80 else 0)
            req_d = req[idx] if idx < len(req) else live_pct
            safe_d = max(0, min(100, max(req_d, live_pct if t < 80 else 0, curve_floor)))
            nf = pynvml.nvmlDeviceGetNumFans(h)
            for f in range(nf):
                pynvml.nvmlDeviceSetFanSpeed_v2(h, f, safe_d)
            applied.append(safe_d)
        time.sleep(1.2)
        nv = ctypes.CDLL("libnvidia-ml.so.1")
        class F(ctypes.Structure):
            _fields_ = [("v", ctypes.c_uint), ("f", ctypes.c_uint), ("s", ctypes.c_uint)]
        rpms = []
        for idx in range(cnt):
            h_ptr = ctypes.c_void_p()
            nv.nvmlDeviceGetHandleByIndex_v2(idx, ctypes.byref(h_ptr))
            info = F((1 << 24) | ctypes.sizeof(F), 0, 0)
            rc = nv.nvmlDeviceGetFanSpeedRPM(h_ptr, ctypes.byref(info))
            rpms.append(int(info.s) if rc == 0 else 0)
        pynvml.nvmlShutdown()
        print("APPLIED=" + ",".join(str(x) for x in applied))
        print("RPMS=" + ",".join(str(x) for x in rpms))
        PY
        """
        let res = try await runOnHost("zeta", script: script, timeoutSec: 25.0)
        if res.code != 0 {
            throw NSError(domain: "FanSymphony.Zeta", code: Int(res.code), userInfo: [NSLocalizedDescriptionKey: "Zeta blower apply failed: \(res.stderr) \(res.stdout)"])
        }
        if autoRevertSec > 0 {
            let revertScript = """
            sudo -n nohup bash -c 'sleep \(autoRevertSec); /opt/gpu-tools/venv/bin/python -c "import pynvml; pynvml.nvmlInit(); c=pynvml.nvmlDeviceGetCount(); [([pynvml.nvmlDeviceSetDefaultFanSpeed_v2(pynvml.nvmlDeviceGetHandleByIndex(i), f) for f in range(pynvml.nvmlDeviceGetNumFans(pynvml.nvmlDeviceGetHandleByIndex(i)))]) for i in range(c) if pynvml.nvmlDeviceGetTemperature(pynvml.nvmlDeviceGetHandleByIndex(i), 0) < 76]; pynvml.nvmlShutdown()" >/dev/null 2>&1 || true' </dev/null >/dev/null 2>&1 &
            """
            _ = try? await runOnHost("zeta", script: revertScript, timeoutSec: 12.0)
        }
        var applied: [Int] = []
        var rpms: [Double] = []
        for rawLine in res.stdout.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("APPLIED=") {
                applied = line.dropFirst(8).split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            } else if line.hasPrefix("RPMS=") {
                rpms = line.dropFirst(5).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            }
        }
        return (applied, rpms)
    }

    public func restoreZetaAuto() async -> Bool {
        let script = """
        sudo -n /opt/gpu-tools/venv/bin/python - <<'PY'
        import pynvml
        pynvml.nvmlInit()
        cnt = pynvml.nvmlDeviceGetCount()
        for idx in range(cnt):
            h = pynvml.nvmlDeviceGetHandleByIndex(idx)
            if pynvml.nvmlDeviceGetTemperature(h, pynvml.NVML_TEMPERATURE_GPU) < 80:
                for f in range(pynvml.nvmlDeviceGetNumFans(h)):
                    try:
                        pynvml.nvmlDeviceSetDefaultFanSpeed_v2(h, f)
                    except Exception:
                        pass
        pynvml.nvmlShutdown()
        PY
        sudo -n bash -c 'systemctl is-active --quiet gpu-blower.service || systemctl start gpu-blower.service'
        """
        guard let res = try? await runOnHost("zeta", script: script, timeoutSec: 20.0) else {
            return false
        }
        return res.code == 0
    }

    public func installZetaMajorDaemon(rollback: Bool = false) async -> (ok: Bool, message: String) {
        let kitDir = FleetRuntimeConfig.shared.zetaBlowerKitDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kitDir.isEmpty else {
            return (false, "Set zetaBlowerKitDir in Application Support fleet.json first")
        }
        let srcFile = rollback ? "gpu-blower.orig" : "gpu-blower"
        let script = """
        set -e
        SRC="\(kitDir)/\(srcFile)"
        [ -f "$SRC" ] || { echo "Missing $SRC"; exit 2; }
        STAMP=$(date +%Y%m%dT%H%M%S)
        sudo -n cp -a /usr/local/sbin/gpu-blower "/usr/local/sbin/gpu-blower.bak-${STAMP}"
        sudo -n install -m 0755 "$SRC" /usr/local/sbin/gpu-blower
        sudo -n systemctl restart gpu-blower.service
        systemctl is-active gpu-blower.service
        """
        guard let res = try? await runOnHost("zeta", script: script, timeoutSec: 25.0) else {
            return (false, "SSH failed running installer on Zeta")
        }
        let out = (res.stdout + " " + res.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        return (res.code == 0, out.isEmpty ? (res.code == 0 ? "active" : "failed") : out)
    }
}

public final class RawAudioStreamer {
    private static let ignoreSigpipeOnce: Void = {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }()

    private let queue = DispatchQueue(label: "com.nanogenomic.fansymphony.pcmstream")
    private let controlPath = FleetSSHTransport.ownControlPath
    private let sshBin = "/usr/bin/ssh"
    private let remoteScript = FleetRuntimeConfig.shared.remoteIngestScript

    private var proc: Process?
    private var inPipe: Pipe?
    private var shouldRun: Bool = false
    private var reconnectScheduled: Bool = false
    private var attemptCount: Int = 0

    public private(set) var isConnected: Bool = false
    public private(set) var bytesSent: Int64 = 0
    public private(set) var lastError: String? = nil

    public init() {
        _ = Self.ignoreSigpipeOnce
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.shouldRun = true
            self.lastError = nil
            if self.proc?.isRunning != true {
                self.launchLocked()
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.shouldRun = false
            self.teardownLocked()
        }
    }

    public func push(samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, self.shouldRun, self.isConnected, let fh = self.inPipe?.fileHandleForWriting else {
                return
            }
            var pcm = Data(capacity: samples.count * 2)
            for s in samples {
                let clamped = max(-1.0, min(1.0, s))
                var v = Int16(clamped * 32767.0).littleEndian
                withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
            }
            do {
                try fh.write(contentsOf: pcm)
                self.bytesSent += Int64(pcm.count)
            } catch {
                self.lastError = "Stream write failed: \(error.localizedDescription)"
                self.teardownLocked()
                self.scheduleReconnectLocked()
            }
        }
    }

    private func launchLocked() {
        guard shouldRun else { return }
        teardownLocked()

        let sock = FleetSSHTransport.cachedReusableSocket()
        let cfg = FleetRuntimeConfig.shared
        let hostAlias = (attemptCount % 2 == 0) ? cfg.primaryHost : cfg.primaryFallback
        attemptCount += 1

        let p = Process()
        p.executableURL = URL(fileURLWithPath: sshBin)
        p.arguments = FleetSSHTransport.sshArgs(hostAlias: hostAlias, socket: sock, remoteCmd: remoteScript)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        p.environment = env

        let pipe = Pipe()
        let errPipe = Pipe()
        p.standardInput = pipe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe

        p.terminationHandler = { [weak self] finished in
            guard let self else { return }
            if finished.terminationStatus == 255 {
                FleetSSHTransport.invalidateCache()
            }
            self.queue.async {
                if self.proc === finished {
                    let errData = errPipe.fileHandleForReading.availableData
                    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !errStr.isEmpty {
                        self.lastError = errStr
                    }
                    self.isConnected = false
                    self.proc = nil
                    self.inPipe = nil
                    if self.shouldRun {
                        self.scheduleReconnectLocked()
                    }
                }
            }
        }

        do {
            try p.run()
            self.proc = p
            self.inPipe = pipe
            self.isConnected = true
            self.bytesSent = 0
            self.lastError = nil
        } catch {
            self.lastError = error.localizedDescription
            self.isConnected = false
            self.scheduleReconnectLocked()
        }
    }

    private func teardownLocked() {
        isConnected = false
        if let fh = inPipe?.fileHandleForWriting {
            try? fh.close()
        }
        inPipe = nil
        if let p = proc, p.isRunning {
            p.terminate()
        }
        proc = nil
    }

    private func scheduleReconnectLocked() {
        guard shouldRun, !reconnectScheduled else { return }
        reconnectScheduled = true
        queue.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self else { return }
            self.reconnectScheduled = false
            if self.shouldRun && self.proc?.isRunning != true {
                self.launchLocked()
            }
        }
    }
}
