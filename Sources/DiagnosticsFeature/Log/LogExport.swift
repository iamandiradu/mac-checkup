import Foundation
import AppKit
import CheckupCore

public enum LogExport {
    /// UTF-8 CSV with a BOM (for Excel): every stored occurrence, not only grouped rows. Pure.
    public static func csv(_ events: [LogEvent]) -> String {
        let iso = DateFormatter(); iso.locale = Locale(identifier: "en_US_POSIX"); iso.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        var out = "\u{FEFF}" + ReportExporter.csvLine(["When", "Level", "Process", "Subsystem", "Category", "ID", "Message"]) + "\n"
        for e in events.sorted(by: { $0.date > $1.date }) {
            let id = Grouping.shortHash(e.formatString?.isEmpty == false ? e.formatString! : Grouping.template(e.message))
            out += ReportExporter.csvLine([iso.string(from: e.date), String(describing: e.level), e.process, e.subsystem ?? "",
                                           e.category ?? "", id, e.message]) + "\n"
        }
        return out
    }

    @MainActor
    static func exportCSV(_ events: [LogEvent]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacCheckup_Log_\(AppPaths.fileStamp()).csv"
        panel.directoryURL = AppPaths.reportsEffective
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try csv(events).data(using: .utf8)?.write(to: url, options: .atomic)
            ActivityLog.shared.add(tool: L.s("diag.log.exportTool", "Log export"), note: url.lastPathComponent, kind: .ok)
            ReportExporter.reveal(url)
        } catch {
            Confirm.inform(title: L.s("diag.log.exportFailed", "The file could not be saved."), message: error.localizedDescription)
        }
    }

    @MainActor
    static func exportHTML(_ r: LogScanResult, hideHarmless: Bool) {
        let rows = r.groups.filter { !(hideHarmless && KnowledgeBase.isHarmless($0)) }.prefix(500).map { g -> [String] in
            [Format.date(g.last, time: true), g.level.label, Headline.forGroup(g), g.process, String(g.count)]
        }
        let section = ReportSection(id: "log", title: L.s("diag.log.title", "System log"),
                                    summary: L.s("diag.log.summaryLine", "{0} messages in {1} groups", r.total, r.groups.count),
                                    table: ReportTable(headers: [L.s("diag.log.col.when", "When"), L.s("diag.log.col.level", "Level"),
                                                                 L.s("diag.log.col.what", "What happened"), L.s("diag.log.col.process", "Process"),
                                                                 L.s("diag.log.col.count", "Count")], rows: Array(rows)))
        let doc = ReportDocument(title: L.s("diag.log.title", "System log"), subtitle: Format.date(r.interval.start, time: true) + " – " + Format.date(r.interval.end, time: true), sections: [section])
        guard let url = ReportExporter.askDestination(name: "Log", kind: .html) else { return }
        do { try ReportExporter.write(doc, kind: .html, to: url); ReportExporter.reveal(url) } catch {
            Confirm.inform(title: L.s("diag.log.exportFailed", "The file could not be saved."), message: error.localizedDescription)
        }
    }

    static func openConsole(file: URL? = nil) {
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        if let file {
            NSWorkspace.shared.open([file], withApplicationAt: console, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.openApplication(at: console, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// Search query without user names, home paths or private tokens.
    public static func searchQuery(process: String, message: String) -> String {
        var m = Headline.collapsePrivate(message).replacingOccurrences(of: "<private>", with: "")
        m = Grouping.template(m).replacingOccurrences(of: "<path>", with: "").replacingOccurrences(of: "<uuid>", with: "")
            .replacingOccurrences(of: "<hex>", with: "").replacingOccurrences(of: "<n>", with: "")
        m = m.replacingOccurrences(of: NSUserName(), with: "")
        m = m.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if m.count > 100 { m = String(m.prefix(100)) }
        return "macOS \(process) \(m)".trimmingCharacters(in: .whitespaces)
    }
}
