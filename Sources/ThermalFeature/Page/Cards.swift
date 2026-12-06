import SwiftUI
import CheckupCore

/// Thin strip under a chart: red = stress test running, orange = throttling (SMD Win chart marks).
struct PeriodStrip: View {
    var periods: [(DateInterval, Color)]
    var window: TimeInterval
    var now: Date

    var body: some View {
        Canvas { ctx, size in
            let start = now.addingTimeInterval(-window)
            for (p, color) in periods {
                let a = max(0, p.start.timeIntervalSince(start) / window)
                let endDate = p.duration == 0 ? now : p.end
                let b = min(1, endDate.timeIntervalSince(start) / window)
                guard b > a else { continue }
                ctx.fill(Path(CGRect(x: size.width * a, y: 0, width: max(2, size.width * (b - a)), height: size.height)), with: .color(color))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// Pure: keeps only the 1 Hz points that fall inside one of the periods (others become nil), so the
/// test segment of a curve can be drawn over it in another colour. The last value is "now", each earlier one
/// a second older. An open period (duration 0) lasts until now.
enum ChartMask {
    static func mask(_ values: [Double?], periods: [DateInterval], now: Date) -> [Double?] {
        guard !periods.isEmpty else { return values.map { _ in nil } }
        let n = values.count
        return values.enumerated().map { i, v in
            guard let v else { return nil }
            let t = now.addingTimeInterval(-Double(n - 1 - i))
            let inside = periods.contains { p in
                let end = p.duration == 0 ? now : p.end
                return t >= p.start.addingTimeInterval(-0.5) && t <= end.addingTimeInterval(0.5)
            }
            return inside ? v : nil
        }
    }
}

/// One labelled live chart inside a CPU/GPU card.
struct LiveChart: View {
    var title: String
    var value: String?
    var values: [Double?]
    var secondary: [Double?]? = nil
    var range: ClosedRange<Double>?
    var color: Color
    var hover: (Double) -> String
    var periods: [(DateInterval, Color)]
    var window: TimeInterval
    /// "Red curve while the test runs": the part of the curve inside these periods is redrawn in `tint.color`.
    var tint: (periods: [DateInterval], color: Color)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let value { Text(value).font(.caption.weight(.semibold)).monospacedDigit() }
            }
            ZStack {
                if let secondary {
                    Sparkline(values: secondary, range: range ?? Sparkline.resolvedRange(values: values + secondary, fixed: nil),
                              color: Palette.current(scheme).chartGray, fill: false,
                              gridlines: false)
                }
                let yRange = range ?? Sparkline.resolvedRange(values: values + (secondary ?? []), fixed: nil)
                Sparkline(values: values, range: yRange,
                          color: color, fill: SettingsStore.shared.settings.chartFill,
                          gridlines: SettingsStore.shared.settings.chartGridlines, hoverFormat: hover)
                if let tint, !tint.periods.isEmpty {
                    let masked = ChartMask.mask(values, periods: tint.periods, now: Date())
                    if masked.contains(where: { $0 != nil }) {
                        Sparkline(values: masked, range: yRange, color: tint.color, fill: false, gridlines: false)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 46)
            if !periods.isEmpty { PeriodStrip(periods: periods, window: window, now: Date()) }
        }
    }
}

/// Processor / graphics card: dial with min/max, three charts, footer facts, progress while tested.
struct ComponentCard<Footer: View>: View {
    var title: String
    var temp: Double?
    var limits: ThermalLimits
    var minMax: SeriesStats?
    var rangeLabel: String
    var charts: [LiveChart]
    var progress: Double?
    var timeText: String?
    var badges: [(String, Severity)]
    @ViewBuilder var footer: () -> Footer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(title, alert: temp.map { limits.severity(for: $0) }.flatMap { $0 >= .warning ? $0 : nil }, accessory: {
            HStack(spacing: 4) {
                ForEach(badges, id: \.0) { b in StatusPill(b.0, severity: b.1) }
            }
        }) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 6) {
                    if let t = temp {
                        DialGauge(fraction: t / max(1, limits.critical), label: Format.temperature(t), severity: limits.severity(for: t))
                            .frame(width: 96, height: 96)
                    } else {
                        DialGauge(fraction: 0, label: "—").frame(width: 96, height: 96)
                            .help(L.s("thermal.card.notemp", "This Mac does not report this temperature."))
                    }
                    if let p = progress {
                        ProgressView(value: p).progressViewStyle(.linear).frame(width: 90).tint(Palette.current(scheme).critical)
                    }
                    if let timeText { Text(timeText).font(.caption2).monospacedDigit().foregroundStyle(.secondary) }
                    if let mm = minMax {
                        HStack(spacing: 6) {
                            Label(Format.temperature(mm.min), systemImage: "arrow.down").labelStyle(.titleAndIcon)
                            Label(Format.temperature(mm.max), systemImage: "arrow.up").labelStyle(.titleAndIcon)
                        }
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        Text(L.s("thermal.card.maxwindow", "max {0} · {1}", Format.temperature(mm.max), rangeLabel))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 110)
                VStack(spacing: 8) {
                    ForEach(Array(charts.enumerated()), id: \.offset) { _, c in c }
                }
            }
            Divider().padding(.vertical, 4)
            footer()
        }
    }
}

