import SwiftUI

/// Live fleet fan view: plain-English RPM / fan level / blade count / blade-pass tone,
/// beating-pair alerts, a hub address quick editor, and pull-to-refresh.
///
/// Blade counts are editable per fan and persisted in UserDefaults under
/// `"<node name>:<fan name>"`, seeded from the server-reported blade count or 7.
struct FansTabView: View {
    @ObservedObject var model: IOSFanSymphonyModel
    @State private var bladeOverrides: [String: Int] = [:]

    private static let bladeCountsDefaultsKey = "fansymphony_fan_blade_counts"

    var body: some View {
        NavigationStack {
            List {
                connectionBanner
                hubURLEditor
                if !beatingAlerts.isEmpty {
                    beatingAlertsBanner
                }
                let nodes = model.fans?.nodes ?? []
                if nodes.isEmpty {
                    Text(model.fansError ?? "No fan readings yet — check the hub address and pull down to refresh.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(nodes) { node in
                    nodeCard(node)
                }
            }
            .navigationTitle("Fans")
            .refreshable { await model.refreshFans() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await model.refreshFans() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh")
                }
            }
            .onAppear(perform: loadBladeOverrides)
        }
    }

    // MARK: - Banners

    private var connectionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: model.fansLastFetchOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(model.fansLastFetchOK ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.fansLastFetchOK ? "Connected — showing live fan readings" : "Can't reach the hub — pull down to try again")
                    .font(.subheadline).bold()
                    .foregroundColor(model.fansLastFetchOK ? .green : .red)
                if let err = model.fansError, !err.isEmpty, !model.fansLastFetchOK {
                    Text(err).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                if model.fans?.readonly == true {
                    Text("Read-only view — the hub only reports readings, it does not change fan speeds.")
                        .font(.caption)
                        .foregroundColor(.cyan)
                }
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private var hubURLEditor: some View {
        HStack(spacing: 8) {
            Image(systemName: "link").foregroundColor(.secondary)
            TextField("Hub address", text: Binding(
                get: { model.hubURL },
                set: { model.setHubURL($0) }
            ))
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .autocorrectionDisabled()
            .font(.callout.monospaced())
            .onSubmit { Task { await model.refreshFans() } }
        }
    }

    // MARK: - Beating pair alerts

    private struct BeatingAlert: Identifiable {
        let id: String
        let text: String
        let severe: Bool
    }

    private var beatingAlerts: [BeatingAlert] {
        var out: [BeatingAlert] = []
        var serverReported = false
        for node in model.fans?.nodes ?? [] {
            for pair in node.beatingPairs {
                guard let hz = pair.beatHz, hz <= 25.0 else { continue }
                serverReported = true
                out.append(BeatingAlert(
                    id: "\(node.name):\(pair.id)",
                    text: "\(pair.summary) are beating at \(String(format: "%.1f", hz)) Hz — that hum is audible. Adjust one fan's speed to move it away.",
                    severe: hz <= 12.0
                ))
            }
        }
        if !serverReported {
            var active: [(label: String, hz: Double)] = []
            for node in model.fans?.nodes ?? [] {
                for fan in node.fans {
                    guard let rpm = fan.rpm, rpm > 0 else { continue }
                    let key = "\(node.name):\(fan.name)"
                    let blades = bladeOverrides[key] ?? fan.blades ?? 7
                    let hz = (rpm * Double(blades) / 60.0).rounded()
                    active.append((label: "\(node.name) \(fan.name)", hz: hz))
                }
            }
            for i in 0..<active.count {
                for j in (i + 1)..<active.count {
                    let diff = abs(active[i].hz - active[j].hz)
                    if diff > 0.2 && diff <= 25.0 {
                        out.append(BeatingAlert(
                            id: "local:\(active[i].label)~\(active[j].label)",
                            text: "\(active[i].label) (\(Int(active[i].hz)) Hz) + \(active[j].label) (\(Int(active[j].hz)) Hz) are beating at \(String(format: "%.1f", diff)) Hz — audible warble.",
                            severe: diff <= 12.0
                        ))
                    }
                }
            }
        }
        return out
    }

    private var beatingAlertsBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.3.fill")
                Text("Beating fans detected")
            }
            .font(.subheadline).bold()
            ForEach(beatingAlerts) { alert in
                Text(alert.text)
                    .font(.caption)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alert.severe ? Color.red.opacity(0.25) : Color.orange.opacity(0.22))
                    .foregroundColor(alert.severe ? .red : .orange)
                    .cornerRadius(8)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Node cards

    private func nodeCard(_ node: FleetNodeSnapshot) -> some View {
        Section {
            if !node.ok {
                Label(node.error ?? "This machine did not respond.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundColor(.red)
            }
            if let temps = node.tempsC, !temps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(temps.sorted(by: { $0.key < $1.key }), id: \.key) { entry in
                            Text("\(entry.key): \(String(format: "%.0f", entry.value))°C")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color(white: 0.18))
                                .cornerRadius(6)
                        }
                    }
                }
            }
            HStack {
                Text("Fan control: \(node.mode ?? "auto")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }
            ForEach(Array(node.fans.enumerated()), id: \.offset) { _, fan in
                fanRow(node: node, fan: fan)
            }
            if node.fans.isEmpty && node.ok {
                Text("No fans reported by this machine.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: node.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundColor(node.ok ? .green : .red)
                Text(node.name)
                if let host = node.host, !host.isEmpty {
                    Text(host).font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    private func fanRow(node: FleetNodeSnapshot, fan: FleetFanEntry) -> some View {
        let blades = bladeBinding(node: node.name, fan: fan.name, serverBlades: fan.blades)
        let rpm = fan.rpm ?? 0
        let toneHz: Double? = rpm > 0 ? rpm * Double(blades.wrappedValue) / 60.0 : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(fan.name).font(.callout).bold()
                Spacer()
                Text(rpm > 0 ? "\(String(format: "%.0f", rpm)) RPM" : "not reported")
                    .font(.callout.monospacedDigit())
                    .foregroundColor(rpm > 0 ? .primary : .secondary)
            }
            HStack {
                if let duty = fan.duty {
                    Text("Fan level \(String(format: "%.0f", duty))%")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if let toneHz {
                    Text(String(format: "%.1f Hz tone", toneHz))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.cyan)
                }
            }
            Stepper(value: blades, in: 3...17) {
                Text("Blades: \(blades.wrappedValue)")
                    .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Blade count persistence (per "<node>:<fan>" key)

    private func loadBladeOverrides() {
        if let stored = UserDefaults.standard.dictionary(forKey: FansTabView.bladeCountsDefaultsKey) as? [String: Int] {
            bladeOverrides = stored
        }
    }

    private func bladeBinding(node: String, fan: String, serverBlades: Int?) -> Binding<Int> {
        let key = "\(node):\(fan)"
        return Binding(
            get: { bladeOverrides[key] ?? serverBlades ?? 7 },
            set: { newValue in
                let clamped = min(17, max(3, newValue))
                bladeOverrides[key] = clamped
                var dict = UserDefaults.standard.dictionary(forKey: FansTabView.bladeCountsDefaultsKey) as? [String: Int] ?? [:]
                dict[key] = clamped
                UserDefaults.standard.set(dict, forKey: FansTabView.bladeCountsDefaultsKey)
            }
        )
    }
}