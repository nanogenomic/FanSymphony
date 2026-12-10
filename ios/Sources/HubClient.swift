import Foundation

public struct HubHealth: Codable {
    public let ok: Bool
    public let streaming: Bool?
    public let sample_rate: Int?
}

public struct HubDevice: Codable, Identifiable {
    public let id: String
    public let display_name: String
    public let ssh_target: String
    public let role: String
    public let board_vendor: String?
    public let board_name: String?
    public let backends: [String]?
    public let control_summary: String?
    public let reachable: Bool?
    public let read_only_locked: Bool?
}

// MARK: - Fleet fan telemetry (/api/fans)
//
// Canonical schema: {readonly, updated_at, nodes: [{name, host, ok, error, mode,
// temps_c, fans: [{name, rpm, duty, blades, bpf_hz}], beating_pairs}]}
// Every field except node/fan identity is optional and decoded via decodeIfPresent
// (plus tolerant key aliases) so minor payload variations never throw.

public struct FleetFanEntry: Decodable, Identifiable {
    public let name: String
    public let rpm: Double?
    public let duty: Double?
    public let blades: Int?
    public let bpfHz: Double?

    public var id: String { "\(name)|\(rpm.map { String($0) } ?? "-")" }

    private enum CodingKeys: String, CodingKey {
        case name, label, rpm, duty, blades
        case bpfHz = "bpf_hz"
        case bpfHzAlt = "bpfHz"
    }

    public init(name: String, rpm: Double? = nil, duty: Double? = nil, blades: Int? = nil, bpfHz: Double? = nil) {
        self.name = name
        self.rpm = rpm
        self.duty = duty
        self.blades = blades
        self.bpfHz = bpfHz
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let n = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil, !n.isEmpty {
            name = n
        } else if let l = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? nil, !l.isEmpty {
            name = l
        } else {
            name = "Fan"
        }
        rpm = (try? c.decodeIfPresent(Double.self, forKey: .rpm)) ?? nil
        duty = (try? c.decodeIfPresent(Double.self, forKey: .duty)) ?? nil
        if let b = (try? c.decodeIfPresent(Int.self, forKey: .blades)) ?? nil {
            blades = b
        } else {
            let d = (try? c.decodeIfPresent(Double.self, forKey: .blades)) ?? nil
            blades = d.map { Int($0) }
        }
        if let f = (try? c.decodeIfPresent(Double.self, forKey: .bpfHz)) ?? nil {
            bpfHz = f
        } else {
            bpfHz = (try? c.decodeIfPresent(Double.self, forKey: .bpfHzAlt)) ?? nil
        }
    }
}

public struct FleetBeatingPair: Decodable, Identifiable {
    public let first: String?
    public let second: String?
    public let beatHz: Double?

    public var id: String { "\(first ?? "?")~\(second ?? "?")" }

    /// Plain-English summary, e.g. "CPU fan + Case fans (x4)".
    public var summary: String {
        switch (first, second) {
        case let (a?, b?) where !a.isEmpty && !b.isEmpty: return "\(a) + \(b)"
        case let (a?, _): return a
        case let (_, b?): return b
        default: return "two fans"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case first, second, fanA = "fan_a", fanB = "fan_b", a, b, left, right
        case beatHz = "beat_hz"
        case beatHzAlt = "beatHz"
        case beat, hz
        case sources
    }

    public init(first: String? = nil, second: String? = nil, beatHz: Double? = nil) {
        self.first = first
        self.second = second
        self.beatHz = beatHz
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var f = (try? c.decodeIfPresent(String.self, forKey: .first)) ?? nil
        if f == nil { f = (try? c.decodeIfPresent(String.self, forKey: .fanA)) ?? nil }
        if f == nil { f = (try? c.decodeIfPresent(String.self, forKey: .a)) ?? nil }
        if f == nil { f = (try? c.decodeIfPresent(String.self, forKey: .left)) ?? nil }
        var s = (try? c.decodeIfPresent(String.self, forKey: .second)) ?? nil
        if s == nil { s = (try? c.decodeIfPresent(String.self, forKey: .fanB)) ?? nil }
        if s == nil { s = (try? c.decodeIfPresent(String.self, forKey: .b)) ?? nil }
        if s == nil { s = (try? c.decodeIfPresent(String.self, forKey: .right)) ?? nil }
        if (f == nil || s == nil), let arr = (try? c.decodeIfPresent([String].self, forKey: .sources)) ?? nil {
            if f == nil, arr.count >= 1 { f = arr[0] }
            if s == nil, arr.count >= 2 { s = arr[1] }
        }
        self.first = f
        self.second = s
        if let h = (try? c.decodeIfPresent(Double.self, forKey: .beatHz)) ?? nil {
            beatHz = h
        } else if let h = (try? c.decodeIfPresent(Double.self, forKey: .beatHzAlt)) ?? nil {
            beatHz = h
        } else if let h = (try? c.decodeIfPresent(Double.self, forKey: .beat)) ?? nil {
            beatHz = h
        } else {
            beatHz = (try? c.decodeIfPresent(Double.self, forKey: .hz)) ?? nil
        }
    }
}

public struct FleetNodeSnapshot: Decodable, Identifiable {
    public let name: String
    public let host: String?
    public let ok: Bool
    public let error: String?
    public let mode: String?
    public let tempsC: [String: Double]?
    public let fans: [FleetFanEntry]
    public let beatingPairs: [FleetBeatingPair]

