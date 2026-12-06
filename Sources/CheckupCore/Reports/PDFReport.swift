import Foundation
import CoreGraphics
import CoreText
import AppKit

/// Core Graphics PDF writer with the shared header / footer / pagination, so every report looks the same.
/// Always renders with light colours.
public enum PDFReport {
    /// A4, or US Letter where the locale uses it.
    public static var pageSize: CGSize {
        let region = Locale.current.region?.identifier ?? ""
        return ["US", "CA", "MX"].contains(region) ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
    }

    public enum RenderError: Error { case cannotCreate }

    public static func render(_ doc: ReportDocument, to url: URL, author: String = "Mac Checkup") throws {
        var box = CGRect(origin: .zero, size: pageSize)
        let info: [CFString: Any] = [kCGPDFContextTitle: doc.title, kCGPDFContextAuthor: author, kCGPDFContextCreator: "Mac Checkup \(AppVersion.display)"]
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw RenderError.cannotCreate }
        var w = Writer(ctx: ctx, page: box)
        w.beginPage()
        w.text(doc.title, size: 20, bold: true)
        if let b = ReportBranding.headerLine { w.text(b, size: 10, bold: true) }
        if let s = doc.subtitle { w.text(s, size: 10, color: Writer.gray) }
        w.text(Format.date(doc.generated, time: true), size: 9, color: Writer.gray)
        if let o = doc.overall { w.space(4); w.text(o.text, size: 12, bold: true, color: Writer.color(o.severity)) }
        w.space(8)
        for s in doc.sections { w.section(s) }
        w.endPage()
        ctx.closePDF()
    }

    struct Writer {
        static let gray = CGColor(gray: 0.42, alpha: 1)
        static let black = CGColor(gray: 0.08, alpha: 1)
        static func color(_ s: Severity) -> CGColor {
            switch s {
            case .ok: CGColor(red: 0.12, green: 0.62, blue: 0.32, alpha: 1)
            case .info: CGColor(red: 0.18, green: 0.48, blue: 0.96, alpha: 1)
            case .warning: CGColor(red: 0.80, green: 0.48, blue: 0, alpha: 1)
            case .critical: CGColor(red: 0.85, green: 0.18, blue: 0.13, alpha: 1)
            case .notTested: gray
            }
        }

        let ctx: CGContext
        let page: CGRect
        let margin: CGFloat = 42
        var y: CGFloat = 0          // distance from the top of the page
        var pageNumber = 0
        var contentWidth: CGFloat { page.width - margin * 2 }
        var bottomLimit: CGFloat { page.height - margin - 22 }

        mutating func beginPage() {
            ctx.beginPDFPage(nil)
            pageNumber += 1
            y = margin
        }

        mutating func endPage() {
            let footer = attributed(ReportBranding.footer, size: 8, bold: false, color: Writer.gray)
            draw(footer, x: margin, top: page.height - margin + 4, width: contentWidth * 0.8)
            let num = attributed(L.s("core.report.page", "Page {0}", pageNumber), size: 8, bold: false, color: Writer.gray)
            draw(num, x: page.width - margin - 60, top: page.height - margin + 4, width: 60, align: .right)
            ctx.endPDFPage()
        }

        mutating func ensure(_ height: CGFloat) {
            if y + height > bottomLimit { endPage(); beginPage() }
        }

        mutating func space(_ h: CGFloat) { y += h }

        func attributed(_ s: String, size: CGFloat, bold: Bool, color: CGColor, align: NSTextAlignment = .left) -> NSAttributedString {
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            let para = NSMutableParagraphStyle()
            para.alignment = align; para.lineBreakMode = .byWordWrapping
            return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .black, .paragraphStyle: para])
        }

        func height(_ a: NSAttributedString, width: CGFloat) -> CGFloat {
            let fs = CTFramesetterCreateWithAttributedString(a)
            let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil,
                                                                    CGSize(width: width, height: .greatestFiniteMagnitude), nil)
            return ceil(size.height)
        }

        /// Draws text whose top edge is `top` points below the page top.
        func draw(_ a: NSAttributedString, x: CGFloat, top: CGFloat, width: CGFloat, align: NSTextAlignment = .left) {
            var text = a
            if align != .left, let m = a.mutableCopy() as? NSMutableAttributedString {
                let para = NSMutableParagraphStyle(); para.alignment = align
                m.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: m.length))
                text = m
            }
            let h = height(text, width: width) + 2
            let rect = CGRect(x: x, y: page.height - top - h, width: width, height: h)
            let fs = CTFramesetterCreateWithAttributedString(text)
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
            CTFrameDraw(frame, ctx)
        }

        mutating func text(_ s: String, size: CGFloat, bold: Bool = false, color: CGColor = Writer.black, indent: CGFloat = 0) {
            let a = attributed(s, size: size, bold: bold, color: color)
            let h = height(a, width: contentWidth - indent)
            ensure(h + 2)
            draw(a, x: margin + indent, top: y, width: contentWidth - indent)
            y += h + 3
        }

        mutating func section(_ s: ReportSection) {
            ensure(46)
            ctx.setStrokeColor(CGColor(gray: 0.85, alpha: 1)); ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: margin, y: page.height - y)); ctx.addLine(to: CGPoint(x: page.width - margin, y: page.height - y))
            ctx.strokePath()
            y += 6
            if let sev = s.severity {
                ctx.setFillColor(Writer.color(sev))
                ctx.fillEllipse(in: CGRect(x: margin, y: page.height - y - 11, width: 7, height: 7))
                text(s.title, size: 12, bold: true, indent: 12)
            } else {
                text(s.title, size: 12, bold: true)
            }
            if let summary = s.summary { text(summary, size: 10) }
            if let fig = s.figure {
                ensure(fig.height + 6)
                let rect = CGRect(x: margin, y: page.height - y - fig.height, width: contentWidth, height: fig.height)
                ctx.saveGState(); fig.draw(ctx, rect); ctx.restoreGState()
                y += fig.height + 6
            }
            let labelWidth = contentWidth * 0.36
            for r in s.rows {
                let l = attributed(r.label, size: 9.5, bold: false, color: Writer.gray)
                let v = attributed(r.value, size: 9.5, bold: false, color: r.severity.map { $0 >= .warning ? Writer.color($0) : Writer.black } ?? Writer.black)
                let h = max(height(l, width: labelWidth), height(v, width: contentWidth - labelWidth - 8))
                ensure(h + 2)
                draw(l, x: margin, top: y, width: labelWidth)
                draw(v, x: margin + labelWidth + 8, top: y, width: contentWidth - labelWidth - 8)
                y += h + 3
            }
            if let t = s.table, !t.headers.isEmpty {
                let colW = contentWidth / CGFloat(t.headers.count)
                func line(_ cells: [String], bold: Bool) -> (attrs: [NSAttributedString], h: CGFloat) {
                    let attrs = cells.map { attributed($0, size: 8.5, bold: bold, color: bold ? Writer.gray : Writer.black) }
                    return (attrs, attrs.map { height($0, width: colW - 6) }.max() ?? 10)
                }
                for (i, row) in ([t.headers] + t.rows).enumerated() {
                    let padded = Array((row + Array(repeating: "", count: t.headers.count)).prefix(t.headers.count))
                    let (attrs, h) = line(padded, bold: i == 0)
                    ensure(h + 2)
                    for (c, a) in attrs.enumerated() { draw(a, x: margin + CGFloat(c) * colW, top: y, width: colW - 6) }
                    y += h + 3
                }
            }
            for n in s.notes { text(n, size: 9, color: Writer.gray) }
            y += 8
        }
    }
}

