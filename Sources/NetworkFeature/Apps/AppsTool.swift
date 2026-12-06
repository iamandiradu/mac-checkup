import SwiftUI
import CheckupCore

/// Apps tool: per-app network usage, connections, grouping, export, block/allow, alerts menu.
struct AppsTool: View {
    @ObservedObject var store = AppUsageStore.shared
    @ObservedObject var blocks = AppBlockStore.shared
    @ObservedObject var alerts = NetworkAlerts.shared
    @ObservedObject var settings = SettingsStore.shared
    @State private var search = ""
    @State private var listeningOnly = false
    @State private var grouped = SettingsStore.shared.value("network.appsGrouped", default: true)
    @State private var selection: AppNetRow.ID?

    private var shown: [AppNetRow] {
        var rows = grouped ? AppUsageStore.group(store.rows) : store.rows
        if listeningOnly { rows = rows.filter { $0.listening > 0 } }
        if !search.isEmpty {
            rows = rows.filter { r in
                r.name.localizedCaseInsensitiveContains(search) || (r.path ?? "").localizedCaseInsensitiveContains(search)
                    || r.remotes.contains { $0.remoteHost.contains(search) || (ReverseDNS.shared.cached($0.remoteHost).flatMap { $0 } ?? "").localizedCaseInsensitiveContains(search) }
            }
        }
        return rows.sorted {
            let a = $0.downBps + $0.upBps, b = $1.downBps + $1.upBps
            if a != b { return a > b }
            if $0.ended != $1.ended { return !$0.ended }
            return ($0.totalIn + $0.totalOut) > ($1.totalIn + $1.totalOut)
        }
    }

