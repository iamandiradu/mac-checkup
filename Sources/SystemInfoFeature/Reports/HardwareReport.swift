import Foundation
import CheckupCore

/// Report sections built from the inventory (shared by the Hardware PDF, the full report, "Copy all" and
/// hardware_info.txt). Rows without a value are omitted; tables are only added when they have rows.
public enum ReportSections {
    public static let prefix = "system-info."

    public static func hardware(_ inv: HardwareInventory, now: Date = Date(), withFigures: Bool = true) -> [ReportSection] {
        let cards = Dictionary(uniqueKeysWithValues: InfoCards.all(inv, now: now).map { ($0.id, $0) })
        var out: [ReportSection] = []

        // Machine
        var machine = ReportSection(id: prefix + "machine", title: L.s("sysinfo.report.machine", "Machine"),
                                    summary: [inv.machine.marketingName, inv.machine.chipType].compactMap { $0 }.joined(separator: " · "),
                                    rows: InfoCards.machineFacts(inv, now: now).map { ReportRow($0.label, $0.value) })
        if withFigures { machine.figure = Catalog.illustration(Catalog.machineKey(formFactor: inv.machine.formFactor), inventory: inv).figure(height: 90) }
        let attention = Attention.items(inv, now: now)
        if !attention.isEmpty {
            machine.severity = Severity.worst(attention.map(\.severity))
            machine.notes = attention.map { "• " + $0.title }
        }
        out.append(machine)

        if let c = cards["chip"] {
            var s = section(c, id: "processor", title: L.s("sysinfo.report.processor", "Processor"))
            if withFigures { s.figure = Catalog.illustration(Catalog.chipKey, inventory: inv).figure(height: 90) }
            out.append(s)
        }
        if let c = cards["memory"] { out.append(section(c, id: "memory", title: L.s("sysinfo.card.memory", "Memory"))) }
        out.append(merged([cards["graphics"], cards["displays"]], id: "graphics", title: L.s("sysinfo.report.graphics", "Graphics and displays")))
        if let c = cards["storage"] { out.append(section(c, id: "storage", title: L.s("sysinfo.report.storage", "Storage devices"))) }
        out.append(merged([cards["network"]], id: "network", title: L.s("sysinfo.report.network", "Network interfaces")))
        out.append(merged([cards["power"], cards["bluetooth"], cards["ports"], cards["audio"], cards["camera"]], id: "peripherals", title: L.s("sysinfo.report.peripherals", "Peripherals and power")))
        out.append(merged([cards["macos"], cards["protection"]], id: "os", title: L.s("sysinfo.report.os", "Operating system")))
        return out.filter { !$0.rows.isEmpty || $0.table != nil || $0.summary?.isEmpty == false }
    }

    static func rows(_ c: InfoCard) -> [ReportRow] {
        var r = c.facts.filter { !$0.value.isEmpty }.map { ReportRow($0.label, $0.value, severity: $0.severity) }
        for item in c.items {
            let detail = ([item.subtitle].compactMap { $0 } + item.facts.map { "\($0.label): \($0.value)" }).filter { !$0.isEmpty }.joined(separator: " · ")
            r.append(ReportRow(item.title, detail.isEmpty ? "✓" : detail, severity: item.severity.flatMap { $0 >= .warning ? $0 : nil }))
        }
        return r
    }

    static func section(_ c: InfoCard, id: String, title: String) -> ReportSection {
        ReportSection(id: prefix + id, title: title, severity: c.severity.flatMap { $0 >= .warning ? $0 : nil },
                      summary: [c.headline, c.status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". "),
                      rows: rows(c), notes: c.notes)
    }

    static func merged(_ cards: [InfoCard?], id: String, title: String) -> ReportSection {
        let list = cards.compactMap { $0 }
        var lines: [ReportRow] = []
        var notes: [String] = []
        var summary: [String] = []
        for c in list {
            if list.count > 1 { lines.append(ReportRow(c.title, c.headline ?? "")) } else if let h = c.headline { summary.append(h) }
            lines += rows(c)
            if let s = c.status { summary.append(s) }
            notes += c.notes
        }
        let sev = list.compactMap(\.severity).max()
        return ReportSection(id: prefix + id, title: title, severity: sev.flatMap { $0 >= .warning ? $0 : nil },
                             summary: summary.isEmpty ? nil : summary.joined(separator: ". "),
                             rows: lines.filter { !$0.value.isEmpty || !$0.label.isEmpty }, notes: notes)
    }
}

