import Foundation

public enum DiscoverySource: String, Codable, CaseIterable, Hashable {
    case tailscale = "Tailscale"
    case sshConfig = "SSH"
    case gatewayHop = "Gateway LAN"
    case custom = "Custom"
}

public enum NodeAcousticRole: String, Codable, CaseIterable, Identifiable {
    case controllable = "Controllable"
    case acousticPeer = "Acoustic Peer (Read-Only)"
    case ignored = "Ignored"

    public var id: String { rawValue }
}

public enum FanBackendKind: String, Codable, CaseIterable, Hashable {
    case hwmonPwm = "hwmon PWM"
    case supermicroIpmi = "Supermicro IPMI"
    case tyanIpmi = "TYAN IPMI"
    case dellIdracIpmi = "Dell iDRAC IPMI"
    case genericIpmi = "Generic IPMI"
    case nvidiaNvml = "NVIDIA NVML"
    case blackholeHwmon = "Blackhole Hwmon"
    case gpufandDaemon = "gpufand Daemon"
    case cpuFanCurveDaemon = "cpu-fan-curve Daemon"
    case none = "No Fans"
}

public struct DetectedHwmonChip: Codable, Hashable {
    public let hwmonId: String
    public let name: String
    public let fanCount: Int
    public let pwmCount: Int
    public let tempCount: Int
    public let pwmWritable: Bool
    public let fanRpms: [String: Double]
    public let tempsC: [String: Double]

    public init(
        hwmonId: String,
        name: String,
        fanCount: Int,
        pwmCount: Int,
        tempCount: Int,
        pwmWritable: Bool,
        fanRpms: [String: Double] = [:],
        tempsC: [String: Double] = [:]
    ) {
        self.hwmonId = hwmonId
        self.name = name
        self.fanCount = fanCount
        self.pwmCount = pwmCount
        self.tempCount = tempCount
        self.pwmWritable = pwmWritable
        self.fanRpms = fanRpms
        self.tempsC = tempsC
    }
}

public struct DetectedGpuFan: Codable, Hashable {
    public let index: Int
    public let name: String
    public let fanPct: Int?
    public let tempC: Double?

    public init(index: Int, name: String, fanPct: Int? = nil, tempC: Double? = nil) {
        self.index = index
        self.name = name
        self.fanPct = fanPct
        self.tempC = tempC
    }
}

public struct FanZoneMapping: Codable, Hashable {
    public let zoneId: String
    public let hwmonId: String?
    public let pwmPath: String?
    public let mappedFans: [String]
    public let plateaus: [Int: Double]
    public let jitterPwms: [Int]
    public let inferredBlades: [String: Int]
    public let measuredDbaDelta: Double?

    public init(
        zoneId: String,
        hwmonId: String? = nil,
        pwmPath: String? = nil,
        mappedFans: [String] = [],
        plateaus: [Int: Double] = [:],
        jitterPwms: [Int] = [],
        inferredBlades: [String: Int] = [:],
        measuredDbaDelta: Double? = nil
    ) {
        self.zoneId = zoneId
        self.hwmonId = hwmonId
        self.pwmPath = pwmPath
        self.mappedFans = mappedFans
        self.plateaus = plateaus
        self.jitterPwms = jitterPwms
        self.inferredBlades = inferredBlades
        self.measuredDbaDelta = measuredDbaDelta
    }
}

public struct NodeCalibrationProfile: Codable, Hashable {
    public let schema: String
    public let nodeId: String
    public let hostname: String
    public let calibratedAtIso: String
    public let backend: FanBackendKind
    public let zones: [FanZoneMapping]
    public let roomVerified: Bool
    public let notes: String

    public init(
        schema: String = "fansymphony-node-cal/v1",
        nodeId: String,
        hostname: String,
        calibratedAtIso: String,
        backend: FanBackendKind,
        zones: [FanZoneMapping],
        roomVerified: Bool,
        notes: String = ""
    ) {
        self.schema = schema
        self.nodeId = nodeId
        self.hostname = hostname
        self.calibratedAtIso = calibratedAtIso
        self.backend = backend
        self.zones = zones
        self.roomVerified = roomVerified
        self.notes = notes
    }
}

public struct CustomRouteEntry: Codable, Hashable, Identifiable {
    public var id: String { "\(label)|\(sshTarget)|\(jumpHost ?? "")" }
    public let label: String
    public let sshTarget: String
    public let jumpHost: String?

    public init(label: String, sshTarget: String, jumpHost: String? = nil) {
        self.label = label
        self.sshTarget = sshTarget
        self.jumpHost = jumpHost?.isEmpty == true ? nil : jumpHost
    }
}

public struct DiscoveredDevice: Codable, Identifiable, Hashable {
    public let id: String
    public var displayName: String
    public var sshTarget: String
    public var sshUser: String?
    public var sshPort: Int?
    public var jumpHost: String?
    /// When set, executes SSH through `gatewayHopHost` (reusing gateway's keys/LAN route).
    public var gatewayHopHost: String?
    public var tailscaleIPs: [String]
    public var tailscaleDNS: String?
    public var osName: String
    public var online: Bool
    public var reachable: Bool?
    public var sources: [DiscoverySource]
    public var role: NodeAcousticRole
    public var boardVendor: String
    public var boardName: String
    public var backends: [FanBackendKind]
    public var hwmonChips: [DetectedHwmonChip]
    public var gpuFans: [DetectedGpuFan]
    public var ipmitoolPresent: Bool
    public var ttSmiPresent: Bool
    public var gpufandActive: Bool
    public var cpuFanCurveActive: Bool
    public var controlSummary: String
    public var readOnlyLocked: Bool
    public var probeError: String?
    public var lastProbedIso: String?

