import SwiftUI
import CheckupCore

/// SMD Win's processor steps and advanced processor settings, mapped to Apple silicon: the three steps are the
/// energy modes; boost / min-max state / USB suspend / PCIe link power have no user setting and are explained.
struct ProcessorNotesCard: View {
    @ObservedObject private var store = PowerStore.shared
    @ObservedObject private var hub = SensorHub.shared
    @State private var expanded = false

    var body: some View {
        SectionCard(L.s("power.cpu.title", "Processor speed"), subtitle: L.s("power.cpu.subtitle", "What macOS does now, and the Windows settings that do not exist here")) {
            let src: PowerSource = store.hasBattery && SensorHub.isOnBattery() ? .battery : .ac
            let mode = EnergyMode.read(store.settings[src])
            HStack(spacing: 16) {
                step(L.s("power.cpu.cool", "Cool & quiet"), .low, mode)
                step(L.s("power.cpu.normal", "Normal"), .automatic, mode)
                step(L.s("power.cpu.full", "Full speed"), .high, mode)
            }
            if let s = hub.latest, !s.clusters.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.s("power.cpu.live", "Live: how fast the cores run right now")).font(.caption).foregroundStyle(.secondary)
                    ForEach(s.clusters, id: \.kind.rawValue) { c in
                        HStack {
                            Text(c.kind == .efficiency ? L.s("power.cpu.eCores", "Efficiency cores") : L.s("power.cpu.pCores", "Performance cores"))
                                .frame(width: 150, alignment: .leading)
                            BlockBar(fraction: c.maxMHz > 0 ? c.mhz / c.maxMHz : 0, blocks: 14)
                            Text("\(Format.frequency(mhz: c.mhz)) / \(Format.frequency(mhz: c.maxMHz)) · \(Format.percent(c.activeRatio * 100)) \(L.s("power.cpu.active", "active"))")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
            DisclosureGroup(L.s("power.cpu.advanced", "Advanced processor settings"), isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("power.cpu.whatNow", "What macOS does now")).font(.subheadline.weight(.semibold))
                    ForEach(nowFacts(src), id: \.self) { Text("• " + $0).foregroundStyle(.secondary) }
                    Text(L.s("power.cpu.naTitle", "Not applicable on Apple silicon")).font(.subheadline.weight(.semibold)).padding(.top, 4)
                    Text(L.s("power.cpu.naText", "Processor boost mode, minimum and maximum processor state, USB selective suspend and PCI Express link power saving are Windows settings. On Apple silicon macOS manages core speeds, idle cores and device power by itself and offers no control for them; the energy mode above is the only choice."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
        }
    }

    private func step(_ title: String, _ m: EnergyMode, _ current: EnergyMode?) -> some View {
        let unavailable = m == .high && !EnergyMode.highSupported(capabilities: store.capabilities)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: current == m ? "checkmark.circle.fill" : "circle").foregroundStyle(current == m ? Color.accentColor : .secondary)
                Text(title).fontWeight(current == m ? .semibold : .regular)
            }
            Text(unavailable ? L.s("power.cpu.notOffered", "Not offered on this Mac") : m.title).font(.caption).foregroundStyle(.secondary)
        }
        .opacity(unavailable ? 0.5 : 1)
        .help(m.subtitle)
    }

    private func nowFacts(_ s: PowerSource) -> [String] {
        var out: [String] = []
        if let mode = EnergyMode.read(store.settings[s]) { out.append("\(PowerKeys.label("powermode")): \(mode.title)") }
        for key in ["displaysleep", "sleep", "disksleep", "powernap", "womp"] {
            if let v = store.value(key, s) { out.append("\(PowerKeys.label(key)): \(PowerKeys.valueText(key, v))") }
        }
        return out
    }
}
