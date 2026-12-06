import SwiftUI
import CheckupCore

/// One Dashboard row: dial + big value + history chart + DETAILS column + status pill + delayed alert outline.
/// Clicking the row opens its page.
struct ComponentRow: View {
    let model: ComponentRowModel
    let chart: RowChartData?
    let outline: Severity?
    let showDetails: Bool
    let height: CGFloat
    let sensorsUnavailable: Bool
    @ObservedObject var store: DashboardStore
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let p = Palette.current(scheme)
        HStack(alignment: .top, spacing: 16 * theme.scale) {
            leftColumn.frame(width: 120 * theme.scale)
            middleColumn.frame(maxWidth: .infinity)
            if showDetails && !model.details.isEmpty {
                Divider()
                detailsColumn.frame(width: 260 * theme.scale)
            }
        }
        .padding(14 * theme.scale)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .background(p.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(outline.map { p.color(for: $0) } ?? (hovering ? Color.accentColor.opacity(0.35) : p.cardBorder),
                          lineWidth: outline == nil ? 1 : 1.5))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { AppRouter.shared.navigate(to: model.kind.page, target: model.kind.target) }
        .help(L.s("dash.row.open", "Click to open {0}", L.s("core.page.\(model.kind.page.rawValue)", model.kind.page.rawValue)))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    // MARK: Columns

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: model.kind.symbol).foregroundStyle(.secondary)
                Text(model.kind.title).font(.headline).lineLimit(1)
            }
            DialGauge(fraction: model.dialFraction, label: model.dialLabel, severity: model.dialSeverity)
                .frame(width: 64, height: 64)
            if sensorsUnavailable && (model.kind == .cpu || model.kind == .gpu) {
                StatusPill(L.s("dash.status.noSensor", "No sensor data"), severity: .notTested)
                Button(L.s("dash.sensors.settings", "Sensor settings")) { AppRouter.shared.navigate(to: .settings, target: "advanced") }
                    .buttonStyle(.accentLink).font(.caption)
            } else {
                StatusPill(model.status.text, severity: model.status.severity)
            }
            if let badge = model.badge {
                Label(badge, systemImage: "thermometer.high").font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.current(scheme).warning).lineLimit(2)
            }
        }
    }

    private var middleColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.bigValue).font(.system(size: 26 * theme.scale, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let c = model.bigCaption { Text(c).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if let mm = chart?.minMax, let chart, chart.points >= DashboardStore.minimumPoints {
                    Text("▼ \(chart.format(mm.min))  ▲ \(chart.format(mm.max))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            chartView.frame(maxHeight: .infinity)
            footer
        }
    }

    @ViewBuilder
    private var chartView: some View {
        ZStack {
            if let chart {
                Sparkline(values: chart.values, range: chart.range, color: chartColor, fill: settings.settings.chartFill,
                          gridlines: settings.settings.chartGridlines, hoverFormat: { chart.format($0) })
                if let second = chart.second {
                    Sparkline(values: second, range: chart.range, color: Palette.current(scheme).chartGray, fill: false, gridlines: false)
                        .allowsHitTesting(false)
                }
                if chart.points < DashboardStore.minimumPoints {
                    Text(L.s("dash.chart.collecting", "Collecting data…")).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                }
            }
        }
        .frame(minHeight: 40)
        .contextMenu { chartMenu }
    }

    @ViewBuilder
    private var chartMenu: some View {
        ForEach(DashboardWindow.allCases, id: \.self) { w in
            Button { store.window = w } label: {
                if store.window == w { Label(w.title, systemImage: "checkmark") } else { Text(w.title) }
            }
        }
        Divider()
        Button {
            SettingsStore.shared.update { $0.chartGridlines.toggle() }
        } label: {
            if settings.settings.chartGridlines { Label(L.s("dash.chart.gridlines", "Gridlines"), systemImage: "checkmark") }
            else { Text(L.s("dash.chart.gridlines", "Gridlines")) }
        }
    }

    private var chartColor: Color {
        let p = Palette.current(scheme)
        switch settings.settings.chartColorMode.rawValue {
        case "lightBlue": return p.chartLightBlue
        case "gray": return p.chartGray
        default: return theme.chart
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            ForEach(model.footer) { cell in
                VStack(alignment: .leading, spacing: 1) {
                    Text(cell.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    Text(cell.display).font(.caption.weight(.medium)).monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var detailsColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L.s("dash.details", "DETAILS")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(model.details) { d in
                HStack(spacing: 4) {
                    FactRow(d.label, d.value, severity: d.severity).font(.caption).lineLimit(1)
                    if let bars = d.signalBars { SignalBars(bars: bars, severity: d.severity) }
                }
                if let usage = d.usage { UsageBar(fraction: usage, severity: d.severity) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Thin space-use bar under a volume line (APFS volume usage).
struct UsageBar: View {
    let fraction: Double
    let severity: Severity?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(severity.map { p.color(for: $0) } ?? Color.accentColor)
                    .frame(width: max(2, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// Four Wi-Fi signal bars; the weak-signal colour comes from the detail's severity.
struct SignalBars: View {
    let bars: Int
    let severity: Severity?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= bars ? (severity.map { p.color(for: $0) } ?? Color.primary.opacity(0.75)) : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(3 + i * 2))
            }
        }
        .frame(height: 11, alignment: .bottom)
        .accessibilityLabel(L.s("dash.net.bars", "{0} of 4 bars", bars))
    }
}
