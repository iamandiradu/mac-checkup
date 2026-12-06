import SwiftUI
import CheckupCore

/// Line drawing of this Mac (MacBook, iMac, Mac mini, Mac Studio, Mac Pro) with a callout per component.
/// The tested component is drawn in orange; hovering a callout highlights it (and the matching card).
struct DeviceSketch: View {
    let formFactor: MachineInfo.FormFactor
    let marks: [BenchTest: Double]
    let active: BenchTest?
    let live: String?
    @Binding var hovered: BenchTest?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Canvas { ctx, s in draw(ctx, s) }
                ForEach(BenchTest.runOrder, id: \.self) { t in
                    callout(t).position(anchor(t, size))
                }
            }
        }
        .accessibilityLabel(L.s("bench.sketch", "Drawing of this Mac"))
    }

    private func device(_ s: CGSize) -> CGRect {
        CGRect(x: s.width * 0.28, y: s.height * 0.12, width: s.width * 0.44, height: s.height * 0.7)
    }

    private func anchor(_ t: BenchTest, _ s: CGSize) -> CGPoint {
        let d = device(s)
        switch t {
        case .processor: return CGPoint(x: d.minX - 70, y: d.minY + d.height * 0.2)
        case .memory: return CGPoint(x: d.minX - 70, y: d.minY + d.height * 0.75)
        case .graphics: return CGPoint(x: d.maxX + 70, y: d.minY + d.height * 0.2)
        case .storage: return CGPoint(x: d.maxX + 70, y: d.minY + d.height * 0.75)
        }
    }

    @ViewBuilder
    private func callout(_ t: BenchTest) -> some View {
        let isActive = active == t
        VStack(spacing: 2) {
            Text(t.title).font(.caption.weight(.semibold))
            if isActive, let live { Text(live).font(.caption2.monospacedDigit()) }
            else if let m = marks[t] { Text(Format.number(m, decimals: 1)).font(.callout.weight(.bold)).foregroundStyle(Color(hex: Scoring.scaleColorHex(m))) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(isActive ? Color.orange.opacity(0.25) : (hovered == t ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))))
        .onHover { hovered = $0 ? t : (hovered == t ? nil : hovered) }
    }

    private func draw(_ ctx: GraphicsContext, _ s: CGSize) {
        let pal = Palette.current(scheme)
        let line = pal.muted.opacity(0.8)
        let d = device(s)
        let stroke = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        var parts: [BenchTest: CGRect] = [:]
        switch formFactor {
        case .macBookAir, .macBookPro, .unknown:
            let screen = CGRect(x: d.minX + d.width * 0.08, y: d.minY, width: d.width * 0.84, height: d.height * 0.68)
            ctx.stroke(Path(roundedRect: screen, cornerRadius: 8), with: .color(line), style: stroke)
            ctx.stroke(Path(roundedRect: screen.insetBy(dx: 6, dy: 6), cornerRadius: 4), with: .color(line.opacity(0.5)), style: stroke)
            var base = Path()
            base.move(to: CGPoint(x: d.minX, y: d.minY + d.height * 0.78))
            base.addLine(to: CGPoint(x: d.maxX, y: d.minY + d.height * 0.78))
            base.addLine(to: CGPoint(x: d.maxX - d.width * 0.04, y: d.minY + d.height * 0.86))
            base.addLine(to: CGPoint(x: d.minX + d.width * 0.04, y: d.minY + d.height * 0.86))
            base.closeSubpath()
            ctx.stroke(base, with: .color(line), style: stroke)
            ctx.stroke(Path(CGRect(x: screen.minX, y: screen.maxY, width: screen.width, height: d.height * 0.1)), with: .color(line.opacity(0.4)), style: stroke)
            let chip = CGRect(x: d.midX - 22, y: d.minY + d.height * 0.71, width: 44, height: 10)
            parts = [.processor: chip, .graphics: chip.offsetBy(dx: 0, dy: 0), .memory: chip.insetBy(dx: 14, dy: 0), .storage: CGRect(x: d.midX + 30, y: chip.minY, width: 26, height: 8)]
        case .iMac:
            let screen = CGRect(x: d.minX, y: d.minY, width: d.width, height: d.height * 0.72)
            ctx.stroke(Path(roundedRect: screen, cornerRadius: 10), with: .color(line), style: stroke)
            ctx.stroke(Path(CGRect(x: screen.minX, y: screen.maxY - d.height * 0.12, width: screen.width, height: d.height * 0.12)), with: .color(line.opacity(0.5)), style: stroke)
            var stand = Path()
            stand.move(to: CGPoint(x: d.midX - 20, y: screen.maxY)); stand.addLine(to: CGPoint(x: d.midX - 28, y: d.maxY))
            stand.move(to: CGPoint(x: d.midX + 20, y: screen.maxY)); stand.addLine(to: CGPoint(x: d.midX + 28, y: d.maxY))
            stand.move(to: CGPoint(x: d.midX - 50, y: d.maxY)); stand.addLine(to: CGPoint(x: d.midX + 50, y: d.maxY))
            ctx.stroke(stand, with: .color(line), style: stroke)
            let chip = CGRect(x: d.midX - 22, y: screen.maxY - d.height * 0.09, width: 44, height: 12)
            parts = [.processor: chip, .graphics: chip, .memory: chip.insetBy(dx: 14, dy: 0), .storage: chip.offsetBy(dx: 52, dy: 0)]
        case .macMini, .macStudio:
            let h = formFactor == .macMini ? d.height * 0.3 : d.height * 0.5
            let body = CGRect(x: d.minX, y: d.maxY - h, width: d.width, height: h)
            ctx.stroke(Path(roundedRect: body, cornerRadius: 12), with: .color(line), style: stroke)
            let chip = CGRect(x: d.midX - 24, y: body.midY - 8, width: 48, height: 16)
            parts = [.processor: chip, .graphics: chip, .memory: chip.insetBy(dx: 16, dy: 0), .storage: chip.offsetBy(dx: 60, dy: 0)]
        case .macPro:
            let body = CGRect(x: d.minX + d.width * 0.15, y: d.minY, width: d.width * 0.7, height: d.height)
            ctx.stroke(Path(roundedRect: body, cornerRadius: 8), with: .color(line), style: stroke)
            for i in 0..<8 {
                let y = body.minY + 14 + CGFloat(i) * (body.height - 28) / 8
                for j in 0..<6 { ctx.stroke(Path(ellipseIn: CGRect(x: body.minX + 12 + CGFloat(j) * (body.width - 24) / 6, y: y, width: 8, height: 8)), with: .color(line.opacity(0.4)), lineWidth: 1) }
            }
            let chip = CGRect(x: body.midX - 24, y: body.midY - 8, width: 48, height: 16)
            parts = [.processor: chip, .graphics: chip, .memory: chip.insetBy(dx: 16, dy: 0), .storage: chip.offsetBy(dx: 0, dy: 30)]
        }
        for t in BenchTest.runOrder {
            guard let r = parts[t] else { continue }
            let hot = active == t || hovered == t
            ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(active == t ? Color.orange : (hot ? Color.accentColor : line.opacity(0.35))))
            var leader = Path()
            let a = anchor(t, s)
            leader.move(to: CGPoint(x: r.midX, y: r.midY))
            leader.addLine(to: CGPoint(x: a.x + (a.x < r.midX ? 50 : -50), y: a.y))
            ctx.stroke(leader, with: .color(hot ? Color.orange : line.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }
}

/// Continuous red → green class bar with a pin at the mark; each class takes the same width.
struct ClassBar: View {
    let mark: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    LinearGradient(colors: stride(from: 0.0, through: 10, by: 1).map { Color(hex: Scoring.scaleColorHex($0)) }, startPoint: .leading, endPoint: .trailing)
                        .clipShape(Capsule()).frame(height: 8)
                    Image(systemName: "mappin")
                        .font(.title3).foregroundStyle(.primary)
                        .offset(x: geo.size.width * Scoring.classPosition(mark) - 7, y: -12)
                }
            }
            .frame(height: 22)
            HStack(spacing: 0) {
                ForEach(PerformanceClass.allCases, id: \.self) { c in
                    Text(c.title).font(.caption2)
                        .fontWeight(Scoring.performanceClass(mark) == c ? .bold : .regular)
                        .foregroundStyle(Scoring.performanceClass(mark) == c ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }
}
