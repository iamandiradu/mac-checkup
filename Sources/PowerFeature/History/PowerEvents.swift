import Foundation
import CheckupCore

/// State of the Mac over time (Power History day bars).
enum MachineState: String, Sendable { case running, sleep, off, crash, unknown }

struct TimelineSegment: Equatable, Sendable {
    var start: Date
    var end: Date
    var state: MachineState
}

/// Pure timeline arithmetic over power events.
enum PowerTimeline {
    /// State a given event puts the Mac in (nil = marker only).
    static func stateAfter(_ e: PowerEvent) -> MachineState? {
        switch e.kind {
        case .start, .restart, .wake, .login: return .running
        case .sleep: return .sleep
        case .shutdown: return .off
        case .unexpectedShutdown, .crash: return nil
        case .darkWake, .logout, .warning: return nil
        }
    }

    /// Segments covering [from, to) (clipped at `now`). The state before the first event comes from the
    /// last event before `from`; with no earlier event it is `.unknown`.
    static func segments(events: [PowerEvent], from: Date, to: Date, now: Date = Date()) -> [TimelineSegment] {
        let end = min(to, now)
        guard end > from else { return [] }
        let sorted = events.sorted { $0.date < $1.date }
        var state: MachineState = .unknown
        for e in sorted where e.date < from { if let s = stateAfter(e) { state = s } }
        var out: [TimelineSegment] = []
        var cursor = from
        for e in sorted where e.date >= from && e.date < end {
            if e.kind == .unexpectedShutdown || e.kind == .crash {
                // The stop happened before the next start; mark a short crash slice at the event.
                if e.date > cursor { out.append(TimelineSegment(start: cursor, end: e.date, state: state)) }
                let crashEnd = min(end, e.date.addingTimeInterval(600))
                out.append(TimelineSegment(start: e.date, end: crashEnd, state: .crash))
                cursor = crashEnd
                continue
            }
            guard let s = stateAfter(e) else { continue }
            if e.date > cursor { out.append(TimelineSegment(start: cursor, end: e.date, state: state)) }
            cursor = max(cursor, e.date)
            state = s
        }
        if end > cursor { out.append(TimelineSegment(start: cursor, end: end, state: state)) }
        // Merge neighbours with the same state.
        var merged: [TimelineSegment] = []
        for s in out where s.end > s.start {
            if var last = merged.last, last.state == s.state, last.end == s.start { last.end = s.end; merged[merged.count - 1] = last }
            else { merged.append(s) }
        }
        return merged
    }

    /// Seconds spent running inside [from, to).
    static func runningSeconds(events: [PowerEvent], from: Date, to: Date, now: Date = Date()) -> TimeInterval {
        segments(events: events, from: from, to: to, now: now).filter { $0.state == .running }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    /// Average hours on per day over the last `days` days that have data (nil without data).
    static func awakeHoursPerDay(events: [PowerEvent], now: Date = Date(), days: Int = 14, calendar: Calendar = .current) -> Double? {
        guard let first = events.map(\.date).min() else { return nil }
        let startOfToday = calendar.startOfDay(for: now)
        let from = max(calendar.date(byAdding: .day, value: -days, to: startOfToday) ?? first, calendar.startOfDay(for: first))
        guard from < now else { return nil }
        let secs = runningSeconds(events: events, from: from, to: now, now: now)
        let spanDays = max(1, now.timeIntervalSince(from) / 86400)
        return secs / 3600 / spanDays
    }

    /// Unexpected shut-downs and kernel panics since `since`.
    static func unexpectedCount(_ events: [PowerEvent], since: Date) -> Int {
        events.filter { ($0.kind == .unexpectedShutdown || $0.kind == .crash) && $0.date >= since }.count
    }

    /// Merges sources. Identical events collapse by id; starts and shut-downs reported by two sources
    /// within 2 minutes collapse into one (the one with more detail wins). Older than `keepDays` is dropped.
    static func merge(_ lists: [[PowerEvent]], keepDays: Int = 120, now: Date = Date()) -> [PowerEvent] {
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86400)
        func family(_ k: PowerEventKind) -> Int? {
            switch k { case .start, .restart: return 1; case .shutdown: return 2; default: return nil }
        }
        var out: [PowerEvent] = []
        var seen = Set<String>()
        var lastOfFamily: [Int: Int] = [:]
        for e in lists.joined().sorted(by: { $0.date < $1.date }) where e.date >= cutoff {
            if seen.contains(e.id) { continue }
            seen.insert(e.id)
            if let fam = family(e.kind) {
                if let i = lastOfFamily[fam], abs(out[i].date.timeIntervalSince(e.date)) < 120 {
                    if out[i].detail.isEmpty && !e.detail.isEmpty { out[i] = e }
                    continue
                }
                lastOfFamily[fam] = out.count
            }
            out.append(e)
        }
        return out
    }

