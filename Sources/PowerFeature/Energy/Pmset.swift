import Foundation
import CheckupCore

// MARK: - Models

/// Power source sections of `pmset -g custom` and the matching pmset write flags.
enum PowerSource: String, Codable, CaseIterable, Sendable {
    case battery, ac, ups

    /// Flag for `pmset <flag> key value`.
    var flag: String {
        switch self {
        case .battery: return "-b"
        case .ac: return "-c"
        case .ups: return "-u"
        }
    }

    /// Section header in `pmset -g custom` / `pmset -g cap`.
    var header: String {
        switch self {
        case .battery: return "Battery Power"
        case .ac: return "AC Power"
        case .ups: return "UPS Power"
        }
    }

    static func from(header: String) -> PowerSource? {
        let h = header.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("battery") { return .battery }
        if h.hasPrefix("ac") { return .ac }
        if h.hasPrefix("ups") { return .ups }
        return nil
    }

    var title: String {
        switch self {
        case .battery: return L.s("power.source.battery", "On battery")
        case .ac: return L.s("power.source.ac", "On power adapter")
        case .ups: return L.s("power.source.ups", "On UPS")
        }
    }
}

/// One live power assertion from `pmset -g assertions`.
struct PowerAssertion: Equatable, Codable, Sendable, Identifiable {
    var pid: Int32
    var process: String
    var type: String
    var name: String
    var preventsDisplaySleep: Bool
    var ageSeconds: Double?
    /// coreaudiod and other daemons hold assertions on behalf of another process.
    var createdForPID: Int32? = nil
    var timeoutSeconds: Double? = nil
    var resources: String? = nil

    var id: String { "\(pid)|\(type)|\(name)" }

    /// Stable identity for "hide from this list" (survives restarts of the app holding it).
    var hideKey: String { "\(process)|\(type)|\(name)" }

    enum Category: String, Codable, Sendable { case screen, sleep, background, activity }

    var category: Category {
        switch type {
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion", "InternalPreventDisplaySleep", "PreventDisplaySleep":
            return .screen
        case "PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion", "DenySystemSleep", "SystemIsActive":
            return .sleep
        case "UserIsActive", "PreventSystemSleepSecurityIndicator":
            return .activity
        default:
            return .background
        }
    }

    /// True for the assertions macOS itself holds while the screen is on or while the user types.
    var isRoutineSystem: Bool {
        if process == "powerd" && name.contains("display is on") { return true }
        if process == "WindowServer" && type == "UserIsActive" { return true }
        if type == "InternalPreventDisplaySleep" { return true }
        return false
    }
}

/// Kernel-level assertion (device or driver keeping the Mac awake or armed for wake).
struct KernelAssertion: Equatable, Codable, Sendable {
    var type: String
    var description: String
    var owner: String
}

/// Parsed `pmset -g assertions`.
struct AssertionReport: Equatable, Sendable {
    var systemWide: [String: Int] = [:]
    var processes: [PowerAssertion] = []
    var kernel: [KernelAssertion] = []
}

enum PowerEventKind: String, Codable, CaseIterable, Sendable {
    case start, shutdown, restart, unexpectedShutdown, sleep, wake, darkWake, login, logout, crash
    /// Warning raised by Mac Checkup itself (heat, throttling, drive or battery alert). Never stored in power-events.json.
    case warning

    var title: String {
        switch self {
        case .start: return L.s("power.event.start", "Started")
        case .shutdown: return L.s("power.event.shutdown", "Shut down")
        case .restart: return L.s("power.event.restart", "Restarted")
        case .unexpectedShutdown: return L.s("power.event.unexpected", "Unexpected shut-down")
        case .sleep: return L.s("power.event.sleep", "Went to sleep")
        case .wake: return L.s("power.event.wake", "Woke from sleep")
        case .darkWake: return L.s("power.event.darkWake", "Maintenance wake (screen off)")
        case .login: return L.s("power.event.login", "Signed in")
        case .logout: return L.s("power.event.logout", "Signed out")
        case .crash: return L.s("power.event.crash", "Kernel panic (crash)")
        case .warning: return L.s("power.event.warning", "Warning from Mac Checkup")
        }
    }

