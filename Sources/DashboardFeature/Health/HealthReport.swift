import Foundation
import AppKit
import CheckupCore

/// Health Check reports: the window's own HTML/PDF export and the "Health summary" section of the combined report.
enum HealthReport {
    static func document(_ record: HealthRunRecord) -> ReportDocument {
        let v = HealthScore.verdict(record.results)
        var sections = [summarySection(record)]
        for g in HealthGroup.allCases {
            let rows = record.results.filter { $0.group == g }
            guard !rows.isEmpty else { continue }
            let status = HealthScore.groupStatus(rows)
            sections.append(ReportSection(
                id: "health.\(g)", title: g.title, severity: status.severity, summary: status.text,
                rows: rows.map { ReportRow($0.title + ($0.tag.map { " (\($0))" } ?? ""), $0.summary, severity: $0.severity) },
                notes: rows.filter { $0.severity >= .warning }.compactMap { r in r.advice.map { "\(r.title): \($0)" } }))
        }
        return ReportDocument(title: L.s("dash.window.health-check", "System Health Check"),
                              subtitle: machineLine(),
                              generated: record.date,
                              overall: (v.headline + " · " + L.s("dash.health.scoreLine", "score {0}/100", HealthScore.score(record.results)), v.severity),
                              sections: sections)
    }

    /// "Health summary" (verdict, score, problem list) for the combined report.
    static func summarySection(_ record: HealthRunRecord) -> ReportSection {
        let v = HealthScore.verdict(record.results)
        let c = HealthScore.counts(record.results)
        let problems = HealthScore.problems(record.results)
        var rows = [
            ReportRow(L.s("dash.report.verdict", "Verdict"), v.headline, severity: v.severity),
            ReportRow(L.s("dash.report.score", "Score"), "\(HealthScore.score(record.results)) / 100"),
            ReportRow(L.s("dash.report.checked", "Checked"), Format.date(record.date, time: true)),
            ReportRow(L.s("dash.report.counts", "Results"),
                      L.s("dash.report.countsValue", "{0} OK · {1} to check · {2} problems · {3} info · {4} not tested", c.ok, c.warning, c.critical, c.info, c.notTested)),
        ]
        rows += problems.map { ReportRow($0.title, $0.summary, severity: $0.severity) }
        return ReportSection(id: "health.summary", title: L.s("dash.report.summary", "Health summary"), severity: v.severity,
                             summary: HealthScore.verdictDetail(record.results), rows: rows,
                             notes: problems.compactMap { p in p.advice.map { "\(p.title): \($0)" } },
                             duration: record.duration)
    }

    static func machineLine() -> String {
        let m = MachineInfo.current
        return [m.marketingName, m.chipName, Sysctl.string("kern.osproductversion").map { "macOS " + $0 }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Asks for a destination and writes the report. Returns the written URL (nil when cancelled).
    @MainActor
    @discardableResult
    static func export(_ record: HealthRunRecord, kind: ReportExporter.Kind) -> URL? {
        guard let url = ReportExporter.askDestination(name: "HealthCheck", kind: kind) else { return nil }
        do {
            try ReportExporter.write(document(record), kind: kind, to: url)
            ActivityLog.shared.add(tool: L.s("dash.window.health-check", "System Health Check"),
                                   note: L.s("dash.report.saved", "Report saved: {0}", url.lastPathComponent))
            ReportExporter.reveal(url)
            return url
        } catch {
            Confirm.inform(title: L.s("dash.report.failed", "The report could not be saved"), message: error.localizedDescription)
            return nil
        }
    }

    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
