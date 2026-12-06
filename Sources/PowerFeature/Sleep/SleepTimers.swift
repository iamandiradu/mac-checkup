import SwiftUI
import Combine
import CoreGraphics
import CheckupCore

enum SleepSummary {
    /// Pure: effective idle-sleep minutes (Apple silicon notebooks never sleep before the display turns off).
    static func effectiveSleep(sleep: Int?, display: Int?) -> Int? {
        guard let s = sleep else { return nil }
        if s == 0 { return 0 }
        if let d = display, d > s { return d }
        return s
    }

    static func sentence(display: Int?, sleep: Int?) -> String? {
        let eff = effectiveSleep(sleep: sleep, display: display)
        switch (display, eff) {
        case (let d?, 0?) where d > 0:
            return L.s("power.sleep.sentenceNoSleep", "The display turns off after {0} without use; the Mac itself never sleeps on its own.", PowerKeys.minutes(d))
        case (0?, 0?):
            return L.s("power.sleep.sentenceNever", "Neither the display nor the Mac ever turns off on its own.")
        case (0?, let s?):
            return L.s("power.sleep.sentenceDisplayOn", "The display stays on; the Mac sleeps after {0} without use.", PowerKeys.minutes(s))
        case (let d?, let s?):
            return L.s("power.sleep.sentence", "The display turns off after {0} and the Mac sleeps after {1} without use.", PowerKeys.minutes(d), PowerKeys.minutes(s))
        default:
            return nil
        }
    }

    static let choices = [1, 2, 3, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 0]

    /// Seconds since the last keyboard, mouse or trackpad input.
    static func idleSeconds() -> TimeInterval {
        if let p = IORegistry.properties(className: "IOHIDSystem"), let ns = p["HIDIdleTime"] as? NSNumber {
            return ns.doubleValue / 1_000_000_000
        }
        return min(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved),
                   CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown))
    }
}

