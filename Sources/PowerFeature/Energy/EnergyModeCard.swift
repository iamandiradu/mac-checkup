import SwiftUI
import CheckupCore

/// Half-circle dial built from 14 blocks with a needle (SMD Win power plan dial). Last blocks warm up.
struct BlockDial: View {
    let lit: Int
    var total: Int = 14
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height - 4)
            let radius = min(size.width / 2, size.height) - 10
            let gap = 0.025
            for i in 0..<total {
                let a0 = Double.pi + Double(i) / Double(total) * Double.pi + gap / 2
                let a1 = Double.pi + Double(i + 1) / Double(total) * Double.pi - gap / 2
                var path = Path()
                path.addArc(center: center, radius: radius, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                let color: Color = i >= lit ? p.muted.opacity(0.2) : (i >= 11 ? p.critical : i >= 9 ? p.warning : p.chartBlue)
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 12, lineCap: .butt))
            }
            let angle = Double.pi + (Double(lit) - 0.5) / Double(total) * Double.pi
            var needle = Path()
            needle.move(to: center)
            needle.addLine(to: CGPoint(x: center.x + cos(angle) * (radius - 18), y: center.y + sin(angle) * (radius - 18)))
            ctx.stroke(needle, with: .color(.primary), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)), with: .color(.primary))
        }
        .frame(width: 170, height: 95)
        .accessibilityLabel(Text("\(lit)/\(total)"))
    }
}