    /// "today 14:03" / "yesterday 08:12" / "Mon 3 Dec 09:00".
    static func relativeStamp(_ d: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let tf = DateFormatter(); tf.locale = LanguageStore.shared.locale; tf.dateFormat = "HH:mm"
        if calendar.isDate(d, inSameDayAs: now) { return L.s("power.time.today", "today {0}", tf.string(from: d)) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) {
            return L.s("power.time.yesterday", "yesterday {0}", tf.string(from: d))
        }
        return Format.date(d, time: true)
    }
}

/// Filters of the Power History list.
enum PowerEventFilter: String, CaseIterable, Sendable {
    case all, power, warnings, crashes, login

    func matches(_ e: PowerEvent) -> Bool {
        switch self {
        case .all: return true
        case .power: return [.start, .shutdown, .restart, .sleep, .wake, .darkWake, .unexpectedShutdown].contains(e.kind)
        case .warnings: return e.unexpected || e.kind == .unexpectedShutdown || e.kind == .crash || e.kind == .warning
        case .crashes: return e.kind == .crash || e.kind == .unexpectedShutdown
        case .login: return e.kind == .login || e.kind == .logout
        }
    }

    var title: String {
        switch self {
        case .all: return L.s("power.filter.all", "All")
        case .power: return L.s("power.filter.power", "Power")
        case .warnings: return L.s("power.filter.warnings", "Warnings")
        case .crashes: return L.s("power.filter.crashes", "Crashes")
        case .login: return L.s("power.filter.login", "Sign-ins")
        }
    }
}

/// Human description of one event's detail.
enum PowerEventText {
    static func title(_ e: PowerEvent) -> String {
        switch e.kind {
        case .wake:
            let c = WakeCause.classify(e.detail)
            return c == .other ? e.kind.title : L.s("power.event.wakeBy", "Woke from sleep — {0}", c.text)
        case .unexpectedShutdown:
            return L.s("power.event.unexpectedLong", "Unexpected shut-down — power loss, forced off or freeze")
        default:
            return e.kind.title
        }
    }

    static func detail(_ e: PowerEvent) -> String {
        if e.detail.hasPrefix("cause:"), let code = Int(e.detail.dropFirst(6)) { return ShutdownCause(code: code).explanation }
        switch e.kind {
        case .sleep: return sleepReason(e.detail)
        case .darkWake: return WakeCause.describe(e.detail)
        case .login, .logout: return e.detail
        case .crash, .warning: return e.detail
        default: return ""
        }
    }

    static func sleepReason(_ raw: String) -> String {
        let r = raw.lowercased()
        if r.contains("clamshell") { return L.s("power.sleepReason.lid", "lid closed") }
        if r.contains("idle") { return L.s("power.sleepReason.idle", "not used for a while") }
        if r.contains("maintenance") || r.contains("sleep service") { return L.s("power.sleepReason.backToSleep", "back to sleep after maintenance") }
        if r.contains("software") || r.contains("user") || r.contains("apple menu") { return L.s("power.sleepReason.menu", "chosen from the menu") }
        if r.contains("power button") { return L.s("power.wake.button", "power button") }
        if r.contains("low power") || r.contains("battery") { return L.s("power.sleepReason.battery", "battery almost empty") }
        return raw
    }
}

/// Loads starts, stops, sleeps, wakes, logins and crashes from every macOS source and keeps a
/// local copy (power-events.json) so the history grows beyond what macOS keeps.
enum PowerHistoryLoader {
    static var storeURL: URL { AppPaths.file("power-events.json") }

    static func loadStored() -> [PowerEvent] { AppPaths.readJSON([PowerEvent].self, from: storeURL) ?? [] }

