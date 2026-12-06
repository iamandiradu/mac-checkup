import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/network.md
public enum NetworkModule {
    public static let id = "network"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .network, group: .hardware, order: 3, symbol: "network",
                           title: { L.s("core.page.network", "Network") },
                           keywords: { [L.s("net.tab.wifi", "Wi-Fi"), L.s("net.tab.ping", "Ping"), L.s("net.tab.speed", "Speed test"),
                                        L.s("net.tab.firewall", "Firewall"), "DNS", "IP", "LAN", "traceroute"] }) { NetworkPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "network-app-detail", title: { L.s("net.window.network-app-detail", "App network detail") },
                             defaultSize: CGSize(width: 820, height: 640)) { value in NetworkAppDetailWindow(value: value) },
        ]
        m.healthChecks = NetworkHealth.checks
        m.reportSections = { await NetworkReport.sections() }
        m.diagnostics = NetworkDiagnostics.contributions
        m.onLaunch = { NetworkLifecycle.launch() }
        m.onTerminate = { NetworkLifecycle.terminate() }
        return m
    }()
}

/// Auxiliary window "network-app-detail" (value = "pid:<n>", bundle path or executable path).
public struct NetworkAppDetailWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        AppDetailView(value: value).padding(16)
    }
}

/// Launch / quit hooks: reverters, internet-lost notification, background ping and alerts when enabled.
@MainActor
enum NetworkLifecycle {
    static func launch() {
        ChangeJournal.shared.registerReverter(kind: SocketFilter.journalKind) { await SocketFilter.revert($0) }
        ChangeJournal.shared.registerReverter(kind: QuickFixStore.resetKind) { await QuickFixStore.revertReset($0) }

        let watcher = PathWatcher.shared
        watcher.onChange = { online in
            if !online {
                AppRouter.shared.setBadge(PageBadge(text: nil, severity: .critical), for: .network)
                if NetSettings.notifyInternetLost {
                    _ = NotificationHub.shared.post(AppNotification(kind: .internetLost, severity: .critical,
                                                                    title: L.s("net.notif.lostTitle", "Internet connection lost"),
                                                                    body: L.s("net.notif.lostBody", "This Mac has no network connection. Open Network > Diagnose to see where it breaks."),
                                                                    page: .network))
                }
            } else if !PingMonitor.shared.outages.contains(where: \.inProgress) {
                AppRouter.shared.setBadge(nil, for: .network)
            }
        }
        watcher.start()

        if SettingsStore.shared.settings.pingBackgroundTracking {
            PingMonitor.shared.start(host: SettingsStore.shared.settings.pingHost)
        }
        if NetSettings.anyAlertOn { NetworkAlerts.shared.apply() }
    }

    static func terminate() {
        if PingMonitor.shared.running { PingMonitor.shared.stop() }
        LANSpeedServer.shared.stop()
    }
}

/// Health checks contributed to the System Health Check window. Read-only, fast, never prompt.
enum NetworkHealth {
    static var checks: [HealthCheckDefinition] {
        [
            HealthCheckDefinition(id: "network.internet", group: .system, order: 40,
                                  title: { L.s("net.health.internet", "Internet connection") }, timeout: 10) { await internet() },
            HealthCheckDefinition(id: "network.dns", group: .system, order: 41,
                                  title: { L.s("net.health.dns", "DNS answers") }, timeout: 8) { await dns() },
            HealthCheckDefinition(id: "network.wifi", group: .system, order: 42,
                                  title: { L.s("net.health.wifi", "Wi-Fi signal") }, timeout: 5) { wifi() },
            HealthCheckDefinition(id: "network.sharing", group: .security, order: 40,
                                  title: { L.s("net.health.sharing", "Open sharing services") }, timeout: 12) { await sharing() },
        ]
    }

    static let diagnoseAction = JumpAction.page(PageID.network.rawValue, target: "diagnose")