/// Hardware report (OV-10): the System Information page as a PDF ("OnePage" template).
public enum HardwareReport {
    public static let fileName = "SystemInfo"

    public static func document(_ inv: HardwareInventory, branding: Branding, now: Date = Date()) -> ReportDocument {
        var sections = ReportSections.hardware(inv, now: now)
        if branding.isActive, !sections.isEmpty {
            sections[0].rows.insert(contentsOf: branding.textLines.map { line -> ReportRow in
                let parts = line.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                return ReportRow(parts.first ?? "", parts.count > 1 ? parts[1] : "")
            }, at: 0)
        }
        let subtitle = [inv.machine.marketingName, inv.machine.chipType, inv.memory.totalBytes.map { Format.bytes($0) },
                        inv.os.productVersion.map { "macOS " + $0 }].compactMap { $0 }.joined(separator: " · ")
        return ReportDocument(title: L.s("sysinfo.report.hardwareTitle", "Hardware report"), subtitle: subtitle, generated: now, sections: sections)
    }

    /// Writes the PDF ("OnePage": cards in two columns like the page, branded footer, page numbers).
    public static func exportPDF(_ inv: HardwareInventory, to url: URL, branding: Branding = .current) throws {
        var doc = document(inv, branding: branding)
        // Smaller drawings fit the half-width cards.
        for i in doc.sections.indices where doc.sections[i].figure != nil {
            let key = i == 0 ? Catalog.machineKey(formFactor: inv.machine.formFactor) : Catalog.chipKey
            doc.sections[i].figure = Catalog.illustration(key, inventory: inv).figure(height: 70)
        }
        try CardPDF.render(doc, to: url, branding: branding)
    }

    /// Plain text used by "Copy all" and hardware_info.txt.
    public static func plainText(_ inv: HardwareInventory, branding: Branding) -> String {
        var doc = document(inv, branding: branding)
        doc.sections = ReportSections.hardware(inv, withFigures: false)
        let head = branding.textLines
        return (head.isEmpty ? "" : head.joined(separator: "\n") + "\n\n") + doc.plainText
    }
}

public enum ReportFormat: String, CaseIterable, Sendable { case html, pdf }

/// Full diagnostic/health report (OV-11): this module's hardware sections plus every module's sections.
public enum FullReportComposer {
    public static let fileName = "Report"

    public static func compose(includeModules: Bool = true) async -> ReportDocument {
        let inv = await InventoryStore.shared.inventoryForReport()
        return await compose(inventory: inv, includeModules: includeModules, collect: { await ModuleRegistry.shared.collectReportSections() })
    }

    /// Testable core: `collect` returns the other modules' sections (the registry includes this module too).
    public static func compose(inventory inv: HardwareInventory, includeModules: Bool, now: Date = Date(),
                               collect: () async -> [ReportSection]) async -> ReportDocument {
        let own = ReportSections.hardware(inv, now: now)
        var sections = own
        if includeModules {
            let others = await collect().filter { !$0.id.hasPrefix(ReportSections.prefix) }
            sections += others
        }
        let problems = sections.compactMap(\.severity).filter { $0 >= .warning }
        let worst = Severity.worst(problems)
        let overall: (String, Severity) = problems.isEmpty
            ? (L.s("sysinfo.report.allGood", "Nothing needs attention"), .ok)
            : (L.s("sysinfo.report.toCheck", "{0} areas need attention", problems.count), worst)
        let subtitle = [inv.machine.marketingName, inv.machine.chipType, inv.os.productVersion.map { "macOS " + $0 }].compactMap { $0 }.joined(separator: " · ")
        return ReportDocument(title: L.s("sysinfo.report.fullTitle", "System report"), subtitle: subtitle, generated: now, overall: overall, sections: sections)
    }

    public static func export(_ format: ReportFormat, to url: URL) async throws {
        let doc = await compose(includeModules: true)
        switch format {
        case .html: try HTMLReport.render(doc).write(to: url, atomically: true, encoding: .utf8)
        case .pdf: try PDFReport.render(doc, to: url)
        }
        ActivityLog.shared.add(tool: L.s("sysinfo.report.fullTitle", "System report"), note: url.lastPathComponent)
    }
}
