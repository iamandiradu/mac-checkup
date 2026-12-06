import SwiftUI
import CheckupCore

/// Auxiliary window "network-app-detail" (value = "pid:<n>" or the app's bundle / executable path).
struct AppDetailView: View {
    let value: String?
    @ObservedObject var store = AppUsageStore.shared
    @State private var tick = 0

    private var rows: [AppNetRow] {
        guard let v = value else { return [] }
        if v.hasPrefix("pid:"), let pid = Int32(v.dropFirst(4)) { return store.rows.filter { $0.pids.contains(pid) } }
        return store.rows.filter { $0.bundlePath == v || $0.path == v || $0.name == v }
    }

    var body: some View {
        let rs = rows
        let group = AppUsageStore.group(rs).first
        VStack(alignment: .leading, spacing: 12) {
            if let g = group {
                HStack(spacing: 10) {
                    AppIcon(path: g.bundlePath ?? g.path, size: 32)
                    VStack(alignment: .leading) {
                        Text(g.name).font(.title2.weight(.semibold))
                        Text(g.path ?? L.s("net.detail.pathUnreadable", "path not readable (protected process)")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    AppBlockButton(row: g)
                }
                if store.source == .nettop {
                    content(g)
                } else {
                    fallback(g)
                }
            } else if store.lastUpdate == nil {
                StateView(.loading(L.s("net.top.loading", "Reading connections…")))
            } else {
                StateView(.empty(L.s("net.detail.gone", "This app has no network activity right now, or it has ended.")))
            }
        }
        .padding(16)
        .frame(minWidth: 720, minHeight: 520)
        .onAppear { store.acquire("detail") }
        .onDisappear { store.release("detail") }
    }

    @ViewBuilder private func content(_ g: AppNetRow) -> some View {
        let hist = store.combinedHistory(pids: g.pids)
        let remotes = store.remotes(pids: g.pids)
        SectionCard(L.s("net.detail.chart", "Traffic — last 5 minutes"), subtitle: L.s("net.detail.chartTip", "Blue: download · grey: upload")) {
            if hist.count < 3 {
                StateView(.loading(L.s("net.traffic.collecting", "Collecting…"))).frame(height: 120)
            } else {
                DualRateChart(down: hist.map { Optional($0.0) }, up: hist.map { Optional($0.1) }, floor: 64 * 1024).frame(height: 130)
            }
        }
        Text(L.s("net.detail.totals", "Since {0}: down {1} · up {2} · {3} addresses", NetUtil.time(g.firstSeen), Format.bytes(g.totalIn), Format.bytes(g.totalOut), Set(remotes.map(\.host)).count))
            .font(.callout)
        if remotes.isEmpty {
            StateView(.empty(L.s("net.detail.noRemotes", "No remote address seen yet.")))
        } else {
            Table(remotes) {
                TableColumn(L.s("net.detail.site", "Site")) { r in
                    Text(ReverseDNS.shared.cached(r.host).flatMap { $0 }.map { "[\($0)]" } ?? "").font(.caption).lineLimit(1)
                }.width(min: 120, ideal: 200)
                TableColumn(L.s("net.detail.address", "Address")) { r in Text("\(r.host):\(r.port ?? 0)").font(.caption.monospacedDigit()).textSelection(.enabled) }.width(min: 110, ideal: 170)
                TableColumn(L.s("net.detail.protocol", "Protocol")) { r in Text(r.proto.uppercased()).font(.caption) }.width(min: 40, ideal: 50)
                TableColumn(L.s("net.detail.service", "Service")) { r in Text(PortServices.name(remotePort: r.port, localPort: nil, udp: r.proto.hasPrefix("udp"))).font(.caption) }.width(min: 70, ideal: 110)
                TableColumn(L.s("net.apps.colLocation", "Location")) { r in Text(GeoIP.shared.countryDisplay(r.host)).font(.caption) }.width(min: 60, ideal: 100)
                TableColumn(L.s("net.detail.sent", "Sent")) { r in Text(Format.bytes(r.bytesOut)).font(.caption.monospacedDigit()) }.width(min: 50, ideal: 65)
                TableColumn(L.s("net.detail.received", "Received")) { r in Text(Format.bytes(r.bytesIn)).font(.caption.monospacedDigit()) }.width(min: 50, ideal: 65)
                TableColumn(L.s("net.detail.last", "Last activity")) { r in Text(NetUtil.time(r.lastActivity)).font(.caption.monospacedDigit()) }.width(min: 60, ideal: 70)
            }
            .onAppear { ReverseDNS.shared.prefetch(remotes.map(\.host)) }
            .onChange(of: remotes.count) { _ in ReverseDNS.shared.prefetch(remotes.map(\.host)) }
            HStack {
                Spacer()
                Button(L.s("net.export", "Export CSV…")) {
                    let rows = remotes.map { r in
                        [ReverseDNS.shared.cached(r.host).flatMap { $0 } ?? "", r.host, String(r.port ?? 0), r.proto,
                         PortServices.name(remotePort: r.port, localPort: nil, udp: r.proto.hasPrefix("udp")), GeoIP.shared.countryCode(r.host) ?? "",
                         String(r.bytesOut), String(r.bytesIn), ISO8601DateFormatter().string(from: r.lastActivity)]
                    }
                    NetUtil.saveCSV(name: NetUtil.fileName("Network-\(g.name.replacingOccurrences(of: "/", with: "-"))"),
                                    header: ["Site", "Address", "Port", "Protocol", "Service", "Country", "Sent", "Received", "Last activity"], rows: rows)
                }
            }
        }
    }

    /// When per-flow data is unavailable: plain connection details.
    @ViewBuilder private func fallback(_ g: AppNetRow) -> some View {
        VerdictLine(severity: .info, text: L.s("net.detail.noLive", "Live traffic per address is not available"),
                    detail: L.s("net.detail.noLiveWhy", "nettop could not be used; these are the TCP connections the system lists for this app."))
        FactRow("PID", g.pids.map(String.init).joined(separator: ", "))
        FactRow(L.s("net.apps.colConns", "Conns"), String(g.connections))
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(g.remotes) { c in
                    Text("\(c.proto)  \(c.localHost):\(c.localPort ?? 0) → \(c.remoteHost):\(c.remotePort ?? 0)  \(c.state)  \(GeoIP.shared.countryDisplay(c.remoteHost))")
                        .font(.system(.caption, design: .monospaced))
                }
            }
        }
    }
}
