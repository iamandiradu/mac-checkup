import SwiftUI
import CheckupCore

/// DNS lookup: system resolution time, addresses with owner/country, extra records via MiniDNS, 4 pings, map.
@MainActor
final class DNSLookupStore: ObservableObject {
    static let shared = DNSLookupStore()

    @Published var host = "apple.com"
    @Published private(set) var running = false
    @Published private(set) var status: String?
    @Published private(set) var queried: String?
    @Published private(set) var resolveMs: Double?
    @Published private(set) var addresses: [String] = []
    @Published private(set) var records: [DNSType: [DNSRecord]] = [:]
    @Published private(set) var pings: [Double?] = []
    @Published private(set) var owners: [String: IPInfoLookup.Info] = [:]
    @Published private(set) var isIPInput = false
    private var task: Task<Void, Never>?

    var server: String { SystemNetwork.dnsServers().first ?? "1.1.1.1" }

    func lookup() {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !h.isEmpty else { return }
        task?.cancel()
        running = true; queried = h; resolveMs = nil; addresses = []; records = [:]; pings = []; owners = [:]
        isIPInput = NetAddress.isIPAddress(h)
        status = L.s("net.dns.resolving", "Resolving…")
        let server = self.server
        task = Task { [weak self] in
            guard let self else { return }
            if self.isIPInput {
                self.addresses = [h]
                if let name = MiniDNS.reverseName(h) {
                    let r = await Self.ask(name, .ptr, server)
                    self.records[.ptr] = r
                }
            } else {
                guard let t = await ICMPPinger.resolveTime(h) else {
                    self.status = L.s("net.dns.failed", "The name could not be resolved.")
                    self.running = false
                    return
                }
                self.resolveMs = t.ms
                self.addresses = t.addresses
                for type in [DNSType.cname, .aaaa, .mx, .ns, .txt] {
                    if Task.isCancelled { return }
                    self.records[type] = await Self.ask(h, type, server)
                }
                let dmarc = await Self.ask("_dmarc." + h, .txt, server)
                self.records[.ptr] = []   // not used for names
                self.dmarc = dmarc.map(\.value)
            }
            self.status = nil
            ReverseDNS.shared.prefetch(self.addresses)
            let target = self.addresses.first ?? h
            for _ in 0..<4 {
                if Task.isCancelled { return }
                let o = await ICMPPinger.pingAsync(target, timeout: 1.5)
                if case .reply(let ms, _) = o { self.pings.append(ms) } else { self.pings.append(nil) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if NetSettings.onlineIpInfo { await self.fetchOwners() }
            self.running = false
        }
    }

    @Published private(set) var dmarc: [String] = []

    func fetchOwners() async {
        let ips = addresses.filter { NetAddress.isPublic($0) }
        await IPInfoLookup.shared.lookup(ips)
        owners = await IPInfoLookup.shared.all()
    }

    nonisolated static func ask(_ name: String, _ type: DNSType, _ server: String) async -> [DNSRecord] {
        await withTimeout(5) { MiniDNS.ask(name, type: type, server: server)?.0.answers.filter { $0.type == type.rawValue } } ?? []
    }

    func owner(_ ip: String) -> String {
        if !NetAddress.isPublic(ip) { return L.s("net.dns.ownNetwork", "address in your own network") }
        if let o = owners[ip] {
            let parts = [IPInfoLookup.ownerName(o.org), o.city, o.country].filter { !$0.isEmpty }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        return GeoIP.shared.countryDisplay(ip)
    }

    var mapPoints: [MapPoint] {
        let items = addresses.enumerated().compactMap { i, a -> (hop: Int, place: GeoPlaces.Place, target: Bool)? in
            guard let p = GeoPlaces.locate(a, host: nil, online: owners[a]) else { return nil }
            return (i + 1, p, true)
        }
        return WorldMapView.merged(items)
    }

    var pingAverage: Double? { let v = pings.compactMap { $0 }; return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
}

struct DNSTool: View {
    @ObservedObject private var store = DNSLookupStore.shared
    @ObservedObject private var test = DNSTestStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.dns.title", "DNS Lookup"),
                      text: L.s("net.dns.intro", "DNS record lookup and ping for any domain or IP address. Nothing is changed.")) {
                TextField(L.s("net.trace.host", "Name or address"), text: $store.host)
                    .textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(run)
                Button(L.s("net.dns.lookup", "Lookup"), action: run).keyboardShortcut(.defaultAction).disabled(store.running)
            }
            if let s = store.status {
                HStack { if store.running { ProgressView().controlSize(.small) }; Text(s).foregroundStyle(.secondary) }
            }
            if let q = store.queried, store.status == nil || store.running {
                tiles(q)
                if !store.addresses.isEmpty { addressesCard }
                recordsCard
                if !store.mapPoints.isEmpty {
                    SectionCard(L.s("net.dns.map", "Map — Where the servers are (approximate)")) {
                        WorldMapView(points: store.mapPoints).frame(height: 220)
                    }
                }
                pingCard
                DNSCompareCard(store: test)
            } else if store.queried == nil {
                StateView(.empty(L.s("net.dns.empty", "Enter a name such as apple.com and press Lookup.")))
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .onAppear { if let a = NetworkStore.shared.takeArgument(.dns) { store.host = a; run() } }
    }

    private func run() {
        store.lookup()
        test.run(name: store.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private func tiles(_ q: String) -> some View {
        HStack(spacing: 10) {
            StatTile(label: L.s("net.dns.name", "Name"), value: q)
            StatTile(label: L.s("net.dns.resolvedIn", "Resolved in"), value: NetUtil.ms(store.resolveMs))
            let lost = store.pings.filter { $0 == nil }.count
            StatTile(label: L.s("net.dns.avgPing", "Average ping"), value: NetUtil.ms(store.pingAverage),
                     severity: lost > 0 ? .warning : nil,
                     help: L.s("net.dns.lostOf", "{0} of {1} lost", lost, store.pings.count))
        }
    }

    private var addressesCard: some View {
        SectionCard(L.s("net.dns.addresses", "Addresses — Where this name points")) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(store.addresses, id: \.self) { a in
                    HStack {
                        Text(a).font(.body.monospaced()).textSelection(.enabled)
                        Spacer()
                        Text(store.owner(a)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contextMenu {
                        Button(L.s("net.copyAddress", "Copy address")) { NetUtil.copy(a) }
                        Button(L.s("net.traceThis", "Trace route")) { NetworkStore.shared.open(.trace, target: a) }
                    }
                }
                if !NetSettings.onlineIpInfo, store.addresses.contains(where: { NetAddress.isPublic($0) }) {
                    Button(L.s("net.dns.ownersOnline", "Owners and cities (online)")) {
                        let ok = Confirm.ask(title: L.s("net.ipinfo.title", "Look up owners online?"),
                                             message: L.s("net.ipinfo.msg", "The public addresses on the route are sent to ipinfo.io to learn the company and city behind them. Nothing else is sent. You can turn this off in Network settings."),
                                             confirmTitle: L.s("net.ipinfo.allow", "Allow"))
                        if ok { NetSettings.set("onlineIpInfo", true); Task { await store.fetchOwners() } }
                    }
                }
            }
        }
    }

    private var recordsCard: some View {
        SectionCard(L.s("net.dns.records", "Records")) {
            VStack(alignment: .leading, spacing: 8) {
                if store.isIPInput {
                    row(L.s("net.dns.ptr", "Reverse name (PTR)"), store.records[.ptr]?.map(\.value) ?? [], none: L.s("net.dns.noPTR", "No reverse name."))
                } else {
                    if let c = store.records[.cname], !c.isEmpty { row(L.s("net.dns.cname", "Alias of (CNAME)"), c.map(\.value), none: "") }
                    let v6 = store.addresses.filter { $0.contains(":") } + (store.records[.aaaa]?.map(\.value) ?? [])
                    row(L.s("net.dns.ipv6", "IPv6"), Array(Set(v6)).sorted(), none: L.s("net.dns.noIPv6", "No IPv6 address — the site works over IPv4 only."))
                    let mx = (store.records[.mx] ?? []).sorted { ($0.priority ?? 0) < ($1.priority ?? 0) }
                    row(L.s("net.dns.mx", "Mail servers (MX)"), mx.map { "\($0.priority ?? 0)  \($0.value)" }, none: L.s("net.dns.noMX", "This domain does not receive e-mail."))
                    row(L.s("net.dns.ns", "Name servers (NS)"), store.records[.ns]?.map(\.value) ?? [], none: "—")
                    let txt = store.records[.txt]?.map(\.value) ?? []
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L.s("net.dns.mailProtection", "E-mail protection")).font(.callout.weight(.semibold))
                        Text(MailProtection.hasSPF(txt) ? L.s("net.dns.spfYes", "SPF: yes — the domain lists which servers may send its e-mail.")
                                                        : L.s("net.dns.spfNo", "SPF: missing — anyone could send e-mail that claims to come from this domain."))
                        Text(MailProtection.hasDMARC(store.dmarc) ? L.s("net.dns.dmarcYes", "DMARC: yes — receivers are told what to do with fake e-mail.")
                                                                  : L.s("net.dns.dmarcNo", "DMARC: missing — receivers get no rule for fake e-mail from this domain."))
                    }.font(.callout)
                    row(L.s("net.dns.txt", "Text records (TXT)"), txt, none: "—")
                }
            }
        }
    }

    private func row(_ title: String, _ values: [String], none: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold))
            if values.isEmpty { Text(store.running ? "…" : none).foregroundStyle(.secondary).font(.callout) }
            ForEach(values, id: \.self) { Text($0).font(.callout.monospaced()).textSelection(.enabled).lineLimit(3) }
        }
    }

    private var pingCard: some View {
        SectionCard(L.s("net.dns.ping", "Ping test — 4 replies, one after another")) {
            let top = max(10, store.pings.compactMap { $0 }.max() ?? 10)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(store.pings.enumerated()), id: \.offset) { i, p in
                    HStack {
                        Text("\(i + 1)").frame(width: 16)
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 3).fill(p == nil ? Color.red.opacity(0.6) : Color.accentColor.opacity(0.7))
                                .frame(width: p.map { max(4, g.size.width * CGFloat($0 / top)) } ?? 8)
                        }.frame(height: 10)
                        Text(p.map { NetUtil.ms($0) } ?? L.s("net.ping.noReply", "No reply")).monospacedDigit().frame(width: 80, alignment: .trailing)
                    }
                }
                if store.pings.isEmpty { Text(store.running ? "…" : "—").foregroundStyle(.secondary) }
            }
        }
    }
}