    /// Pure: verdict for the internet check (unit-tested).
    static func internetVerdict(gateway: String?, internetMs: Double?) -> (Severity, String) {
        if gateway == nil && internetMs == nil {
            return (.critical, L.s("net.health.internetNone", "Not connected to any network."))
        }
        guard let ms = internetMs else {
            return (.critical, L.s("net.health.internetDown", "The internet does not answer (the router does)."))
        }
        if ms > 150 { return (.warning, L.s("net.health.internetSlow", "Connected, but slow to answer ({0}).", NetUtil.ms(ms))) }
        return (.ok, L.s("net.health.internetOk", "Connected — the internet answers in {0}.", NetUtil.ms(ms)))
    }

    static func internet() async -> HealthCheckResult {
        let gw = SystemNetwork.globalIPv4().router
        var ms = await ICMPPinger.medianAsync("1.1.1.1", timeout: 1.5)
        if ms == nil { ms = await ICMPPinger.medianAsync("8.8.8.8", timeout: 1.5) }
        if ms == nil, let r = await ICMPPinger.resolveTime("www.apple.com", timeout: 3), !r.addresses.isEmpty {
            // ICMP may be blocked on this network; a working name lookup still proves a connection
            ms = r.ms
        }
        let v = internetVerdict(gateway: gw, internetMs: ms)
        return HealthCheckResult(id: "network.internet", group: .system, title: L.s("net.health.internet", "Internet connection"),
                                 severity: v.0, summary: v.1,
                                 advice: v.0 == .ok ? nil : L.s("net.health.internetAdvice", "Run Network > Diagnose to see whether the router, the provider or DNS is the problem."),
                                 actionTitle: v.0 == .ok ? nil : L.s("net.tab.diagnose", "Diagnose"), action: v.0 == .ok ? nil : diagnoseAction)
    }

    static func dns() async -> HealthCheckResult {
        let title = L.s("net.health.dns", "DNS answers")
        guard SystemNetwork.globalIPv4().interface != nil else {
            return HealthCheckResult(id: "network.dns", group: .system, title: title, severity: .notTested,
                                     summary: L.s("net.health.offline", "Not tested — this Mac is offline."))
        }
        let r = await ICMPPinger.resolveTime("www.apple.com", timeout: 4)
        guard let r, !r.addresses.isEmpty else {
            return HealthCheckResult(id: "network.dns", group: .system, title: title, severity: .critical,
                                     summary: L.s("net.health.dnsFail", "Website names cannot be resolved."),
                                     advice: L.s("net.health.dnsAdvice", "Try Network > Quick fixes > Flush DNS, or use another DNS server such as 1.1.1.1."),
                                     actionTitle: L.s("net.tab.fixes", "Quick fixes"), action: .page(PageID.network.rawValue, target: "fixes"))
        }
        let sev: Severity = r.ms > 300 ? .warning : .ok
        return HealthCheckResult(id: "network.dns", group: .system, title: title, severity: sev,
                                 summary: sev == .ok ? L.s("net.health.dnsOk", "Names resolve in {0}.", NetUtil.ms(r.ms))
                                                     : L.s("net.health.dnsSlow", "Names resolve slowly ({0}).", NetUtil.ms(r.ms)),
                                 advice: sev == .ok ? nil : L.s("net.health.dnsSlowAdvice", "Compare DNS servers in Network > DNS; another server may answer faster."),
                                 actionTitle: sev == .ok ? nil : L.s("net.tab.dns", "DNS"), action: sev == .ok ? nil : .page(PageID.network.rawValue, target: "dns"))
    }

