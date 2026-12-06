import SwiftUI
import CheckupCore

/// One step of the chain This Mac -> Interface -> Router -> DNS -> Internet.
struct PathNode: Equatable {
    var state: Severity = .notTested
    var sub: String = ""
    var value: String = ""
}

/// Verdict of the chain. Pure inputs so the logic is unit-tested.
struct PathVerdict: Equatable {
    var severity: Severity
    var title: String
    var note: String
}

enum PathLogic {
    struct Input: Equatable {
        var connected: Bool
        var gateway: String?
        var routerMs: Double?
        var routerNeedsPermission = false
        var dnsMs: Double?
        var internetMs: Double?
        var weakWiFi = false
        var signalText = ""
    }

    static func states(_ i: Input) -> (router: Severity, dns: Severity, net: Severity) {
        let r: Severity = i.gateway == nil ? .critical : i.routerNeedsPermission ? .info : i.routerMs == nil ? .critical : i.routerMs! > 50 ? .warning : .ok
        let d: Severity = i.dnsMs == nil ? .critical : i.dnsMs! > 300 ? .warning : .ok
        let n: Severity = i.internetMs == nil ? .critical : i.internetMs! > 120 ? .warning : .ok
        return (r, d, n)
    }

    /// The first step that does not work, in one plain sentence (texts as in SMD Win).
    static func verdict(_ i: Input) -> PathVerdict {
        guard i.connected else {
            return PathVerdict(severity: .critical, title: L.s("net.path.v.notConnected", "Not connected"),
                               note: L.s("net.path.v.notConnectedNote", "This Mac is not connected to any network — check the cable or turn on Wi-Fi."))
        }
        let s = states(i)
        if i.gateway == nil || s.router == .critical {
            return PathVerdict(severity: .critical, title: L.s("net.path.v.router", "Router not answering"),
                               note: i.gateway == nil
                               ? L.s("net.path.v.noGateway", "The interface has no router address — the network did not give this Mac a proper address. Try Renew DHCP lease.")
                               : L.s("net.path.v.routerNote", "The router does not answer — restart the router, or check the cable / Wi-Fi signal."))
        }
        if s.net == .critical && s.dns == .critical {
            return PathVerdict(severity: .critical, title: L.s("net.path.v.noInternet", "No internet"),
                               note: L.s("net.path.v.noInternetNote", "The router works but there is no internet — the provider or the router's internet connection is down."))
        }
        if s.dns == .critical {
            return PathVerdict(severity: .critical, title: L.s("net.path.v.dns", "Names don't resolve"),
                               note: L.s("net.path.v.dnsNote", "The internet answers, but website names can't be found — try Flush DNS, or set another DNS (for example 1.1.1.1)."))
        }
        if s.net == .critical {
            return PathVerdict(severity: .warning, title: L.s("net.path.v.pingBlocked", "Ping blocked"),
                               note: L.s("net.path.v.pingBlockedNote", "Websites resolve, but the internet test address does not answer to ping — often a firewall on the network; pages may still work."))
        }
        if s.net == .warning || s.router == .warning || s.dns == .warning || i.weakWiFi {
            let note: String
            if i.weakWiFi { note = L.s("net.path.v.weakWifi", "Wi-Fi signal is weak ({0}) — move closer to the router or use a cable.", i.signalText) }
            else if s.router == .warning { note = L.s("net.path.v.slowRouter", "The router answers slowly ({0}) — it may be overloaded or the Wi-Fi is congested.", NetUtil.ms(i.routerMs)) }
            else if s.dns == .warning { note = L.s("net.path.v.slowDns", "DNS answers slowly ({0}) — another DNS server may be faster.", NetUtil.ms(i.dnsMs)) }
            else { note = L.s("net.path.v.slowNet", "The internet answers slowly ({0}) — the network or the provider is busy. Nothing to fix on this Mac.", NetUtil.ms(i.internetMs)) }
            return PathVerdict(severity: .warning, title: L.s("net.path.v.slow", "Works · slow"), note: note)
        }
        let routerText = i.routerNeedsPermission ? L.s("net.path.permission", "permission needed") : NetUtil.ms(i.routerMs)
        return PathVerdict(severity: .ok, title: L.s("net.path.v.ok", "Everything works"),
                           note: L.s("net.path.v.okNote", "Router {0} · DNS {1} · internet {2}.", routerText, NetUtil.ms(i.dnsMs), NetUtil.ms(i.internetMs)))
    }
}

