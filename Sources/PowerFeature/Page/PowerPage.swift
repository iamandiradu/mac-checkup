import SwiftUI
import CheckupCore

enum PowerTab: String, CaseIterable, Sendable { case battery, powerSleep }

enum PowerSection: String, CaseIterable, Sendable {
    case noBattery, battery, health, lowPower, apps, powerNow, batteryTest
    case check, energyMode, keepAwake, sleep, awake, startup, recent, processor, ups
}

/// Pure layout decision (unit-tested): what each Mac shows, in which order.
enum PowerLayout {
    static func sections(isLaptop: Bool, tab: PowerTab) -> [PowerSection] {
        guard isLaptop else {
            return [.noBattery, .powerNow, .energyMode, .check, .sleep, .keepAwake, .awake, .startup, .recent, .processor, .ups]
        }
        switch tab {
        case .battery: return [.battery, .health, .lowPower, .apps, .powerNow, .batteryTest]
        case .powerSleep: return [.check, .energyMode, .sleep, .keepAwake, .awake, .startup, .recent, .processor, .ups]
        }
    }

    /// Deep-link target → tab and section to scroll to. Unknown targets are ignored.
    static func target(_ t: String, isLaptop: Bool) -> (tab: PowerTab, section: PowerSection)? {
        let pair: (PowerTab, PowerSection)
        switch t {
        case "battery": guard isLaptop else { return (.powerSleep, .noBattery) }; pair = (.battery, .battery)
        case "energy": pair = (.powerSleep, .energyMode)
        case "sleep": pair = (.powerSleep, .sleep)
        case "awake": pair = (.powerSleep, .awake)
        case "history": pair = (.powerSleep, .recent)
        default: return nil
        }
        return pair
    }

    /// "N % · health M %" badge of the Battery tab.
    static func batteryBadge(percent: Double?, health: Double?) -> String? {
        guard let p = percent else { return nil }
        if let h = health { return L.s("power.tab.badge", "{0} · health {1}", Format.percent(p), Format.percent(h)) }
        return Format.percent(p)
    }
}

/// Entry view of the "power" page.
public struct PowerPage: View {
    @ObservedObject private var store = PowerStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var tab: PowerTab = .battery
    @State private var scrollTarget: PowerSection?

    public init() {}

    public var body: some View {
        let laptop = store.hasBattery
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(L.s("core.page.power", "Power"), subtitle: subtitle) {
                HStack(spacing: 8) {
                    KeepAwakeMenu()
                    Button(L.s("power.window.power-check", "Power check")) { AppRouter.shared.openWindow(id: "power-check") }
                    Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .help(L.s("core.app.refresh", "Refresh"))
                }
            }
            .padding([.horizontal, .top], 20)
            if laptop {
                Picker("", selection: $tab) {
                    Text([L.s("power.tab.battery", "Battery"), PowerLayout.batteryBadge(percent: store.battery?.percent,
                          health: store.profile?.maximumCapacityPercent ?? store.battery?.healthPercent)].compactMap { $0 }.joined(separator: "  ·  "))
                        .tag(PowerTab.battery)
                    Text(L.s("power.tab.powerSleep", "Power & sleep")).tag(PowerTab.powerSleep)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 460).padding(.horizontal, 20).padding(.bottom, 8)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(PowerLayout.sections(isLaptop: laptop, tab: tab), id: \.rawValue) { s in
                            section(s).id(s)
                        }
                    }
                    .padding()
                }
                .onChange(of: scrollTarget) { _, t in
                    if let t { withAnimation { proxy.scrollTo(t, anchor: .top) }; scrollTarget = nil }
                }
            }
        }
        .task { await store.refreshIfStale(); await store.loadHistory() }
        .onChange(of: router.refreshToken) { _, _ in Task { await store.refresh(); await store.loadHistory(force: true) } }
        .onAppear { consumeTarget() }
        .onChange(of: router.targetToken) { _, _ in consumeTarget() }
    }

    private var subtitle: String {
        if store.hasBattery, let b = store.battery, let a = store.assessment {
            return "\(Format.percent(b.percent)) · \(BatteryVerdict.headline(a.verdict))"
        }
        return L.s("power.page.subtitle", "Energy use, sleep and start-up")
    }

    private func consumeTarget() {
        guard let t = router.consumeTarget(for: .power), let r = PowerLayout.target(t, isLaptop: store.hasBattery) else { return }
        tab = r.tab
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { scrollTarget = r.section }
    }

    @ViewBuilder
    private func section(_ s: PowerSection) -> some View {
        switch s {
        case .noBattery: NoBatteryPanel()
        case .battery: BatteryCard()
        case .health: BatteryHealthCard()
        case .lowPower: LowPowerCard()
        case .apps: EnergyImpactCard()
        case .powerNow: PowerNowCard()
        case .batteryTest: BatteryTestCard()
        case .check: PowerCheckCard()
        case .energyMode: EnergyModeCard()
        case .keepAwake: KeepAwakeCard()
        case .sleep: SleepTimersCard()
        case .awake: AwakeCard()
        case .startup: StartupCard()
        case .recent: RecentEventsCard()
        case .processor: ProcessorNotesCard()
        case .ups: UPSCard()
        }
    }
}

/// Auxiliary window "power-history".
public struct PowerHistoryWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View { PowerHistoryView() }
}

/// Auxiliary window "power-check".
public struct PowerCheckWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View { PowerCheckView() }
}

/// Auxiliary window "battery-history".
public struct BatteryHistoryWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View { BatteryHistoryView() }
}
