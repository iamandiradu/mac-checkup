import Foundation
import CheckupCore

/// One knowledge-base entry: how to recognise a unified-log message and what it means in plain words.
/// Texts live in the language packs as `diag.kb.<id>.title|meaning|steps` (steps separated by new lines).
public struct KnowledgeEntry {
    public var id: String
    public var match: (LogEvent) -> Bool
    /// `.critical` = serious, `.warning` = watch, `.ok` = routine.
    public var severity: Severity
    /// Routine macOS noise: hidden by "Hide harmless".
    public var harmless: Bool
    public var page: PageID?
    public var pageTarget: String?

    public var title: String { L.s("diag.kb.\(id).title", id) }
    public var meaning: String { L.s("diag.kb.\(id).meaning", "") }
    public var steps: [String] {
        guard LanguageStore.shared.rawText("diag.kb.\(id).steps", language: "en") != nil else { return [] }
        return L.s("diag.kb.\(id).steps", "").split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public var hasSteps: Bool { LanguageStore.shared.rawText("diag.kb.\(id).steps", language: "en") != nil }
}

public enum KnowledgeBase {
    public static let entries: [KnowledgeEntry] = KnowledgeEntries.all

    private static let byID: [String: KnowledgeEntry] = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    /// First matching entry (entries are ordered from specific to general).
    public static func explain(_ event: LogEvent) -> KnowledgeEntry? {
        entries.first { $0.match(event) }
    }

    public static func entry(id: String?) -> KnowledgeEntry? { id.flatMap { byID[$0] } }

    /// Severity of a group for colouring and charts: KB severity, else by level.
    public static func severity(of group: EventGroup) -> Severity {
        if let e = entry(id: group.kbID) { return e.severity }
        return group.level == .fault ? .critical : group.level == .error ? .warning : .info
    }

    public static func isHarmless(_ group: EventGroup) -> Bool { entry(id: group.kbID)?.harmless ?? false }
}

/// Declarative matcher used to build the entries.
struct KBRule {
    /// Process names (case-insensitive, exact).
    var process: [String] = []
    /// Subsystem prefixes. When both `process` and `subsystem` are given, either one may match.
    var subsystem: [String] = []
    /// At least one of these substrings (case-insensitive) in the message or format string.
    var any: [String] = []
    /// Every inner list must have at least one match.
    var all: [[String]] = []
    var exclude: [String] = []

    func matches(_ e: LogEvent) -> Bool {
        if !process.isEmpty || !subsystem.isEmpty {
            let p = e.process.lowercased()
            let procOK = process.contains { $0.lowercased() == p }
            let subOK = subsystem.contains { s in (e.subsystem ?? "").lowercased().hasPrefix(s.lowercased()) }
            if !(procOK || subOK) { return false }
        }
        if any.isEmpty && all.isEmpty && exclude.isEmpty { return true }
        let text = (e.message + "\n" + (e.formatString ?? "")).lowercased()
        if !exclude.isEmpty, exclude.contains(where: { text.contains($0.lowercased()) }) { return false }
        if !any.isEmpty, !any.contains(where: { text.contains($0.lowercased()) }) { return false }
        for group in all where !group.contains(where: { text.contains($0.lowercased()) }) { return false }
        return true
    }
}