/// Checks the chain every 10 s while the overview is visible.
final class ConnectionPathStore: ObservableObject {
    static let shared = ConnectionPathStore()
    @Published private(set) var nodes = [PathNode](repeating: PathNode(), count: 5)
    @Published private(set) var verdict: PathVerdict?
    @Published private(set) var interfaceTitle = ""
    @Published private(set) var lastInput: PathLogic.Input?
    @Published private(set) var lastChecked: Date?
    private var busy = false

    @MainActor func check() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let snap = await Task.detached { SystemNetwork.snapshot() }.value
            let ifaces = await Task.detached { InterfaceCollector.collect(includeMedia: false) }.value
            let wifi = await Task.detached { WiFiReader.quickLink() }.value
            let primary = ifaces.first { $0.id == snap.primaryInterface }
            var n = [PathNode](repeating: PathNode(), count: 5)
            let connected = primary != nil && (primary?.ipv4.isEmpty == false)
            n[0] = PathNode(state: connected ? .ok : .critical, sub: primary?.ipv4.first ?? L.s("net.path.noIP", "no IP address"), value: connected ? "OK" : "")
            guard let p = primary, connected else {
                n[1] = PathNode(state: .critical, sub: L.s("net.path.notConnected", "not connected"), value: "")
                nodes = n; interfaceTitle = L.s("net.path.interface", "Interface")
                let input = PathLogic.Input(connected: false)
                verdict = PathLogic.verdict(input); lastInput = input; lastChecked = Date()
                return
            }
            interfaceTitle = p.kind == .wifi ? L.s("net.kind.wifi", "Wi-Fi") : p.kind == .ethernet ? L.s("net.kind.ethernet", "Ethernet") : p.kind == .vpn ? "VPN" : L.s("net.path.interface", "Interface")
            var weak = false, signalText = ""
            var sub1 = p.displayName
            if p.kind == .wifi, let w = wifi {
                weak = w.rssi != 0 && w.rssi < -70
                signalText = "\(w.rssi) dBm"
                sub1 = (w.ssid ?? p.displayName) + (w.rssi != 0 ? " · \(w.rssi) dBm" : "")
            }
            n[1] = PathNode(state: weak ? .warning : .ok, sub: sub1, value: p.linkSpeedMbps.map { NetUtil.mbps($0) } ?? "")
            let gw = snap.gateway
            async let routerProbe: (Double?, Bool) = {
                guard let gw else { return (nil, false) }
                let first = await ICMPPinger.pingAsync(gw, timeout: 1.5)
                if case .unreachable = first, NetAddress.isPrivate(gw) {
                    // macOS refuses to send into the local network without the Local Network permission
                    return (nil, true)
                }
                return (await ICMPPinger.medianAsync(gw, timeout: 1.5), false)
            }()
            async let dnsProbe = ICMPPinger.resolveTime("www.apple.com", timeout: 3)
            async let netProbe = ICMPPinger.medianAsync("1.1.1.1", timeout: 2)
            let (router, needsPermission) = await routerProbe
            let dns = await dnsProbe
            var net = await netProbe
            var netHost = "1.1.1.1"
            if net == nil { net = await ICMPPinger.medianAsync("8.8.8.8", timeout: 2); netHost = "8.8.8.8" }
            let input = PathLogic.Input(connected: true, gateway: gw, routerMs: router, routerNeedsPermission: needsPermission && router == nil,
                                        dnsMs: dns?.ms, internetMs: net, weakWiFi: weak, signalText: signalText)
            let s = PathLogic.states(input)
            n[2] = PathNode(state: s.router, sub: gw ?? L.s("net.path.noGateway", "no router"),
                            value: input.routerNeedsPermission ? L.s("net.path.permission", "permission needed") : router.map { NetUtil.ms($0) } ?? L.s("net.path.noReply", "no reply"))
            n[3] = PathNode(state: s.dns, sub: snap.dns.first ?? "DNS", value: dns.map { NetUtil.ms($0.ms) } ?? L.s("net.path.failed", "failed"))
            n[4] = PathNode(state: s.net, sub: netHost, value: net.map { NetUtil.ms($0) } ?? L.s("net.path.noReply", "no reply"))
            nodes = n
            verdict = PathLogic.verdict(input)
            lastInput = input
            lastChecked = Date()
        }
    }
}

