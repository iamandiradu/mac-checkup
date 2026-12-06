import SwiftUI

/// Canvas line chart for 1 Hz histories: smooth line, optional fill, gaps where values are nil,
/// optional gridlines and hover read-out. Cheap enough for many charts refreshing every second.
public struct Sparkline: View {
    @Environment(\.theme) private var theme
    let values: [Double?]
    let range: ClosedRange<Double>?
    let color: Color?
    let fill: Bool
    let gridlines: Bool
    let hoverFormat: ((Double) -> String)?
    @State private var hoverX: CGFloat?

    /// - Parameters:
    ///   - range: fixed Y range; nil = auto from data (never flatter than 1 unit).
    ///   - hoverFormat: when set, hovering shows the value and its age ("-12s" / "now").
    public init(values: [Double?], range: ClosedRange<Double>? = nil, color: Color? = nil, fill: Bool = true,
                gridlines: Bool = false, hoverFormat: ((Double) -> String)? = nil) {
        self.values = values; self.range = range; self.color = color; self.fill = fill
        self.gridlines = gridlines; self.hoverFormat = hoverFormat
    }

    public var body: some View {
        let stroke = color ?? theme.chart
        Canvas { ctx, size in
            let r = Sparkline.resolvedRange(values: values, fixed: range)
            if gridlines {
                var grid = Path()
                for i in 1..<4 {
                    let y = size.height * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                for i in 1..<6 {
                    let x = size.width * CGFloat(i) / 6
                    grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                ctx.stroke(grid, with: .color(.secondary.opacity(0.15)), lineWidth: 0.5)
            }
            for segment in Sparkline.segments(values: values, size: size, range: r) {
                guard segment.count > 1 else { continue }
                let line = Sparkline.smoothPath(segment)
                if fill {
                    var area = line
                    area.addLine(to: CGPoint(x: segment.last!.x, y: size.height))
                    area.addLine(to: CGPoint(x: segment.first!.x, y: size.height))
                    area.closeSubpath()
                    ctx.fill(area, with: .linearGradient(Gradient(colors: [stroke.opacity(0.28), stroke.opacity(0.02)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                }
                ctx.stroke(line, with: .color(stroke), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if let hoverX, let hoverFormat, values.count > 1 {
                let idx = min(values.count - 1, max(0, Int((hoverX / size.width * CGFloat(values.count - 1)).rounded())))
                var rule = Path()
                rule.move(to: CGPoint(x: hoverX, y: 0)); rule.addLine(to: CGPoint(x: hoverX, y: size.height))
                ctx.stroke(rule, with: .color(.secondary.opacity(0.5)), lineWidth: 0.5)
                if let v = values[idx] {
                    let age = values.count - 1 - idx
                    let label = hoverFormat(v) + "  " + (age == 0 ? L.s("core.chart.now", "now") : "-\(age)s")
                    let text = ctx.resolve(Text(label).font(.caption2).foregroundColor(.primary))
                    let w = text.measure(in: size).width
                    ctx.draw(text, at: CGPoint(x: min(max(hoverX, w / 2 + 2), size.width - w / 2 - 2), y: 7))
                }
            }
        }
        .onContinuousHover { phase in
            guard hoverFormat != nil else { return }
            switch phase {
            case .active(let p): hoverX = p.x
            case .ended: hoverX = nil
            }
        }
        .accessibilityHidden(true)
    }

    /// Pure: Y range used for drawing.
    public static func resolvedRange(values: [Double?], fixed: ClosedRange<Double>?) -> ClosedRange<Double> {
        if let fixed, fixed.upperBound > fixed.lowerBound { return fixed }
        let v = values.compactMap { $0 }
        guard let lo = v.min(), let hi = v.max() else { return 0...1 }
        return hi - lo < 1 ? (lo - 0.5)...(lo + 0.5 + (hi - lo)) : lo...hi
    }

    /// Pure: point runs split at nil gaps. Newest value sits at the right edge.
    public static func segments(values: [Double?], size: CGSize, range: ClosedRange<Double>) -> [[CGPoint]] {
        guard values.count > 1 else { return [] }
        let span = range.upperBound - range.lowerBound
        var out: [[CGPoint]] = [], cur: [CGPoint] = []
        for (i, v) in values.enumerated() {
            guard let v else { if !cur.isEmpty { out.append(cur); cur = [] }; continue }
            let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
            let t = span > 0 ? (min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / span : 0.5
            cur.append(CGPoint(x: x, y: size.height - 1 - (size.height - 2) * CGFloat(t)))
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Catmull-Rom spline through the points.
    public static func smoothPath(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard let first = pts.first else { return path }
        path.move(to: first)
        guard pts.count > 2 else { pts.dropFirst().forEach { path.addLine(to: $0) }; return path }
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

/// 270° dial gauge with a value in the middle.
public struct DialGauge: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    let fraction: Double
    let label: String
    let severity: Severity?
    public init(fraction: Double, label: String, severity: Severity? = nil) {
        self.fraction = fraction; self.label = label; self.severity = severity
    }
    public var body: some View {
        let c = severity.flatMap { $0 >= .warning ? Palette.current(scheme).color(for: $0) : nil } ?? theme.accent
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Color.secondary.opacity(0.18), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * min(max(fraction, 0), 1)).stroke(c, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(135))
            Text(label).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit().minimumScaleFactor(0.6)
        }
        .padding(3)
        .aspectRatio(1, contentMode: .fit)
    }
}