    /// - Parameter includeUnifiedLog: run `log show` for shutdown causes (admin users only, slow).
    static func load(includeUnifiedLog: Bool = CommandRunner.isAdminUser) async -> (events: [PowerEvent], charges: [ChargeSample], notes: [String]) {
        var notes: [String] = []
        // pmset log: streamed and filtered so the 20 000-line log never sits in memory twice.
        var logLines: [String] = []
        var chargeLines: [String] = []
        for await line in CommandRunner.stream(Pmset.path, ["-g", "log"], timeout: 60, mergeStderr: false) {
            if Pmset.isEventLine(line) { logLines.append(line) }
            else if line.contains("Charge:") && line.contains("Summary") { chargeLines.append(line) }
        }
        let logEvents = Pmset.parseLog(logLines.joined(separator: "\n"))
        let charges = Pmset.parseChargeSamples((logLines + chargeLines).joined(separator: "\n"))
        if logLines.isEmpty { notes.append(L.s("power.history.noPmsetLog", "The macOS power log could not be read.")) }

        let last = await PowerEnvironment.shell.run("/usr/bin/last", [], timeout: 20)
        let lastEvents = last.ok ? PowerLogParsing.parseLast(last.stdout) : []

        var causeEvents: [PowerEvent] = []
        if includeUnifiedLog {
            let r = await PowerEnvironment.shell.run("/usr/bin/log", ["show", "--last", "14d", "--style", "compact",
                                                                     "--predicate", "eventMessage CONTAINS \"Previous shutdown cause\""], timeout: 90)
            if r.ok {
                causeEvents = PowerLogParsing.parseShutdownCauses(r.stdout).compactMap { c in
                    let cause = ShutdownCause(code: c.code)
                    return cause.unexpected ? PowerEvent(date: c.date, kind: .unexpectedShutdown, detail: "cause:\(c.code)", unexpected: true) : nil
                }
            } else {
                notes.append(L.s("power.history.noUnifiedLog", "Shut-down causes could not be read from the system log."))
            }
        } else {
            notes.append(L.s("power.history.standardUser", "You are signed in as a standard user, so shut-down causes from the system log are not included. Starts, stops, sleep and wake are still shown."))
        }

        var bootEvents: [PowerEvent] = []
        if let boot = MachineInfo.current.bootTime { bootEvents.append(PowerEvent(date: boot, kind: .start, detail: "")) }

        let panics = panicEvents()
        let stored = loadStored()
        let merged = PowerTimeline.merge([stored, logEvents, lastEvents, causeEvents, bootEvents, panics])
        try? AppPaths.writeJSON(merged, to: storeURL)
        return (merged, charges, notes)
    }

    /// Kernel panic reports in /Library/Logs/DiagnosticReports (readable without admin on most systems).
    static func panicEvents() -> [PowerEvent] {
        let dirs = ["/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports/Retired"]
        var out: [PowerEvent] = []
        for d in dirs {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: d) else { continue }
            for n in names where n.hasSuffix(".panic") || (n.lowercased().hasPrefix("panic") && n.hasSuffix(".ips")) || n.hasPrefix("Kernel-") {
                let path = d + "/" + n
                let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? nil
                if let date { out.append(PowerEvent(date: date, kind: .crash, detail: n, unexpected: true)) }
            }
        }
        return out
    }

    /// CSV export of the event list.
    static func csv(_ events: [PowerEvent]) -> String {
        let iso = ISO8601DateFormatter()
        var lines = [ReportExporter.csvLine(["date", "event", "detail", "unexpected", "charge"])]
        for e in events.sorted(by: { $0.date > $1.date }) {
            lines.append(ReportExporter.csvLine([iso.string(from: e.date), PowerEventText.title(e), PowerEventText.detail(e),
                                                 e.unexpected ? "yes" : "no", e.charge.map { "\($0)" } ?? ""]))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Per-day warnings merged into Power History: the heat, throttling, drive and battery alerts Mac Checkup
/// itself raised (kept by the notification centre). They are markers only and are not stored with the power events.
enum PowerWarnings {
    static let kinds: Set<AlertKind> = [.cpuTemperature, .gpuTemperature, .thermalThrottling, .driveHealth, .batteryService]

    /// Pure: alerts → warning events (warning severity or worse, the relevant kinds only).
    static func events(from alerts: [AppNotification]) -> [PowerEvent] {
        alerts.filter { kinds.contains($0.kind) && $0.severity >= .warning }
            .map { PowerEvent(date: $0.date, kind: .warning, detail: $0.title) }
    }
}