    var symbol: String {
        switch self {
        case .start, .restart: return "power"
        case .shutdown: return "poweroff"
        case .unexpectedShutdown: return "exclamationmark.triangle.fill"
        case .sleep: return "moon.fill"
        case .wake: return "sun.max.fill"
        case .darkWake: return "moon.haze"
        case .login, .logout: return "person.crop.circle"
        case .crash: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.circle"
        }
    }
}

/// One start, stop, sleep, wake, login or crash.
struct PowerEvent: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var date: Date
    var kind: PowerEventKind
    /// Raw detail (wake reason tokens, sleep reason, shutdown cause code, user name). Decoded when rendered.
    var detail: String
    var unexpected: Bool
    var charge: Int? = nil
    var onBattery: Bool? = nil

    init(date: Date, kind: PowerEventKind, detail: String, unexpected: Bool = false, charge: Int? = nil, onBattery: Bool? = nil) {
        self.id = "\(kind.rawValue)-\(Int(date.timeIntervalSince1970))-\(PowerEvent.stableHash(detail))"
        self.date = date; self.kind = kind; self.detail = detail; self.unexpected = unexpected
        self.charge = charge; self.onBattery = onBattery
    }

    /// Deterministic short hash (Swift's hashValue is seeded per run).
    static func stableHash(_ s: String) -> String {
        var h: UInt32 = 5381
        for b in s.utf8 { h = (h &<< 5) &+ h &+ UInt32(b) }
        return String(h & 0xffffff, radix: 16)
    }
}

/// Charge level recorded by macOS in the power log at sleep / wake / assertion summaries.
struct ChargeSample: Codable, Equatable, Sendable {
    var date: Date
    var percent: Int
    var onAC: Bool
}

/// One line of `pmset -g batt` / `pmset -g ps`.
struct BatteryLine: Equatable, Sendable {
    var drawingFrom: String?
    var name: String
    var percent: Int?
    var state: String
    var minutesRemaining: Int?
    var present: Bool
    var isInternal: Bool { name.hasPrefix("InternalBattery") }
}

/// One entry of `pmset -g sched`.
struct ScheduledEvent: Equatable, Codable, Sendable, Identifiable {
    var index: Int?
    var type: String
    var date: Date?
    var owner: String?
    var repeating: Bool
    var text: String
    var id: String { "\(repeating)-\(index ?? -1)-\(text)" }
    /// Apple's own maintenance wakes (calendar, push, Time Machine). Shown, but not offered for cancelling.
    var isSystem: Bool { (owner ?? "").hasPrefix("com.apple.") }
}

/// One pmset value to write.
struct PmsetChange: Equatable, Codable, Sendable {
    var source: PowerSource
    var key: String
    var value: String

    var journalKey: String { "power.pmset.\(source.rawValue).\(key)" }
    var arguments: [String] { [source.flag, key, value] }
    var command: String { CommandRunner.shellCommand("/usr/bin/pmset", arguments) }

    static func parse(journalKey: String) -> (source: PowerSource, key: String)? {
        let parts = journalKey.split(separator: ".", maxSplits: 3).map(String.init)
        guard parts.count == 4, parts[0] == "power", parts[1] == "pmset", let s = PowerSource(rawValue: parts[2]) else { return nil }
        return (s, parts[3])
    }
}

typealias PowerSettings = [PowerSource: [String: String]]

// MARK: - Parsers (pure)

enum Pmset {
    static let path = "/usr/bin/pmset"
    static let posix = Locale(identifier: "en_US_POSIX")

