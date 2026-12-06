import Foundation
import CheckupCore

/// Time range buttons of the Log page.
public enum LogRange: Equatable, Sendable, Hashable {
    case hour1, hours6, hours24, days7, days30
    case day(Date)
    case custom(Date, Date)

    public static let presets: [LogRange] = [.hour1, .hours6, .hours24, .days7, .days30]

    public func interval(now: Date = Date()) -> DateInterval {
        switch self {
        case .hour1: return DateInterval(start: now.addingTimeInterval(-3600), end: now)
        case .hours6: return DateInterval(start: now.addingTimeInterval(-6 * 3600), end: now)
        case .hours24: return DateInterval(start: now.addingTimeInterval(-86400), end: now)
        case .days7: return DateInterval(start: now.addingTimeInterval(-7 * 86400), end: now)
        case .days30: return DateInterval(start: now.addingTimeInterval(-30 * 86400), end: now)
        case .day(let d):
            let s = Calendar.current.startOfDay(for: d)
            return DateInterval(start: s, end: min(now, s.addingTimeInterval(86400)))
        case .custom(let a, let b): return DateInterval(start: min(a, b), end: max(a, b))
        }
    }

    public var label: String {
        switch self {
        case .hour1: return L.s("diag.log.range.1h", "1 h")
        case .hours6: return L.s("diag.log.range.6h", "6 h")
        case .hours24: return L.s("diag.log.range.24h", "24 h")
        case .days7: return L.s("diag.log.range.7d", "7 days")
        case .days30: return L.s("diag.log.range.30d", "30 days")
        case .day(let d): return Format.date(d)
        case .custom(let a, let b): return Format.date(a, time: true) + " – " + Format.date(b, time: true)
        }
    }

    /// Length of each slice read newest-first, so long ranges stop early at the cap.
    var sliceLength: TimeInterval {
        let len = interval().duration
        if len <= 6 * 3600 { return len }
        if len <= 86400 { return 6 * 3600 }
        if len <= 7 * 86400 { return 86400 }
        return 2 * 86400
    }

    /// Ranges of a week or more use a restricted predicate to stay within the time budget.
    var isLong: Bool { interval().duration > 2 * 86400 }
}

/// Level buttons mapped to unified-log message types. There is no "warning" level in the unified
/// log: "Notices" are default-level messages that match a knowledge-base pattern worth watching.
public enum LogFilter: String, CaseIterable, Sendable {
    case errFault, critical, errors, notices, all

    public var label: String {
        switch self {
        case .errFault: return L.s("diag.log.filter.errFault", "Errors & faults")
        case .critical: return L.s("diag.log.filter.critical", "Faults")
        case .errors: return L.s("diag.log.filter.errors", "Errors")
        case .notices: return L.s("diag.log.filter.notices", "Notices")
        case .all: return L.s("diag.log.filter.all", "All")
        }
    }

    var minimumLevel: LogLevel {
        switch self { case .critical: return .fault; case .errors, .errFault: return .error; case .notices, .all: return .default }
    }
}

public struct LogScanResult: Sendable {
    public var interval: DateInterval
    public var groups: [EventGroup]
    /// Stored occurrences (capped).
    public var events: [LogEvent]
    public var total: Int
    public var tooMany: Bool
    public var timeRanOut: Bool
    public var cancelled: Bool
}

public final class LogScanner: ObservableObject {
    public static let shared = LogScanner()
    public static let eventCap = 50_000

    @Published public private(set) var state: LoadState<[EventGroup]> = .empty(L.s("diag.log.pressScan", "Press Scan to read the system log."))
    @Published public private(set) var scanned = 0
    @Published public private(set) var result: LogScanResult?
    @Published public private(set) var running = false
    @Published public var range: LogRange = .hours24
    @Published public var filter: LogFilter = .errFault
    @Published public var source: AnalysisSource = .thisMac
    @Published public private(set) var lastError: String?

    private var task: Task<Void, Never>?

    public init() {
        let days = SettingsStore.shared.value("diagnostics-tools.logDefaultRange", default: "24h")
        range = ["1h": .hour1, "6h": .hours6, "24h": .hours24, "7d": .days7, "30d": .days30][days] ?? .hours24
    }

