import Foundation
import CheckupCore

/// Repeated messages collapsed into one row. The unified log's formatString is the natural
/// equivalent of a Windows event ID.
public struct EventGroup: Identifiable, Equatable, Sendable {
    public var id: String              // group key
    public var process: String
    public var subsystem: String?
    public var category: String?
    public var level: LogLevel
    public var template: String
    public var count: Int
    public var first: Date
    public var last: Date
    public var newest: LogEvent
    /// Knowledge-base entry id, when one matches.
    public var kbID: String?

    /// Short stable hash of the format string, shown as "ID".
    public var shortID: String { Grouping.shortHash(template) }
}

public enum Grouping {
    private static let uuid = try! NSRegularExpression(pattern: #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#)
    private static let hex = try! NSRegularExpression(pattern: #"\b0x[0-9A-Fa-f]+\b"#)
    private static let path = try! NSRegularExpression(pattern: #"(?<![\w<])(?:~|/)(?:[^\s/:,;'"()\[\]]+/)*[^\s/:,;'"()\[\]]*"#)
    private static let number = try! NSRegularExpression(pattern: #"(?<![A-Za-z_])-?\d+(?:\.\d+)?"#)

    /// Pure: replaces UUIDs, hex values, paths and numbers with placeholders so repeats of the same
    /// message group together.
    public static func template(_ message: String) -> String {
        var s = Headline.collapsePrivate(message)
        s = replace(uuid, in: s, with: "<uuid>")
        s = replace(hex, in: s, with: "<hex>")
        s = replace(path, in: s, with: "<path>")
        s = replace(number, in: s, with: "<n>")
        return s
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }

    /// Group key = process, subsystem, category, format string (or message template) and level.
    public static func key(_ e: LogEvent) -> String {
        let t = (e.formatString?.isEmpty == false ? e.formatString! : template(e.message))
        return [e.process, e.subsystem ?? "", e.category ?? "", t, String(e.level.rawValue)].joined(separator: "\u{1F}")
    }

    /// Pure: groups events, newest group first.
    public static func group(_ events: [LogEvent]) -> [EventGroup] {
        var acc = Accumulator()
        for e in events { acc.add(e) }
        return acc.groups()
    }

    /// Incremental grouping used while streaming (keeps counts for every event even beyond the stored cap).
    public struct Accumulator {
        private var map: [String: EventGroup] = [:]
        public init() {}
        public mutating func add(_ e: LogEvent) {
            let k = key(e)
            if var g = map[k] {
                g.count += 1
                if e.date < g.first { g.first = e.date }
                if e.date >= g.last { g.last = e.date; g.newest = e }
                map[k] = g
            } else {
                let t = e.formatString?.isEmpty == false ? e.formatString! : template(e.message)
                map[k] = EventGroup(id: k, process: e.process, subsystem: e.subsystem, category: e.category, level: e.level,
                                    template: t, count: 1, first: e.date, last: e.date, newest: e,
                                    kbID: KnowledgeBase.explain(e)?.id)
            }
        }
        public var count: Int { map.count }
        public func groups() -> [EventGroup] { map.values.sorted { $0.last != $1.last ? $0.last > $1.last : $0.id < $1.id } }
    }

    /// FNV-1a 32-bit, 8 hex digits.
    public static func shortHash(_ s: String) -> String {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h ^= UInt32(b); h = h &* 16777619 }
        return String(format: "%08X", h)
    }
}

extension Headline {
    /// Row headline: knowledge-base title when known, else the first sentence of the newest message.
    public static func forGroup(_ g: EventGroup) -> String {
        if let e = KnowledgeBase.entry(id: g.kbID) { return e.title }
        return make(message: g.newest.message, process: g.process, subsystem: g.subsystem)
    }
}