    static let logDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = posix; f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"; return f
    }()

    /// `pmset -g custom`: per-source key/value tables.
    static func parseCustom(_ text: String) -> PowerSettings {
        var out: PowerSettings = [:]
        var current: PowerSource?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasSuffix(":"), !raw.hasPrefix(" "), let s = PowerSource.from(header: String(line.dropLast())) {
                current = s; out[s] = out[s] ?? [:]; continue
            }
            guard let src = current, let (k, v) = splitKeyValue(line) else { continue }
            out[src]?[k] = v
        }
        return out
    }

    /// `pmset -g` (currently in use): flat key/value table, parenthesised notes dropped.
    static func parseCurrent(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) where raw.hasPrefix(" ") {
            if let (k, v) = splitKeyValue(raw.trimmingCharacters(in: .whitespaces)) { out[k] = v }
        }
        return out
    }

    /// "Sleep On Power Button 1" → ("Sleep On Power Button", "1"); "sleep 0 (sleep prevented by X)" → ("sleep", "0").
    static func splitKeyValue(_ line: String) -> (String, String)? {
        var l = line
        if let p = l.firstIndex(of: "("), l.hasSuffix(")") { l = String(l[..<p]).trimmingCharacters(in: .whitespaces) }
        let tokens = l.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count >= 2 else { return nil }
        return (tokens.dropLast().joined(separator: " "), tokens.last!)
    }

    /// `pmset -g cap`: every capability name of every section.
    static func parseCapabilities(_ text: String) -> Set<String> {
        var out = Set<String>()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasSuffix(":") || line.lowercased().hasPrefix("capabilities") { continue }
            out.insert(line)
        }
        return out
    }

    /// `pmset -g assertions`: process assertions only (see `parseAssertionReport` for everything).
    static func parseAssertions(_ text: String) -> [PowerAssertion] { parseAssertionReport(text).processes }

    static func parseAssertionReport(_ text: String) -> AssertionReport {
        var report = AssertionReport()
        enum Section { case none, systemWide, processes, kernel }
        var section = Section.none
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("Assertion status system-wide") { section = .systemWide; continue }
            if line.hasPrefix("Listed by owning process") { section = .processes; continue }
            if line.hasPrefix("Kernel Assertions") { section = .kernel; continue }
            if line.hasPrefix("Idle sleep preventers") { section = .none; continue }
            switch section {
            case .none: continue
            case .systemWide:
                if let (k, v) = splitKeyValue(line), let n = Int(v) { report.systemWide[k] = n }
            case .processes:
                if line.hasPrefix("pid "), let a = parseAssertionLine(line) {
                    report.processes.append(a)
                } else if !report.processes.isEmpty {
                    var last = report.processes.removeLast()
                    if line.hasPrefix("Created for PID:") {
                        let n = line.dropFirst("Created for PID:".count).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
                        last.createdForPID = Int32(n)
                    } else if line.hasPrefix("Timeout will fire in") {
                        let rest = line.dropFirst("Timeout will fire in".count).trimmingCharacters(in: .whitespaces)
                        last.timeoutSeconds = rest.split(separator: " ").first.flatMap { Double($0) }
                    } else if line.hasPrefix("Resources:") {
                        last.resources = line.dropFirst("Resources:".count).trimmingCharacters(in: .whitespaces)
                    }
                    report.processes.append(last)
                }
            case .kernel:
                guard line.hasPrefix("id=") else { continue }
                var fields: [String: String] = [:]
                var type = ""
                // "id=570  level=255 0x100=MAGICWAKE creat=19/11/2026, 08:40 mod=... description=en0 owner=IOSkywalkNetworkBSDClient"
                for token in line.split(separator: " ") {
                    let t = String(token)
                    if let eq = t.firstIndex(of: "=") {
                        let k = String(t[..<eq]), v = String(t[t.index(after: eq)...])
                        if k.hasPrefix("0x") { type = v } else { fields[k] = v }
                    }
                }
                if let d = line.range(of: "description=") {
                    let rest = line[d.upperBound...]
                    let desc = rest.range(of: " owner=").map { String(rest[..<$0.lowerBound]) } ?? String(rest)
                    fields["description"] = desc
                }
                report.kernel.append(KernelAssertion(type: type, description: fields["description"] ?? "", owner: fields["owner"] ?? ""))
            }
        }
        return report
    }

    /// `pid 1266(Google Chrome): [0x001124e700019c42] 00:00:00 NoIdleSleepAssertion named: "Playing audio"`
    static func parseAssertionLine(_ line: String) -> PowerAssertion? {
        guard line.hasPrefix("pid "), let close = line.range(of: "): [") else { return nil }
        let head = line[line.index(line.startIndex, offsetBy: 4)..<close.lowerBound]
        guard let open = head.firstIndex(of: "("), let pid = Int32(head[..<open]) else { return nil }
        let process = String(head[head.index(after: open)...])
        let afterBracket = line[close.upperBound...]
        guard let endBracket = afterBracket.firstIndex(of: "]") else { return nil }
        let rest = afterBracket[afterBracket.index(after: endBracket)...].trimmingCharacters(in: .whitespaces)
        let parts = rest.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return nil }
        let age = parseHMS(parts[0])
        let type = parts[1]
        var name = ""
        if parts.count == 3, let n = parts[2].range(of: "named: \"") {
            let tail = parts[2][n.upperBound...]
            name = tail.lastIndex(of: "\"").map { String(tail[..<$0]) } ?? String(tail)
        }
        let display = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion", "PreventDisplaySleep", "InternalPreventDisplaySleep"].contains(type)
        return PowerAssertion(pid: pid, process: process, type: type, name: name, preventsDisplaySleep: display, ageSeconds: age)
    }

    /// "07:41:27" → seconds (hours may exceed 24).
    static func parseHMS(_ s: String) -> Double? {
        let p = s.split(separator: ":").compactMap { Double($0) }
        guard p.count == 3 else { return nil }
        return p[0] * 3600 + p[1] * 60 + p[2]
    }

    /// `pmset -g batt` / `pmset -g ps`: the internal battery line (or the first battery-like source).
    static func parseBattery(_ text: String) -> BatteryLine? {
        let lines = parseBatteryLines(text)
        return lines.first(where: \.isInternal) ?? lines.first
    }

    static func parseBatteryLines(_ text: String) -> [BatteryLine] {
        var from: String?
        var out: [BatteryLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Now drawing from") {
                if let a = line.firstIndex(of: "'"), let b = line.lastIndex(of: "'"), a < b {
                    from = String(line[line.index(after: a)..<b])
                }
                continue
            }
            guard line.hasPrefix("-") else { continue }
            let body = line.dropFirst()
            let tab = body.firstIndex(of: "\t") ?? body.range(of: ")")?.upperBound ?? body.endIndex
            var name = String(body[..<tab]).trimmingCharacters(in: .whitespaces)
            if let idr = name.range(of: " (id=") { name = String(name[..<idr.lowerBound]) }
            let rest = String(body[tab...]).trimmingCharacters(in: .whitespaces)
            let fields = rest.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            var percent: Int?
            if let f = fields.first, f.hasSuffix("%") { percent = Int(f.dropLast()) }
            let state = fields.count > 1 ? fields[1] : ""
            var minutes: Int?
            let tail = fields.count > 2 ? fields[2] : ""
            if let r = tail.range(of: #"(\d+):(\d{2}) remaining"#, options: .regularExpression) {
                let hm = tail[r].split(separator: " ")[0].split(separator: ":")
                if hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]) { minutes = h * 60 + m }
            }
            let present = !rest.contains("present: false")
            out.append(BatteryLine(drawingFrom: from, name: name, percent: percent, state: state.lowercased(), minutesRemaining: minutes, present: present))
        }
        return out
    }

    static let schedFormatters: [DateFormatter] = ["MM/dd/yyyy HH:mm:ss", "MM/dd/yy HH:mm:ss"].map {
        let f = DateFormatter(); f.locale = posix; f.dateFormat = $0; return f
    }

    /// `pmset -g sched`.
    static func parseSchedule(_ text: String) -> [ScheduledEvent] {
        var out: [ScheduledEvent] = []
        var repeating = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("Scheduled power events") { repeating = false; continue }
            if line.hasPrefix("Repeating power events") { repeating = true; continue }
            if repeating {
                // "wakepoweron at 8:00AM weekdays only"
                let type = line.split(separator: " ").first.map(String.init) ?? line
                out.append(ScheduledEvent(index: nil, type: type, date: nil, owner: nil, repeating: true, text: line))
                continue
            }
            // " [0]  wake at 12/05/2026 22:57:36 by 'owner'"
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let index = Int(line[line.index(after: line.startIndex)..<close])
            let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            let type = rest.split(separator: " ").first.map(String.init) ?? ""
            var date: Date?
            if let at = rest.range(of: " at ") {
                let afterAt = rest[at.upperBound...]
                let dateText = afterAt.range(of: " by ").map { String(afterAt[..<$0.lowerBound]) } ?? String(afterAt)
                for f in schedFormatters { if let d = f.date(from: dateText.trimmingCharacters(in: .whitespaces)) { date = d; break } }
            }
            var owner: String?
            if let by = rest.range(of: " by ") {
                owner = rest[by.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "' "))
            }
            out.append(ScheduledEvent(index: index, type: type, date: date, owner: owner, repeating: false, text: line))
        }
        return out
    }

    /// `pmset -g stats`: "Sleep Count:497" → ["Sleep Count": 497].
    static func parseStats(_ text: String) -> [String: Int] {
        var out: [String: Int] = [:]
        for line in text.components(separatedBy: .newlines) {
            let p = line.split(separator: ":", maxSplits: 1)
            if p.count == 2, let n = Int(p[1].trimmingCharacters(in: .whitespaces)) {
                out[p[0].trimmingCharacters(in: .whitespaces)] = n
            }
        }
        return out
    }

    /// Splits one `pmset -g log` line into (date, domain, message). Lines without a timestamp return nil.
    static func splitLogLine(_ line: String) -> (date: Date, domain: String, message: String)? {
        guard line.count > 26, let first = line.first, first.isNumber else { return nil }
        let stamp = String(line.prefix(25))
        guard let date = logDateFormatter.date(from: stamp) else { return nil }
        let rest = line.dropFirst(25)
        guard let tab = rest.firstIndex(of: "\t") else {
            let t = rest.trimmingCharacters(in: .whitespaces)
            let domain = t.split(separator: " ").first.map(String.init) ?? ""
            return (date, domain, t.dropFirst(domain.count).trimmingCharacters(in: .whitespaces))
        }
        let domain = rest[..<tab].trimmingCharacters(in: .whitespaces)
        let message = rest[rest.index(after: tab)...].trimmingCharacters(in: .whitespaces)
        return (date, domain, message)
    }

    /// True for the log lines `parseLog` uses (stream filter for the 20 000-line log).
    static func isEventLine(_ line: String) -> Bool {
        guard line.count > 26 else { return false }
        // "yyyy-MM-dd HH:mm:ss +zzzz " is 26 characters; the domain column follows.
        let d = line.dropFirst(25).drop(while: { $0 == " " }).prefix(20)
        return d.hasPrefix("Sleep") || d.hasPrefix("Wake ") || d.hasPrefix("Wake\t") || d.hasPrefix("DarkWake")
            || d.hasPrefix("Start") || d.hasPrefix("Shutdown") || d.hasPrefix("Restart") || d.hasPrefix("Failure")
    }

    /// `pmset -g log`: sleeps, wakes, dark wakes, starts and shut-downs (fixed English tokens; the log is not localised).
    static func parseLog(_ text: String) -> [PowerEvent] {
        var out: [PowerEvent] = []
        for line in text.components(separatedBy: .newlines) {
            guard let (date, domain, message) = splitLogLine(line) else { continue }
            let (charge, onBatt) = chargeInfo(message)
            switch domain {
            case "Sleep":
                out.append(PowerEvent(date: date, kind: .sleep, detail: quoted(after: "due to", in: message) ?? message, charge: charge, onBattery: onBatt))
            case "Wake":
                out.append(PowerEvent(date: date, kind: .wake, detail: wakeReason(message), charge: charge, onBattery: onBatt))
            case "DarkWake":
                out.append(PowerEvent(date: date, kind: .darkWake, detail: wakeReason(message), charge: charge, onBattery: onBatt))
            case "Start":
                out.append(PowerEvent(date: date, kind: .start, detail: message))
            case "Restart":
                out.append(PowerEvent(date: date, kind: .restart, detail: message))
            case "Shutdown", "ShutdownCause", "Shutdown Cause":
                if let code = shutdownCode(in: message) {
                    let c = ShutdownCause(code: code)
                    out.append(PowerEvent(date: date, kind: c.unexpected ? .unexpectedShutdown : .shutdown, detail: "cause:\(code)", unexpected: c.unexpected))
                } else {
                    out.append(PowerEvent(date: date, kind: .shutdown, detail: message))
                }
            default:
                continue
            }
        }
        return out
    }

    /// Charge level at every timestamped line that carries one ("Using Batt (Charge:100%)", "Using AC(Charge: 96)").
    static func parseChargeSamples(_ text: String) -> [ChargeSample] {
        var out: [ChargeSample] = []
        for line in text.components(separatedBy: .newlines) {
            guard line.contains("Charge:"), let (date, _, message) = splitLogLine(line) else { continue }
            let (charge, onBatt) = chargeInfo(message)
            if let charge, let onBatt { out.append(ChargeSample(date: date, percent: charge, onAC: !onBatt)) }
        }
        return out
    }

    /// (charge %, on battery) from "Using Batt (Charge:100%)" / "Using AC (Charge:94%)" / "Using AC(Charge: 96)".
    static func chargeInfo(_ message: String) -> (Int?, Bool?) {
        var onBatt: Bool?
        if let u = message.range(of: "Using ") {
            let w = message[u.upperBound...].prefix(4).uppercased()
            if w.hasPrefix("BATT") { onBatt = true } else if w.hasPrefix("AC") { onBatt = false }
        }
        var charge: Int?
        if let c = message.range(of: "Charge:") {
            let digits = message[c.upperBound...].drop(while: { $0 == " " }).prefix(while: \.isNumber)
            charge = Int(digits)
        }
        return (charge, onBatt)
    }

    /// 'Clamshell Sleep' from "Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=…".
    static func quoted(after marker: String, in s: String) -> String? {
        guard let r = s.range(of: marker) else { return nil }
        let tail = s[r.upperBound...]
        guard let a = tail.firstIndex(of: "'") else { return nil }
        let after = tail[tail.index(after: a)...]
        guard let b = after.firstIndex(of: "'") else { return nil }
        return String(after[..<b])
    }

    /// Text between "due to" and "Using" of a wake line.
    static func wakeReason(_ message: String) -> String {
        guard let r = message.range(of: "due to ") else { return "" }
        var tail = message[r.upperBound...]
        if let u = tail.range(of: " Using ") { tail = tail[..<u.lowerBound] }
        return tail.trimmingCharacters(in: CharacterSet(charactersIn: " :/"))
    }

    static func shutdownCode(in s: String) -> Int? {
        guard let r = s.range(of: #"[Cc]ause:?\s*(-?\d+)"#, options: .regularExpression) else { return nil }
        let digits = s[r].drop(while: { !$0.isNumber && $0 != "-" })
        return Int(digits)
    }

    /// `nvram -p`: name → value.
    static func parseNVRAM(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            out[String(line[..<tab])] = String(line[line.index(after: tab)...])
        }
        return out
    }
}

