import SwiftUI
import CheckupCore

struct PublicIPInfo: Equatable, Codable {
    var ip: String
    var isp: String?
    var city: String?
    var region: String?
    var country: String?
    var asn: String?
    var timezone: String?
    var ipv6: String?
    var fallback: Bool = false
    var location: String? {
        let parts = [city, region, country].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Tolerant readers of the two providers' JSON (never throw; timezone may be an object). Pure, unit-tested.
enum PublicIPParser {
    private static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func ipwho(_ data: Data) -> PublicIPInfo? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ip = str(o["ip"]) else { return nil }
        if let ok = o["success"] as? Bool, !ok { return nil }
        let conn = o["connection"] as? [String: Any]
        let tz: String? = (o["timezone"] as? [String: Any]).flatMap { str($0["id"]) } ?? str(o["timezone"])
        return PublicIPInfo(ip: ip, isp: str(conn?["isp"]) ?? str(conn?["org"]), city: str(o["city"]), region: str(o["region"]),
                            country: str(o["country"]), asn: str(conn?["asn"]).map { $0.hasPrefix("AS") ? $0 : "AS" + $0 }, timezone: tz)
    }

    static func ipapi(_ data: Data) -> PublicIPInfo? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ip = str(o["ip"]) else { return nil }
        if o["error"] as? Bool == true { return nil }
        return PublicIPInfo(ip: ip, isp: str(o["org"]), city: str(o["city"]), region: str(o["region"]), country: str(o["country_name"]),
                            asn: str(o["asn"]), timezone: str(o["timezone"]), fallback: true)
    }
}

/// Fetched only when the Network page opens or the user presses Retry; cached 10 minutes.
final class PublicIPStore: ObservableObject {
    static let shared = PublicIPStore()
    @Published private(set) var state: LoadState<PublicIPInfo> = .loading
    @Published private(set) var updated: Date?
    @Published private(set) var loading = false

    @MainActor func loadIfNeeded() {
        if let u = updated, Date().timeIntervalSince(u) < 600, state.value != nil { return }
        load()
    }

    @MainActor func load() {
        guard !loading, !NetSettings.hidePublicIP else { return }
        loading = true
        if state.value == nil { state = .loading }
        Task { @MainActor in
            let session = URLSession(configuration: .ephemeral)
            var info: PublicIPInfo?
            if let u = URL(string: "https://ipwho.is/?fields=ip,success,type,country,country_code,region,city,connection,timezone"),
               let (d, _) = try? await session.data(for: URLRequest(url: u, timeoutInterval: 8)) {
                info = PublicIPParser.ipwho(d)
            }
            if info == nil, let u = URL(string: "https://ipapi.co/json/"), let (d, _) = try? await session.data(for: URLRequest(url: u, timeoutInterval: 8)) {
                info = PublicIPParser.ipapi(d)
            }
            if var i = info {
                // IPv6: the provider saw an IPv6 address, or the interface has a global IPv6 address (local fact)
                if i.ip.contains(":") { i.ipv6 = i.ip }
                else if let primary = await InterfaceCollector.collectAsync(includeMedia: false).first(where: \.isPrimary) {
                    i.ipv6 = primary.ipv6.first { NetAddress.isPublic($0) }
                }
                state = .loaded(i); updated = Date()
            } else {
                AppLog.info("Public IP: both providers failed")
                state = .failed(L.s("net.pip.unavailable", "The public address could not be read — no internet, or both providers did not answer."))
            }
            loading = false
        }
    }
}

struct PublicIPCard: View {
    @ObservedObject var store = PublicIPStore.shared
    @ObservedObject var settings = SettingsStore.shared
    @State private var copied = false

    var body: some View {
        let hidden = NetSettings.hidePublicIP
        SectionCard(L.s("net.pip.title", "Public IP"), accessory: {
            HStack(spacing: 6) {
                if !hidden {
                    if let ip = store.state.value?.ip {
                        Button(copied ? L.s("net.pip.copied", "Copied") : L.s("net.pip.copy", "Copy")) { NetUtil.copy(ip); copied = true }
                    }
                    Button(L.s("net.pip.retry", "Retry")) { store.load() }.disabled(store.loading)
                }
                Button(hidden ? L.s("net.pip.show", "Show") : L.s("net.pip.hide", "Hide")) {
                    NetSettings.set("hidePublicIP", !hidden)
                    if hidden { store.load() }
                }
            }
            .controlSize(.small)
        }) {
            if hidden {
                Text(L.s("net.pip.hiddenNote", "Hidden. Nothing is requested while the card is hidden.")).font(.callout).foregroundStyle(.secondary)
            } else {
                store.state.view(loadingText: L.s("net.pip.loading", "Asking ipwho.is…")) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(i.ip).font(.title3.weight(.semibold).monospacedDigit()).textSelection(.enabled)
                            if SystemNetwork.isVPNInterface(SystemNetwork.globalIPv4().interface) { Chip(text: L.s("net.pip.vpn", "VPN active"), severity: .info) }
                        }
                        FactRow(L.s("net.pip.provider", "Provider"), i.isp)
                        FactRow(L.s("net.pip.location", "Location"), i.location)
                        FactRow("ASN", i.asn)
                        FactRow(L.s("net.pip.timezone", "Time zone"), i.timezone)
                        FactRow("IPv6", i.ipv6)
                        Text(L.s("net.pip.updated", "Last updated: {0}", store.updated.map(NetUtil.time) ?? "") + (i.fallback ? " " + L.s("net.pip.fallback", "(fallback source ipapi.co)") : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { store.loadIfNeeded() }
        .onChange(of: copied) { _, c in if c { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false } } }
    }
}
