import Foundation
import CheckupCore

/// Pure scoring of Health Check results (unit-tested).
/// Only "judged" results count (ok / warning / critical); `info` and `notTested` rows are listed but left out,
/// and the verdict says so (SMD Win rule: the dial counts only what could be judged).
enum HealthScore {
    struct Counts: Equatable {
        var ok = 0, warning = 0, critical = 0, info = 0, notTested = 0
        var judged: Int { ok + warning + critical }
        var problems: Int { warning + critical }
    }

    static func counts(_ results: [HealthCheckResult]) -> Counts {
        var c = Counts()
        for r in results {
            switch r.severity {
            case .ok: c.ok += 1
            case .warning: c.warning += 1
            case .critical: c.critical += 1
            case .info: c.info += 1
            case .notTested: c.notTested += 1
            }
        }
        return c
    }

    /// 0…100: share of judged checks that passed; a warning counts half. 0 when nothing could be judged.
    static func score(_ results: [HealthCheckResult]) -> Int {
        let c = counts(results)
        guard c.judged > 0 else { return 0 }
        return Int((100 * (Double(c.ok) + 0.5 * Double(c.warning)) / Double(c.judged)).rounded())
    }

    /// Worst judged severity and the headline ("Healthy · nothing to fix", "Mostly healthy · 2 things to check", "3 things to fix").
    static func verdict(_ results: [HealthCheckResult]) -> (severity: Severity, headline: String) {
        let c = counts(results)
        if c.judged == 0 { return (.notTested, L.s("dash.health.verdict.none", "Not checked yet")) }
        if c.critical > 0 {
            return (.critical, c.problems == 1 ? L.s("dash.health.verdict.fix1", "1 thing to fix") : L.s("dash.health.verdict.fixN", "{0} things to fix", c.problems))
        }
        if c.warning > 0 {
            return (.warning, c.warning == 1 ? L.s("dash.health.verdict.check1", "Mostly healthy · 1 thing to check")
                                             : L.s("dash.health.verdict.checkN", "Mostly healthy · {0} things to check", c.warning))
        }
        return (.ok, L.s("dash.health.verdict.healthy", "Healthy · nothing to fix"))
    }

    /// One sentence under the headline.
    static func verdictDetail(_ results: [HealthCheckResult]) -> String {
        let c = counts(results)
        var text: String
        if c.judged == 0 { text = L.s("dash.health.detail.none", "Run the check to see how this Mac is doing. Nothing is changed on the Mac.") }
        else if c.critical > 0 { text = L.s("dash.health.detail.fix", "Start with the first item in the list: it is the most important.") }
        else if c.warning > 0 { text = L.s("dash.health.detail.check", "Nothing is broken; a few things are worth a look when you have time.") }
        else if c.notTested > 0 { text = L.s("dash.health.detail.missing", "Everything checked looks good. Run the missing tests for a complete picture.") }
        else { text = L.s("dash.health.detail.good", "Everything checked looks good.") }
        if c.judged > 0, c.notTested + c.info > 0 {
            text += " " + L.s("dash.health.detail.dial", "The score counts the {0} checks that could be judged; {1} not tested and {2} for information only are left out.", c.judged, c.notTested, c.info)
        }
        return text
    }

    /// Problems first (critical, warning), then information, not tested, and OK; inside a rank by group, then input order.
    static func ordered(_ results: [HealthCheckResult]) -> [HealthCheckResult] {
        func rank(_ s: Severity) -> Int {
            switch s { case .critical: 0; case .warning: 1; case .info: 2; case .notTested: 3; case .ok: 4 }
        }
        return results.enumerated().sorted { a, b in
            let ra = rank(a.element.severity), rb = rank(b.element.severity)
            if ra != rb { return ra < rb }
            if a.element.group != b.element.group { return a.element.group.rawValue < b.element.group.rawValue }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// The "Needs attention" list: warnings and criticals, most important first.
    static func problems(_ results: [HealthCheckResult]) -> [HealthCheckResult] {
        ordered(results).filter { $0.severity >= .warning }
    }

    /// Group status line ("All clear", "2 to check", "1 warning", "3 OK · 1 not tested").
    static func groupStatus(_ results: [HealthCheckResult]) -> (severity: Severity, text: String) {
        let c = counts(results)
        if c.critical > 0 { return (.critical, c.critical == 1 ? L.s("dash.health.group.crit1", "1 problem") : L.s("dash.health.group.critN", "{0} problems", c.critical)) }
        if c.warning > 0 { return (.warning, L.s("dash.health.group.check", "{0} to check", c.warning)) }
        if c.notTested > 0 { return (.notTested, L.s("dash.health.group.partial", "{0} OK · {1} not tested", c.ok, c.notTested)) }
        return (.ok, L.s("dash.health.group.clear", "All clear"))
    }

    /// Plain-text report ("Copy report").
    static func plainText(_ results: [HealthCheckResult], date: Date?) -> String {
        let v = verdict(results)
        var lines = [L.s("dash.window.health-check", "System Health Check") + (date.map { " · " + Format.date($0, time: true) } ?? ""),
                     v.headline + " · " + L.s("dash.health.scoreLine", "score {0}/100", score(results)), ""]
        for g in HealthGroup.allCases {
            let rows = results.filter { $0.group == g }
            guard !rows.isEmpty else { continue }
            lines.append(g.title.uppercased())
            for r in rows { lines.append(line(r)) }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func line(_ r: HealthCheckResult) -> String {
        "[\(severityWord(r.severity))] \(r.title): \(r.summary)" + (r.advice.map { " → " + $0 } ?? "")
    }

    static func severityWord(_ s: Severity) -> String {
        switch s {
        case .ok: L.s("core.report.pass", "PASS")
        case .info: L.s("core.report.info", "INFO")
        case .warning: L.s("core.report.warning", "WARNING")
        case .critical: L.s("core.report.critical", "PROBLEM")
        case .notTested: L.s("core.report.notTested", "NOT TESTED")
        }
    }
}