// MARK: - Shutdown cause

/// Decodes "Previous shutdown cause" codes (fixed, documented by Apple support and long-standing community lists).
struct ShutdownCause: Equatable, Sendable {
    var code: Int
    var unexpected: Bool { code != 5 && code != 7 }

    enum Group: String { case normal, forced, powerLoss, thermal, battery, hardware }

    var group: Group {
        switch code {
        case 5, 7: return .normal
        case 3: return .forced
        case 0: return .powerLoss
        case -3, -86, -95, -74, -84, -71, -100, -101: return .thermal
        case -60, -61, -62, -102, -103, -104: return .battery
        default: return .hardware
        }
    }

    var explanation: String {
        switch group {
        case .normal: return L.s("power.cause.normal", "Normal shut-down from the menu or by software.")
        case .forced: return L.s("power.cause.forced", "The power button was held down to force the Mac off.")
        case .powerLoss: return L.s("power.cause.powerLoss", "Power was lost (cable pulled, power cut, or the battery ran out).")
        case .thermal: return L.s("power.cause.thermal", "The Mac turned itself off because a part got too hot (code {0}).", code)
        case .battery: return L.s("power.cause.battery", "The battery or its power management stopped the Mac (code {0}).", code)
        case .hardware: return L.s("power.cause.hardware", "A hardware or system protection stopped the Mac (code {0}).", code)
        }
    }
}

