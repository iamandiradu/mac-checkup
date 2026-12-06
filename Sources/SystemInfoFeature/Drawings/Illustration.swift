import Foundation
import CoreGraphics
import CoreText
import AppKit
import SwiftUI
import CheckupCore

/// Colour roles of a drawing. Resolved at draw time per theme (screen) or always light (PDF, HTML).
public enum Role: String, CaseIterable, Sendable {
    case body, bodyDark, edge, screen, screenGlow, substrate, lid, die, dieCore, dieCoreE, gpu, gold, memoryChip, accent, ok, warn, crit, muted, label, labelOnDark

    func hex(dark: Bool) -> String {
        switch (self, dark) {
        case (.body, false): return "#D9DCE1"
        case (.body, true): return "#4A4F57"
        case (.bodyDark, false): return "#A9AEB6"
        case (.bodyDark, true): return "#33373D"
        case (.edge, false): return "#7D838C"
        case (.edge, true): return "#9AA1AC"
        case (.screen, false): return "#1E2530"
        case (.screen, true): return "#0E1117"
        case (.screenGlow, false): return "#3B6FD8"
        case (.screenGlow, true): return "#2F5BB5"
        case (.substrate, false): return "#3C7A4E"
        case (.substrate, true): return "#2E5E3C"
        case (.lid, false): return "#C9CDD3"
        case (.lid, true): return "#5C626B"
        case (.die, false): return "#2A2E35"
        case (.die, true): return "#1B1E23"
        case (.dieCore, false): return "#4F8EF7"
        case (.dieCore, true): return "#5B9CFF"
        case (.dieCoreE, false): return "#34C3A0"
        case (.dieCoreE, true): return "#3DD6AF"
        case (.gpu, false): return "#9B6CF0"
        case (.gpu, true): return "#A97FFF"
        case (.gold, _): return "#D4A73A"
        case (.memoryChip, false): return "#30343B"
        case (.memoryChip, true): return "#202328"
        case (.accent, false): return "#2F7BF6"
        case (.accent, true): return "#5B9CFF"
        case (.ok, false): return "#1E9E52"
        case (.ok, true): return "#34C76F"
        case (.warn, false): return "#D98200"
        case (.warn, true): return "#F5A524"
        case (.crit, false): return "#D92D20"
        case (.crit, true): return "#FF5A4F"
        case (.muted, false): return "#8A8F98"
        case (.muted, true): return "#6B7280"
        case (.label, false): return "#2A2E35"
        case (.label, true): return "#E6E8EB"
        case (.labelOnDark, _): return "#F2F4F7"
        }
    }

    func cgColor(dark: Bool) -> CGColor {
        let (r, g, b) = Role.rgb(hex(dark: dark))
        return CGColor(red: r, green: g, blue: b, alpha: 1)
    }

    static func rgb(_ hex: String) -> (CGFloat, CGFloat, CGFloat) {
        var v: UInt64 = 0
        Scanner(string: String(hex.dropFirst())).scanHexInt64(&v)
        return (CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
    }
}

/// One primitive of a drawing, in the drawing's own coordinates (origin top-left).
public enum ArtShape: Sendable {
    case rect(CGRect, radius: CGFloat = 0, fill: Role?, stroke: Role? = nil, lineWidth: CGFloat = 1)
    case ellipse(CGRect, fill: Role?, stroke: Role? = nil, lineWidth: CGFloat = 1)
    case polygon([CGPoint], fill: Role?, stroke: Role? = nil, lineWidth: CGFloat = 1)
    case line(CGPoint, CGPoint, stroke: Role, lineWidth: CGFloat = 1, dashed: Bool = false)
    /// Text centred on `center` (horizontally) with its baseline at `center.y + size * 0.35`.
    case text(String, center: CGPoint, size: CGFloat, role: Role, bold: Bool = false)

    var bounds: CGRect {
        switch self {
        case .rect(let r, _, _, _, _), .ellipse(let r, _, _, _): return r
        case .polygon(let pts, _, _, _):
            let xs = pts.map(\.x), ys = pts.map(\.y)
            return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
        case .line(let a, let b, _, _, _): return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        case .text(_, let c, let s, _, _): return CGRect(x: c.x, y: c.y - s / 2, width: 0, height: s)
        }
    }
}

/// A drawing is data: a box and ordered shapes with colour roles (port of SMD Win's HardwareArt model).
public struct Illustration: Sendable {
    public var key: String
    public var size: CGSize
    public var shapes: [ArtShape]
    public init(key: String, size: CGSize, shapes: [ArtShape]) { self.key = key; self.size = size; self.shapes = shapes }

    // MARK: Core Graphics (screen via SwiftUI Canvas and PDF share this path)

    /// Draws into `rect` of a context whose origin is bottom-left (PDF space), keeping the aspect ratio.
    public func draw(in ctx: CGContext, rect: CGRect, dark: Bool = false, flipped: Bool = false) {
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        ctx.saveGState()
        if flipped {
            // top-left origin already (SwiftUI / NSView flipped)
            ctx.translateBy(x: rect.minX + (rect.width - w) / 2, y: rect.minY + (rect.height - h) / 2)
            ctx.scaleBy(x: scale, y: scale)
        } else {
            ctx.translateBy(x: rect.minX + (rect.width - w) / 2, y: rect.minY + (rect.height - h) / 2 + h)
            ctx.scaleBy(x: scale, y: -scale)
        }
        for s in shapes { Illustration.draw(s, in: ctx, dark: dark) }
        ctx.restoreGState()
    }