    public var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, host, ok, error, mode, fans
        case tempsC = "temps_c"
        case tempsAlt = "temps"
        case beatingPairs = "beating_pairs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? "Unknown node"
        host = (try? c.decodeIfPresent(String.self, forKey: .host)) ?? nil
        error = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? nil
        mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil
        let decodedOk = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? nil
        ok = decodedOk ?? (error == nil)
        if let rawTemps = (try? c.decodeIfPresent([String: Double?].self, forKey: .tempsC)) ?? nil {
            let cleaned = rawTemps.compactMapValues { $0 }
            tempsC = cleaned.isEmpty ? nil : cleaned
        } else if let rawTemps = (try? c.decodeIfPresent([String: Double?].self, forKey: .tempsAlt)) ?? nil {
            let cleaned = rawTemps.compactMapValues { $0 }
            tempsC = cleaned.isEmpty ? nil : cleaned
        } else {
            tempsC = nil
        }
        fans = ((try? c.decodeIfPresent([FleetFanEntry].self, forKey: .fans)) ?? nil) ?? []
        beatingPairs = ((try? c.decodeIfPresent([FleetBeatingPair].self, forKey: .beatingPairs)) ?? nil) ?? []
    }
}

public struct FleetFansResponse: Decodable {
    public let readonly: Bool
    public let updatedAt: Double?
    public let nodes: [FleetNodeSnapshot]

    private enum CodingKeys: String, CodingKey {
        case readonly
        case updatedAt = "updated_at"
        case ts
        case nodes
        case hosts
    }

    public init(readonly: Bool = true, updatedAt: Double? = nil, nodes: [FleetNodeSnapshot]) {
        self.readonly = readonly
        self.updatedAt = updatedAt
        self.nodes = nodes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readonly = ((try? c.decodeIfPresent(Bool.self, forKey: .readonly)) ?? nil) ?? true
        if let u = (try? c.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? nil {
            updatedAt = u
        } else {
            updatedAt = (try? c.decodeIfPresent(Double.self, forKey: .ts)) ?? nil
        }
        if let n = (try? c.decodeIfPresent([FleetNodeSnapshot].self, forKey: .nodes)) ?? nil {
            nodes = n
        } else if let h = (try? c.decodeIfPresent([String: FleetNodeSnapshot].self, forKey: .hosts)) ?? nil {
            // Tolerate a map-of-hosts payload shape.
            nodes = h.values.sorted { $0.name < $1.name }
        } else {
            nodes = []
        }
    }
}

public final class HubClient: @unchecked Sendable {
    public var baseURL: String

    public init(baseURL: String = "http://127.0.0.1:19110") {
        self.baseURL = baseURL
    }

    private func makeURL(_ path: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(trimmed)\(path)")
    }

    public func checkHealth() async -> Bool {
        guard let url = makeURL("/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let h = try? JSONDecoder().decode(HubHealth.self, from: data) else {
            return false
        }
        return h.ok
    }

    public func postPCM(samples: [Float]) async -> Bool {
        guard !samples.isEmpty, let url = makeURL("/pcm") else { return false }
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = pcm
        req.timeoutInterval = 2.5
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    public func fetchFans() async throws -> FleetFansResponse {
        guard let url = makeURL("/api/fans") else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6.0
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(FleetFansResponse.self, from: data)
    }

    public func fetchDevices() async throws -> [HubDevice] {
        guard let url = makeURL("/api/devices") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode([HubDevice].self, from: data)
    }

    public func discoverAndProbe(gateway: String = "") async throws -> [HubDevice] {
        guard let url = makeURL("/api/discover") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["gateway": gateway, "probe": true])
        req.timeoutInterval = 25.0
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode([HubDevice].self, from: data)
    }

    public func setRole(deviceId: String, role: String, readOnlyLocked: Bool) async throws -> HubDevice {
        guard let url = makeURL("/api/devices/role") else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "id": deviceId, "role": role, "read_only_locked": readOnlyLocked
        ])
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(HubDevice.self, from: data)
    }

    public func calibrate(deviceId: String) async throws -> String {
        guard let url = makeURL("/api/calibrate") else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["id": deviceId])
        req.timeoutInterval = 75.0
        let (data, _) = try await URLSession.shared.data(for: req)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