/// Save helpers shared by every exporting page.
public enum ReportExporter {
    public enum Kind: String { case pdf, html, json, csv, txt, zip }

    /// "MacCheckup_<name>_yyyyMMdd_HHmm.<ext>" in the effective report folder.
    public static func defaultURL(name: String, kind: Kind, date: Date = Date()) -> URL {
        AppPaths.reportsEffective.appendingPathComponent("MacCheckup_\(name)_\(AppPaths.fileStamp(date)).\(kind.rawValue)")
    }

    /// Shows a save panel starting in the report folder. Returns nil when cancelled.
    @MainActor
    public static func askDestination(name: String, kind: Kind) -> URL? {
        let panel = NSSavePanel()
        let suggestion = defaultURL(name: name, kind: kind)
        panel.directoryURL = suggestion.deletingLastPathComponent()
        panel.nameFieldStringValue = suggestion.lastPathComponent
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func write(_ doc: ReportDocument, kind: Kind, to url: URL) throws {
        switch kind {
        case .pdf: try PDFReport.render(doc, to: url)
        case .html: try HTMLReport.render(doc).write(to: url, atomically: true, encoding: .utf8)
        default: try doc.plainText.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @MainActor
    public static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    /// CSV line with RFC 4180 quoting.
    public static func csvLine(_ fields: [String]) -> String {
        fields.map { f in
            f.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
        }.joined(separator: ",")
    }
}