// MARK: - `log show` and `last` parsing

enum PowerLogParsing {
    static let logShowFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Pmset.posix; f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()

    /// Lines of `log show --style compact --predicate 'eventMessage CONTAINS "Previous shutdown cause"'`:
    /// "2026-11-19 08:28:52.123 Df kernel[0:0] Previous shutdown cause: 5".
    static func parseShutdownCauses(_ text: String) -> [(date: Date, code: Int)] {
        var out: [(Date, Int)] = []
        for line in text.components(separatedBy: .newlines) where line.contains("Previous shutdown cause") {
            guard let d = logShowFormatter.date(from: String(line.prefix(19))) else { continue }
            if let r = line.range(of: "Previous shutdown cause:") {
                let n = line[r.upperBound...].trimmingCharacters(in: .whitespaces).prefix(while: { $0.isNumber || $0 == "-" })
                if let code = Int(n) { out.append((d, code)) }
            }
        }
        return out
    }

    /// Parses `last` output (reboot, shutdown and console logins). Lines carry no year: the most recent
    /// past occurrence relative to `now` is used.
    static func parseLast(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> [PowerEvent] {
        var out: [PowerEvent] = []
        // The weekday is dropped: it only matches the real year, and the year is guessed.
        let f = DateFormatter(); f.locale = Pmset.posix; f.timeZone = calendar.timeZone; f.dateFormat = "MMM d HH:mm yyyy"
        let year = calendar.component(.year, from: now)
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("wtmp begins") { continue }
            let kind: PowerEventKind
            var user = ""
            if line.hasPrefix("reboot") { kind = .start }
            else if line.hasPrefix("shutdown") { kind = .shutdown }
            else if line.contains(" console ") {
                kind = .login
                user = String(line.split(separator: " ").first ?? "")
            } else { continue }
            guard let r = line.range(of: #"(Mon|Tue|Wed|Thu|Fri|Sat|Sun) +[A-Z][a-z]{2} +\d{1,2} \d{2}:\d{2}"#, options: .regularExpression) else { continue }
            let stamp = line[r].split(separator: " ").dropFirst().joined(separator: " ")
            guard var d = f.date(from: "\(stamp) \(year)") else { continue }
            if d > now.addingTimeInterval(86400), let prev = f.date(from: "\(stamp) \(year - 1)") { d = prev }
            out.append(PowerEvent(date: d, kind: kind, detail: user))
            if kind == .login, line.contains(" - "), let lr = line.range(of: #" - (\d{2}):(\d{2}) +\((?:(\d+)\+)?(\d{2}):(\d{2})\)"#, options: .regularExpression) {
                // "radu console Thu Nov 19 08:29 - 10:12  (01:43)" → logout at login + duration
                let durText = line[lr].split(separator: "(").last?.dropLast() ?? ""
                var days = 0.0
                var hm = String(durText)
                if let plus = hm.firstIndex(of: "+") { days = Double(hm[..<plus]) ?? 0; hm = String(hm[hm.index(after: plus)...]) }
                let parts = hm.split(separator: ":").compactMap { Double($0) }
                if parts.count == 2 {
                    let end = d.addingTimeInterval(days * 86400 + parts[0] * 3600 + parts[1] * 60)
                    out.append(PowerEvent(date: end, kind: .logout, detail: user))
                }
            }
        }
        return out
    }
}
