import Foundation

/// Self-contained HTML report (inline CSS, print rules, inline SVG marks instead of emoji).
public enum HTMLReport {
    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func cssClass(_ s: Severity?) -> String {
        switch s { case .ok?: "ok"; case .info?: "info"; case .warning?: "warn"; case .critical?: "crit"; default: "none" }
    }

    static func tag(_ s: Severity) -> String {
        switch s {
        case .ok: L.s("core.report.pass", "PASS")
        case .info: L.s("core.report.info", "INFO")
        case .warning: L.s("core.report.warning", "WARNING")
        case .critical: L.s("core.report.critical", "PROBLEM")
        case .notTested: L.s("core.report.notTested", "NOT TESTED")
        }
    }

    static func mark(_ s: Severity) -> String {
        let color = ["#9aa1ac", "#1e9e52", "#2f7bf6", "#d98200", "#d92d20"][s.rawValue]
        return "<svg width=\"10\" height=\"10\" viewBox=\"0 0 10 10\" aria-hidden=\"true\"><circle cx=\"5\" cy=\"5\" r=\"5\" fill=\"\(color)\"/></svg>"
    }

    public static func render(_ doc: ReportDocument) -> String {
        var h = """
        <!DOCTYPE html><html lang="\(LanguageStore.shared.current)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(doc.title))</title>
        <style>
        body{font:14px -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;color:#1b1f24;background:#f4f5f7;margin:0;padding:24px}
        .wrap{max-width:900px;margin:0 auto}
        h1{font-size:24px;margin:0 0 4px}.sub{color:#5b6470;margin:2px 0}
        .badge{display:inline-block;padding:4px 10px;border-radius:12px;font-weight:600;margin:10px 0}
        .card{background:#fff;border:1px solid #e3e6ea;border-radius:10px;padding:14px 16px;margin:12px 0;break-inside:avoid}
        .card h2{font-size:16px;margin:0 0 6px;display:flex;align-items:center;gap:8px}
        .tag{font-size:11px;font-weight:700;padding:2px 8px;border-radius:10px;margin-left:auto}
        .ok{color:#1e9e52;background:#e6f6ec}.info{color:#2f7bf6;background:#e8f0fe}.warn{color:#b86e00;background:#fdf1dc}
        .crit{color:#d92d20;background:#fde8e6}.none{color:#5b6470;background:#eceef1}
        table{border-collapse:collapse;width:100%;margin-top:6px}td,th{padding:4px 8px;border-bottom:1px solid #eef0f2;text-align:left;vertical-align:top}
        td.k{color:#5b6470;width:38%}th{font-weight:600;color:#5b6470}
        .note{color:#5b6470;margin:6px 0 0}.foot{color:#7a828c;font-size:12px;margin-top:18px;text-align:center}
        @media print{body{background:#fff;padding:0}.card{border-color:#ccc}}
        </style></head><body><div class="wrap">
        <h1>\(escape(doc.title))</h1>
        """
        if let w = ReportBranding.headerLine { h += "<p class=\"sub\"><strong>\(escape(w))</strong></p>" }
        if let sub = doc.subtitle { h += "<p class=\"sub\">\(escape(sub))</p>" }
        h += "<p class=\"sub\">\(escape(Format.date(doc.generated, time: true))) · Mac Checkup \(escape(AppVersion.display))</p>"
        if let o = doc.overall { h += "<div class=\"badge \(cssClass(o.severity))\">\(escape(o.text))</div>" }
        for s in doc.sections {
            h += "<div class=\"card\"><h2>"
            if let sev = s.severity { h += mark(sev) }
            h += escape(s.title)
            if let sev = s.severity { h += "<span class=\"tag \(cssClass(sev))\">\(escape(tag(sev)))</span>" }
            h += "</h2>"
            if let summary = s.summary { h += "<p>\(escape(summary))</p>" }
            if let svg = s.figure?.svg { h += svg }
            if !s.rows.isEmpty {
                h += "<table>"
                for r in s.rows {
                    h += "<tr><td class=\"k\">\(escape(r.label))</td><td>\(r.severity.map(mark) ?? "") \(escape(r.value))</td></tr>"
                }
                h += "</table>"
            }
            if let t = s.table {
                h += "<table><tr>" + t.headers.map { "<th>\(escape($0))</th>" }.joined() + "</tr>"
                for row in t.rows { h += "<tr>" + row.map { "<td>\(escape($0))</td>" }.joined() + "</tr>" }
                h += "</table>"
            }
            for n in s.notes { h += "<p class=\"note\">\(escape(n))</p>" }
            if let d = s.duration { h += "<p class=\"note\">\(escape(Format.duration(d)))</p>" }
            h += "</div>"
        }
        h += "<p class=\"foot\">\(escape(ReportBranding.footer))</p></div></body></html>"
        return h
    }
}
