import Foundation
import AppKit
import CheckupCore

/// Parsers for the setuid `ps` fallback (root processes whose rusage is not readable unprivileged).
enum PsParser {
    /// Pure: `ps -axo pid=,time=,rss=` → pid → (CPU seconds, resident bytes). TIME is "[[dd-]hh:]mm:ss.ss".
    static func timeRss(_ text: String) -> [Int32: (cpu: Double, rss: UInt64)] {
        var out: [Int32: (cpu: Double, rss: UInt64)] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard p.count >= 3, let pid = Int32(p[0]), let cpu = cpuTime(String(p[1])), let rss = UInt64(p[2]) else { continue }
            out[pid] = (cpu, rss * 1024)
        }
        return out
    }

    /// Pure: `ps -axo pid=,pcpu=,rss=` → pid → (CPU %, resident bytes).
    static func pcpuRss(_ text: String) -> [Int32: (pcpu: Double, rss: UInt64)] {
        var out: [Int32: (pcpu: Double, rss: UInt64)] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard p.count >= 3, let pid = Int32(p[0]), let cpu = Double(p[1].replacingOccurrences(of: ",", with: ".")), let rss = UInt64(p[2]) else { continue }
            out[pid] = (cpu, rss * 1024)
        }
        return out
    }

    /// Pure: "1-02:03:04.50" / "02:03:04" / "3:04.50" → seconds.
    static func cpuTime(_ s: String) -> Double? {
        var days = 0.0
        var rest = Substring(s)
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let parts = rest.split(separator: ":").map { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let v = parts.map { $0! }
        var secs = 0.0
        for x in v { secs = secs * 60 + x }
        return days * 86400 + secs
    }
}

enum LoginSegment: String, CaseIterable { case appsOnly, withServices
    var title: String {
        self == .appsOnly ? L.s("soft.login.seg.apps", "Apps only") : L.s("soft.login.seg.services", "With background services")
    }
}

@MainActor
final class LoginStore: ObservableObject {
    static let shared = LoginStore()

    @Published private(set) var state: LoadState<[LoginEntry]> = .loading
    @Published private(set) var entries: [LoginEntry] = []
    @Published private(set) var automation: AutomationState = .unknown
    @Published private(set) var measures: [String: LoginMeasure] = [:]
    @Published private(set) var reopenWindows: Bool?
    @Published private(set) var btmLoaded = false
    @Published var segment: LoginSegment = .appsOnly
    @Published var search = ""
    @Published var selectedID: String?
    @Published var busy = false
    @Published var lastOutcome: ChangeOutcome?
    private var loadedAt: Date?

    func loadIfNeeded() { if loadedAt == nil { load() } }

    func load() {
        if entries.isEmpty { state = .loading }
        Task {
            async let open = LoginItemsCollector.openAtLogin()
            async let launchd = LaunchdCollector.collect(includeSystem: false)
            async let cron = LoginItemsCollector.cronEntries()
            let (o, items, c) = await (open, launchd, cron)
            let loaded = Set(items.filter(\.loaded).map(\.label))
            var list = o.0
            for d in LoginItemActions.disabledFromApp() where !list.contains(where: { $0.id == d.id }) { list.append(d) }
            list += LoginItemsCollector.launchdEntries(items: items)
            let helpers = await Task.detached { () -> [LoginEntry] in
                let running = Set(ProcessSampler().sample().map(\.path))
                return LoginItemsCollector.embeddedHelpers(loadedLabels: loaded, runningPaths: running)
            }.value
            list += helpers.filter { h in !list.contains { $0.label != nil && $0.label == h.label } }
            list += c
            list += LoginItemsCollector.loginHooks()
            // Bundle sizes for the impact fallback (cached app sizes).
            let cache = AppScanner.SizeCache.load()
            for i in list.indices {
                if let app = list[i].owningApp ?? (list[i].path?.hasSuffix(".app") == true ? list[i].path : nil) {
                    list[i].bundleSize = cache.entries[app]?.bytes
                }
            }
            self.automation = o.1
            self.entries = list
            self.reopenWindows = LoginItemsCollector.reopenWindows()
            self.loadedAt = Date()
            self.state = .loaded(list)
            await self.measure()
        }
    }

