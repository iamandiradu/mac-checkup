import SwiftUI
import CheckupCore

/// Small latency tile: last / average / loss to the configured host, with a short history.
struct PingTile: View {
    @ObservedObject var probe: PingProbe
    @ObservedObject private var settings = SettingsStore.shared

    var body: some View {
        let st = probe.stats
        let sev = PingProbe.severity(st)
        SectionCard(L.s("dash.ping.title", "Ping"), subtitle: probe.host.isEmpty ? settings.settings.pingHost : probe.host,
                    accessory: { StatusPill(pillText(st), severity: sev) }) {
            if probe.invalidHost {
                Text(L.s("dash.ping.invalid", "The ping host in Settings is not a valid name or address."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L.s("dash.ping.settings", "Open Settings")) { AppRouter.shared.navigate(to: .settings, target: "general") }
                    .buttonStyle(.accentLink).font(.caption)
            } else if st.sent == 0 {
                StateView(.loading(L.s("dash.ping.waiting", "Measuring…"))).frame(height: 70)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(st.last.map { Format.number($0, decimals: $0 < 10 ? 1 : 0) } ?? "—")
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(st.last == nil ? L.s("dash.ping.lost", "no answer") : "ms").foregroundStyle(.secondary)
                }
                Sparkline(values: probe.history, color: nil, fill: false, hoverFormat: { Format.number($0, decimals: 0) + " ms" })
                    .frame(height: 28)
                HStack {
                    FactRow(L.s("dash.ping.avg", "Average"), st.average.map { Format.number($0, decimals: 0) + " ms" })
                    FactRow(L.s("dash.ping.loss", "Loss"), Format.percent(st.lossPercent))
                }
                .font(.caption)
            }
            Text(L.s("dash.ping.privacy", "Sends a small ping to this host every 3 s while the Dashboard is open."))
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture { AppRouter.shared.navigate(to: .network, target: "ping") }
    }

    private func pillText(_ st: PingProbe.Stats) -> String {
        switch PingProbe.severity(st) {
        case .critical: L.s("dash.ping.bad", "Losing packets")
        case .warning: st.last == nil ? L.s("dash.ping.lostShort", "Lost") : L.s("dash.ping.slow", "Slow")
        case .ok: L.s("dash.ping.good", "Good")
        default: L.s("dash.ping.idle", "Waiting")
        }
    }
}

/// Top apps by CPU and by memory (3 each, helpers folded into their app) plus the process count.
struct ActivityCard: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        SectionCard(L.s("dash.activity.title", "Activity"),
                    subtitle: store.processCount > 0 ? L.s("dash.activity.count", "{0} processes", store.processCount) : nil) {
            if store.topCPU.isEmpty && store.topMemory.isEmpty {
                StateView(.loading(nil)).frame(height: 70)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    column(L.s("dash.activity.cpu", "Top CPU"), store.topCPU) { Format.percent($0.cpuPercent) }
                    column(L.s("dash.activity.memory", "Top memory"), store.topMemory) { Format.bytes($0.footprintBytes) }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { AppRouter.shared.navigate(to: .processes) }
    }

    private func column(_ title: String, _ apps: [AppUsage], value: @escaping (AppUsage) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(apps) { a in
                HStack {
                    Text(a.name).font(.caption).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(value(a)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Health card: 0–100 score with sub-scores, last Health Check verdict and "Run health check".
struct HealthCard: View {
    let inputs: DashboardHealthScore.Inputs?
    @ObservedObject private var runner = HealthRunner.shared
    @ObservedObject private var monitor = HealthMonitor.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(L.s("dash.healthCard.title", "Health")) {
            if let inputs {
                let r = DashboardHealthScore.compute(inputs, limits: ThermalLimits.cpu)
                HStack(alignment: .center, spacing: 12) {
                    DialGauge(fraction: Double(r.score) / 100, label: "\(r.score)", severity: r.severity).frame(width: 62, height: 62)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.label).font(.headline).foregroundStyle(Palette.current(scheme).color(for: r.severity == .ok ? .ok : r.severity))
                        Text(r.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(spacing: 3) {
                    ForEach(r.parts) { part in
                        HStack(spacing: 6) {
                            Text(part.title).font(.caption2).foregroundStyle(.secondary).frame(width: 96, alignment: .leading).lineLimit(1)
                            BlockBar(fraction: Double(part.score) / 100, blocks: 10,
                                     color: Palette.current(scheme).color(for: part.score >= 75 ? .ok : part.score >= 50 ? .warning : .critical))
                            Text(part.label).font(.caption2).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing).lineLimit(1)
                        }
                    }
                }
            } else {
                StateView(.loading(nil)).frame(height: 70)
            }
            Divider()
            HStack {
                StatusDot(monitor.state)
                Text(lastCheckText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(L.s("dash.health.run", "Run health check")) { AppRouter.shared.openWindow(id: "health-check", value: "run") }
                    .controlSize(.small)
            }
            if !monitor.liveProblems.isEmpty {
                ProblemList(monitor.liveProblems, allGoodText: "", limit: 2)
            }
        }
    }

    private var lastCheckText: String {
        guard let last = runner.lastRun else { return L.s("dash.healthCard.never", "Health Check not run yet") }
        return HealthScore.verdict(runner.results).headline + " · " + Format.date(last)
    }
}
