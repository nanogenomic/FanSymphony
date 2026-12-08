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
