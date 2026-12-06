import Foundation
import CheckupCore

/// Counts for one calendar day.
public struct DayCounts: Codable, Equatable, Sendable {
    public var panics = 0
    public var shutdowns = 0
    public var crashes = 0
    public var hangs = 0
    public var systemEvents = 0
    /// Log page: grouped serious / watch problems seen that day.
    public var seriousLog = 0
    public var watchLog = 0
    public init() {}

    var total: Int { panics + shutdowns + crashes + hangs + systemEvents }

    /// Keeps the highest value per field (re-scans of the same day must not add up).
    mutating func mergeMax(_ o: DayCounts) {
        panics = max(panics, o.panics); shutdowns = max(shutdowns, o.shutdowns); crashes = max(crashes, o.crashes)
        hangs = max(hangs, o.hangs); systemEvents = max(systemEvents, o.systemEvents)
        seriousLog = max(seriousLog, o.seriousLog); watchLog = max(watchLog, o.watchLog)
    }
}

public struct DayBucket: Equatable, Sendable, Identifiable {
    public var day: Date
    public var counts: DayCounts
    public var id: Date { day }
}

public struct StabilityOverview: Equatable, Sendable {
    public var days: [DayBucket]
    public var panics: Int
    public var shutdowns: Int
    public var crashes: Int
    public var hangs: Int
    public var systemEvents: Int
    public var verdict: Severity
    public var score: Int
    public var topApps: [(name: String, count: Int)]
    /// Newest 6 reports that are not panics.
    public var otherProblems: [DiagnosticReportFile]

    public static func == (a: StabilityOverview, b: StabilityOverview) -> Bool {
        a.days == b.days && a.panics == b.panics && a.shutdowns == b.shutdowns && a.crashes == b.crashes && a.hangs == b.hangs
            && a.systemEvents == b.systemEvents && a.verdict == b.verdict && a.score == b.score
            && a.topApps.map(\.name) == b.topApps.map(\.name) && a.topApps.map(\.count) == b.topApps.map(\.count)
            && a.otherProblems == b.otherProblems
    }
}