    static func wifi() -> HealthCheckResult {
        let title = L.s("net.health.wifi", "Wi-Fi signal")
        guard let l = WiFiReader.quickLink(), l.associated else {
            return HealthCheckResult(id: "network.wifi", group: .system, title: title, severity: .notTested,
                                     summary: L.s("net.health.wifiNot", "Not tested — this Mac is not on Wi-Fi."))
        }
        let q = ChannelAnalysis.quality(rssi: l.rssi, noise: l.noise)
        let summary: String
        switch q {
        case .ok, .info: summary = L.s("net.health.wifiGood", "Good signal ({0} dBm).", l.rssi)
        case .warning: summary = L.s("net.health.wifiFair", "Fair signal ({0} dBm) — speed may drop.", l.rssi)
        default: summary = L.s("net.health.wifiWeak", "Weak signal ({0} dBm) — expect drop-outs.", l.rssi)
        }
        let bad = q >= .warning
        return HealthCheckResult(id: "network.wifi", group: .system, title: title, severity: q == .info ? .ok : q, summary: summary,
                                 advice: bad ? L.s("net.health.wifiAdvice", "Move closer to the router, or check Network > Wi-Fi > Channel analysis for a quieter channel.") : nil,
                                 actionTitle: bad ? L.s("net.tab.wifi", "Wi-Fi") : nil, action: bad ? .page(PageID.network.rawValue, target: "wifi") : nil)
    }

    /// Pure: listening ports reachable from other computers, mapped through PortKnowledge (unit-tested).
    static func exposed(_ sockets: [ListeningSocket]) -> [(port: Int, info: PortInfo?, command: String)] {
        var seen = Set<Int>()
        var out: [(port: Int, info: PortInfo?, command: String)] = []
        for s in sockets.sorted(by: { $0.port < $1.port }) where !s.isLoopback && s.proto.uppercased() == "TCP" && !seen.contains(s.port) {
            seen.insert(s.port)
            out.append((s.port, PortKnowledge.describe(port: s.port), s.command))
        }
        return out
    }

    static func sharingVerdict(_ list: [(port: Int, info: PortInfo?, command: String)]) -> (Severity, String) {
        let sharing = list.filter { $0.info?.sharingService != nil || ($0.info?.risk ?? .ok) >= .warning }
        if sharing.isEmpty { return (.ok, L.s("net.health.sharingNone", "No sharing service accepts connections from other computers.")) }
        let names = sharing.prefix(4).map { "\($0.info?.name ?? "\($0.port)") (\($0.port))" }.joined(separator: ", ")
        let sev: Severity = sharing.contains { $0.info?.risk == .critical } ? .warning : .info
        return (sev, L.s("net.health.sharingSome", "Open to the network: {0}.", names))
    }

    static func sharing() async -> HealthCheckResult {
        let title = L.s("net.health.sharing", "Open sharing services")
        let ns = await CommandRunner.run("/usr/sbin/netstat", ["-anv", "-p", "tcp"], timeout: 8)
        var sockets = ConnectionsParser.listening(fromNetstat: ConnectionsParser.netstat(ns.stdout))
        if sockets.isEmpty {
            let l = await CommandRunner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], timeout: 8)
            sockets = ConnectionsParser.lsofListening(l.stdout)
        }
        if sockets.isEmpty && !ns.ok {
            return HealthCheckResult(id: "network.sharing", group: .security, title: title, severity: .notTested,
                                     summary: L.s("net.health.sharingUnread", "Not tested — the list of listening ports could not be read."))
        }
        let v = sharingVerdict(exposed(sockets))
        return HealthCheckResult(id: "network.sharing", group: .security, title: title, severity: v.0, summary: v.1,
                                 advice: v.0 == .ok ? nil : L.s("net.health.sharingAdvice", "Turn off sharing services you do not use in System Settings > General > Sharing."),
                                 actionTitle: v.0 == .ok ? nil : L.s("net.ports.openSharing", "Open Sharing settings"),
                                 action: v.0 == .ok ? nil : .url(SettingsPane.sharing))
    }
}

