import SwiftUI
import CheckupCore

/// Entry view of the "network" page: header buttons + tool tab bar. Tool state lives in module-owned stores,
/// so a running test keeps going when the tab (or the page) changes.
public struct NetworkPage: View {
    public init() {}

    @ObservedObject private var net = NetworkStore.shared
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var path = PathWatcher.shared

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(L.s("core.page.network", "Network"), subtitle: L.s("net.page.subtitle", "Connection · traffic · interfaces · tools")) {
                Button { net.open(.diagnose) } label: { Label(L.s("net.tab.diagnose", "Diagnose"), systemImage: "stethoscope") }
                Button(L.s("net.action.networkSettings", "Network Settings")) { SettingsPane.open(SettingsPane.network) }
                Button(L.s("net.action.wifiSettings", "Wi-Fi Settings")) { SettingsPane.open(SettingsPane.wifi) }
                Button(L.s("net.action.routerAdmin", "Router Admin")) { openRouter() }
                Button { net.showSettings = true } label: { Image(systemName: "gearshape") }
                    .help(L.s("net.settings.title", "Network settings"))
            }
            tabBar
            if !path.satisfied && net.tool != .overview && net.tool != .wifi && net.tool != .firewall && net.tool != .fixes && net.tool != .diagnose {
                VerdictLine(severity: .warning, text: L.s("net.page.offline", "This Mac is not connected to a network right now."),
                            detail: L.s("net.page.offlineNote", "Tools that need the network will not get answers until the connection is back. Diagnose shows where it breaks."))
            }
            ScrollView {
                toolView(net.tool)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.bottom, 16)
            }
        }
        .padding(16)
        .sheet(isPresented: $net.showSettings) { NetworkSettingsSheet() }
        .onAppear {
            PathWatcher.shared.start()
            if let t = router.consumeTarget(for: .network) { net.handle(target: t) }
        }
        .onChange(of: router.targetToken) {
            if let t = router.consumeTarget(for: .network) { net.handle(target: t) }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(NetworkTool.tabs) { t in
                    let selected = net.tool == t || (t == .speed && net.tool == .lanSpeed) || (t == .overview && net.tool == .diagnose)
                    Button { net.tool = t } label: {
                        Text(t.title)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                }
            }
        }
    }

    @ViewBuilder private func toolView(_ tool: NetworkTool) -> some View {
        switch tool {
        case .overview: NetworkOverview()
        case .speed:
            VStack(alignment: .leading, spacing: 10) {
                SpeedTool()
                Button(L.s("net.page.lanSpeedLink", "LAN speed test between two Macs →")) { net.tool = .lanSpeed }.buttonStyle(.accentLink)
            }
        case .lanSpeed:
            VStack(alignment: .leading, spacing: 10) {
                Button(L.s("net.page.backToSpeed", "← Internet speed test")) { net.tool = .speed }.buttonStyle(.accentLink)
                LANSpeedTool()
            }
        case .ping: PingTool()
        case .trace: TraceTool()
        case .dns: DNSTool()
        case .ports: PortsTool()
        case .lan: LANTool()
        case .wifi: WiFiTool()
        case .firewall: FirewallTool()
        case .apps: AppsTool()
        case .fixes: QuickFixesTool()
        case .diagnose: DiagnoseTool()
        }
    }

    private func openRouter() {
        if let gw = SystemNetwork.globalIPv4().router {
            NetUtil.openInBrowser(gw)
        } else {
            Confirm.inform(title: L.s("net.action.routerAdmin", "Router Admin"),
                           message: L.s("net.page.noGateway", "No router address was found. Connect to a network first."))
        }
    }
}

/// Overview tab: connection path, traffic, interfaces, public IP, top apps.
struct NetworkOverview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ConnectionPathCard()
            TrafficCard()
            HStack(alignment: .top, spacing: 12) {
                InterfacesCard().frame(maxWidth: .infinity)
                VStack(spacing: 12) {
                    PublicIPCard()
                    TopAppsCard()
                }
                .frame(width: 340)
            }
        }
    }
}

/// Header settings sheet: alerts, background ping, chart window, public IP, online lookups.
struct NetworkSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var alerts = NetworkAlerts.shared
    @State private var bump = 0

    private func binding(_ key: String, _ def: Bool, after: (() -> Void)? = nil) -> Binding<Bool> {
        Binding(get: { _ = bump; return NetSettings.bool(key, def) },
                set: { NetSettings.set(key, $0); bump += 1; after?() })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.s("net.settings.title", "Network settings")).font(.title2.weight(.semibold))
            Form {
                Section(L.s("net.settings.ping", "Ping monitor")) {
                    Toggle(L.s("net.settings.bgPing", "Track in background (even when the Network page is closed)"),
                           isOn: Binding(get: { settings.settings.pingBackgroundTracking },
                                         set: { v in
                                             settings.update { $0.pingBackgroundTracking = v }
                                             if v { PingMonitor.shared.start(host: settings.settings.pingHost) }
                                         }))
                    Text(L.s("net.settings.bgPingNote", "Pings {0} once a second while Mac Checkup runs. Almost no data is used.", settings.settings.pingHost))
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle(L.s("net.settings.notifyLost", "Notify me when the internet connection is lost"), isOn: binding("notifyInternetLost", true))
                }
                Section(L.s("net.alerts.menu", "Alerts")) {
                    Toggle(L.s("net.alerts.newApp", "An app uses the internet for the first time"),
                           isOn: Binding(get: { _ = bump; return NetSettings.alertNewApp }, set: { alerts.setNewApp($0); bump += 1 }))
                    Picker(L.s("net.alerts.mb", "More than … MB per minute"),
                           selection: Binding(get: { _ = bump; return NetSettings.alertMbPerMin }, set: { alerts.setMbPerMin($0); bump += 1 })) {
                        Text(L.s("net.alerts.off", "Off")).tag(0)
                        ForEach([10, 50, 100, 500], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                    Toggle(L.s("net.alerts.blocklist", "Contact with known malware control servers"),
                           isOn: Binding(get: { _ = bump; return NetSettings.alertBlocklist }, set: { alerts.setBlocklist($0); bump += 1 }))
                    Text(L.s("net.settings.alertsFooter", "While an alert is on, the per-app traffic monitor keeps running in the background (a little CPU). The malware list is downloaded from feodotracker.abuse.ch once a day, only while that alert is on."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(L.s("net.settings.overview", "Overview")) {
                    Picker(L.s("net.settings.window", "Traffic chart window"),
                           selection: Binding(get: { _ = bump; return NetSettings.trafficWindow }, set: { NetSettings.set("trafficWindow", $0); bump += 1 })) {
                        ForEach([300, 600, 1800, 3600], id: \.self) { Text(TrafficCard.windowText($0)).tag($0) }
                    }
                    Toggle(L.s("net.settings.hideIP", "Hide the public IP card"), isOn: binding("hidePublicIP", false))
                    Text(L.s("net.settings.ipNote", "The public IP is asked from ipwho.is (fallback ipapi.co) when the Network page opens."))
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle(L.s("net.settings.ipinfo", "Allow online owner and city lookups (ipinfo.io) without asking each time"), isOn: binding("onlineIpInfo", false))
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(L.s("core.close", "Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 620)
    }
}
