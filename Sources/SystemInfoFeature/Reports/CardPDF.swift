import Foundation
import CoreGraphics
import CoreText
import AppKit
import CheckupCore

/// "OnePage" template of the Hardware report: the page's cards in two columns, like the app, with the shared
/// branded footer and page numbers. A card that does not fit the rest of a column moves to the other column or
/// the next page; a card taller than a whole column is split ("continued").
enum CardPDF {
    static let margin: CGFloat = 36
    static let gap: CGFloat = 12
    static let pad: CGFloat = 9
    static let gray = CGColor(gray: 0.42, alpha: 1)
    static let black = CGColor(gray: 0.08, alpha: 1)
    static let border = CGColor(gray: 0.84, alpha: 1)

    static func color(_ s: Severity) -> CGColor {
        switch s {
        case .critical: return CGColor(red: 0.85, green: 0.18, blue: 0.13, alpha: 1)
        case .warning: return CGColor(red: 0.80, green: 0.48, blue: 0, alpha: 1)
        case .ok: return CGColor(red: 0.12, green: 0.62, blue: 0.32, alpha: 1)
        default: return gray
        }
    }

    static func text(_ s: String, size: CGFloat, bold: Bool = false, color: CGColor = black) -> NSAttributedString {
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: s, attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
                                                          .foregroundColor: NSColor(cgColor: color) ?? .black, .paragraphStyle: para])
    }

    static func height(_ a: NSAttributedString, width: CGFloat) -> CGFloat {
        let fs = CTFramesetterCreateWithAttributedString(a)
        return ceil(CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil).height)
    }

    /// One drawable line of a card.
    enum Line {
        case title(NSAttributedString, Severity?)
        case summary(NSAttributedString)
        case figure(ReportFigure)
        case row(NSAttributedString, NSAttributedString)
        case note(NSAttributedString)

        func height(width: CGFloat) -> CGFloat {
            switch self {
            case .title(let a, _): return CardPDF.height(a, width: width - 12) + 4
            case .summary(let a), .note(let a): return CardPDF.height(a, width: width) + 3
            case .figure(let f): return f.height + 6
            case .row(let l, let v): return max(CardPDF.height(l, width: width * 0.42 - 4), CardPDF.height(v, width: width * 0.58)) + 2
            }
        }
    }

    static func lines(_ s: ReportSection, continued: Bool = false) -> [Line] {
        var out: [Line] = [.title(text(s.title, size: 11, bold: true), s.severity)]
        if let sum = s.summary, !sum.isEmpty { out.append(.summary(text(sum, size: 8.5, color: gray))) }
        if let f = s.figure { out.append(.figure(f)) }
        for r in s.rows {
            out.append(.row(text(r.label, size: 8, color: gray), text(r.value, size: 8, color: (r.severity ?? .ok) >= .warning ? color(r.severity!) : black)))
        }
        if let t = s.table { for row in t.rows { out.append(.row(text(row.first ?? "", size: 8, color: gray), text(row.dropFirst().joined(separator: " · "), size: 8))) } }
        for n in s.notes { out.append(.note(text(n, size: 7.5, color: gray))) }
        return out
    }

    static func render(_ doc: ReportDocument, to url: URL, branding: Branding) throws {
        var box = CGRect(origin: .zero, size: PDFReport.pageSize)
        let info: [CFString: Any] = [kCGPDFContextTitle: doc.title, kCGPDFContextAuthor: "Mac Checkup", kCGPDFContextCreator: "Mac Checkup \(AppVersion.display)"]
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw PDFReport.RenderError.cannotCreate }
        let page = box
        let colW = (page.width - margin * 2 - gap) / 2
        let inner = colW - pad * 2
        let bottom = page.height - margin - 20
        var pageNo = 0
        var colY: [CGFloat] = [0, 0]

        func draw(_ a: NSAttributedString, x: CGFloat, top: CGFloat, width: CGFloat) {
            let h = height(a, width: width) + 2
            let rect = CGRect(x: x, y: page.height - top - h, width: width, height: h)
            let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(a), CFRange(), CGPath(rect: rect, transform: nil), nil)
            CTFrameDraw(frame, ctx)
        }

        func endPage() {
            draw(text(branding.footer, size: 8, color: gray), x: margin, top: page.height - margin + 4, width: page.width * 0.6)
            let num = text(L.s("core.report.page", "Page {0}", pageNo), size: 8, color: gray)
            draw(num, x: page.width - margin - 60, top: page.height - margin + 4, width: 60)
            ctx.endPDFPage()
        }

        func beginPage(first: Bool) {
            ctx.beginPDFPage(nil)
            pageNo += 1
            var y = margin
            if first {
                let title = text(doc.title, size: 20, bold: true)
                draw(title, x: margin, top: y, width: page.width - margin * 2); y += height(title, width: page.width) + 2
                if let b = branding.headerLine { let a = text(b, size: 10, bold: true); draw(a, x: margin, top: y, width: page.width - margin * 2); y += height(a, width: page.width) + 2 }
                if let s = doc.subtitle { let a = text(s, size: 10, color: gray); draw(a, x: margin, top: y, width: page.width - margin * 2); y += height(a, width: page.width - margin * 2) + 2 }
                let d = text(Format.date(doc.generated, time: true), size: 8.5, color: gray)
                draw(d, x: margin, top: y, width: page.width - margin * 2); y += 16
            }
            colY = [y, y]
        }

        // Split each section into card chunks that fit one column.
        let maxCard = bottom - margin - 120
        var cards: [[Line]] = []
        for s in doc.sections {
            var current: [Line] = []
            var h: CGFloat = pad * 2
            for line in lines(s) {
                let lh = line.height(width: inner)
                if h + lh > maxCard, current.count > 1 {
                    cards.append(current)
                    current = [.title(text(s.title + " " + L.s("sysinfo.report.continued", "(continued)"), size: 11, bold: true), nil)]
                    h = pad * 2 + current[0].height(width: inner)
                }
                current.append(line); h += lh
            }
            if !current.isEmpty { cards.append(current) }
        }

        beginPage(first: true)
        for card in cards {
            let h = card.reduce(pad * 2) { $0 + $1.height(width: inner) }
            var col = colY[0] <= colY[1] ? 0 : 1
            if colY[col] + h > bottom {
                col = 1 - col
                if colY[col] + h > bottom { endPage(); beginPage(first: false); col = 0 }
            }
            let x = margin + CGFloat(col) * (colW + gap)
            let top = colY[col]
            let rect = CGRect(x: x, y: page.height - top - h, width: colW, height: h)
            ctx.setStrokeColor(border); ctx.setLineWidth(0.6)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)); ctx.strokePath()
            var y = top + pad
            for line in card {
                let lh = line.height(width: inner)
                switch line {
                case .title(let a, let sev):
                    if let sev {
                        ctx.setFillColor(color(sev))
                        ctx.fillEllipse(in: CGRect(x: x + pad, y: page.height - y - 10, width: 6, height: 6))
                        draw(a, x: x + pad + 10, top: y, width: inner - 10)
                    } else { draw(a, x: x + pad, top: y, width: inner) }
                case .summary(let a), .note(let a): draw(a, x: x + pad, top: y, width: inner)
                case .figure(let f):
                    let fr = CGRect(x: x + pad, y: page.height - y - f.height, width: inner, height: f.height)
                    ctx.saveGState(); f.draw(ctx, fr); ctx.restoreGState()
                case .row(let l, let v):
                    draw(l, x: x + pad, top: y, width: inner * 0.42 - 4)
                    draw(v, x: x + pad + inner * 0.42, top: y, width: inner * 0.58)
                }
                y += lh
            }
            colY[col] = top + h + gap
        }
        endPage()
        ctx.closePDF()
    }
}