/// Report sections: interfaces, connection path result, Wi-Fi link, last speed tests.
enum NetworkReport {
    static func sections() async -> [ReportSection] {
        var out: [ReportSection] = []
        let ifaces = await Task.detached { InterfaceCollector.collect() }.value
        out.append(interfacesSection(ifaces))
        out.append(await pathSection())
        if let w = await Task.detached(operation: { WiFiReader.quickLink() }).value, w.associated { out.append(wifiSection(w)) }
        if let s = speedSection() { out.append(s) }
        return out
    }

    static func interfacesSection(_ list: [InterfaceInfo]) -> ReportSection {
        let shown = list.filter { $0.kind != .loopback && ($0.state != .disconnected || $0.kind == .wifi || $0.kind == .ethernet) }
        let rows = shown.map { i in
            [i.displayName + " (\(i.id))", i.stateText, i.ipv4.joined(separator: ", "), i.linkSpeedMbps.map { NetUtil.mbps($0) } ?? "", i.mac ?? ""]
        }
        let inUse = shown.filter { $0.state == .inUse }.count
        return ReportSection(id: "network.interfaces", title: L.s("net.report.interfaces", "Network interfaces"),
                             severity: inUse > 0 ? .ok : .warning,
                             summary: L.s("net.if.count", "{0} found · {1} in use", shown.count, inUse),
                             table: ReportTable(headers: [L.s("net.if.col.name", "Interface"), L.s("net.if.col.state", "State"), "IPv4",
                                                          L.s("net.if.col.speed", "Speed"), "MAC"], rows: rows),
                             notes: [L.s("net.report.privacy", "This section contains MAC addresses and local IP addresses; review before sharing.")])
    }

    static func pathSection() async -> ReportSection {
        let snap = SystemNetwork.snapshot()
        let gw = snap.gateway
        async let router: Double? = gw == nil ? nil : ICMPPinger.medianAsync(gw!, timeout: 1.5)
        async let dns = ICMPPinger.resolveTime("www.apple.com", timeout: 3)
        async let net = ICMPPinger.medianAsync("1.1.1.1", timeout: 2)
        let r = await router, d = await dns, n = await net
        let input = PathLogic.Input(connected: snap.primaryInterface != nil, gateway: gw, routerMs: r,
                                    routerNeedsPermission: gw != nil && r == nil && NetAddress.isPrivate(gw!) && n != nil,
                                    dnsMs: d?.ms, internetMs: n)
        let v = PathLogic.verdict(input)
        return ReportSection(id: "network.path", title: L.s("net.report.path", "Connection path"), severity: v.severity, summary: v.title + " — " + v.note,
                             rows: [ReportRow(L.s("net.path.router", "Router"), [gw, r.map { NetUtil.ms($0) }].compactMap { $0 }.joined(separator: " · ")),
                                    ReportRow("DNS", [snap.dns.first, d.map { NetUtil.ms($0.ms) }].compactMap { $0 }.joined(separator: " · ")),
                                    ReportRow(L.s("net.path.internet", "Internet"), n.map { "1.1.1.1 · " + NetUtil.ms($0) } ?? L.s("net.path.noReply", "no reply"))])
    }

    static func wifiSection(_ w: WiFiLink) -> ReportSection {
        let q = ChannelAnalysis.quality(rssi: w.rssi, noise: w.noise)
        var rows: [ReportRow] = []
        if let s = w.ssid { rows.append(ReportRow(L.s("net.wifi.network", "Network"), s)) }
        rows.append(ReportRow(L.s("net.wifi.signal", "Signal"), "\(w.rssi) dBm (\(ChannelAnalysis.qualityPercent(rssi: w.rssi))%)", severity: q))
        if let n = w.noise { rows.append(ReportRow(L.s("net.wifi.snr", "Noise / SNR"), "\(n) dBm · \(w.rssi - n) dB")) }
        let band = [w.band?.title, w.channel.map { L.s("net.wifi.ch", "ch {0}", $0) }, w.widthMHz.map { "\($0) MHz" }].compactMap { $0 }.joined(separator: " · ")
        if !band.isEmpty { rows.append(ReportRow(L.s("net.wifi.band", "Band"), band)) }
        if let r = w.txRate { rows.append(ReportRow(L.s("net.wifi.linkSpeed", "Link speed"), NetUtil.mbps(r))) }
        if let p = w.phy { rows.append(ReportRow(L.s("net.wifi.standard", "Standard"), p)) }
        if let s = w.security, !s.isEmpty { rows.append(ReportRow(L.s("net.wifi.security", "Security"), s, severity: s == "Open" || s == "WEP" ? .critical : nil)) }
        return ReportSection(id: "network.wifi", title: L.s("net.report.wifi", "Wi-Fi link"), severity: q, rows: rows)
    }