struct ConnectionPathCard: View {
    @ObservedObject var store = ConnectionPathStore.shared
    @Environment(\.colorScheme) private var scheme

    private var titles: [String] {
        [L.s("net.path.thisMac", "This Mac"), store.interfaceTitle.isEmpty ? L.s("net.path.interface", "Interface") : store.interfaceTitle,
         L.s("net.path.router", "Router"), "DNS", L.s("net.path.internet", "Internet")]
    }
    private let symbols = ["laptopcomputer", "wifi", "wifi.router", "text.magnifyingglass", "globe"]

    var body: some View {
        let p = Palette.current(scheme)
        SectionCard(L.s("net.path.title", "Connection"), alert: store.verdict.map { $0.severity >= .warning ? $0.severity : nil } ?? nil) {
            VStack(alignment: .leading, spacing: 12) {
                if let v = store.verdict {
                    HStack(spacing: 8) {
                        StatusDot(v.severity, size: 10)
                        Text(v.title).font(.headline).foregroundStyle(p.color(for: v.severity))
                        Text(v.severity == .ok ? L.s("net.path.every10", "Each step is checked every 10 seconds") : v.note)
                            .font(.callout).foregroundStyle(v.severity == .ok ? .secondary : .primary).lineLimit(2).help(v.note)
                    }
                } else {
                    HStack { ProgressView().controlSize(.small); Text(L.s("net.path.checking", "Checking the connection…")).foregroundStyle(.secondary) }
                }
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<5, id: \.self) { i in
                        if i > 0 {
                            Rectangle().fill(store.nodes[i].state == .notTested ? Color.secondary.opacity(0.3) : p.color(for: store.nodes[i].state))
                                .frame(height: 3).frame(maxWidth: .infinity).padding(.top, 22)
                        }
                        Button { tap(i) } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    Circle().stroke(store.nodes[i].state == .notTested ? Color.secondary.opacity(0.3) : p.color(for: store.nodes[i].state), lineWidth: 3)
                                        .frame(width: 44, height: 44)
                                    Image(systemName: i == 1 && store.interfaceTitle != L.s("net.kind.wifi", "Wi-Fi") ? "cable.connector" : symbols[i]).font(.system(size: 18))
                                }
                                Text(titles[i]).font(.caption.weight(.semibold))
                                Text(store.nodes[i].sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                Text(store.nodes[i].value).font(.caption2.monospacedDigit())
                                    .foregroundStyle(store.nodes[i].state == .notTested ? .secondary : p.color(for: store.nodes[i].state))
                            }
                            .frame(width: 110)
                        }
                        .buttonStyle(.plain)
                        .help(i == 1 ? L.s("net.path.tapWifi", "Open the Wi-Fi tool") : i >= 2 ? L.s("net.path.tapPing", "Monitor this address with Ping") : "")
                    }
                }
            }
        }
        .whileVisible(every: 10) { store.check() }
    }

    private func tap(_ i: Int) {
        switch i {
        case 1: NetworkStore.shared.open(.wifi)
        case 2, 3, 4:
            let host = store.nodes[i].sub
            if NetAddress.isIPAddress(host) { NetworkStore.shared.open(.ping, target: host) }
        default: break
        }
    }
}
