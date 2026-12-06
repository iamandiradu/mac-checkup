import Foundation

/// Shared status scale used by pills, health checks, problems and reports.
public enum Severity: Int, Codable, Comparable, CaseIterable, Sendable {
    case notTested = 0
    case ok = 1
    case info = 2
    case warning = 3
    case critical = 4

    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

    /// Worst (highest) severity of a list; `.notTested` for an empty list.
    public static func worst(_ list: [Severity]) -> Severity { list.max() ?? .notTested }
}

/// What a problem row or a health-check row can jump to.
public enum JumpAction: Codable, Equatable, Sendable {
    /// Navigate to an in-app page (PageID raw value) with an optional target (e.g. a tab name or host).
    case page(String, target: String?)
    /// Open a URL (System Settings deep link, web page, file URL).
    case url(String)
    /// Open an auxiliary window by id.
    case window(String)
}

/// One plain-language problem, shown problems-first on pages and in "Needs attention" lists.
public struct Problem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var severity: Severity
    public var title: String
    public var explanation: String
    public var actionTitle: String?
    public var action: JumpAction?

    public init(id: String, severity: Severity, title: String, explanation: String = "",
                actionTitle: String? = nil, action: JumpAction? = nil) {
        self.id = id; self.severity = severity; self.title = title; self.explanation = explanation
        self.actionTitle = actionTitle; self.action = action
    }
}

/// Generic load state for page sections. Every screen must handle all five.
public enum LoadState<Value> {
    case loading
    case loaded(Value)
    case empty(String)
    case failed(String)
    /// The data needs a permission the user has not granted; `hint` says which and `action` opens the right pane.
    case noPermission(hint: String, action: JumpAction?)

    public var value: Value? { if case .loaded(let v) = self { return v }; return nil }
}
