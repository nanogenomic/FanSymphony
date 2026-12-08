import Foundation
import SwiftUI

struct DeviceDiscoverySheet: View {
    @ObservedObject var model: FanSymphonyModel
    @Environment(\.dismiss) private var dismiss

    @State private var gatewayHost: String = ""
    @State private var customLabel: String = ""
    @State private var customTarget: String = ""
    @State private var customJump: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Network Devices & Fan Autodetection")
                        .font(.title3).bold()
                    Text("Auto-discovers Tailscale peers, ~/.ssh/config routes, optional gateway hops & hardware backends (hwmon / IPMI / NVML / PCIe accelerators)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await model.runNetworkDiscovery(gatewayHost: gatewayHost, probeAfter: true) }
                } label: {
                    Label(model.discoveryBusy ? "Scanning..." : "Autodiscover + Probe All", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .disabled(model.discoveryBusy)

                Button {
                    Task { await model.probeAllDiscoveredDevices() }
                } label: {
                    Label("Re-Probe Hardware", systemImage: "stethoscope")
                }
                .buttonStyle(.bordered)
                .disabled(model.discoveryBusy || model.discoveredDevices.isEmpty)

                TextField("Gateway hop host (optional)", text: $gatewayHost)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)

                Spacer()

                Text(model.discoveryStatus)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            // Add pointed route bar
            HStack(spacing: 8) {
                Text("Add Pointed Route:")
                    .font(.caption).bold()
                    .foregroundColor(.secondary)
                TextField("Label (e.g. lab-box)", text: $customLabel)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                TextField("user@host or Tailscale IP", text: $customTarget)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                TextField("Optional ProxyJump (e.g. alpha)", text: $customJump)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                Button("Add & Probe") {
                    let tgt = customTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !tgt.isEmpty else { return }
                    let lbl = customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    let jmp = customJump.trimmingCharacters(in: .whitespacesAndNewlines)
                    let entry = CustomRouteEntry(label: lbl.isEmpty ? tgt : lbl, sshTarget: tgt, jumpHost: jmp.isEmpty ? nil : jmp)
                    customLabel = ""
                    customTarget = ""
                    customJump = ""
                    Task { await model.addCustomRouteAndProbe(entry, gatewayHost: gatewayHost) }
                }
                .buttonStyle(.bordered)
                .disabled(customTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.discoveryBusy)
            }
            .padding(8)
            .background(Color(white: 0.13))
            .cornerRadius(8)

            if model.discoveredDevices.isEmpty {
                VStack(spacing: 8) {
                    Text("No network devices cached yet.")
                        .font(.subheadline)
                    Text("Click 'Autodiscover + Probe All' to scan your Tailscale peers, ~/.ssh/config routes, and LAN hosts.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.10))
                .cornerRadius(8)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.discoveredDevices) { dev in
                            deviceRow(dev)
                        }
                    }
                    .padding(4)
                }
                .background(Color(white: 0.09))
                .cornerRadius(8)
            }
        }
        .padding(16)
        .frame(minWidth: 940, minHeight: 560)
        .preferredColorScheme(.dark)
        .onAppear {
            if model.discoveredDevices.isEmpty {
                Task { await model.runNetworkDiscovery(gatewayHost: gatewayHost, probeAfter: false) }
            }
        }
    }

    @ViewBuilder
    private func deviceRow(_ dev: DiscoveredDevice) -> some View {
        let profile = model.calibrationProfiles[dev.id]
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(statusColor(dev))
                .frame(width: 9, height: 9)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(dev.displayName)
                        .font(.subheadline).bold()
                    Text("(\(dev.sshTarget)\(dev.gatewayHopHost.map { " via \($0)" } ?? dev.jumpHost.map { " -J \($0)" } ?? ""))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ForEach(dev.sources, id: \.self) { src in
                        Text(src.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.cyan.opacity(0.18))
                            .cornerRadius(4)
                    }
                    Button {
                        model.toggleReadOnlyLock(deviceId: dev.id)
                    } label: {
                        Image(systemName: dev.isReadOnlyLocked ? "lock.fill" : "lock.open")
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(dev.isReadOnlyLocked ? .orange : .secondary)
                    .help(dev.isReadOnlyLocked ? "Unlock controls for this device" : "Lock device read-only (Acoustic Peer)")
                    if dev.isReadOnlyLocked {
                        Text("LOCKED READ-ONLY")
                            .font(.caption2).bold()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.22))
                            .foregroundColor(.orange)
                            .cornerRadius(4)
                    }
                }

                HStack(spacing: 8) {
                    if !dev.boardName.isEmpty || !dev.boardVendor.isEmpty {
                        Text("\(dev.boardVendor) \(dev.boardName)".trimmingCharacters(in: .whitespaces))
                            .font(.caption)
                            .foregroundColor(.teal)
                    }
                    Text(dev.controlSummary)
                        .font(.caption)
                        .foregroundColor(dev.reachable == false ? .red : .secondary)
                }

                if let prof = profile {
                    Text("Calibrated \(prof.calibratedAtIso) • \(prof.zones.count) zone(s) mapped (\(prof.backend.rawValue))")
                        .font(.caption2)
                        .foregroundColor(.green)
                }
            }

            Spacer()

            Picker("Role", selection: Binding(
                get: { dev.role },
                set: { newRole in model.setDeviceRole(deviceId: dev.id, role: newRole) }
            )) {
                ForEach(NodeAcousticRole.allCases) { r in
                    Text(r.rawValue).tag(r)
                }
            }
            .labelsHidden()
            .frame(width: 175)
            .disabled(dev.isReadOnlyLocked)

            Button("Probe") {
                Task { await model.probeSingleDevice(deviceId: dev.id) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.discoveryBusy)

            Button("Calibrate") {
                Task { await model.calibrateDevice(deviceId: dev.id) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .controlSize(.small)
            .disabled(model.discoveryBusy || dev.role != .controllable || dev.isReadOnlyLocked)
        }
        .padding(10)
        .background(Color(white: 0.13))
        .cornerRadius(8)
    }

    private func statusColor(_ dev: DiscoveredDevice) -> Color {
        if dev.reachable == true { return .green }
        if dev.reachable == false { return .red }
        return dev.online ? .yellow : .gray
    }
}