    static func draw(_ s: ArtShape, in ctx: CGContext, dark: Bool) {
        func paint(_ path: CGPath, fill: Role?, stroke: Role?, lw: CGFloat, dashed: Bool = false) {
            if let fill { ctx.addPath(path); ctx.setFillColor(fill.cgColor(dark: dark)); ctx.fillPath() }
            if let stroke {
                ctx.addPath(path); ctx.setStrokeColor(stroke.cgColor(dark: dark)); ctx.setLineWidth(lw)
                ctx.setLineDash(phase: 0, lengths: dashed ? [3, 3] : [])
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
        }
        switch s {
        case .rect(let r, let radius, let fill, let stroke, let lw):
            paint(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil), fill: fill, stroke: stroke, lw: lw)
        case .ellipse(let r, let fill, let stroke, let lw):
            paint(CGPath(ellipseIn: r, transform: nil), fill: fill, stroke: stroke, lw: lw)
        case .polygon(let pts, let fill, let stroke, let lw):
            let p = CGMutablePath(); p.addLines(between: pts); p.closeSubpath()
            paint(p, fill: fill, stroke: stroke, lw: lw)
        case .line(let a, let b, let stroke, let lw, let dashed):
            let p = CGMutablePath(); p.move(to: a); p.addLine(to: b)
            paint(p, fill: nil, stroke: stroke, lw: lw, dashed: dashed)
        case .text(let str, let c, let size, let role, let bold):
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            let attr = NSAttributedString(string: str, attributes: [.font: font, .foregroundColor: NSColor(cgColor: role.cgColor(dark: dark)) ?? .black])
            let line = CTLineCreateWithAttributedString(attr)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.saveGState()
            // The drawing space has y down: flip locally so glyphs are upright. The text matrix is not part of
            // the graphics state, so it is put back by hand (the PDF writer draws its own text afterwards).
            let savedMatrix = ctx.textMatrix
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: c.x - CGFloat(width) / 2, y: c.y + size * 0.35)
            CTLineDraw(line, ctx)
            ctx.textMatrix = savedMatrix
            ctx.restoreGState()
        }
    }

    // MARK: SVG (HTML report)

    public func svg(width: CGFloat? = nil) -> String {
        let w = width ?? size.width
        let h = w * size.height / size.width
        var out = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Illustration.n(w))\" height=\"\(Illustration.n(h))\" viewBox=\"0 0 \(Illustration.n(size.width)) \(Illustration.n(size.height))\" role=\"img\">"
        for s in shapes { out += Illustration.svg(s) }
        return out + "</svg>"
    }

    static func n(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }

    static func paintAttr(fill: Role?, stroke: Role?, lw: CGFloat) -> String {
        var a = " fill=\"\(fill?.hex(dark: false) ?? "none")\""
        if let stroke { a += " stroke=\"\(stroke.hex(dark: false))\" stroke-width=\"\(n(lw))\"" }
        return a
    }

    static func svg(_ s: ArtShape) -> String {
        switch s {
        case .rect(let r, let radius, let fill, let stroke, let lw):
            return "<rect x=\"\(n(r.minX))\" y=\"\(n(r.minY))\" width=\"\(n(r.width))\" height=\"\(n(r.height))\" rx=\"\(n(radius))\"\(paintAttr(fill: fill, stroke: stroke, lw: lw))/>"
        case .ellipse(let r, let fill, let stroke, let lw):
            return "<ellipse cx=\"\(n(r.midX))\" cy=\"\(n(r.midY))\" rx=\"\(n(r.width / 2))\" ry=\"\(n(r.height / 2))\"\(paintAttr(fill: fill, stroke: stroke, lw: lw))/>"
        case .polygon(let pts, let fill, let stroke, let lw):
            return "<polygon points=\"\(pts.map { "\(n($0.x)),\(n($0.y))" }.joined(separator: " "))\"\(paintAttr(fill: fill, stroke: stroke, lw: lw))/>"
        case .line(let a, let b, let stroke, let lw, let dashed):
            return "<line x1=\"\(n(a.x))\" y1=\"\(n(a.y))\" x2=\"\(n(b.x))\" y2=\"\(n(b.y))\" stroke=\"\(stroke.hex(dark: false))\" stroke-width=\"\(n(lw))\"\(dashed ? " stroke-dasharray=\"3 3\"" : "")/>"
        case .text(let str, let c, let size, let role, let bold):
            return "<text x=\"\(n(c.x))\" y=\"\(n(c.y + size * 0.35))\" font-size=\"\(n(size))\" font-family=\"-apple-system, Helvetica, Arial, sans-serif\" text-anchor=\"middle\"\(bold ? " font-weight=\"bold\"" : "") fill=\"\(role.hex(dark: false))\">\(HTMLReport.escape(str))</text>"
        }
    }

    /// Report figure (PDF uses Core Graphics, HTML uses the SVG).
    public func figure(height: CGFloat) -> ReportFigure {
        let copy = self
        return ReportFigure(height: height, svg: "<div class=\"figure\">" + svg(width: height * size.width / size.height) + "</div>") { ctx, rect in
            let target = CGRect(x: rect.minX, y: rect.minY, width: min(rect.width, rect.height * copy.size.width / copy.size.height), height: rect.height)
            copy.draw(in: ctx, rect: target, dark: false)
        }
    }
}

/// SwiftUI view of an illustration (follows light/dark).
public struct IllustrationView: View {
    @Environment(\.colorScheme) private var scheme
    let illustration: Illustration
    public init(_ illustration: Illustration) { self.illustration = illustration }
    public var body: some View {
        Canvas { context, size in
            let dark = scheme == .dark
            context.withCGContext { cg in
                illustration.draw(in: cg, rect: CGRect(origin: .zero, size: size), dark: dark, flipped: true)
            }
        }
        .aspectRatio(illustration.size.width / illustration.size.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
