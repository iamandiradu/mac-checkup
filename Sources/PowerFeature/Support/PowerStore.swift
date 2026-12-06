import SwiftUI
import CheckupCore

/// Module-owned state that survives navigation: pmset settings, assertions, schedule, battery, history.
@MainActor
final class PowerStore: ObservableObject {
    static let shared = PowerStore()

    enum Phase: Equatable { case idle, loading, loaded, failed(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var settings: PowerSettings = [:]
    @Published private(set) var capabilities: Set<String> = []
    @Published private(set) var assertions = AssertionReport()
    @Published private(set) var assertionsReadable = true
    @Published private(set) var schedule: [ScheduledEvent] = []
    @Published private(set) var sources: [BatteryLine] = []
    @Published private(set) var stats: [String: Int] = [:]
    @Published private(set) var nvram: [String: String] = [:]
    @Published private(set) var profile: SystemPowerProfile?
    @Published private(set) var battery: BatteryInfo?
    @Published private(set) var assessment: BatteryAssessment?
    @Published private(set) var lastRefresh: Date?

    @Published private(set) var events: [PowerEvent] = []
    @Published private(set) var charges: [ChargeSample] = []
    @Published private(set) var historyNotes: [String] = []
    @Published private(set) var historyLoading = false
    @Published private(set) var historyLoaded = false

    @Published var hidden: Set<String> = Set(SettingsStore.shared.value("power.hiddenAssertions", default: [String]()))
    /// Last applied change per card, for the inline "Undo" links.
    @Published var busy: Set<String> = []

    let hasBattery = BatteryPresence.hasInternalBattery()
    private var lastVerdict: BatteryVerdictKind?
    private var lastBatteryRead = Date.distantPast

    // MARK: Loading

    func refresh() async {
        if phase != .loaded { phase = .loading }
        async let s = Pmset.read()
        async let c = Pmset.readCapabilities()
        async let a = Pmset.readAssertions()
        async let sch = Pmset.readSchedule()
        async let ps = Pmset.readBatteryLines()
        async let st = Pmset.readStats()
        async let nv = PowerJournal.readNVRAM()
        let (settings, caps, asr, sched, lines, stats, nvram) = await (s, c, a, sch, ps, st, nv)
        if settings.isEmpty {
            phase = .failed(L.s("power.error.pmset", "The energy settings could not be read (pmset did not answer)."))
        } else {
            phase = .loaded
        }
        self.settings = settings
        self.capabilities = caps
        self.assertionsReadable = asr != nil
        self.assertions = asr ?? AssertionReport()
        self.schedule = sched
        self.sources = lines
        self.stats = stats
        self.nvram = nvram
        refreshBattery(force: true)
        lastRefresh = Date()
        updateBadge()
        if profile == nil || hasBattery { profile = await SystemPowerProfile.read() }
        updateBadge()
    }

    func refreshIfStale(_ age: TimeInterval = 30) async {
        if phase == .loading { return }
        if let l = lastRefresh, Date().timeIntervalSince(l) < age { return }
        await refresh()
    }

    func loadHistory(force: Bool = false) async {
        if historyLoading || (historyLoaded && !force) { return }
        historyLoading = true
        if events.isEmpty {
            // Stored history can hold months of events: decode it off the main thread.
            events = await Task.detached(priority: .userInitiated) { PowerHistoryLoader.loadStored() }.value
        }
        let r = await PowerHistoryLoader.load()
        events = (r.events + PowerWarnings.events(from: NotificationHub.shared.items)).sorted { $0.date < $1.date }
        charges = r.charges; historyNotes = r.notes
        historyLoading = false; historyLoaded = true
        updateBadge()
    }

    /// Reads the battery (cheap IORegistry call); confirms a "not charging" verdict over two readings.
    func refreshBattery(force: Bool = false) {
        guard hasBattery else { battery = nil; assessment = nil; return }
        if !force, Date().timeIntervalSince(lastBatteryRead) < 4.5 { return }
        lastBatteryRead = Date()
        guard let b = BatteryParser.read() else { battery = nil; assessment = nil; return }
        let first = BatteryVerdict.assess(b, confirmed: false)
        let confirmed = lastVerdict == first.verdict || lastVerdict == .notCharging
        let a = BatteryVerdict.assess(b, confirmed: confirmed)
        lastVerdict = BatteryVerdict.assess(b, confirmed: true).verdict
        if battery != b { battery = b }
        if assessment != a { assessment = a }
    }

    // MARK: Derived values

    var isLaptop: Bool { hasBattery }

    /// Sources shown in the UI: Battery + Power Adapter on notebooks, Power Adapter only on desktops (UPS when present).
    var visibleSources: [PowerSource] {
        var list: [PowerSource] = hasBattery ? [.battery, .ac] : [.ac]
        if settings[.ups] != nil { list.append(.ups) }
        return list.filter { settings[$0] != nil || $0 == .ac }
    }

    func value(_ key: String, _ source: PowerSource) -> String? { settings[source]?[key] }
    func int(_ key: String, _ source: PowerSource) -> Int? { value(key, source).flatMap(Int.init) }

    var visibleAssertions: [PowerAssertion] {
        assertions.processes.filter { $0.category != .activity && !$0.isRoutineSystem && !hidden.contains($0.hideKey) }
    }
    var hiddenAssertions: [PowerAssertion] { assertions.processes.filter { hidden.contains($0.hideKey) } }

    func hide(_ a: PowerAssertion) { hidden.insert(a.hideKey); persistHidden() }
    func unhide(_ a: PowerAssertion) { hidden.remove(a.hideKey); persistHidden() }
    private func persistHidden() { SettingsStore.shared.setValue("power.hiddenAssertions", Array(hidden).sorted()) }

    var checkContext: PowerCheckContext {
        var c = PowerCheckContext()
        c.isLaptop = hasBattery
        c.schedule = schedule
        c.condition = profile?.condition
        c.recommendedAdapterWatts = PowerCheck.recommendedAdapterWatts(marketingName: MachineInfo.current.marketingName, model: MachineInfo.current.modelIdentifier)
        c.hidden = hidden
        return c
    }

    func findings() -> [PowerFinding] {
        PowerCheck.evaluate(settings: settings, assertions: assertions.processes, battery: SensorHub.shared.latest?.battery,
                            events: events, context: checkContext)
    }

    func updateBadge() {
        guard phase == .loaded else { return }
        let worst = Severity.worst(findings().map(\.severity))
        if worst >= .warning {
            let n = findings().filter { $0.severity >= .warning }.count
            AppRouter.shared.setBadge(PageBadge(text: "\(n)", severity: worst), for: .power)
        } else {
            AppRouter.shared.setBadge(nil, for: .power)
        }
    }
}

/// Running average of whole-Mac power since launch (fed off the main thread by SensorHub.subscribe()).
final class SessionPower: @unchecked Sendable {
    static let shared = SessionPower()
    private let lock = NSLock()
    private var sum = 0.0
    private var count = 0
    private var started = false
    private(set) var since = Date()

    var average: Double? { lock.lock(); defer { lock.unlock() }; return count > 10 ? sum / Double(count) : nil }

    func add(_ w: Double) { lock.lock(); sum += w; count += 1; lock.unlock() }

    func start() {
        lock.lock(); if started { lock.unlock(); return }; started = true; since = Date(); lock.unlock()
        Task.detached(priority: .utility) {
            for await s in SensorHub.shared.subscribe() {
                if let w = PowerNowModel.wholeMacWatts(s) { SessionPower.shared.add(w) }
            }
        }
    }
}