struct EnergyModeCard: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var source: PowerSource = .battery
    @State private var temporary = false

    var body: some View {
        SectionCard(L.s("power.mode.title", "Energy mode"), subtitle: L.s("power.mode.subtitle", "How fast the Mac may run, and how much energy it may use"), accessory: {
            if store.hasBattery {
                Picker("", selection: $source) {
                    Text(L.s("power.source.batteryShort", "Battery")).tag(PowerSource.battery)
                    Text(L.s("power.source.acShort", "Power Adapter")).tag(PowerSource.ac)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            }
        }) {
            switch store.phase {
            case .idle:
                StateView(.loading(nil))
            case .loading where store.settings.isEmpty:
                StateView(.loading(nil))
            case .failed(let m):
                StateView(.failed(m))
            default:
                content
            }
        }
        .onAppear { if !store.hasBattery { source = .ac } }
    }

    @ViewBuilder
    private var content: some View {
        let src = store.hasBattery ? source : .ac
        let mode = EnergyMode.read(store.settings[src])
        let highOK = EnergyMode.highSupported(capabilities: store.capabilities)
        if let mode {
            HStack(alignment: .center, spacing: 20) {
                VStack(spacing: 4) {
                    BlockDial(lit: mode.blocks)
                    Text(mode.title).font(.headline)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(EnergyMode.ordered, id: \.rawValue) { m in
                        let disabled = m == .high && !highOK
                        Button { choose(m, source: src) } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: m == mode ? "largecircle.fill.circle" : "circle")
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(m.title).fontWeight(m == mode ? .semibold : .regular)
                                    Text(disabled ? L.s("power.mode.highNA", "This Mac does not offer High Power Mode (only some MacBook Pro, Mac mini and Mac Studio models do).") : m.subtitle)
                                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(disabled || m == mode || store.busy.contains("mode"))
                        .opacity(disabled ? 0.5 : 1)
                    }
                }
            }
            if store.hasBattery {
                Text(L.s("power.mode.perSource", "On battery: {0} · On power adapter: {1}. macOS switches by itself when the charger is plugged in or out.",
                         EnergyMode.read(store.settings[.battery])?.title ?? "–", EnergyMode.read(store.settings[.ac])?.title ?? "–"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Toggle(L.s("power.mode.temporary", "Only while Mac Checkup is open"), isOn: $temporary)
                    .help(L.s("power.mode.temporaryHelp", "The previous mode is put back when Mac Checkup quits (or at the next start after a crash)."))
                Spacer()
                Button(L.s("power.reset.button", "Reset to defaults")) { Task { await EnergyDefaults.confirmAndRestore() } }
            }
            UndoLink(prefixes: ["power.pmset.battery.powermode", "power.pmset.ac.powermode", "power.pmset.battery.lowpowermode",
                                "power.pmset.ac.lowpowermode", "power.pmset.battery.highpowermode", "power.pmset.ac.highpowermode"])
        } else {
            Text(L.s("power.mode.unreadable", "The energy mode is not reported for this power source.")).foregroundStyle(.secondary)
        }
    }

    private func choose(_ m: EnergyMode, source: PowerSource) {
        let changes = EnergyMode.changes(to: m, source: source, values: store.settings[source])
        store.busy.insert("mode")
        Task {
            await PowerActions.confirmAndApply(changes, title: L.s("power.mode.changeTitle", "Energy mode {0}: {1}", source.title.lowercased(), m.title),
                                               message: m.subtitle, temporary: temporary)
            store.busy.remove("mode")
        }
    }
}

/// "Reset to defaults": `pmset restoredefaults` with every current value journalled first, so each key can be undone.
enum EnergyDefaults {
    /// Keys `pmset` reports but cannot set back (or that Apple marks as unsupported to change).
    static let excluded: Set<String> = ["hibernatefile", "networkoversleep", "Sleep On Power Button"]

    /// Only keys that `pmset <flag> key value` accepts are journalled (pure).
    static func journalled(_ key: String) -> Bool { !excluded.contains(key) && !key.contains(" ") }

    @MainActor
    static func confirmAndRestore() async {
        let store = PowerStore.shared
        let details = store.visibleSources.flatMap { s in
            (store.settings[s] ?? [:]).keys.sorted().filter { journalled($0) }.map { k in
                "\(s.title): \(PowerKeys.label(k)) = \(PowerKeys.valueText(k, store.settings[s]?[k] ?? ""))"
            }
        }
        guard Confirm.ask(title: L.s("power.reset.title", "Restore the default energy settings?"),
                          message: L.s("power.reset.message", "All energy settings (energy mode, sleep timers, Power Nap, wake options) go back to the macOS defaults. Today's values are saved so you can undo:"),
                          details: details + ["/usr/bin/pmset restoredefaults"], confirmTitle: L.s("power.reset.confirm", "Restore defaults")) else { return }
        _ = await restore(title: L.s("power.reset.title", "Restore the default energy settings?"))
        await store.refresh()
    }

    /// Journals every key, runs restoredefaults, keeps records only for keys that changed (main actor: see `Pmset.apply`).
    @MainActor
    static func restore(title: String) async -> PowerApplyResult {
        let before = await Pmset.read()
        let journal = PowerEnvironment.journal
        var keys: [String] = []
        for (s, values) in before {
            for (k, v) in values where journalled(k) {
                let c = PmsetChange(source: s, key: k, value: v)
                if journal.record(forKey: c.journalKey) == nil {
                    journal.record(ChangeRecord(key: c.journalKey, module: PowerModule.id, kind: Pmset.journalKind, title: title,
                                                detail: "/usr/bin/pmset restoredefaults", original: .string(v), applied: .string(v), needsAdmin: true))
                    keys.append(c.journalKey)
                }
            }
        }
        let r = await PowerEnvironment.shell.runAdmin(script: CommandRunner.shellCommand(Pmset.path, ["restoredefaults"]), prompt: nil)
        let after = await Pmset.read()
        for key in keys {
            guard let (s, k) = PmsetChange.parse(journalKey: key), var rec = journal.record(forKey: key) else { continue }
            if let now = after[s]?[k], .string(now) != rec.original, r.ok {
                rec.applied = .string(now); journal.record(rec)
            } else {
                journal.forget(key: key)
            }
        }
        if r.cancelledByUser { return .cancelled }
        guard r.ok else { return .failed(r.stderr) }
        PowerEnvironment.activity?.add(tool: title, note: "pmset restoredefaults", kind: .ok)
        return .applied
    }
}