    // MARK: Predicates (pure)

    /// Builds the `--predicate` text. Search text is escaped (quotes and backslashes) so it can never change
    /// the predicate's structure; arguments are passed as an array, never through a shell.
    public static func predicate(minimumLevel: LogLevel, search: String?) -> String {
        var levels: [Int]
        switch minimumLevel {
        case .fault: levels = [17]
        case .error: levels = [16, 17]
        case .default: levels = [0, 16, 17]
        case .info: levels = [0, 1, 16, 17]
        case .debug: levels = [0, 1, 2, 16, 17]
        }
        var p = "(" + levels.map { "messageType == \($0)" }.joined(separator: " OR ") + ")"
        if let s = search?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            let q = escape(s)
            p += " AND (eventMessage CONTAINS[c] \"\(q)\" OR process CONTAINS[c] \"\(q)\" OR subsystem CONTAINS[c] \"\(q)\")"
        }
        return p
    }

    /// Predicate for a filter; long ranges keep faults plus errors from processes the knowledge base knows.
    public static func predicate(filter: LogFilter, search: String?, restricted: Bool) -> String {
        switch filter {
        case .critical: return predicate(minimumLevel: .fault, search: search)
        case .errors:
            var p = "(messageType == 16)"
            if let s = search?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                let q = escape(s); p += " AND (eventMessage CONTAINS[c] \"\(q)\" OR process CONTAINS[c] \"\(q)\" OR subsystem CONTAINS[c] \"\(q)\")"
            }
            return p
        case .notices:
            var p = "(messageType == 0)"
            if let s = search?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                let q = escape(s); p += " AND (eventMessage CONTAINS[c] \"\(q)\" OR process CONTAINS[c] \"\(q)\")"
            } else {
                p += " AND (process IN {" + watchedProcesses.map { "\"\($0)\"" }.joined(separator: ", ") + "})"
            }
            return p
        case .all: return predicate(minimumLevel: .default, search: search)
        case .errFault:
            if restricted, (search ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                let procs = watchedProcesses.map { "\"\($0)\"" }.joined(separator: ", ")
                return "(messageType == 17) OR (messageType == 16 AND process IN {\(procs)})"
            }
            return predicate(minimumLevel: .error, search: search)
        }
    }

    /// Processes whose errors matter for long scans and notices.
    static let watchedProcesses = ["kernel", "WindowServer", "launchd", "backupd", "powerd", "softwareupdated", "syspolicyd",
                                   "diskarbitrationd", "ReportCrash", "watchdogd", "thermalmonitord", "configd", "mDNSResponder",
                                   "bluetoothd", "airportd", "wifid", "cupsd", "fsck_apfs", "XProtect", "loginwindow", "spindump"]

    public static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n", "\r", "\t": out += " "
            default:
                if ch.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) { out.append(ch) }
            }
        }
        return out
    }

    static func timeString(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: d)
    }

    // MARK: Scanning

    public func scan(range: LogRange, minimumLevel: LogLevel, search: String?) {
        let f: LogFilter = minimumLevel == .fault ? .critical : minimumLevel == .error ? .errFault : .all
        scan(range: range, filter: f, search: search)
    }

    public func scan(range: LogRange, filter: LogFilter, search: String?) {
        cancel()
        self.range = range; self.filter = filter
        let archive = source.logArchive
        if case .volume = source {
            state = .noPermission(hint: L.s("diag.log.volumeHint", "The log of another volume can only be read from a .logarchive. On that Mac run 'log collect' (or create a sysdiagnose) and open the result with Other Mac…"), action: nil)
            return
        }
        if archive == nil && !CommandRunner.isAdminUser {
            state = .noPermission(hint: L.s("diag.log.notAdmin", "Reading the system log needs an administrator account. You can still open Console, or run one scan as administrator."), action: nil)
            return
        }
        running = true; scanned = 0; lastError = nil
        state = .loading
        AppRouter.shared.setTestRunning(true, on: .log)
        // An archive from another Mac (or an older sysdiagnose) ends long before "now": relative ranges such
        // as "last 24 h" count back from the archive's own end time.
        let anchor = archive.flatMap(LogArchiveInfo.endDate(of:)) ?? Date()
        let interval = range.interval(now: anchor)
        let slice = range.sliceLength
        let predicate = Self.predicate(filter: filter, search: search, restricted: range.isLong)
        let budget: TimeInterval = range.isLong ? 90 : 45
        let searchText = search?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let scanner = self
        task = Task.detached(priority: .userInitiated) {
            let started = Date()
            var acc = Grouping.Accumulator()
            var events: [LogEvent] = []
            var total = 0, tooMany = false, timeOut = false, denied = false
            var sliceEnd = interval.end
            outer: while sliceEnd > interval.start {
                let sliceStart = max(interval.start, sliceEnd.addingTimeInterval(-slice))
                var args = ["show", "--style", "ndjson", "--start", Self.timeString(sliceStart), "--end", Self.timeString(sliceEnd), "--predicate", predicate]
                if let archive { args += ["--archive", archive.path] }
                let remaining = max(5, budget - Date().timeIntervalSince(started))
                for await line in CommandRunner.stream("/usr/bin/log", args, timeout: remaining) {
                    if Task.isCancelled { break outer }
                    if line.contains("Must be admin") { denied = true; break outer }
                    guard let e = LogParser.event(ndjsonLine: line) else { continue }
                    if !Self.keep(e, filter: filter, search: searchText) { continue }
                    total += 1
                    acc.add(e)
                    if events.count < Self.eventCap { events.append(e) } else { tooMany = true; break outer }
                    if total % 1000 == 0 { let n = total; await MainActor.run { scanner.scanned = n } }
                }
                if Date().timeIntervalSince(started) >= budget { timeOut = sliceStart > interval.start; break }
                sliceEnd = sliceStart
            }
            let cancelled = Task.isCancelled
            let groups = acc.groups()
            let res = LogScanResult(interval: interval, groups: groups, events: events, total: total, tooMany: tooMany, timeRanOut: timeOut, cancelled: cancelled)
            if !denied && !cancelled && archive == nil { DailyHistory.shared.merge(Self.dailyCounts(groups: groups, events: events)) }
            let finalTotal = total, wasDenied = denied
            await MainActor.run {
                self.running = false
                self.scanned = finalTotal
                AppRouter.shared.setTestRunning(false, on: .log)
                if wasDenied {
                    self.state = .noPermission(hint: L.s("diag.log.notAdmin", "Reading the system log needs an administrator account. You can still open Console, or run one scan as administrator."), action: nil)
                    return
                }
                self.result = res
                self.state = groups.isEmpty ? .empty(L.s("diag.log.nothing", "No problems were logged in this range. That is a good result.")) : .loaded(groups)
            }
        }
    }

    /// One-off scan through the administrator prompt for standard users (output is limited).
    public func scanAsAdmin(range: LogRange, filter: LogFilter, search: String?) {
        cancel()
        let interval = range.interval()
        let args = ["show", "--style", "ndjson", "--start", Self.timeString(interval.start), "--end", Self.timeString(interval.end),
                    "--predicate", Self.predicate(filter: filter, search: search, restricted: true)]
        let script = CommandRunner.shellCommand("/usr/bin/log", args) + " | /usr/bin/head -n 20000"
        running = true; state = .loading
        task = Task {
            let r = await CommandRunner.runAdmin(script: script, prompt: L.s("diag.log.adminPrompt", "Mac Checkup wants to read the system log once."))
            var acc = Grouping.Accumulator(); var events: [LogEvent] = []
            for line in r.stdout.split(separator: "\n") {
                if let e = LogParser.event(ndjsonLine: String(line)), Self.keep(e, filter: filter, search: search?.lowercased() ?? "") { acc.add(e); events.append(e) }
            }
            let groups = acc.groups(), stored = events
            await MainActor.run {
                self.running = false
                if r.cancelledByUser { self.state = .empty(L.s("diag.log.adminCancelled", "Nothing was read: the administrator prompt was cancelled.")); return }
                self.result = LogScanResult(interval: interval, groups: groups, events: stored, total: stored.count, tooMany: stored.count >= 20000, timeRanOut: false, cancelled: false)
                self.state = groups.isEmpty ? .empty(L.s("diag.log.nothing", "No problems were logged in this range. That is a good result.")) : .loaded(groups)
            }
        }
    }

    static func keep(_ e: LogEvent, filter: LogFilter, search: String) -> Bool {
        if filter == .notices {
            guard let k = KnowledgeBase.explain(e), !k.harmless else { return false }
        }
        if !search.isEmpty {
            let hay = (e.message + " " + e.process + " " + (e.subsystem ?? "")).lowercased()
            if !hay.contains(search) { return false }
        }
        return true
    }

    public func cancel() {
        guard let t = task else { return }
        t.cancel(); task = nil
        if running {
            running = false
            AppRouter.shared.setTestRunning(false, on: .log)
            state = .empty(L.s("diag.log.cancelled", "Scan stopped. Press Scan to start again."))
        }
    }

    /// Per-day distinct serious and watch groups (pure).
    static func dailyCounts(groups: [EventGroup], events: [LogEvent]) -> [String: DayCounts] {
        var serious: [String: Set<String>] = [:], watch: [String: Set<String>] = [:]
        let sevByKey = Dictionary(groups.map { ($0.id, (KnowledgeBase.severity(of: $0), KnowledgeBase.isHarmless($0))) }, uniquingKeysWith: { a, _ in a })
        for e in events {
            let k = Grouping.key(e)
            guard let (sev, harmless) = sevByKey[k], !harmless else { continue }
            let day = DailyHistory.key(e.date)
            if sev == .critical { serious[day, default: []].insert(k) } else if sev == .warning { watch[day, default: []].insert(k) }
        }
        var out: [String: DayCounts] = [:]
        for (d, s) in serious { out[d, default: DayCounts()].seriousLog = s.count }
        for (d, s) in watch { out[d, default: DayCounts()].watchLog = s.count }
        return out
    }

    /// Oldest entry the unified log still holds (oldest file in the diagnostics store).
    public static func retentionStart() -> Date? {
        let fm = FileManager.default
        var oldest: Date?
        for sub in ["Persist", "Special"] {
            let dir = URL(fileURLWithPath: "/private/var/db/diagnostics").appendingPathComponent(sub)
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    oldest = min(oldest ?? d, d)
                }
            }
        }
        return oldest
    }
}