struct SleepTimersCard: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var idle: TimeInterval = SleepSummary.idleSeconds()
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        SectionCard(L.s("power.sleep.title", "When the Mac is not used"), subtitle: L.s("power.sleep.subtitle", "Display and sleep timers")) {
            if store.settings.isEmpty {
                if case .failed(let m) = store.phase { StateView(.failed(m)) } else { StateView(.loading(nil)) }
            } else {
                let sources = store.visibleSources.filter { $0 != .ups }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    if sources.count > 1 {
                        GridRow {
                            Text("")
                            ForEach(sources, id: \.self) { Text($0 == .battery ? L.s("power.source.batteryShort", "Battery") : L.s("power.source.acShort", "Power Adapter")).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                        }
                    }
                    ForEach(["displaysleep", "sleep", "disksleep"], id: \.self) { key in
                        if sources.contains(where: { store.value(key, $0) != nil }) {
                            GridRow {
                                Text(PowerKeys.label(key))
                                ForEach(sources, id: \.self) { s in minutePicker(key, s) }
                            }
                        }
                    }
                    ForEach(["powernap", "womp"], id: \.self) { key in
                        if sources.contains(where: { store.value(key, $0) != nil }) {
                            GridRow {
                                Text(PowerKeys.label(key))
                                ForEach(sources, id: \.self) { s in toggle(key, s) }
                            }
                        }
                    }
                }
                let current: PowerSource = store.hasBattery && SensorHub.isOnBattery() ? .battery : .ac
                if let s = SleepSummary.sentence(display: store.int("displaysleep", current), sleep: store.int("sleep", current)) {
                    Text(s).foregroundStyle(.secondary)
                }
                timeline(current)
                if store.hasBattery, store.int("sleep", .ac) != nil, store.int("displaysleep", .ac) ?? 0 > 0 {
                    Text(L.s("power.sleep.appleSilicon", "On Apple silicon notebooks the Mac never sleeps before the display turns off, so the effective sleep time is the later of the two."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                lidFacts
                UndoLink(prefixes: ["power.pmset.battery.displaysleep", "power.pmset.ac.displaysleep", "power.pmset.battery.sleep", "power.pmset.ac.sleep",
                                    "power.pmset.battery.disksleep", "power.pmset.ac.disksleep", "power.pmset.battery.powernap", "power.pmset.ac.powernap",
                                    "power.pmset.battery.womp", "power.pmset.ac.womp"])
            }
        }
        .onReceive(timer) { _ in idle = SleepSummary.idleSeconds() }
    }

    @ViewBuilder
    private func minutePicker(_ key: String, _ s: PowerSource) -> some View {
        if let v = store.int(key, s) {
            let choices = SleepSummary.choices.contains(v) ? SleepSummary.choices : (SleepSummary.choices.dropLast() + [v, 0]).sorted { a, b in a == 0 ? false : b == 0 ? true : a < b }
            Picker("", selection: Binding(get: { v }, set: { n in set(key, "\(n)", s) })) {
                ForEach(choices, id: \.self) { n in Text(PowerKeys.valueText(key, "\(n)")).tag(n) }
            }
            .labelsHidden().frame(width: 130)
            .disabled(store.busy.contains("sleep"))
        } else {
            Text("")
        }
    }

    @ViewBuilder
    private func toggle(_ key: String, _ s: PowerSource) -> some View {
        if let v = store.value(key, s) {
            Toggle("", isOn: Binding(get: { v == "1" }, set: { on in set(key, on ? "1" : "0", s) })).labelsHidden()
                .disabled(store.busy.contains("sleep"))
        } else {
            Text("")
        }
    }

    private func set(_ key: String, _ value: String, _ s: PowerSource) {
        store.busy.insert("sleep")
        Task {
            await PowerActions.confirmAndApply([PmsetChange(source: s, key: key, value: value)],
                                               title: "\(PowerKeys.label(key)) (\(s.title.lowercased())): \(PowerKeys.valueText(key, value))",
                                               message: key == "womp" ? L.s("power.womp.text", "With this on, network traffic (for example someone opening a shared folder) can wake the Mac.")
                                                       : key == "powernap" ? L.s("power.powernap.text", "Power Nap lets the Mac check mail, update iCloud and make backups while asleep.")
                                                       : L.s("power.sleep.changeText", "The timer changes for this power source."))
            store.busy.remove("sleep")
        }
    }

    /// Thin timeline: last use → display off → sleep.
    @ViewBuilder
    private func timeline(_ s: PowerSource) -> some View {
        let d = store.int("displaysleep", s), sl = SleepSummary.effectiveSleep(sleep: store.int("sleep", s), display: d)
        HStack(spacing: 6) {
            Label(L.s("power.sleep.lastUse", "Last use {0} ago", Format.duration(idle)), systemImage: "hand.tap").font(.caption)
            if let d, d > 0 {
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                Label(L.s("power.sleep.screenOffIn", "display off in {0}", Format.duration(max(0, Double(d) * 60 - idle))), systemImage: "display").font(.caption)
            }
            if let sl, sl > 0 {
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                Label(L.s("power.sleep.sleepIn", "sleep in {0}", Format.duration(max(0, Double(sl) * 60 - idle))), systemImage: "moon").font(.caption)
            }
        }
        .foregroundStyle(.secondary)
        .help(L.s("power.sleep.timelineHelp", "Apps that keep the Mac awake (see below) can delay these."))
    }

    private var lidFacts: some View {
        VStack(alignment: .leading, spacing: 2) {
            if store.hasBattery {
                FactRow(L.s("power.sleep.lid", "Closing the lid"), L.s("power.sleep.lidValue", "Sleep (unless an external display, keyboard and power are connected)"))
            }
            FactRow(L.s("power.sleep.button", "Pressing the power button"),
                    store.value("Sleep On Power Button", .ac) == "0" ? L.s("power.sleep.buttonNothing", "Nothing (only a long press turns the Mac off)")
                                                                    : L.s("power.sleep.buttonSleep", "Sleep (hold it to turn the Mac off)"))
            Text(L.s("power.sleep.fixedNote", "macOS does not let you change what the lid and the power button do."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