    /// Measures each entry's process this session (CPU seconds, memory, start delay after login).
    func measure() async {
        let snapshot = entries
        let login = BootHistory.consoleLoginTime()
        let result = await Task.detached { () -> [String: LoginMeasure] in
            let samples = ProcessSampler().sample()
            let ps = PsParser.timeRss(CommandRunner.runSync("/bin/ps", ["-axo", "pid=,time=,rss="], timeout: 10).stdout)
            var out: [String: LoginMeasure] = [:]
            for e in snapshot where e.enabled {
                guard let path = e.measuredPath, !path.isEmpty else { continue }
                let match = samples.filter { $0.path == path || $0.path.hasPrefix(path + "/") }
                guard let first = match.min(by: { ($0.startTime ?? .distantFuture) < ($1.startTime ?? .distantFuture) }) else { continue }
                var cpu = 0.0
                var mem: UInt64 = 0
                var any = false
                for m in match {
                    if let c = ProcInfo.cpuSeconds(m.pid) { cpu += c; any = true } else if let p = ps[m.pid] { cpu += p.cpu; any = true }
                    mem += m.footprintBytes ?? ps[m.pid]?.rss ?? 0
                }
                var delay: TimeInterval?
                if let l = login, let s = first.startTime, s >= l { delay = s.timeIntervalSince(l) }
                out[e.id] = LoginMeasure(pid: first.pid, cpuSeconds: any ? cpu : nil, footprintBytes: mem > 0 ? mem : nil, startDelay: delay)
            }
            return out
        }.value
        measures = result
    }

    func impact(_ e: LoginEntry) -> ImpactLevel {
        if let m = measures[e.id] {
            return LoginImpact.estimate(e, sample: nil, cpuSeconds: m.cpuSeconds, footprintBytes: m.footprintBytes)
        }
        return LoginImpact.estimate(e, sample: nil)
    }

    func visible() -> [LoginEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var list = entries.filter { segment == .withServices || ($0.kind != .daemon) }
        if !q.isEmpty {
            list = list.filter { $0.name.lowercased().contains(q) || ($0.developer ?? "").lowercased().contains(q) || ($0.command ?? "").lowercased().contains(q) }
        }
        return list.sorted { a, b in
            if a.enabled != b.enabled { return a.enabled }
            let ia = impact(a), ib = impact(b)
            if ia != ib { return ia > ib }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var selected: LoginEntry? { entries.first { $0.id == selectedID } }
    var enabledCount: Int { entries.filter(\.enabled).count }

    func select(target: String) {
        if let e = entries.first(where: { $0.label == target || $0.id == target || $0.name == target || $0.path == target }) {
            if e.kind == .daemon { segment = .withServices }
            selectedID = e.id
        }
    }

    // MARK: Actions

    func setEnabled(_ e: LoginEntry, _ on: Bool) async {
        busy = true; defer { busy = false }
        lastOutcome = on ? await LoginItemActions().enable(e) : await LoginItemActions().disable(e)
        load()
    }

    func remove(_ e: LoginEntry) async {
        busy = true; defer { busy = false }
        lastOutcome = await LoginItemActions().disable(e, remove: true)
        if lastOutcome == .done { selectedID = nil }
        load()
    }

    /// Moves every broken entry to the backup after one confirmation.
    func cleanBroken() async {
        busy = true; defer { busy = false }
        for e in entries where e.broken && e.isSwitchable {
            _ = await LoginItemActions().disable(e, remove: true)
        }
        load()
    }

    /// Optional enrichment: Background Task Management list (one admin prompt).
    func readBTM() async {
        let r = await CommandRunner.runAdmin(script: "/usr/bin/sfltool dumpbtm", prompt: L.s("soft.login.btmPrompt", "Mac Checkup wants to read the complete list of background items."))
        if r.cancelledByUser { return }
        guard r.ok else { lastOutcome = .failed(ServiceController.errorText(r)); return }
        let extra = LoginItemsCollector.btmEntries(BTMParser.parse(r.stdout))
        var list = entries
        for e in extra where !list.contains(where: { ($0.label != nil && $0.label == e.label) || ($0.path != nil && $0.path == e.path) || ($0.owningApp != nil && $0.owningApp == e.path) }) {
            list.append(e)
        }
        entries = list
        btmLoaded = true
        state = .loaded(list)
    }
}