    public init(
        id: String,
        displayName: String,
        sshTarget: String,
        sshUser: String? = nil,
        sshPort: Int? = nil,
        jumpHost: String? = nil,
        gatewayHopHost: String? = nil,
        tailscaleIPs: [String] = [],
        tailscaleDNS: String? = nil,
        osName: String = "linux",
        online: Bool = true,
        reachable: Bool? = nil,
        sources: [DiscoverySource] = [],
        role: NodeAcousticRole = .acousticPeer,
        boardVendor: String = "",
        boardName: String = "",
        backends: [FanBackendKind] = [],
        hwmonChips: [DetectedHwmonChip] = [],
        gpuFans: [DetectedGpuFan] = [],
        ipmitoolPresent: Bool = false,
        ttSmiPresent: Bool = false,
        gpufandActive: Bool = false,
        cpuFanCurveActive: Bool = false,
        controlSummary: String = "Not probed yet",
        readOnlyLocked: Bool = false,
        probeError: String? = nil,
        lastProbedIso: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.sshTarget = sshTarget
        self.sshUser = sshUser
        self.sshPort = sshPort
        self.jumpHost = jumpHost
        self.gatewayHopHost = gatewayHopHost
        self.tailscaleIPs = tailscaleIPs
        self.tailscaleDNS = tailscaleDNS
        self.osName = osName
        self.online = online
        self.reachable = reachable
        self.sources = sources
        self.role = role
        self.boardVendor = boardVendor
        self.boardName = boardName
        self.backends = backends
        self.hwmonChips = hwmonChips
        self.gpuFans = gpuFans
        self.ipmitoolPresent = ipmitoolPresent
        self.ttSmiPresent = ttSmiPresent
        self.gpufandActive = gpufandActive
        self.cpuFanCurveActive = cpuFanCurveActive
        self.controlSummary = controlSummary
        self.readOnlyLocked = readOnlyLocked
        self.probeError = probeError
        self.lastProbedIso = lastProbedIso
    }

    public var isReadOnlyLocked: Bool {
        readOnlyLocked
    }

    public var canCalibrateDirectly: Bool {
        if role != .controllable || isReadOnlyLocked { return false }
        return hwmonChips.contains { $0.pwmCount > 0 && $0.pwmWritable }
            || backends.contains(.supermicroIpmi)
            || backends.contains(.tyanIpmi)
            || backends.contains(.dellIdracIpmi)
    }
}

public func canonicalNodeId(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let at = s.lastIndex(of: "@") {
        s = String(s[s.index(after: at)...])
    }
    if let dot = s.firstIndex(of: ".") {
        let prefix = String(s[..<dot])
        if !prefix.isEmpty && !prefix.allSatisfy({ $0.isNumber }) {
            s = prefix
        }
    }
    for suffix in ["-cp", "-lan", "-vpn", "-direct", "-mgmt", "-bmc", "-root", "-compute"] {
        if s.hasSuffix(suffix) && s.count > suffix.count {
            s = String(s.dropLast(suffix.count))
        }
    }
    return s
}

// MARK: - Discovery & Hardware Classification

public enum NetworkDiscoveryEngine {