public enum Stability {
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }

    /// Pure: buckets reports (and unexpected shutdown dates) into the last `days` calendar days, scores and judges them.
    /// Verdict: panic -> critical; unexpected shutdowns or more than 5 app crashes/hangs -> warning; else ok.
    public static func overview(_ reports: [DiagnosticReportFile], days: Int, now: Date, shutdowns: [Date] = []) -> StabilityOverview {
        let cal = calendar
        let today = cal.startOfDay(for: now)
        guard let first = cal.date(byAdding: .day, value: -(days - 1), to: today) else {
            return StabilityOverview(days: [], panics: 0, shutdowns: 0, crashes: 0, hangs: 0, systemEvents: 0, verdict: .ok, score: 100, topApps: [], otherProblems: [])
        }
        var buckets: [Date: DayCounts] = [:]
        for i in 0..<days { if let d = cal.date(byAdding: .day, value: i, to: first) { buckets[d] = DayCounts() } }
        let inRange = reports.filter { $0.date >= first && $0.date <= now.addingTimeInterval(60) }
        var appCounts: [String: Int] = [:]
        for r in inRange {
            let d = cal.startOfDay(for: r.date)
            guard buckets[d] != nil else { continue }
            switch r.kind {
            case .panic: buckets[d]!.panics += 1
            case .crash: buckets[d]!.crashes += 1
            case .hang, .spin: buckets[d]!.hangs += 1
            case .jetsam, .gpuRestart, .sleepWake, .shutdownStall: buckets[d]!.systemEvents += 1
            default: break
            }
            if r.kind == .crash || r.kind == .hang || r.kind == .spin, let name = r.process, !name.isEmpty {
                appCounts[name, default: 0] += 1
            }
        }
        for s in shutdowns where s >= first && s <= now.addingTimeInterval(60) {
            let d = cal.startOfDay(for: s)
            if buckets[d] != nil { buckets[d]!.shutdowns += 1 }
        }
        let list = buckets.keys.sorted().map { DayBucket(day: $0, counts: buckets[$0]!) }
        let panics = list.reduce(0) { $0 + $1.counts.panics }
        let sd = list.reduce(0) { $0 + $1.counts.shutdowns }
        let crashes = list.reduce(0) { $0 + $1.counts.crashes }
        let hangs = list.reduce(0) { $0 + $1.counts.hangs }
        let sys = list.reduce(0) { $0 + $1.counts.systemEvents }
        let verdict: Severity = panics > 0 ? .critical : (sd > 0 || crashes + hangs > 5) ? .warning : .ok
        let top = appCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map { (name: $0.key, count: $0.value) }
        let others = inRange.filter { $0.kind != .panic && !$0.kind.isMinor }.sorted { $0.date > $1.date }.prefix(6)
        return StabilityOverview(days: list, panics: panics, shutdowns: sd, crashes: crashes, hangs: hangs, systemEvents: sys,
                                 verdict: verdict, score: score(panics: panics, shutdowns: sd, crashesAndHangs: crashes + hangs, systemEvents: sys),
                                 topApps: Array(top), otherProblems: Array(others))
    }

    /// Pure score 0…100: each panic costs 25, each unexpected shutdown 10, app crashes/hangs 2 each (max 40),
    /// system events 3 each (max 15).
    public static func score(panics: Int, shutdowns: Int, crashesAndHangs: Int, systemEvents: Int) -> Int {
        let s = 100 - panics * 25 - shutdowns * 10 - min(crashesAndHangs * 2, 40) - min(systemEvents * 3, 15)
        return max(0, min(100, s))
    }

    public static func verdictText(_ o: StabilityOverview) -> String {
        switch o.verdict {
        case .critical: return L.s("diag.stab.verdict.critical", "Unstable: the Mac had kernel panics")
        case .warning:
            return o.shutdowns > 0 ? L.s("diag.stab.verdict.shutdowns", "Mostly stable, but it stopped unexpectedly")
                                   : L.s("diag.stab.verdict.apps", "Stable, but some apps crash or freeze often")
        default: return L.s("diag.stab.verdict.ok", "Stable")
        }
    }

    /// "Previous shutdown cause: -128" → -128. Code 5 is a normal shut down; anything else is unexpected.
    public static func shutdownCause(_ message: String) -> Int? {
        guard let r = message.range(of: "Previous shutdown cause:") else { return nil }
        let rest = message[r.upperBound...].trimmingCharacters(in: .whitespaces)
        let num = rest.prefix { $0 == "-" || $0.isNumber }
        return Int(num)
    }

    public static func isUnexpected(cause: Int) -> Bool { cause != 5 }

    /// Plain words for well-known shutdown cause codes.
    public static func causeText(_ code: Int) -> String {
        switch code {
        case 5: return L.s("diag.sd.5", "Normal shut down")
        case 3: return L.s("diag.sd.3", "Forced off with the power button")
        case 0: return L.s("diag.sd.0", "Power was lost")
        case -3, -95, -86: return L.s("diag.sd.thermal", "Shut down because it was too hot")
        case -60, -62: return L.s("diag.sd.watchdog", "The system stopped responding (watchdog)")
        case -74, -104, -103: return L.s("diag.sd.battery", "Battery or power problem")
        case -128: return L.s("diag.sd.128", "Unknown cause, often a forced restart or power loss")
        default: return L.s("diag.sd.other", "Unexpected stop (code {0})", code)
        }
    }
}

/// Per-day summary persisted in the data folder (log-daily.json) so history survives report rotation
/// and the unified log's short retention. Used by the stability strip and the year heat map.
public final class DailyHistory {
    public static let shared = DailyHistory(url: AppPaths.file("log-daily.json"))
    private let url: URL
    private let lock = NSLock()
    private(set) var days: [String: DayCounts]

    public init(url: URL) {
        self.url = url
        days = AppPaths.readJSON([String: DayCounts].self, from: url) ?? [:]
    }

    public static func key(_ date: Date) -> String {
        let c = Stability.calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func merge(_ update: [String: DayCounts]) {
        lock.lock()
        for (k, v) in update { var cur = days[k] ?? DayCounts(); cur.mergeMax(v); days[k] = cur }
        // keep about 400 days
        if days.count > 420 { for k in days.keys.sorted().prefix(days.count - 400) { days.removeValue(forKey: k) } }
        let snapshot = days
        lock.unlock()
        try? AppPaths.writeJSON(snapshot, to: url)
    }

    public func all() -> [String: DayCounts] { lock.lock(); defer { lock.unlock() }; return days }

    /// Per-day counts derived from reports and shutdown dates (pure).
    public static func counts(reports: [DiagnosticReportFile], shutdowns: [Date]) -> [String: DayCounts] {
        var out: [String: DayCounts] = [:]
        for r in reports {
            let k = key(r.date)
            var c = out[k] ?? DayCounts()
            switch r.kind {
            case .panic: c.panics += 1
            case .crash: c.crashes += 1
            case .hang, .spin: c.hangs += 1
            case .jetsam, .gpuRestart, .sleepWake, .shutdownStall: c.systemEvents += 1
            default: break
            }
            out[k] = c
        }
        for s in shutdowns { out[key(s), default: DayCounts()].shutdowns += 1 }
        return out
    }
}
