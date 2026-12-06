import Foundation
import CheckupCore

/// Unified log message types (`messageType` in ndjson: names or numbers).
public enum LogLevel: Int, Codable, Comparable, CaseIterable, Sendable {
    case debug = 0, info = 1, `default` = 2, error = 3, fault = 4
    public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }

    /// Value of `messageType` in predicates.
    public var predicateValue: Int {
        switch self { case .default: return 0; case .info: return 1; case .debug: return 2; case .error: return 16; case .fault: return 17 }
    }

    static func from(_ v: Any?) -> LogLevel? {
        if let s = v as? String {
            switch s.lowercased() {
            case "fault": return .fault
            case "error": return .error
            case "default", "notice": return .default
            case "info": return .info
            case "debug": return .debug
            default: return nil
            }
        }
        if let n = v as? Int {
            switch n { case 17: return .fault; case 16: return .error; case 0: return .default; case 1: return .info; case 2: return .debug; default: return nil }
        }
        return nil
    }

    var label: String {
        switch self {
        case .fault: return L.s("diag.log.level.fault", "Fault")
        case .error: return L.s("diag.log.level.error", "Error")
        case .default: return L.s("diag.log.level.default", "Notice")
        case .info: return L.s("diag.log.level.info", "Info")
        case .debug: return L.s("diag.log.level.debug", "Debug")
        }
    }
}

public struct LogEvent: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var date: Date
    public var level: LogLevel
    public var process: String
    public var subsystem: String?
    public var category: String?
    public var message: String
    public var formatString: String?
    public var senderImagePath: String?
    public var pid: Int?
    public var threadID: Int?
    public var bootUUID: String?
    public var activityID: Int?

    public init(id: String, date: Date, level: LogLevel, process: String, subsystem: String? = nil, category: String? = nil,
                message: String, formatString: String? = nil, senderImagePath: String? = nil, pid: Int? = nil,
                threadID: Int? = nil, bootUUID: String? = nil, activityID: Int? = nil) {
        self.id = id; self.date = date; self.level = level; self.process = process; self.subsystem = subsystem
        self.category = category; self.message = message; self.formatString = formatString
        self.senderImagePath = senderImagePath; self.pid = pid; self.threadID = threadID; self.bootUUID = bootUUID; self.activityID = activityID
    }
}

public enum LogParser {
    /// Parses one line of `log show --style ndjson`. Non-JSON lines (headers, errors) return nil.
    public static func event(ndjsonLine: String) -> LogEvent? {
        let trimmed = ndjsonLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let t = o["eventType"] as? String, t != "logEvent" { return nil }
        guard let ts = o["timestamp"] as? String, let date = parseDate(ts) else { return nil }
        let level = LogLevel.from(o["messageType"]) ?? .default
        let path = o["processImagePath"] as? String ?? ""
        var process = (path as NSString).lastPathComponent
        if process.isEmpty { process = path.isEmpty ? "?" : path }
        let message = o["eventMessage"] as? String ?? ""
        let subsystem = (o["subsystem"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let category = (o["category"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let pid = o["processID"] as? Int
        let trace = o["traceID"].map { "\($0)" } ?? ""
        let mach = o["machTimestamp"].map { "\($0)" } ?? ts
        return LogEvent(id: "\(mach)-\(pid ?? 0)-\(trace)", date: date, level: level, process: process, subsystem: subsystem,
                        category: category, message: message, formatString: o["formatString"] as? String,
                        senderImagePath: o["senderImagePath"] as? String, pid: pid, threadID: o["threadID"] as? Int,
                        bootUUID: o["bootUUID"] as? String, activityID: o["activityIdentifier"] as? Int)
    }

    /// "2026-12-06 02:01:01.233140+0100"
    static func parseDate(_ s: String) -> Date? {
        if let d = micro.date(from: s) { return d }
        if let d = milli.date(from: s) { return d }
        return plain.date(from: s)
    }
    private static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f; return d
    }
    private static let micro = formatter("yyyy-MM-dd HH:mm:ss.SSSSSSZ")
    private static let milli = formatter("yyyy-MM-dd HH:mm:ss.SSSZ")
    private static let plain = formatter("yyyy-MM-dd HH:mm:ssZ")
}

/// Headline per row: KB title, else the first sentence of the message (private redactions collapsed),
/// else "process – subsystem".
public enum Headline {
    public static func make(message: String, process: String, subsystem: String?, maxLength: Int = 140) -> String {
        var m = collapsePrivate(message).trimmingCharacters(in: .whitespacesAndNewlines)
        if let nl = m.firstIndex(of: "\n") { m = String(m[..<nl]) }
        if let end = sentenceEnd(m) { m = String(m[..<end]) }
        let meaningful = m.replacingOccurrences(of: "<private>", with: "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if meaningful.count < 4 {
            return [process, subsystem].compactMap { $0 }.joined(separator: " – ")
        }
        if m.count > maxLength { m = String(m.prefix(maxLength - 1)) + "…" }
        return m
    }

    /// "<private> <private>, <private>" → "<private>".
    public static func collapsePrivate(_ s: String) -> String {
        guard s.contains("<private>") else { return s }
        guard let re = try? NSRegularExpression(pattern: #"<private>(?:[\s,;:/]*<private>)+"#) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "<private>")
    }

    static func sentenceEnd(_ s: String) -> String.Index? {
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "." || c == "!" || c == "?" {
                let next = s.index(after: i)
                if next == s.endIndex { return next }
                if s[next] == " " {
                    // avoid cutting at version numbers / abbreviations like "e.g."
                    let prev = i > s.startIndex ? s[s.index(before: i)] : " "
                    if prev.isLetter || prev == ")" || prev == "\"" { if s.distance(from: s.startIndex, to: i) > 20 { return next } }
                }
            }
            i = s.index(after: i)
        }
        return nil
    }
}