/// Reads the time span of a `.logarchive` from its Info.plist (written by `log collect` and sysdiagnose).
public enum LogArchiveInfo {
    /// End of the archive: `EndTimeRef.WallTime` in nanoseconds since 1970 (pure).
    public static func endDate(fromInfo dict: [String: Any]) -> Date? {
        guard let ref = dict["EndTimeRef"] as? [String: Any] else { return nil }
        let wall: Double?
        if let n = ref["WallTime"] as? NSNumber { wall = n.doubleValue } else { wall = nil }
        guard let wall, wall > 0 else { return nil }
        return Date(timeIntervalSince1970: wall / 1_000_000_000)
    }

    /// Oldest entry: the earliest `OldestTimeRef.WallTime` of the Persist/Special/Signpost/HighVolume/Live stores (pure).
    public static func startDate(fromInfo dict: [String: Any]) -> Date? {
        let stores = ["PersistMetadata", "SpecialMetadata", "SignpostMetadata", "HighVolumeMetadata", "LiveMetadata"]
        let walls = stores.compactMap { key -> Double? in
            guard let meta = dict[key] as? [String: Any], let ref = meta["OldestTimeRef"] as? [String: Any],
                  let n = ref["WallTime"] as? NSNumber, n.doubleValue > 0 else { return nil }
            return n.doubleValue
        }
        return walls.min().map { Date(timeIntervalSince1970: $0 / 1_000_000_000) }
    }

    static func info(_ archive: URL) -> [String: Any]? {
        NSDictionary(contentsOf: archive.appendingPathComponent("Info.plist")) as? [String: Any]
    }

    public static func endDate(of archive: URL) -> Date? { info(archive).flatMap(endDate(fromInfo:)) }
    public static func startDate(of archive: URL) -> Date? { info(archive).flatMap(startDate(fromInfo:)) }
}