    static func speedSection() -> ReportSection? {
        let records = ["internet", "lan"].compactMap { SpeedRecord.load($0) }
        guard !records.isEmpty else { return nil }
        let rows = records.map { r in
            [r.kind == "lan" ? L.s("net.tab.lanSpeed", "LAN speed") : L.s("net.tab.speed", "Speed test"), Format.date(r.date, time: true),
             r.downMbps.map { NetUtil.mbps($0) } ?? "", r.upMbps.map { NetUtil.mbps($0) } ?? "", NetUtil.ms(r.pingMs), NetUtil.ms(r.jitterMs)]
        }
        return ReportSection(id: "network.speed", title: L.s("net.report.speed", "Last speed tests"),
                             table: ReportTable(headers: [L.s("net.report.test", "Test"), L.s("net.report.date", "Date"), L.s("net.speed.down", "Download"),
                                                          L.s("net.speed.up", "Upload"), L.s("net.speed.pingLabel", "Ping"), L.s("net.speed.jitter", "Jitter")], rows: rows))
    }
}

/// Files for the diagnostic package (no SSIDs / MACs when `redact` is on).
enum NetworkDiagnostics {
    static var contributions: [DiagnosticContribution] {
        [
            DiagnosticContribution(id: "network-interfaces", title: { L.s("net.diagpkg.interfaces", "Network interfaces") },
                                   detail: { "network-interfaces.json" }) { folder, redact in
                let list = redactInterfaces(InterfaceCollector.collect(), redact: redact)
                try? AppPaths.writeJSON(list, to: folder.appendingPathComponent("network-interfaces.json"))
            },
            DiagnosticContribution(id: "ping-outages", title: { L.s("net.diagpkg.outages", "Ping outages") },
                                   detail: { "ping-outages.json" }) { folder, _ in
                try? AppPaths.writeJSON(PingMonitor.loadSavedOutages(), to: folder.appendingPathComponent("ping-outages.json"))
            },
            DiagnosticContribution(id: "wifi-scan", title: { L.s("net.diagpkg.wifi", "Wi-Fi scan") },
                                   detail: { "wifi-scan.json" }) { folder, redact in
                guard WiFiReader.hasHardware else { return }
                let r = WiFiReader.scan()
                try? AppPaths.writeJSON(redactNetworks(r.networks, redact: redact), to: folder.appendingPathComponent("wifi-scan.json"))
            },
        ]
    }

    /// Pure (unit-tested).
    static func redactInterfaces(_ list: [InterfaceInfo], redact: Bool) -> [InterfaceInfo] {
        guard redact else { return list }
        return list.map { var i = $0; if i.mac != nil { i.mac = "redacted" }; return i }
    }

    /// Pure (unit-tested): SSIDs and BSSIDs removed; vendor kept.
    static func redactNetworks(_ list: [SeenNetwork], redact: Bool) -> [SeenNetwork] {
        guard redact else { return list }
        return list.enumerated().map { i, n in var c = n; c.ssid = c.ssid.isEmpty ? "" : "network-\(i + 1)"; c.bssid = ""; return c }
    }
}