/// Footer fact (label over value) used in the card footers.
struct FooterFact: View {
    var label: String
    var value: String?
    var severity: Severity?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let value {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Text(value).font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(severity.flatMap { $0 >= .warning ? Palette.current(scheme).color(for: $0) : nil } ?? .primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Fans card: each fan with RPM and a bar between its minimum and maximum. Fanless Macs get one sentence.
struct FanCard: View {
    var fans: [FanReading]
    var hasFans: Bool
    var manual: Bool

    var body: some View {
        SectionCard(L.s("thermal.fans.title", "Fans"), subtitle: manual ? L.s("thermal.fans.manual", "Manual control active") : nil, accessory: {
            if hasFans {
                Button(L.s("thermal.fans.control", "Fan control…")) { AppRouter.shared.openWindow(id: "fan-control") }
                    .buttonStyle(.accentLink)
            }
        }) {
            if fans.isEmpty {
                Text(hasFans ? L.s("thermal.fans.none", "No fan speed is reported right now.")
                             : L.s("thermal.fans.fanless", "This Mac has no fan; it cools passively and slows down when hot."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(fans) { f in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(L.s("thermal.row.fan", "Fan {0}", f.index + 1))
                                Spacer()
                                Text(SensorUnit.rpm.format(f.rpm)).monospacedDigit().font(.callout.weight(.semibold))
                            }
                            if let lo = f.minRPM, let hi = f.maxRPM, hi > lo {
                                BlockBar(fraction: (f.rpm - lo) / (hi - lo), blocks: 20)
                                HStack {
                                    Text(L.s("thermal.fans.min", "min {0}", Format.number(lo, decimals: 0)))
                                    Spacer()
                                    Text(L.s("thermal.fans.max", "max {0}", Format.number(hi, decimals: 0)))
                                }
                                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                    if fans.allSatisfy({ $0.rpm < 1 }) {
                        Text(L.s("thermal.fans.stopped", "The fans are stopped; Apple silicon Macs often keep them off while cool.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Top processes card: 8 apps by CPU, helpers grouped under their app, own row labelled during tests.
struct TopProcessesCard: View {
    @ObservedObject var store: ThermalStore
    var testRunning: Bool

    var body: some View {
        SectionCard(L.s("thermal.top.title", "Top processes"), subtitle: L.s("thermal.top.subtitle", "By processor use, helpers counted with their app")) {
            if !store.processesLoaded {
                StateView(.loading(nil)).frame(maxWidth: .infinity)
            } else if store.topProcesses.isEmpty {
                Text(L.s("thermal.top.empty", "Nothing is using the processor right now.")).foregroundStyle(.secondary)
            } else {
                let maxCPU = max(100, store.topProcesses.map(\.cpuPercent).max() ?? 100)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(store.topProcesses) { g in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(g.name).lineLimit(1)
                                if testRunning && TopProcesses.isOwn(g) {
                                    Text(L.s("thermal.top.own", "stress test running: this load is the test")).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            BlockBar(fraction: g.cpuPercent / maxCPU, blocks: 10).frame(width: 90)
                            Text(Format.percent(g.cpuPercent)).monospacedDigit().frame(width: 52, alignment: .trailing)
                        }
                        .font(.callout)
                    }
                }
            }
        }
        .onAppear { store.beginProcessSampling() }
        .onDisappear { store.endProcessSampling() }
    }
}
