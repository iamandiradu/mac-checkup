import SwiftUI
import CheckupCore

/// Runs /usr/sbin/traceroute (or traceroute6) and streams hops; adds reverse DNS, roles, owner and place.
@MainActor
final class TraceStore: ObservableObject {
    static let shared = TraceStore()

    @Published var target = "1.1.1.1"
    @Published private(set) var hops: [TraceHop] = []
    @Published private(set) var running = false
    @Published private(set) var destination: String?
    @Published private(set) var status: String?
    @Published private(set) var reached = false
    @Published private(set) var finished = false
    @Published private(set) var owners: [String: IPInfoLookup.Info] = [:]
    @Published private(set) var gateway: String?
    private var task: Task<Void, Never>?

    var roles: [HopRoleKind] { HopRole.classifyAll(hops, gateway: gateway, destination: destination) }

    func start() {
        let host = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !running else { return }
        stop()
        hops = []; destination = nil; reached = false; finished = false; owners = [:]
        running = true
        status = L.s("net.trace.resolving", "Looking up {0}…", host)
        gateway = SystemNetwork.globalIPv4().router
        task = Task { [weak self] in
            let addrs = await Task.detached { DNSResolve.addresses(host) }.value
            let v6 = host.contains(":") || (!addrs.isEmpty && addrs.allSatisfy { $0.contains(":") })
            let tool = v6 ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute"
            let args = v6 ? ["-n", "-q", "3", "-w", "2", "-m", "30", host] : ["-n", "-q", "3", "-w", "2", "-m", "30", host]
            for await line in CommandRunner.stream(tool, args, timeout: 240) {
                guard let self, !Task.isCancelled else { break }
                self.consume(line)
            }
            await self?.complete()
        }
    }

    func stop() {
        task?.cancel(); task = nil
        if running { running = false; status = L.s("net.trace.stopped", "Stopped.") }
    }

    private func consume(_ line: String) {
        if let d = TraceParser.destination(line) {
            destination = d
            status = L.s("net.trace.tracing", "Tracing the route to {0}…", d)
            return
        }
        if line.contains("unknown host") || line.contains("cannot resolve") {
            status = L.s("net.trace.unknownHost", "That name could not be found.")
            return
        }
        guard var hop = TraceParser.hop(line) else { return }
        if let a = hop.address { hop.host = ReverseDNS.shared.cached(a) ?? nil }
        if let i = hops.firstIndex(where: { $0.index == hop.index }) { hops[i] = hop } else { hops.append(hop) }
        if let a = hop.address {
            if a == destination { reached = true }
            let idx = hop.index
            Task.detached {
                let name = ReverseDNS.shared.lookup(a)
                await MainActor.run {
                    if let i = TraceStore.shared.hops.firstIndex(where: { $0.index == idx }) { TraceStore.shared.hops[i].host = name }
                }
            }
        }
    }

    private func complete() async {
        running = false; finished = true
        if hops.isEmpty {
            status = status ?? L.s("net.trace.failed", "Traceroute could not run.")
            return
        }
        status = reached ? L.s("net.trace.done", "Done — {0} hops.", hops.count)
                         : L.s("net.trace.doneNotReached", "Done — the destination did not answer.")
        if NetSettings.onlineIpInfo {
            let ips = hops.compactMap(\.address).filter { NetAddress.isPublic($0) }
            await IPInfoLookup.shared.lookup(ips)
            owners = await IPInfoLookup.shared.all()
        }
    }

    /// Delay from the previous answering hop to this one (ms).
    func added(at i: Int) -> Double? {
        guard let ms = hops[i].avg else { return nil }
        let prev = hops[..<i].last { $0.avg != nil }?.avg ?? 0
        return ms - prev
    }

    func place(_ hop: TraceHop) -> GeoPlaces.Place? {
        guard let a = hop.address, NetAddress.isPublic(a) else { return nil }
        return GeoPlaces.locate(a, host: hop.host, online: owners[a])
    }

    func owner(_ hop: TraceHop) -> String {
        guard let a = hop.address else { return "" }
        if let o = owners[a], !o.org.isEmpty { return IPInfoLookup.ownerName(o.org) }
        if !NetAddress.isPublic(a) { return L.s("net.trace.privateOwner", "Private address") }
        return GeoIP.shared.countryDisplay(a)
    }

    var mapPoints: [MapPoint] {
        let items = hops.compactMap { h -> (hop: Int, place: GeoPlaces.Place, ms: Double?, target: Bool)? in
            guard let p = place(h) else { return nil }
            return (h.index, p, h.avg, h.address == destination)
        }
        return WorldMapView.merged(GeoPlaces.plausible(items).map { ($0.hop, $0.place, $0.target) })
    }

    var csvRows: [[String]] {
        let r = roles
        return hops.enumerated().map { i, h in
            [String(h.index), h.address ?? "*", h.host ?? "", h.avg.map { String(format: "%.1f", $0) } ?? "", String(format: "%.0f", h.lossPercent), r[i].title, owner(h)]
        }
    }
}

/// Delay per hop as bars (light) with the added delay highlighted.
struct HopDelayChart: View {
    let hops: [TraceHop]
    @Environment(\.theme) private var theme
    var body: some View {
        Canvas { ctx, size in
            let top = ChartScale.niceMax(max(10, hops.compactMap(\.avg).max() ?? 10))
            let n = max(1, hops.count)
            let w = size.width / CGFloat(n)
            for (i, h) in hops.enumerated() {
                guard let v = h.avg else {
                    let r = CGRect(x: CGFloat(i) * w + w * 0.3, y: size.height - 3, width: w * 0.4, height: 3)
                    ctx.fill(Path(r), with: .color(.secondary.opacity(0.4)))
                    continue
                }
                let hgt = size.height * CGFloat(v / top)
                let r = CGRect(x: CGFloat(i) * w + w * 0.15, y: size.height - hgt, width: w * 0.7, height: hgt)
                ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(theme.chart.opacity(0.75)))
            }
            ctx.draw(Text(NetUtil.ms(top)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 2, y: 2), anchor: .topLeading)
        }
        .frame(height: 90)
    }
}