    public static let hardwareProbeShellScript = #"""
python3 - <<'PY'
import glob, json, os, shutil, subprocess, urllib.request

def read_txt(path):
    try:
        with open(path, "r", errors="ignore") as f:
            return f.read().replace("\x00", "").strip()
    except OSError:
        return ""

def run_cmd(cmd, timeout=2.5):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return p.returncode, p.stdout
    except Exception:
        return 124, ""

hostname = read_txt("/etc/hostname") or os.uname().nodename
os_pretty = ""
for ln in read_txt("/etc/os-release").splitlines():
    if ln.startswith("PRETTY_NAME="):
        os_pretty = ln.split("=", 1)[1].strip().strip('"')
        break

vendor = read_txt("/sys/devices/virtual/dmi/id/board_vendor") or read_txt("/sys/devices/virtual/dmi/id/sys_vendor")
board = read_txt("/sys/devices/virtual/dmi/id/board_name") or read_txt("/sys/devices/virtual/dmi/id/product_name")
if not board:
    dt_model = read_txt("/proc/device-tree/model")
    if dt_model:
        board = dt_model
        if not vendor:
            vendor = dt_model.split()[0]

hwmon_chips = []
for d in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
    name = read_txt(os.path.join(d, "name")) or os.path.basename(d)
    fan_files = sorted(glob.glob(os.path.join(d, "fan*_input")))
    pwm_files = [p for p in sorted(glob.glob(os.path.join(d, "pwm[0-9]*"))) if os.path.basename(p)[3:].isdigit()]
    temp_files = sorted(glob.glob(os.path.join(d, "temp*_input")))
    if not fan_files and not pwm_files:
        continue
    fan_rpms = {}
    for fp in fan_files[:16]:
        val = read_txt(fp)
        try:
            fan_rpms[os.path.basename(fp).replace("_input", "")] = float(val)
        except ValueError:
            pass
    temps_c = {}
    for tp in temp_files[:12]:
        val = read_txt(tp)
        try:
            temps_c[os.path.basename(tp).replace("_input", "")] = round(float(val) / 1000.0, 1)
        except ValueError:
            pass
    hwmon_chips.append({
        "hwmon_id": os.path.basename(d),
        "name": name,
        "fan_count": len(fan_files),
        "pwm_count": len(pwm_files),
        "temp_count": len(temp_files),
        "pwm_writable": any(os.access(p, os.W_OK) for p in pwm_files),
        "fan_rpms": fan_rpms,
        "temps_c": temps_c,
    })

gpu_fans = []
if shutil.which("nvidia-smi"):
    rc, out = run_cmd(["nvidia-smi", "--query-gpu=index,name,fan.speed,temperature.gpu", "--format=csv,noheader,nounits"], timeout=3.0)
    if rc == 0:
        for ln in out.splitlines():
            parts = [x.strip() for x in ln.split(",")]
            if len(parts) >= 4:
                try:
                    idx = int(parts[0])
                except ValueError:
                    continue
                try:
                    fpct = int(float(parts[2]))
                except ValueError:
                    fpct = None
                try:
                    tc = float(parts[3])
                except ValueError:
                    tc = None
                gpu_fans.append({"index": idx, "name": parts[1], "fan_pct": fpct, "temp_c": tc})

ipmi_present = bool(shutil.which("ipmitool"))
ipmi_dev = bool(glob.glob("/dev/ipmi*"))
tt_present = bool(shutil.which("tt-smi"))
_, gf_act = run_cmd(["systemctl", "is-active", "gpufand"])
_, cf_act = run_cmd(["systemctl", "is-active", "cpu-fan-curve"])
gpufand_http = False
try:
    with urllib.request.urlopen("http://127.0.0.1:19111/state", timeout=0.8) as r:
        gpufand_http = (r.status == 200)
except Exception:
    gpufand_http = False

print(json.dumps({
    "hostname": hostname,
    "os_pretty": os_pretty or os.uname().sysname,
    "kernel": os.uname().release,
    "board_vendor": vendor,
    "board_name": board,
    "hwmon_chips": hwmon_chips,
    "gpu_fans": gpu_fans,
    "ipmitool_present": ipmi_present,
    "ipmi_dev_present": ipmi_dev,
    "tt_smi_present": tt_present,
    "gpufand_active": (gf_act.strip() == "active") or gpufand_http,
    "cpu_fan_curve_active": cf_act.strip() == "active",
}, sort_keys=True))
PY
"""#

    public static func parseTailscaleStatusJSON(_ data: Data) -> [DiscoveredDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var out: [DiscoveredDevice] = []
        if let peers = root["Peer"] as? [String: Any] {
            for (_, rawPeer) in peers {
                guard let peer = rawPeer as? [String: Any] else { continue }
                let hostName = (peer["HostName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let dnsRaw = (peer["DNSName"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let osName = (peer["OS"] as? String ?? "unknown").lowercased()
                let online = (peer["Online"] as? Bool) ?? false
                let ips = (peer["TailscaleIPs"] as? [String]) ?? []
                let ipv4 = ips.first { !$0.contains(":") } ?? ips.first ?? ""
                let shortDNS = dnsRaw.split(separator: ".").first.map(String.init) ?? ""
                let preferredName = !shortDNS.isEmpty ? shortDNS : (!hostName.isEmpty ? hostName : ipv4)
                guard !preferredName.isEmpty else { continue }
                let canon = canonicalNodeId(preferredName)
                let isLinux = osName.contains("linux")
                let defaultRole: NodeAcousticRole
                if !isLinux || !online {
                    defaultRole = .ignored
                } else {
                    defaultRole = .acousticPeer
                }
                let sshTarget = !shortDNS.isEmpty ? shortDNS : (!ipv4.isEmpty ? ipv4 : preferredName)
                out.append(DiscoveredDevice(
                    id: canon,
                    displayName: !hostName.isEmpty ? hostName : preferredName,
                    sshTarget: sshTarget,
                    tailscaleIPs: ips,
                    tailscaleDNS: dnsRaw.isEmpty ? nil : dnsRaw,
                    osName: osName,
                    online: online,
                    sources: [.tailscale],
                    role: defaultRole,
                    controlSummary: isLinux ? (online ? "Tailscale Linux peer (pending probe)" : "Tailscale offline") : "Non-Linux endpoint (\(osName))"
                ))
            }
        }
        return out.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public static func parseSSHConfig(_ text: String) -> [DiscoveredDevice] {
        struct Block {
            var aliases: [String] = []
            var hostName: String?
            var user: String?
            var port: Int?
            var proxyJump: String?
            var hasRemoteCommand: Bool = false
        }

        var blocks: [Block] = []
        var cur: Block? = nil

        for rawLine in text.splitlines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let clean = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
            let parts = clean.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard parts.count >= 2 else { continue }
            let key = parts[0].lowercased()
            let vals = Array(parts.dropFirst())

            if key == "host" {
                if let existing = cur { blocks.append(existing) }
                cur = Block(aliases: vals)
                continue
            }
            guard var active = cur else { continue }
            let val = vals[0]
            switch key {
            case "hostname": active.hostName = val
            case "user": active.user = val
            case "port": active.port = Int(val)
            case "proxyjump": active.proxyJump = val
            case "remotecommand": active.hasRemoteCommand = (val.lowercased() != "none")
            default: break
            }
            cur = active
        }
        if let existing = cur { blocks.append(existing) }

        var devices: [DiscoveredDevice] = []
        for b in blocks {
            for alias in b.aliases {
                if alias.contains("*") || alias.contains("?") || alias.hasPrefix("!") || b.hasRemoteCommand { continue }
                let low = alias.lowercased()
                let hnLow = (b.hostName ?? "").lowercased()
                if low == "github.com" || low == "gitlab.com" || hnLow == "github.com" || hnLow == "gitlab.com" {
                    continue
                }
                if low.hasSuffix("-root") || low.hasSuffix("-compute") {
                    continue
                }
                let canon = canonicalNodeId(alias)
                devices.append(DiscoveredDevice(
                    id: canon,
                    displayName: alias,
                    sshTarget: alias,
                    sshUser: b.user,
                    sshPort: b.port,
                    jumpHost: b.proxyJump,
                    osName: "ssh-route",
                    online: true,
                    sources: [.sshConfig],
                    role: .acousticPeer,
                    controlSummary: "SSH route (pending probe)"
                ))
            }
        }
        return devices
    }

    public static func parseGatewaySSHConfig(_ text: String, gatewayTarget: String) -> [DiscoveredDevice] {
        let parsed = parseSSHConfig(text)
        return parsed.map { d in
            var copy = d
            copy.sources = [.gatewayHop]
            copy.gatewayHopHost = gatewayTarget
            copy.jumpHost = nil
            copy.controlSummary = copy.isReadOnlyLocked
                ? "Read-only peer via \(gatewayTarget)"
                : "LAN node via \(gatewayTarget) (pending probe)"
            return copy
        }
    }

    public static func mergeDiscoveredDevices(
        _ lists: [[DiscoveredDevice]],
        savedRoles: [String: NodeAcousticRole] = [:]
    ) -> [DiscoveredDevice] {
        var byKey: [String: DiscoveredDevice] = [:]

        func aliasPriority(_ d: DiscoveredDevice) -> Int {
            let low = d.sshTarget.lowercased()
            var score = 0
            if d.sources.contains(.sshConfig) { score += 40 }
            if d.sources.contains(.custom) { score += 35 }
            if d.sources.contains(.tailscale) && d.online { score += 30 }
            if d.sources.contains(.gatewayHop) { score += 10 }
            if low == d.id { score += 25 }
            if low.contains("-cp") || low.contains("-vpn") || low.contains("-lan") || low.contains("-mgmt") {
                score -= 6
            }
            if d.jumpHost == nil && d.gatewayHopHost == nil { score += 8 }
            return score
        }

        for list in lists {
            for item in list {
                let key = canonicalNodeId(item.id.isEmpty ? item.sshTarget : item.id)
                if var existing = byKey[key] {
                    // Merge sources & metadata
                    for src in item.sources where !existing.sources.contains(src) {
                        existing.sources.append(src)
                    }
                    for ip in item.tailscaleIPs where !existing.tailscaleIPs.contains(ip) {
                        existing.tailscaleIPs.append(ip)
                    }
                    if existing.tailscaleDNS == nil { existing.tailscaleDNS = item.tailscaleDNS }
                    if existing.osName == "ssh-route" && !item.osName.isEmpty && item.osName != "ssh-route" {
                        existing.osName = item.osName
                    }
                    existing.online = existing.online || item.online
                    if aliasPriority(item) > aliasPriority(existing) {
                        existing.sshTarget = item.sshTarget
                        existing.sshUser = item.sshUser ?? existing.sshUser
                        existing.sshPort = item.sshPort ?? existing.sshPort
                        existing.jumpHost = item.jumpHost
                        existing.gatewayHopHost = item.gatewayHopHost
                        if existing.displayName.contains("-") && !item.displayName.contains("-") {
                            existing.displayName = item.displayName
                        }
                    } else if existing.gatewayHopHost == nil && item.gatewayHopHost != nil {
                        existing.gatewayHopHost = item.gatewayHopHost
                    }
                    existing.readOnlyLocked = existing.readOnlyLocked || item.readOnlyLocked
                    byKey[key] = existing
                } else {
                    var seeded = item
                    seeded = DiscoveredDevice(
                        id: key,
                        displayName: item.displayName,
                        sshTarget: item.sshTarget,
                        sshUser: item.sshUser,
                        sshPort: item.sshPort,
                        jumpHost: item.jumpHost,
                        gatewayHopHost: item.gatewayHopHost,
                        tailscaleIPs: item.tailscaleIPs,
                        tailscaleDNS: item.tailscaleDNS,
                        osName: item.osName,
                        online: item.online,
                        reachable: item.reachable,
                        sources: item.sources,
                        role: item.role,
                        boardVendor: item.boardVendor,
                        boardName: item.boardName,
                        backends: item.backends,
                        hwmonChips: item.hwmonChips,
                        gpuFans: item.gpuFans,
                        ipmitoolPresent: item.ipmitoolPresent,
                        ttSmiPresent: item.ttSmiPresent,
                        gpufandActive: item.gpufandActive,
                        cpuFanCurveActive: item.cpuFanCurveActive,
                        controlSummary: item.controlSummary,
                        readOnlyLocked: item.readOnlyLocked,
                        probeError: item.probeError,
                        lastProbedIso: item.lastProbedIso
                    )
                    byKey[key] = seeded
                }
            }
        }

        return byKey.values.map { d in
            var copy = d
            if copy.isReadOnlyLocked {
                copy.role = .acousticPeer
            } else if let saved = savedRoles[copy.id] {
                copy.role = saved
            }
            return copy
        }.sorted { lhs, rhs in
            if lhs.online != rhs.online { return lhs.online && !rhs.online }
            let lLinux = lhs.osName.lowercased().contains("linux") || lhs.sources.contains(.sshConfig) || lhs.sources.contains(.gatewayHop)
            let rLinux = rhs.osName.lowercased().contains("linux") || rhs.sources.contains(.sshConfig) || rhs.sources.contains(.gatewayHop)
            if lLinux != rLinux { return lLinux && !rLinux }
            return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
        }
    }

    public static func classifyHardwareProbeJSON(_ data: Data, device: DiscoveredDevice) -> DiscoveredDevice {
        var out = device
        out.lastProbedIso = isoNow()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            out.reachable = false
            out.probeError = "Invalid probe JSON"
            return out
        }

        out.reachable = true
        out.online = true
        out.probeError = nil

        let remoteHost = (root["hostname"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !remoteHost.isEmpty && (out.displayName.isEmpty || out.displayName == out.sshTarget) {
            out.displayName = remoteHost
        }
        if let osp = root["os_pretty"] as? String, !osp.isEmpty {
            out.osName = osp
        }
        let vendor = (root["board_vendor"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let board = (root["board_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out.boardVendor = vendor
        out.boardName = board

        var chips: [DetectedHwmonChip] = []
        if let rawChips = root["hwmon_chips"] as? [[String: Any]] {
            for c in rawChips {
                let id = c["hwmon_id"] as? String ?? "hwmon?"
                let name = c["name"] as? String ?? "unknown"
                let fc = c["fan_count"] as? Int ?? 0
                let pc = c["pwm_count"] as? Int ?? 0
                let tc = c["temp_count"] as? Int ?? 0
                let wr = c["pwm_writable"] as? Bool ?? false
                let rpms = (c["fan_rpms"] as? [String: Double]) ?? ((c["fan_rpms"] as? [String: NSNumber])?.mapValues { $0.doubleValue } ?? [:])
                let temps = (c["temps_c"] as? [String: Double]) ?? ((c["temps_c"] as? [String: NSNumber])?.mapValues { $0.doubleValue } ?? [:])
                chips.append(DetectedHwmonChip(hwmonId: id, name: name, fanCount: fc, pwmCount: pc, tempCount: tc, pwmWritable: wr, fanRpms: rpms, tempsC: temps))
            }
        }
        out.hwmonChips = chips

        var gpus: [DetectedGpuFan] = []
        if let rawGpus = root["gpu_fans"] as? [[String: Any]] {
            for g in rawGpus {
                let idx = g["index"] as? Int ?? 0
                let name = g["name"] as? String ?? "GPU"
                let pct = g["fan_pct"] as? Int
                let tc = (g["temp_c"] as? NSNumber)?.doubleValue
                gpus.append(DetectedGpuFan(index: idx, name: name, fanPct: pct, tempC: tc))
            }
        }
        out.gpuFans = gpus

        let ipmiPresent = (root["ipmitool_present"] as? Bool) ?? false
        let ipmiDev = (root["ipmi_dev_present"] as? Bool) ?? false
        let ttPresent = (root["tt_smi_present"] as? Bool) ?? false
        let gfActive = (root["gpufand_active"] as? Bool) ?? false
        let cfActive = (root["cpu_fan_curve_active"] as? Bool) ?? false

        out.ipmitoolPresent = ipmiPresent
        out.ttSmiPresent = ttPresent
        out.gpufandActive = gfActive
        out.cpuFanCurveActive = cfActive

        var detected: [FanBackendKind] = []
        let vb = "\(vendor) \(board)".lowercased()
        // Only treat IPMI as hardware-accessible when /dev/ipmi* exists (or active fan daemon proves it);
        // bare ipmitool CLI installed without /dev/ipmi0 (e.g. cloud/VPS nodes) must NOT unlock IPMI writes.
        let hasIpmi = ipmiDev || gfActive || cfActive
        if vb.contains("supermicro") && hasIpmi {
            detected.append(.supermicroIpmi)
        } else if vb.contains("tyan") && hasIpmi {
            detected.append(.tyanIpmi)
        } else if vb.contains("dell") && hasIpmi {
            detected.append(.dellIdracIpmi)
        } else if ipmiDev && ipmiPresent {
            detected.append(.genericIpmi)
        }

        if gfActive { detected.append(.gpufandDaemon) }
        if cfActive { detected.append(.cpuFanCurveDaemon) }
        if chips.contains(where: { $0.pwmCount > 0 }) { detected.append(.hwmonPwm) }
        if chips.contains(where: { $0.name.lowercased().contains("blackhole") }) || ttPresent {
            detected.append(.blackholeHwmon)
        }
        if !gpus.isEmpty { detected.append(.nvidiaNvml) }
        if detected.isEmpty { detected.append(.none) }

        out.backends = detected

        let hasAnyFanSignal = !chips.isEmpty || !gpus.isEmpty || detected.contains(where: {
            $0 == .supermicroIpmi || $0 == .tyanIpmi || $0 == .dellIdracIpmi || $0 == .gpufandDaemon || $0 == .cpuFanCurveDaemon || $0 == .hwmonPwm
        })
        let hasControllableBackend = chips.contains(where: { $0.pwmCount > 0 })
            || detected.contains(.supermicroIpmi)
            || detected.contains(.tyanIpmi)
            || detected.contains(.dellIdracIpmi)
            || gfActive
            || cfActive

        if out.isReadOnlyLocked {
            out.role = .acousticPeer
            out.controlSummary = "Read-only acoustic peer (\(detected.map { $0.rawValue }.joined(separator: " + ")))"
        } else if !hasAnyFanSignal {
            out.role = .ignored
            out.controlSummary = "No fans detected (VM/fanless)"
        } else if hasControllableBackend {
            out.role = .controllable
            let fanTotal = chips.reduce(0) { $0 + $1.fanCount }
            out.controlSummary = "\(detected.map { $0.rawValue }.joined(separator: " + ")) • \(fanTotal) tach, \(gpus.count) GPU"
        } else {
            out.role = .acousticPeer
            out.controlSummary = "Read-only sensors (\(detected.map { $0.rawValue }.joined(separator: " + ")))"
        }
        return out
    }

    public static func isoNow() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: Date())
    }
}

// MARK: - Generic Auto-Calibration Math (Pure, Deterministic)

public enum AutoCalibrationMath {

    public static func inferBladeCount(peakFreqHz: Double, rpm: Double) -> (blades: Int, errorHz: Double)? {
        guard peakFreqHz > 40.0, rpm > 400.0 else { return nil }
        let raw = 60.0 * peakFreqHz / rpm
        let rounded = Int(round(raw))
        guard rounded >= 3 && rounded <= 17 else { return nil }
        let expectedHz = Double(rounded) * rpm / 60.0
        let err = abs(peakFreqHz - expectedHz)
        guard err <= max(4.0, 0.03 * peakFreqHz) else { return nil }
        return (rounded, err)
    }

    public static func detectPlateauAndJitter(samples: [(pwm: Int, rpm: Double)]) -> (plateaus: [Int: Double], jitterPwms: [Int]) {
        var grouped: [Int: [Double]] = [:]
        for s in samples where s.rpm > 100.0 {
            grouped[s.pwm, default: []].append(s.rpm)
        }
        var plateaus: [Int: Double] = [:]
        var jitter: [Int] = []
        for (pwm, vals) in grouped {
            let sorted = vals.sorted()
            let mid = sorted.count / 2
            let med = sorted.count % 2 == 1 ? sorted[mid] : 0.5 * (sorted[mid - 1] + sorted[mid])
            plateaus[pwm] = med
            if let lo = sorted.first, let hi = sorted.last, (hi - lo) >= 100.0 {
                jitter.append(pwm)
            }
        }
        return (plateaus, jitter.sorted())
    }

    public static func inferZoneFanMapping(
        baselineRpms: [String: Double],
        pulsedRpms: [String: Double],
        minDeltaRpm: Double = 120.0
    ) -> [String] {
        var mapped: [String] = []
        for (fan, pRpm) in pulsedRpms {
            let bRpm = baselineRpms[fan] ?? pRpm
            if abs(pRpm - bRpm) >= minDeltaRpm {
                mapped.append(fan)
            }
        }
        return mapped.sorted()
    }

    public static func detectSameRoomPresence(
        baselinePeakDb: Double,
        pulsedPeakDb: Double,
        matchedBladeCount: Int?
    ) -> (inRoom: Bool, deltaDb: Double) {
        let delta = pulsedPeakDb - baselinePeakDb
        let present = (delta >= 2.5) || (matchedBladeCount != nil && delta >= 1.5)
        return (present, delta)
    }
}

// MARK: - Live Subprocess Discovery, Read-Only Probe & Safe Generic Calibrator

public enum NetworkDiscoveryService {

    public static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("FanSymphony", isDirectory: true)
    }

    public static var devicesFileURL: URL { appSupportDir.appendingPathComponent("network_devices.json") }
    public static var profilesDirURL: URL { appSupportDir.appendingPathComponent("profiles", isDirectory: true) }

    public struct SavedDiscoveryState: Codable {
        public var devices: [DiscoveredDevice] = []
        public var customRoutes: [CustomRouteEntry] = []
        public var savedRoles: [String: NodeAcousticRole] = [:]
        public init() {}
    }

    public static func loadSavedState() -> SavedDiscoveryState {
        guard let data = try? Data(contentsOf: devicesFileURL),
              let state = try? JSONDecoder().decode(SavedDiscoveryState.self, from: data) else {
            return SavedDiscoveryState()
        }
        return state
    }

    public static func saveState(_ state: SavedDiscoveryState) {
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(state) {
            try? data.write(to: devicesFileURL, options: .atomic)
        }
    }

    public static func saveCalibrationProfile(_ profile: NodeCalibrationProfile) {
        try? FileManager.default.createDirectory(at: profilesDirURL, withIntermediateDirectories: true)
        let safe = profile.nodeId.replacingOccurrences(of: "/", with: "_")
        let url = profilesDirURL.appendingPathComponent("\(safe).json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(profile) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func loadCalibrationProfiles() -> [String: NodeCalibrationProfile] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: profilesDirURL, includingPropertiesForKeys: nil) else {
            return [:]
        }
        var out: [String: NodeCalibrationProfile] = [:]
        let dec = JSONDecoder()
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let prof = try? dec.decode(NodeCalibrationProfile.self, from: data) {
                out[prof.nodeId] = prof
            }
        }
        return out
    }

    public static func findTailscaleBinary() -> String? {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/usr/bin/tailscale"
        ]
        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func runLocalCommand(
        executable: String,
        arguments: [String],
        timeoutSec: Double = 6.0
    ) async -> (code: Int32, stdout: String, stderr: String) {
        await withCheckedContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            final class PipeBuffers: @unchecked Sendable {
                private let lock = NSLock()
                private var outData = Data()
                private var errData = Data()
                private var finished = false
                func setOut(_ d: Data) { lock.lock(); outData = d; lock.unlock() }
                func setErr(_ d: Data) { lock.lock(); errData = d; lock.unlock() }
                func readBoth() -> (String, String) {
                    lock.lock()
                    defer { lock.unlock() }
                    return (
                        String(data: outData, encoding: .utf8) ?? "",
                        String(data: errData, encoding: .utf8) ?? ""
                    )
                }
                func claimFinish() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if finished { return false }
                    finished = true
                    return true
                }
            }

            let box = PipeBuffers()
            let grp = DispatchGroup()
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.setOut(outPipe.fileHandleForReading.readDataToEndOfFile())
                grp.leave()
            }
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.setErr(errPipe.fileHandleForReading.readDataToEndOfFile())
                grp.leave()
            }

            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSec)
            timer.setEventHandler {
                if proc.isRunning { proc.terminate() }
            }
            timer.resume()

            proc.terminationHandler = { p in
                timer.cancel()
                grp.notify(queue: .global()) {
                    if box.claimFinish() {
                        let (outS, errS) = box.readBoth()
                        cont.resume(returning: (p.terminationStatus, outS, errS))
                    }
                }
            }

            do {
                try proc.run()
            } catch {
                timer.cancel()
                if box.claimFinish() {
                    cont.resume(returning: (127, "", error.localizedDescription))
                }
            }
        }
    }

    public static func discoverAll(
        includeGatewayHopsFrom: [String] = [],
        customRoutes: [CustomRouteEntry] = [],
        savedRoles: [String: NodeAcousticRole] = [:]
    ) async -> [DiscoveredDevice] {
        var lists: [[DiscoveredDevice]] = []

        // 1. Tailscale peers
        if let tsBin = findTailscaleBinary() {
            let res = await runLocalCommand(executable: tsBin, arguments: ["status", "--json"], timeoutSec: 5.0)
            if res.code == 0, let data = res.stdout.data(using: .utf8) {
                lists.append(NetworkDiscoveryEngine.parseTailscaleStatusJSON(data))
            }
        }

        // 2. Local ~/.ssh/config
        let sshConfigURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        var localSshDevs: [DiscoveredDevice] = []
        if let cfgText = try? String(contentsOf: sshConfigURL, encoding: .utf8) {
            localSshDevs = NetworkDiscoveryEngine.parseSSHConfig(cfgText)
            lists.append(localSshDevs)
        }

        // 3. Optional gateway LAN hops (preferring non-RemoteCommand SSH route when resolving e.g. "alpha")
        for rawGw in includeGatewayHopsFrom where !rawGw.isEmpty {
            let canonGw = canonicalNodeId(rawGw)
            let gw = localSshDevs.first(where: { $0.id == canonGw && $0.sshTarget == rawGw })?.sshTarget
                ?? localSshDevs.first(where: { $0.id == canonGw })?.sshTarget
                ?? rawGw
            let gwArgs = [
                "-o", "BatchMode=yes", "-o", "ConnectTimeout=4",
                "-o", "ControlMaster=no", gw,
                "cat ~/.ssh/config 2>/dev/null || true"
            ]
            let res = await runLocalCommand(executable: "/usr/bin/ssh", arguments: gwArgs, timeoutSec: 7.0)
            if res.code == 0 && !res.stdout.isEmpty {
                lists.append(NetworkDiscoveryEngine.parseGatewaySSHConfig(res.stdout, gatewayTarget: gw))
            }
        }

        // 4. User custom pointed routes
        if !customRoutes.isEmpty {
            let customDevs = customRoutes.map { r in
                DiscoveredDevice(
                    id: canonicalNodeId(r.label.isEmpty ? r.sshTarget : r.label),
                    displayName: r.label.isEmpty ? r.sshTarget : r.label,
                    sshTarget: r.sshTarget,
                    jumpHost: r.jumpHost,
                    osName: "custom-route",
                    online: true,
                    sources: [.custom],
                    role: .acousticPeer,
                    controlSummary: "Custom route (pending probe)"
                )
            }
            lists.append(customDevs)
        }

        return NetworkDiscoveryEngine.mergeDiscoveredDevices(lists, savedRoles: savedRoles)
    }

    private static func buildSSHProbeCommand(device: DiscoveredDevice, remoteCommand: String) -> [String] {
        var baseOpts = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=4",
            "-o", "ControlMaster=no",
            "-o", "RequestTTY=no"
        ]
        if let gw = device.gatewayHopHost, !gw.isEmpty {
            // Execute second hop via the gateway so gateway-held LAN keys work cleanly.
            let target = (device.sshUser.map { "\($0)@\(device.sshTarget)" } ?? device.sshTarget)
            let innerCmd = "ssh -o BatchMode=yes -o ConnectTimeout=4 -o ControlMaster=no \(shellQuote(target)) \(shellQuote(remoteCommand))"
            return baseOpts + [gw, innerCmd]
        }
        if let jump = device.jumpHost, !jump.isEmpty {
            baseOpts += ["-J", jump]
        }
        if let port = device.sshPort {
            baseOpts += ["-p", "\(port)"]
        }
        return baseOpts + [device.sshTarget, remoteCommand]
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func probeDeviceReadOnly(_ device: DiscoveredDevice, timeoutSec: Double = 8.0) async -> DiscoveredDevice {
        let candidates = candidateRoutes(for: device)
        var lastErr = "SSH unreachable"
        for route in candidates {
            let args = buildSSHProbeCommand(device: route, remoteCommand: NetworkDiscoveryEngine.hardwareProbeShellScript)
            let res = await runLocalCommand(executable: "/usr/bin/ssh", arguments: args, timeoutSec: timeoutSec)
            if res.code == 0, let jsonLine = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").last(where: { $0.hasPrefix("{") }),
               let data = jsonLine.data(using: .utf8) {
                return NetworkDiscoveryEngine.classifyHardwareProbeJSON(data, device: route)
            }
            let errMsg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            lastErr = errMsg.isEmpty ? "exit \(res.code)" : String(errMsg.prefix(140))
        }
        var failed = device
        failed.reachable = false
        failed.lastProbedIso = NetworkDiscoveryEngine.isoNow()
        failed.probeError = lastErr
        failed.controlSummary = "Unreachable (\(lastErr))"
        return failed
    }

    private static func candidateRoutes(for device: DiscoveredDevice) -> [DiscoveredDevice] {
        var direct = device
        direct.gatewayHopHost = nil
        var routes: [DiscoveredDevice] = [direct]
        if let gw = device.gatewayHopHost, !gw.isEmpty {
            var viaGw = device
            viaGw.sshTarget = device.id
            viaGw.jumpHost = nil
            viaGw.gatewayHopHost = gw
            routes.append(viaGw)
        }
        if device.sources.contains(.tailscale) && device.jumpHost == nil {
            if let ip = device.tailscaleIPs.first(where: { !$0.contains(":") }) {
                let user = NSUserName()
                var r1 = direct
                r1.sshTarget = "\(user)@\(ip)"
                routes.append(r1)
                var r2 = direct
                r2.sshTarget = ip
                routes.append(r2)
            }
        }
        return routes
    }

    public static func calibrateHwmonNode(
        _ device: DiscoveredDevice,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async throws -> NodeCalibrationProfile {
        if device.isReadOnlyLocked {
            throw NSError(domain: "FanSymphony.Calibrate", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "\(device.displayName) is locked Read-Only (Acoustic Peer)."
            ])
        }
        guard device.role == .controllable else {
            throw NSError(domain: "FanSymphony.Calibrate", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "\(device.displayName) role is '\(device.role.rawValue)' — set Role to Controllable first."
            ])
        }
        let writableChips = device.hwmonChips.filter { $0.pwmCount > 0 && $0.pwmWritable }
        guard let targetChip = writableChips.first else {
            let needsPriv = device.hwmonChips.contains { $0.pwmCount > 0 && !$0.pwmWritable }
            let tip = needsPriv
                ? " Found hwmon PWM on \(device.displayName) without write permissions — grant udev group access to /sys/class/hwmon/hwmon*/pwm*."
                : " Direct generic auto-calibration targets writable Linux hwmon PWM; IPMI hosts (\(device.controlSummary)) use the Fleet Thermal Sync panel."
            throw NSError(domain: "FanSymphony.Calibrate", code: 412, userInfo: [NSLocalizedDescriptionKey: tip])
        }

        await onProgress("Running safe thermal-guarded hwmon sweep on \(device.displayName) (\(targetChip.name))...")

        // Strictly thermal-guarded sweep (abort >= 86C, guaranteed finally restore)
        let sweepScript = """
python3 - <<'PY'
import glob, json, os, time

chip_dir = "/sys/class/hwmon/\(targetChip.hwmonId)"
pwms = [p for p in sorted(glob.glob(os.path.join(chip_dir, "pwm[0-9]*"))) if os.path.basename(p)[3:].isdigit() and os.access(p, os.W_OK)]
fans = sorted(glob.glob(os.path.join(chip_dir, "fan*_input")))
temps = sorted(glob.glob(os.path.join(chip_dir, "temp*_input")))

def read_int(p, default=None):
    try:
        return int(open(p).read().strip())
    except Exception:
        return default

def max_temp_c():
    vals = []
    for t in temps:
        v = read_int(t)
        if v is not None:
            vals.append(v / 1000.0)
    return max(vals) if vals else 0.0

def snap_rpms():
    return {os.path.basename(f).replace("_input", ""): float(read_int(f, 0) or 0) for f in fans}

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
            with open(en, "w") as fh: fh.write("1")
        with open(p, "w") as fh: fh.write("190")
        time.sleep(2.2)
        if max_temp_c() >= 86.0:
            aborted = f"Thermal abort at {max_temp_c():.1f}C"
            break
        pulsed = snap_rpms()
        mapped = sorted([k for k, v in pulsed.items() if abs(v - base_rpms.get(k, v)) >= 120.0])
        samples = []
        for pct in (35, 50, 70, 85, 100):
            if max_temp_c() >= 86.0:
                aborted = f"Thermal abort at {max_temp_c():.1f}C"
                break
            raw_pwm = int(round(pct * 255.0 / 100.0))
            with open(p, "w") as fh: fh.write(str(raw_pwm))
            time.sleep(1.8)
            r = snap_rpms()
            vals = [r[k] for k in (mapped or list(r.keys())) if r.get(k, 0) > 100]
            if vals:
                samples.append([pct, sum(vals) / len(vals)])
        zones.append({"pwm_path": p, "mapped_fans": mapped, "samples": samples})
finally:
    for p, p_val, en, en_val in saved:
        try:
            if p_val is not None:
                with open(p, "w") as fh: fh.write(str(p_val))
            if en and en_val is not None:
                with open(en, "w") as fh: fh.write(str(en_val))
        except Exception:
            pass

print(json.dumps({"aborted": aborted, "zones": zones}))
PY
"""
        let args = buildSSHProbeCommand(device: device, remoteCommand: sweepScript)
        let res = await runLocalCommand(executable: "/usr/bin/ssh", arguments: args, timeoutSec: 75.0)
        guard res.code == 0,
              let jsonLine = res.stdout.components(separatedBy: "\n").last(where: { $0.hasPrefix("{") }),
              let data = jsonLine.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "FanSymphony.Calibrate", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "Calibration sweep failed: \(res.stderr.isEmpty ? "exit \(res.code)" : res.stderr)"
            ])
        }
        if let aborted = root["aborted"] as? String, !aborted.isEmpty {
            throw NSError(domain: "FanSymphony.Calibrate", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "Aborted safely and restored fans: \(aborted)"
            ])
        }
        var zoneMappings: [FanZoneMapping] = []
        if let rawZones = root["zones"] as? [[String: Any]] {
            for (idx, z) in rawZones.enumerated() {
                let pPath = z["pwm_path"] as? String
                let mapped = (z["mapped_fans"] as? [String]) ?? []
                let rawSamples = (z["samples"] as? [[NSNumber]]) ?? []
                let tuples: [(pwm: Int, rpm: Double)] = rawSamples.compactMap { pair in
                    guard pair.count >= 2 else { return nil }
                    return (pair[0].intValue, pair[1].doubleValue)
                }
                let stats = AutoCalibrationMath.detectPlateauAndJitter(samples: tuples)
                zoneMappings.append(FanZoneMapping(
                    zoneId: "zone\(idx)",
                    hwmonId: targetChip.hwmonId,
                    pwmPath: pPath,
                    mappedFans: mapped,
                    plateaus: stats.plateaus,
                    jitterPwms: stats.jitterPwms
                ))
            }
        }
        let profile = NodeCalibrationProfile(
            nodeId: device.id,
            hostname: device.displayName,
            calibratedAtIso: NetworkDiscoveryEngine.isoNow(),
            backend: .hwmonPwm,
            zones: zoneMappings,
            roomVerified: false,
            notes: "Safe thermal-guarded hwmon calibration"
        )
        saveCalibrationProfile(profile)
        await onProgress("Saved calibration for \(device.displayName) (\(zoneMappings.count) zone(s)).")
        return profile
    }
}

private extension String {
    var splitlines: [String] {
        self.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }
}