    var body: some View {
        let rows = shown
        VStack(alignment: .leading, spacing: 10) {
            ToolIntro(title: L.s("net.apps.title", "Network apps"),
                      text: L.s("net.apps.subtitle", "Which apps use the network, how much, and where they connect")) {
                alertsMenu
                Button(L.s("net.refresh", "Refresh")) { store.refreshNow(); blocks.refresh() }
                Button(L.s("net.export", "Export CSV…")) { export(rows) }.disabled(rows.isEmpty)
            }
            HStack(spacing: 12) {
                TextField(L.s("net.apps.search", "Search app, path or address"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                Toggle(L.s("net.apps.listening", "Listening only"), isOn: $listeningOnly)
                Toggle(L.s("net.apps.group", "Group by app"), isOn: $grouped)
                    .onChange(of: grouped) { _, v in SettingsStore.shared.setValue("network.appsGrouped", v) }
                Spacer()
            }
            .toggleStyle(.checkbox)
            Text(sourceText).font(.caption).foregroundStyle(store.source == .nettop ? Color.secondary : Color.orange)
            if rows.contains(where: \.flagged) {
                Label(L.s("net.apps.riskNote", "Marked apps are unsigned or run from an unusual place (Downloads, temporary folders). This is not malware detection — check them if you do not recognise them."),
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if store.lastUpdate == nil {
                StateView(.loading(L.s("net.top.loading", "Reading connections…"))).frame(minHeight: 200)
            } else if store.source == .unavailable {
                StateView(.failed(L.s("net.apps.unavailable", "Network usage per app could not be read on this Mac."))).frame(minHeight: 200)
            } else if rows.isEmpty {
                StateView(.empty(search.isEmpty ? L.s("net.top.empty", "No application is connected to the network right now.") : L.s("net.apps.noMatch", "No app matches the search."))).frame(minHeight: 200)
            } else {
                table(rows).frame(minHeight: 360)
            }
        }
        .onAppear { store.acquire("apps"); blocks.refreshIfStale() }
        .onDisappear { store.release("apps") }
    }

    private var sourceText: String {
        switch store.source {
        case .nettop: L.s("net.apps.sourceNettop", "Traffic from macOS network statistics (TCP and UDP, IPv4 and IPv6), updated every 2 seconds. Names in brackets are reverse lookups.")
        case .netstatOnly: L.s("net.apps.sourceNetstat", "Traffic from the TCP connection counters only (UDP not counted) — nettop is not available.")
        case .unavailable: L.s("net.apps.unavailable", "Network usage per app could not be read on this Mac.")
        }
    }

    private func table(_ rows: [AppNetRow]) -> some View {
        Table(rows, selection: $selection) {
            TableColumn(L.s("net.apps.colProcess", "App")) { r in
                HStack(spacing: 6) {
                    AppIcon(path: r.bundlePath ?? r.path, size: 16)
                    Text(r.name).foregroundStyle(r.ended ? .secondary : .primary)
                    if r.flagged { StatusDot(.warning, size: 6).help(L.s("net.apps.riskTip", "Unsigned program or unusual location")) }
                    if !grouped || r.pids.count == 1 { Text("\(r.pids.first ?? 0)").font(.caption2).foregroundStyle(.secondary) }
                    else { Text("×\(r.pids.count)").font(.caption2).foregroundStyle(.secondary) }
                }
                .help(r.path ?? "")
            }.width(min: 160, ideal: 210)
            TableColumn(L.s("net.apps.colLocation", "Location")) { r in
                Text(r.busiest.map { GeoIP.shared.countryDisplay($0.remoteHost) } ?? "").font(.caption)
            }.width(min: 70, ideal: 110)
            TableColumn(L.s("net.apps.colNow", "Now ↓ / ↑")) { r in
                Text(r.ended ? "" : "\(Format.rate(r.downBps)) / \(Format.rate(r.upBps))").font(.caption.monospacedDigit())
            }.width(min: 110, ideal: 140)
            TableColumn(L.s("net.apps.colTotal", "Total")) { r in
                Text(Format.bytes(r.totalIn + r.totalOut)).font(.caption.monospacedDigit()).help("↓ \(Format.bytes(r.totalIn))  ↑ \(Format.bytes(r.totalOut))")
            }.width(min: 60, ideal: 75)
            TableColumn(L.s("net.apps.colConns", "Conns")) { r in Text("\(r.connections)").monospacedDigit() }.width(min: 40, ideal: 50)
            TableColumn(L.s("net.apps.colRemote", "Remote")) { r in
                let b = r.busiest
                let extra = Set(r.remotes.map(\.remoteHost)).count - 1
                Text(b.map { ($0.remoteHost) + (extra > 0 ? "  +\(extra)" : "") } ?? "").font(.caption.monospacedDigit())
                    .help(r.remotes.prefix(30).map { "\($0.remoteHost):\($0.remotePort ?? 0)" }.joined(separator: "\n"))
            }.width(min: 100, ideal: 140)
            TableColumn(L.s("net.apps.colSite", "Site / service")) { r in
                Text(r.busiest.map(siteText) ?? "").font(.caption).lineLimit(1)
            }.width(min: 120, ideal: 190)
            TableColumn(L.s("net.apps.colState", "State")) { r in
                Text(stateText(r)).font(.caption).foregroundStyle(r.ended ? .secondary : .primary)
            }.width(min: 60, ideal: 80)
            TableColumn(L.s("net.apps.colFirewall", "Firewall")) { r in AppBlockButton(row: r) }.width(min: 110, ideal: 120)
        }
        .contextMenu(forSelectionType: AppNetRow.ID.self) { ids in
            if let id = ids.first, let r = rows.first(where: { $0.id == id }) {
                Button(L.s("net.apps.details", "Details…")) { openDetail(r) }
                if let b = r.busiest {
                    Button(L.s("net.apps.copyRemote", "Copy remote address")) { NetUtil.copy(b.remoteHost) }
                    Button(L.s("net.apps.pingRemote", "Ping this address")) { NetworkStore.shared.open(.ping, target: b.remoteHost) }
                    Button(L.s("net.apps.traceRemote", "Trace the route")) { NetworkStore.shared.open(.trace, target: b.remoteHost) }
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let r = rows.first(where: { $0.id == id }) { openDetail(r) }
        }
    }

    private func siteText(_ c: AppConnection) -> String {
        let name = ReverseDNS.shared.cached(c.remoteHost).flatMap { $0 }.map { "[\($0)]" }
        let svc = PortServices.name(remotePort: c.remotePort, localPort: c.localPort, udp: c.isUDP)
        return [name, svc.isEmpty ? nil : svc].compactMap { $0 }.joined(separator: " · ")
    }

    private func stateText(_ r: AppNetRow) -> String {
        if r.ended { return L.s("net.apps.ended", "ended") }
        if r.connections > 0 { return L.s("net.apps.connected", "Connected") }
        if r.listening > 0 { return L.s("net.apps.listeningState", "Listening") }
        return L.s("net.apps.idle", "Idle")
    }

    private func openDetail(_ r: AppNetRow) {
        AppRouter.shared.openWindow(id: "network-app-detail", value: grouped ? (r.bundlePath ?? r.path ?? r.name) : "pid:\(r.pids.first ?? 0)")
    }

    private var alertsMenu: some View {
        let on = [NetSettings.alertNewApp, NetSettings.alertMbPerMin > 0, NetSettings.alertBlocklist].filter { $0 }.count
        return Menu(on > 0 ? L.s("net.alerts.menuOn", "Alerts · {0} on", on) : L.s("net.alerts.menu", "Alerts")) {
            Toggle(L.s("net.alerts.newApp", "An app uses the internet for the first time"), isOn: Binding(get: { NetSettings.alertNewApp }, set: { alerts.setNewApp($0) }))
            Menu(L.s("net.alerts.mb", "More than … MB per minute")) {
                ForEach([0, 50, 100, 250, 500, 1000], id: \.self) { v in
                    Button { alerts.setMbPerMin(v) } label: {
                        let t = v == 0 ? L.s("net.off", "Off") : "\(v) MB"
                        if NetSettings.alertMbPerMin == v { Label(t, systemImage: "checkmark") } else { Text(t) }
                    }
                }
            }
            Toggle(L.s("net.alerts.blocklist", "Contact with known malware control servers"), isOn: Binding(get: { NetSettings.alertBlocklist }, set: { alerts.setBlocklist($0) }))
            Divider()
            Button(L.s("net.alerts.forget", "Forget the known apps")) { alerts.forgetKnown() }
            Text(L.s("net.alerts.footer", "While an alert is on, the traffic monitor keeps running in the background (a little CPU while traffic is heavy). The blocklist comes from feodotracker.abuse.ch, once a day."))
        }
        .fixedSize()
    }

    private func export(_ rows: [AppNetRow]) {
        let header = ["Program", "PID", "Path", "Protocol", "Down B/s", "Up B/s", "Received", "Sent", "Connections", "State", "Remote", "Site", "Country"]
        var lines: [[String]] = []
        for r in rows {
            let b = r.busiest
            lines.append([r.name, r.pids.map(String.init).joined(separator: " "), r.path ?? "", b?.proto ?? "",
                          String(Int(r.downBps)), String(Int(r.upBps)), String(r.totalIn), String(r.totalOut), String(r.connections),
                          stateText(r), b.map { "\($0.remoteHost):\($0.remotePort ?? 0)" } ?? "", b.map(siteText) ?? "",
                          b.map { GeoIP.shared.countryCode($0.remoteHost) ?? "" } ?? ""])
        }
        NetUtil.saveCSV(name: NetUtil.fileName("Network-Apps"), header: header, rows: lines)
    }
}
