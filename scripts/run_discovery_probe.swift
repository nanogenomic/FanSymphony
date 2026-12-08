import Foundation

@main
struct RunDiscoveryProbe {
    static func main() async {
        var gateways: [String] = []
        var custom: [CustomRouteEntry] = []
        let args = CommandLine.arguments.dropFirst()
        var it = args.makeIterator()
        while let arg = it.next() {
            if arg == "--gateway", let gw = it.next(), !gw.isEmpty {
                gateways.append(gw)
            } else if arg == "--route", let r = it.next(), !r.isEmpty {
                custom.append(CustomRouteEntry(label: r, sshTarget: r))
            }
        }

        let devices = await NetworkDiscoveryService.discoverAll(
            includeGatewayHopsFrom: gateways,
            customRoutes: custom,
            savedRoles: [:]
        )
        let toProbe = devices.filter {
            $0.online && ($0.osName.lowercased().contains("linux") || $0.sources.contains(.sshConfig) || $0.sources.contains(.gatewayHop) || $0.sources.contains(.custom))
        }

        var probedById: [String: DiscoveredDevice] = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        await withTaskGroup(of: DiscoveredDevice.self) { group in
            for dev in toProbe {
                group.addTask {
                    await NetworkDiscoveryService.probeDeviceReadOnly(dev, timeoutSec: 8.0)
                }
            }
            for await updated in group {
                probedById[updated.id] = updated
            }
        }

        let sorted = probedById.values.sorted { $0.id < $1.id }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(sorted), let txt = String(data: data, encoding: .utf8) {
            print(txt)
        }
    }
}