struct HopRow: Identifiable { let i: Int; let h: TraceHop; var id: Int { h.index } }

struct TraceTool: View {
    @ObservedObject private var store = TraceStore.shared
    @State private var selection: TraceHop.ID?
    @State private var showMap = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.tab.trace", "Traceroute"),
                      text: L.s("net.trace.intro", "Shows each step (router) between this Mac and a server, and where the delay is added.")) {
                TextField(L.s("net.trace.host", "Name or address"), text: $store.target)
                    .textFieldStyle(.roundedBorder).frame(width: 220)
                    .onSubmit { store.start() }
                if store.running {
                    Button(L.s("net.stop", "Stop")) { store.stop() }
                } else {
                    Button(L.s("net.trace.start", "Trace")) { store.start() }.keyboardShortcut(.defaultAction)
                }
            }
            if let s = store.status {
                HStack(spacing: 6) {
                    if store.running { ProgressView().controlSize(.small) }
                    Text(s).font(.callout).foregroundStyle(.secondary)
                }
            }
            if store.finished, !store.hops.isEmpty {
                let c = HopRole.conclusion(store.hops, roles: store.roles, reached: store.reached)
                VerdictLine(severity: c.0, text: c.1)
            }
            if store.hops.isEmpty && !store.running {
                StateView(.empty(L.s("net.trace.empty", "Enter a name or address and press Trace.")))
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                hopTable.frame(minHeight: 240)
                SectionCard(L.s("net.trace.delay", "Delay per hop")) { HopDelayChart(hops: store.hops) }
                if !store.mapPoints.isEmpty {
                    SectionCard(L.s("net.trace.map", "Where the route goes")) {
                        VStack(alignment: .leading, spacing: 4) {
                            WorldMapView(points: store.mapPoints).frame(height: 260)
                            Text(L.s("net.trace.mapNote", "Places are approximate: from airport codes in router names, or the country of the address (hollow dots). {0}", GeoIP.attribution))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    if !NetSettings.onlineIpInfo {
                        Button(L.s("net.trace.lookupOwners", "Look up owners online…")) { askOnlineInfo() }
                    }
                    Spacer()
                    Button(L.s("net.exportCSV", "Export CSV…")) {
                        NetUtil.saveCSV(name: NetUtil.fileName("Network-Traceroute"), header: header, rows: store.csvRows)
                    }.disabled(store.hops.isEmpty)
                }
            }
        }
        .onAppear { if let a = NetworkStore.shared.takeArgument(.trace) { store.target = a; store.start() } }
    }

    private var header: [String] {
        ["#", L.s("net.col.address", "Address"), L.s("net.col.name", "Name"), L.s("net.col.delay", "Delay"),
         L.s("net.col.loss", "Loss"), L.s("net.col.role", "Role"), L.s("net.col.owner", "Owner / country")]
    }

    private func askOnlineInfo() {
        let ok = Confirm.ask(title: L.s("net.ipinfo.title", "Look up owners online?"),
                             message: L.s("net.ipinfo.msg", "The public addresses on the route are sent to ipinfo.io to learn the company and city behind them. Nothing else is sent. You can turn this off in Network settings."),
                             confirmTitle: L.s("net.ipinfo.allow", "Allow"))
        guard ok else { return }
        NetSettings.set("onlineIpInfo", true)
        if store.finished { store.start() }
    }

    private var hopTable: some View {
        let roles = store.roles
        let rows = store.hops.enumerated().map { HopRow(i: $0.offset, h: $0.element) }
        return Table(rows, selection: $selection) {
            TableColumn("#") { r in Text("\(r.h.index)").monospacedDigit() }.width(30)
            TableColumn(L.s("net.col.address", "Address")) { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.h.address ?? "*").font(.body.monospaced())
                    if let n = r.h.host { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            }.width(min: 160, ideal: 240)
            TableColumn(L.s("net.col.delay", "Delay")) { r in
                HStack(spacing: 4) {
                    Text(NetUtil.ms(r.h.avg)).monospacedDigit()
                    if let a = store.added(at: r.i), a >= 15 { Text("+\(Int(a.rounded()))").font(.caption).foregroundStyle(.orange) }
                }
            }.width(90)
            TableColumn(L.s("net.col.loss", "Loss")) { r in
                Text(r.h.address == nil ? "—" : "\(Int(r.h.lossPercent))%").monospacedDigit()
                    .foregroundStyle(r.h.lossPercent > 0 && r.h.address != nil ? .orange : .primary)
            }.width(50)
            TableColumn(L.s("net.col.role", "Role")) { r in Text(r.i < roles.count ? roles[r.i].title : "") }.width(min: 120, ideal: 190)
            TableColumn(L.s("net.col.owner", "Owner / country")) { r in Text(store.owner(r.h)).lineLimit(1) }
        }
        .contextMenu(forSelectionType: TraceHop.ID.self) { ids in
            if let id = ids.first, let h = store.hops.first(where: { $0.index == id }), let a = h.address {
                Button(L.s("net.copyAddress", "Copy address")) { NetUtil.copy(a) }
                if let n = h.host { Button(L.s("net.copyName", "Copy name")) { NetUtil.copy(n) } }
                Button(L.s("net.pingThis", "Ping this address")) { NetworkStore.shared.open(.ping, target: a) }
            }
        }
    }
}
