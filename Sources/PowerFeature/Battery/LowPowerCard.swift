import SwiftUI
import Combine
import CheckupCore

/// When Low Power Mode applies (macOS has no automatic percentage threshold: four-way choice instead).
enum LowPowerSchedule: String, CaseIterable, Sendable {
    case never, always, battery, adapter

    var title: String {
        switch self {
        case .never: return L.s("power.lpm.never", "Never")
        case .always: return L.s("power.lpm.always", "Always")
        case .battery: return L.s("power.lpm.battery", "Only on battery")
        case .adapter: return L.s("power.lpm.adapter", "Only on power adapter")
        }
    }

    static func from(battery: EnergyMode?, ac: EnergyMode?) -> LowPowerSchedule {
        switch (battery == .low, ac == .low) {
        case (true, true): return .always
        case (true, false): return .battery
        case (false, true): return .adapter
        default: return .never
        }
    }

    /// pmset changes needed to go from the current per-source modes to this schedule (other modes are left alone).
    func changes(settings: PowerSettings, sources: [PowerSource]) -> [PmsetChange] {
        var out: [PmsetChange] = []
        for s in sources where s != .ups {
            let wantLow: Bool = {
                switch self { case .never: return false; case .always: return true; case .battery: return s == .battery; case .adapter: return s == .ac }
            }()
            let current = EnergyMode.read(settings[s]) ?? .automatic
            if wantLow && current != .low { out += EnergyMode.changes(to: .low, source: s, values: settings[s]) }
            if !wantLow && current == .low { out += EnergyMode.changes(to: .automatic, source: s, values: settings[s]) }
        }
        return out
    }
}

struct LowPowerCard: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var activeNow = ProcessInfo.processInfo.isLowPowerModeEnabled
    private let stateChanged = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)

    var body: some View {
        let sources = store.visibleSources.filter { $0 != .ups }
        let current = LowPowerSchedule.from(battery: EnergyMode.read(store.settings[.battery]), ac: EnergyMode.read(store.settings[.ac]))
        SectionCard(L.s("power.lpm.title", "Low Power Mode"),
                    subtitle: activeNow ? L.s("power.lpm.onNow", "On now") : L.s("power.lpm.offNow", "Off now")) {
            if store.phase == .loaded, EnergyMode.read(store.settings[.ac]) != nil || EnergyMode.read(store.settings[.battery]) != nil {
                HStack {
                    Text(L.s("power.lpm.when", "Turn on")).foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { current }, set: { choose($0, sources: sources) })) {
                        ForEach(store.hasBattery ? LowPowerSchedule.allCases : [.never, .always], id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(maxWidth: 240)
                    .disabled(store.busy.contains("lpm"))
                }
                if let lb = store.value("lessbright", .battery) {
                    Toggle(PowerKeys.label("lessbright"), isOn: Binding(get: { lb == "1" }, set: { on in
                        Task { await PowerActions.confirmAndApply([PmsetChange(source: .battery, key: "lessbright", value: on ? "1" : "0")],
                                                                  title: PowerKeys.label("lessbright"),
                                                                  message: L.s("power.lessbright.message", "The display is dimmed a little whenever the Mac runs on battery.")) }
                    }))
                }
                Text(L.s("power.lpm.noThreshold", "macOS has no battery percentage at which Low Power Mode turns on by itself; choose when it applies instead."))
                    .font(.caption).foregroundStyle(.secondary)
            } else if case .failed(let m) = store.phase {
                Text(m).foregroundStyle(.secondary)
            } else {
                Text(L.s("power.lpm.unreadable", "The Low Power Mode setting could not be read.")).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L.s("power.lpm.whatTitle", "When Low Power Mode is on:")).font(.subheadline.weight(.semibold))
                bullet(L.s("power.lpm.what1", "The chip runs at a lower peak speed (CPU and graphics)"))
                bullet(L.s("power.lpm.what2", "The display is a little dimmer"))
                bullet(L.s("power.lpm.what3", "Background activity such as downloads and syncing happens less often"))
                bullet(L.s("power.lpm.what4", "Fans stay quieter and the battery lasts longer"))
            }
            UndoLink(prefixes: ["power.pmset.battery.powermode", "power.pmset.ac.powermode", "power.pmset.battery.lowpowermode",
                                "power.pmset.ac.lowpowermode", "power.pmset.battery.lessbright"])
        }
        .onReceive(stateChanged.receive(on: RunLoop.main)) { _ in activeNow = ProcessInfo.processInfo.isLowPowerModeEnabled }
    }

    private func bullet(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); Text(s) }.foregroundStyle(.secondary)
    }

    private func choose(_ choice: LowPowerSchedule, sources: [PowerSource]) {
        let changes = choice.changes(settings: store.settings, sources: sources)
        guard !changes.isEmpty else { return }
        store.busy.insert("lpm")
        Task {
            await PowerActions.confirmAndApply(changes, title: L.s("power.lpm.changeTitle", "Low Power Mode: {0}", choice.title),
                                               message: L.s("power.lpm.changeMessage", "Low Power Mode will apply as chosen. Other energy settings stay as they are."))
            store.busy.remove("lpm")
        }
    }
}
