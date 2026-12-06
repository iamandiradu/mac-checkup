import SwiftUI
import CheckupCore

/// Two-series rate chart (download filled in the chart colour, upload as a grey line), newest at the right edge.
struct DualRateChart: View {
    let down: [Double?]
    let up: [Double?]
    var floor: Double = 500 * 1024
    var fixedMax: Double? = nil
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    static func path(_ values: [Double?], size: CGSize, maxV: Double, close: Bool) -> Path {
        var p = Path()
        guard values.count > 1 else { return p }
        let step = size.width / CGFloat(values.count - 1)
        var started = false
        var firstX: CGFloat = 0, lastX: CGFloat = 0
        for (i, v) in values.enumerated() {
            guard let v else { continue }
            let x = CGFloat(i) * step
            let y = size.height - CGFloat(min(v, maxV) / maxV) * size.height
            if !started { p.move(to: CGPoint(x: x, y: y)); started = true; firstX = x } else { p.addLine(to: CGPoint(x: x, y: y)) }
            lastX = x
        }
        if close && started { p.addLine(to: CGPoint(x: lastX, y: size.height)); p.addLine(to: CGPoint(x: firstX, y: size.height)); p.closeSubpath() }
        return p
    }

    var body: some View {
        let peak = max(down.compactMap { $0 }.max() ?? 0, up.compactMap { $0 }.max() ?? 0)
        let maxV = fixedMax ?? ChartScale.niceMax(peak, floor: floor)
        let gray = Palette.current(scheme).chartGray
        Canvas { ctx, size in
            for f in [0.25, 0.5, 0.75] {
                var g = Path(); let y = size.height * f
                g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(g, with: .color(.secondary.opacity(0.12)), lineWidth: 0.5)
            }
            ctx.fill(Self.path(down, size: size, maxV: maxV, close: true), with: .color(theme.chart.opacity(0.18)))
            ctx.stroke(Self.path(down, size: size, maxV: maxV, close: false), with: .color(theme.chart), lineWidth: 1.6)
            ctx.stroke(Self.path(up, size: size, maxV: maxV, close: false), with: .color(gray), lineWidth: 1.3)
        }
        .overlay(alignment: .topLeading) {
            Text(Format.rate(maxV)).font(.caption2).foregroundStyle(.secondary).padding(2)
        }
    }
}

/// Overview traffic card (history from the shared SensorHub, kept in the background).
struct TrafficCard: View {
    @ObservedObject var hub = SensorHub.shared
    @ObservedObject var settings = SettingsStore.shared
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    private var window: Int { NetSettings.trafficWindow }

    static func windowText(_ seconds: Int) -> String {
        seconds >= 3600 ? L.s("net.traffic.hour", "{0} h", seconds / 3600) : L.s("net.traffic.min", "{0} min", seconds / 60)
    }

    var body: some View {
        _ = hub.sampleCount
        let interval = max(0.5, settings.settings.updateSpeed.sensorInterval)
        let count = Int(Double(window) / interval)
        let downAll = hub.history(.netDownBps, last: count)
        let upAll = hub.history(.netUpBps, last: count)
        let down = ChartScale.bucketMax(downAll, maxPoints: 300)
        let up = ChartScale.bucketMax(upAll, maxPoints: 300)
        let peak = downAll.compactMap { $0 }.max() ?? 0
        let p = Palette.current(scheme)
        return SectionCard(L.s("net.traffic.title", "Traffic"),
                           subtitle: L.s("net.traffic.subtitle", "All interfaces · last {0}", Self.windowText(window))) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 24) {
                    figure(L.s("net.traffic.down", "Download"), Format.rate(hub.latest?.netDownBps ?? 0), theme.chart)
                    figure(L.s("net.traffic.up", "Upload"), Format.rate(hub.latest?.netUpBps ?? 0), p.chartGray)
                    figure(L.s("net.traffic.peak", "Peak ({0})", Self.windowText(window)), Format.rate(peak), .primary)
                    Spacer()
                }
                if downAll.compactMap({ $0 }).isEmpty {
                    StateView(.loading(L.s("net.traffic.collecting", "Collecting…"))).frame(height: 140)
                } else {
                    DualRateChart(down: down, up: up).frame(height: 150)
                        .help(L.s("net.traffic.rangeTip", "Right-click to change the time range"))
                        .contextMenu {
                            ForEach([300, 600, 1800, 3600], id: \.self) { w in
                                Button { NetSettings.set("trafficWindow", w) } label: {
                                    if w == window { Label(Self.windowText(w), systemImage: "checkmark") } else { Text(Self.windowText(w)) }
                                }
                            }
                        }
                }
            }
        }
    }

    private func figure(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(color)
        }
    }
}
