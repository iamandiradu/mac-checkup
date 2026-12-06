import SwiftUI
import SystemConfiguration
import CheckupCore

struct LANDevice: Identifiable, Equatable {
    var ip: String
    var name: String?
    var mac: String?
    var vendor: String?
    var kind: DeviceKind = .unknown
    var pingMs: Double?
    var answeredPing: Bool
    var isGateway = false
    var isSelf = false
    var isNew = false
    var services: Set<String> = []
    var model: String?
    var id: String { ip }
    var sortKey: UInt32 { NetAddress.ipv4Value(ip) ?? 0 }
}

/// Bonjour services seen on the local network: IP -> (name, service types, model hint). Main-thread NetService API.
@MainActor
final class BonjourCollector: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let types = ["_airplay._tcp.", "_raop._tcp.", "_ipp._tcp.", "_printer._tcp.", "_pdl-datastream._tcp.", "_hap._tcp.",
                        "_homekit._tcp.", "_googlecast._tcp.", "_smb._tcp.", "_companion-link._tcp.", "_device-info._tcp.", "_sftp-ssh._tcp."]
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    private(set) var found: [String: (name: String, types: Set<String>, model: String?)] = [:]

    func run(seconds: Double) async -> [String: (name: String, types: Set<String>, model: String?)] {
        for t in Self.types {
            let b = NetServiceBrowser(); b.delegate = self
            b.searchForServices(ofType: t, inDomain: "local.")
            browsers.append(b)
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        browsers.forEach { $0.stop() }; services.forEach { $0.stop() }
        browsers = []; services = []
        return found
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated {
            service.delegate = self
            services.append(service)
            service.resolve(withTimeout: 3)
            service.startMonitoring()
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { record(sender) }
    }

    nonisolated func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        MainActor.assumeIsolated { record(sender) }
    }

    private func record(_ s: NetService) {
        let type = s.type.hasSuffix(".") ? String(s.type.dropLast()) : s.type
        var model: String?
        if let txt = s.txtRecordData() {
            let d = NetService.dictionary(fromTXTRecord: txt)
            for k in ["model", "md", "ty", "am"] { if let v = d[k], let str = String(data: v, encoding: .utf8), !str.isEmpty { model = str; break } }
        }
        for a in s.addresses ?? [] {
            guard let ip = Self.ipv4(a) else { continue }
            var e = found[ip] ?? (s.name, [], nil)
            e.types.insert(type)
            if e.model == nil { e.model = model }
            if type == "_device-info._tcp" || type == "_companion-link._tcp" || e.name.isEmpty { e.name = s.name }
            found[ip] = e
        }
    }

    private static func ipv4(_ data: Data) -> String? {
        data.withUnsafeBytes { p -> String? in
            guard p.count >= MemoryLayout<sockaddr_in>.size else { return nil }
            let sa = p.load(as: sockaddr_in.self)
            guard sa.sin_family == sa_family_t(AF_INET) else { return nil }
            let v = UInt32(bigEndian: sa.sin_addr.s_addr)
            return "\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
        }
    }
}

/// Router model through SSDP/UPnP: M-SEARCH, only the gateway's LOCATION is fetched. Cached 10 minutes.
enum RouterIdentity {
    struct Info: Equatable { var vendor: String?; var model: String?; var name: String? }
    nonisolated(unsafe) private static var cache: (String, Date, Info)?

    static func read(gateway: String, mac: String?) async -> Info {
        if let c = cache, c.0 == gateway, Date().timeIntervalSince(c.1) < 600 { return c.2 }
        var info = Info(vendor: OUI.shared.vendor(mac))
        if let loc = await withTimeout(4, { ssdpLocation(from: gateway) }),
           loc.host == gateway,
           let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: loc, timeoutInterval: 4)) {
            let xml = String(decoding: data, as: UTF8.self)
            info.model = [SSDPParser.field(xml, "modelName"), SSDPParser.field(xml, "modelNumber")].compactMap { $0 }.joined(separator: " ")
            if info.model?.isEmpty == true { info.model = nil }
            info.name = SSDPParser.field(xml, "friendlyName")
            if let m = SSDPParser.field(xml, "manufacturer") { info.vendor = m }
        }
        cache = (gateway, Date(), info)
        return info
    }

    private static func ssdpLocation(from gateway: String) -> URL? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); dst.sin_family = sa_family_t(AF_INET); dst.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dst.sin_addr)
        let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"
        let bytes = Array(msg.utf8)
        _ = withUnsafePointer(to: &dst) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        let end = Date().addingTimeInterval(3)
        var buf = [UInt8](repeating: 0, count: 2048)
        while Date() < end {
            var from = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
            if n <= 0 { continue }
            let v = UInt32(bigEndian: from.sin_addr.s_addr)
            let ip = "\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
            guard ip == gateway else { continue }
            if let u = SSDPParser.location(String(decoding: buf[0..<n], as: UTF8.self)) { return u }
        }
        return nil
    }
}

@MainActor
final class LANScanStore: ObservableObject {
    static let shared = LANScanStore()
    @Published private(set) var devices: [LANDevice] = []
    @Published private(set) var running = false
    @Published private(set) var finished = false
    @Published private(set) var status: String?
    @Published private(set) var needsPermission = false
    @Published private(set) var router: RouterIdentity.Info?
    @Published private(set) var newCount = 0
    private var task: Task<Void, Never>?
    private(set) var autoStarted = false

    func autoStart() { if !autoStarted { autoStarted = true; start() } }

    func start() {
        task?.cancel()
        devices = []; finished = false; needsPermission = false; newCount = 0
        let snap = SystemNetwork.snapshot()
        guard let ip = snap.primaryAddress, let mask = snap.primaryMask, !snap.isVPN || snap.gateway != nil else {
            status = L.s("net.lan.noNetwork", "No devices answered — check that this Mac is connected to a network (not only to a VPN).")
            finished = true
            return
        }
        let hosts = NetAddress.hostRange(ip: ip, mask: mask, cap: 1022)
        let gateway = snap.gateway
        let iface = snap.primaryInterface
        running = true
        status = L.s("net.lan.scanning", "Scanning {0} addresses — devices appear as they answer (about 40 seconds)…", hosts.count)
        task = Task { [weak self] in
            guard let self else { return }
            let started = Date()
            let ownMAC = await InterfaceCollector.collectAsync(includeMedia: false).first { $0.id == iface }?.mac
            self.upsert(LANDevice(ip: ip, name: (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ProcessInfo.processInfo.hostName, mac: ownMAC, vendor: OUI.shared.vendor(ownMAC), pingMs: 0, answeredPing: true, isSelf: true))
            async let bonjourTask = BonjourCollector().run(seconds: 8)

            // ICMP sweep, 50 concurrent, 40 s cap
            await withTaskGroup(of: (String, Double?).self) { g in
                var next = 0
                func add() {
                    guard next < hosts.count else { return }
                    let h = hosts[next]; next += 1
                    if h == ip { return add() }
                    g.addTask { (h, await ICMPPinger.pingAsync(h, timeout: 1).ms) }
                }
                for _ in 0..<50 { add() }
                while let (h, ms) = await g.next() {
                    if Task.isCancelled || Date().timeIntervalSince(started) > 40 { g.cancelAll(); break }
                    if let ms { self.upsert(LANDevice(ip: h, pingMs: ms, answeredPing: true, isGateway: h == gateway)) }
                    add()
                }
            }
            if Task.isCancelled { return }
            if let gw = gateway, NetAddress.isPrivate(gw), !self.devices.contains(where: { $0.ip == gw }) {
                if case .error = await ICMPPinger.pingAsync(gw, timeout: 1) { self.needsPermission = true }
            }
            self.status = L.s("net.lan.names", "Looking up names and vendors…")
            // ARP merge
            let arp = await CommandRunner.run("/usr/sbin/arp", ["-an"], timeout: 10)
            for e in ARPParser.parse(arp.stdout) where e.interface == nil || e.interface == iface {
                guard hosts.contains(e.ip) || e.ip == gateway else { continue }
                if let i = self.devices.firstIndex(where: { $0.ip == e.ip }) {
                    self.devices[i].mac = e.mac
                } else {
                    self.upsert(LANDevice(ip: e.ip, mac: e.mac, answeredPing: false, isGateway: e.ip == gateway))
                }
            }
            let bonjour = await bonjourTask
            for i in self.devices.indices {
                let d = self.devices[i]
                self.devices[i].vendor = OUI.shared.vendor(d.mac)
                if let b = bonjour[d.ip] { self.devices[i].services = b.types; self.devices[i].model = b.model; if d.name == nil { self.devices[i].name = b.name } }
            }
            // reverse DNS (1 s) and NetBIOS for the rest
            let ips = self.devices.filter { $0.name == nil }.map(\.ip)
            let names = await withTaskGroup(of: (String, String?).self) { g -> [String: String] in
                for ip in ips {
                    g.addTask {
                        if let n = await withTimeout(1, { ReverseDNS.shared.lookup(ip) }) ?? nil { return (ip, n) }
                        let r = await CommandRunner.run("/usr/bin/smbutil", ["status", ip], timeout: 2)
                        return (ip, NetBIOSParser.name(r.stdout))
                    }
                }
                var out: [String: String] = [:]
                for await (ip, n) in g { if let n { out[ip] = n } }
                return out
            }
            for i in self.devices.indices { if let n = names[self.devices[i].ip] { self.devices[i].name = n } }
            // kinds, probing unclear ones
            for i in self.devices.indices {
                var d = self.devices[i]
                d.kind = DeviceGuess.kind(vendor: d.vendor, name: d.name, services: d.services, isGateway: d.isGateway, isSelf: d.isSelf)
                if d.kind == .unknown, d.answeredPing {
                    let ip = d.ip
                    let open = await withTaskGroup(of: Int?.self) { g -> Set<Int> in
                        for p in [554, 9100, 631, 515] { g.addTask { TCPProbe.isOpen(ip, port: p, timeout: 0.6) ? p : nil } }
                        var s = Set<Int>(); for await p in g { if let p { s.insert(p) } }; return s
                    }
                    d.kind = DeviceGuess.kind(vendor: d.vendor, name: d.name, services: d.services, isGateway: false, isSelf: false, openPorts: open)
                }
                self.devices[i] = d
            }
            // new devices since the last scan of this network
            if let gwMAC = self.devices.first(where: { $0.isGateway })?.mac {
                var h = LANHistory.load()
                let fresh = h.record(router: gwMAC, macs: self.devices.compactMap(\.mac))
                h.save()
                for i in self.devices.indices where self.devices[i].mac.map(fresh.contains) == true { self.devices[i].isNew = true }
                self.newCount = fresh.count
                if let gw = gateway { self.router = await RouterIdentity.read(gateway: gw, mac: gwMAC) }
            }
            self.running = false; self.finished = true
            self.status = self.devices.count <= 1
                ? L.s("net.lan.noneAnswered", "No devices answered — check that this Mac is connected to a network (not only to a VPN).")
                : DeviceGuess.summary(self.devices.map(\.kind), newCount: self.newCount)
        }
    }

    func stop() { task?.cancel(); running = false; status = L.s("net.trace.stopped", "Stopped.") }

    private func upsert(_ d: LANDevice) {
        if let i = devices.firstIndex(where: { $0.ip == d.ip }) {
            if devices[i].pingMs == nil { devices[i].pingMs = d.pingMs }
        } else {
            devices.append(d)
            devices.sort { $0.sortKey < $1.sortKey }
        }
    }
}

struct LANTool: View {
    @ObservedObject private var store = LANScanStore.shared
    @State private var selection: LANDevice.ID?
    @State private var detail: LANDevice?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.lan.title", "LAN Scanner"),
                      text: L.s("net.lan.intro", "Finds the devices on your local network. Takes about 40 seconds; devices appear as they answer.")) {
                if store.running { Button(L.s("net.stop", "Stop")) { store.stop() } }
                else { Button(L.s("net.ports.scan", "Scan")) { store.start() }.keyboardShortcut(.defaultAction) }
            }
            OwnNetworkNote()
            if store.needsPermission {
                HStack {
                    Label(L.s("net.lan.permission", "macOS blocks this app from reaching devices on the local network. Allow it under Privacy & Security › Local Network."), systemImage: "lock")
                    Button(L.s("net.openSettings", "Open Settings")) { SettingsPane.open(SettingsPane.localNetwork) }
                }.font(.callout).foregroundStyle(.orange)
            }
            if let s = store.status {
                HStack { if store.running { ProgressView().controlSize(.small) }; Text(s).foregroundStyle(.secondary) }
            }
            if let r = store.router, r.vendor != nil || r.model != nil {
                Label(L.s("net.lan.router", "Router: {0}", [r.vendor, r.model, r.name].compactMap { $0 }.joined(separator: " · ")), systemImage: "wifi.router")
                    .font(.callout)
            }
            table.frame(minHeight: 300)
        }
        .onAppear { store.autoStart() }
        .sheet(item: $detail) { d in LANDeviceDetail(device: d) { detail = nil } }
    }

    private var table: some View {
        Table(store.devices, selection: $selection) {
            TableColumn("") { d in
                Image(systemName: d.isGateway ? "star.fill" : d.kind.symbol).foregroundStyle(d.isGateway ? .yellow : .secondary)
                    .help(d.isGateway ? L.s("net.lan.isRouter", "This is your router (default gateway)") : d.kind.title)
            }.width(24)
            TableColumn(L.s("net.col.ip", "IP")) { d in
                HStack(spacing: 4) {
                    Text(d.ip).font(.body.monospaced())
                    if d.isNew { Chip(text: L.s("net.lan.new", "new"), severity: .info) }
                }
            }.width(min: 110, ideal: 140)
            TableColumn(L.s("net.col.name", "Name")) { d in
                Text(d.isSelf ? L.s("net.lan.thisMacName", "{0} (this Mac)", d.name ?? "") : d.name ?? "—").lineLimit(1)
            }
            TableColumn(L.s("net.col.mac", "MAC")) { d in Text(d.mac ?? "—").font(.caption.monospaced()) }.width(min: 120, ideal: 140)
            TableColumn(L.s("net.col.vendor", "Vendor")) { d in
                Text(d.vendor ?? (d.mac.map(OUI.isLocallyAdministered) == true ? L.s("net.lan.private", "private address") : "—")).lineLimit(1)
            }
            TableColumn(L.s("net.col.type", "Type")) { d in Text(d.kind.title) }.width(min: 90, ideal: 120)
            TableColumn(L.s("net.col.ping", "Ping")) { d in
                Text(d.answeredPing ? NetUtil.ms(d.pingMs) : L.s("net.lan.noPing", "online, no ping reply")).font(.callout).monospacedDigit()
            }.width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: LANDevice.ID.self) { ids in
            if let id = ids.first, let d = store.devices.first(where: { $0.ip == id }) {
                Button(L.s("net.lan.copyIP", "Copy IP address")) { NetUtil.copy(d.ip) }
                if let m = d.mac { Button(L.s("net.lan.copyMAC", "Copy MAC address")) { NetUtil.copy(m) } }
                Button(L.s("net.lan.ping", "Ping this device")) { NetworkStore.shared.open(.ping, target: d.ip) }
                Button(L.s("net.lan.browser", "Open in browser")) { NetUtil.openInBrowser(d.ip) }
                Button(L.s("net.lan.portScan", "Port Scan")) { NetworkStore.shared.open(.ports, target: d.ip) }
                Divider()
                Button(L.s("net.lan.details", "Details…")) { detail = d }
            }
        } primaryAction: { ids in
            if let id = ids.first { detail = store.devices.first { $0.ip == id } }
        }
    }
}

struct LANDeviceDetail: View {
    let device: LANDevice
    let close: () -> Void
    @State private var open: [Int]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Image(systemName: device.kind.symbol).font(.title2); Text(device.name ?? device.ip).font(.title3.weight(.semibold)); Spacer() }
            FactRow(L.s("net.col.ip", "IP"), device.ip)
            FactRow(L.s("net.col.mac", "MAC"), device.mac ?? "—")
            FactRow(L.s("net.lan.vendorOUI", "Vendor / OUI"), [device.vendor, device.mac.flatMap(OUI.prefix)].compactMap { $0 }.joined(separator: " · "))
            FactRow(L.s("net.col.type", "Type"), device.kind.title)
            if let m = device.model { FactRow(L.s("net.lan.model", "Model"), m) }
            if !device.services.isEmpty { FactRow(L.s("net.lan.services", "Bonjour services"), device.services.sorted().joined(separator: ", ")) }
            Divider()
            Text(L.s("net.lan.commonPorts", "Common ports")).font(.headline)
            if let o = open {
                Text(o.isEmpty ? L.s("net.lan.noPorts", "None of the common ports respond.")
                               : o.map { p in "\(p) \(PortKnowledge.describe(port: p)?.name ?? "")" }.joined(separator: ", "))
            } else { HStack { ProgressView().controlSize(.small); Text(L.s("net.lan.checking", "Checking…")) } }
            HStack {
                Button(L.s("net.lan.browser", "Open in browser")) { NetUtil.openInBrowser(device.ip) }
                Button(L.s("net.lan.portScan", "Port Scan")) { close(); NetworkStore.shared.open(.ports, target: device.ip) }
                Spacer()
                Button(L.s("core.close", "Close"), action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 440)
        .task {
            let ip = device.ip
            let ports = [21, 22, 23, 80, 443, 445, 554, 631, 3389, 5900, 8080, 9100]
            open = await withTaskGroup(of: Int?.self) { g -> [Int] in
                for p in ports { g.addTask { TCPProbe.isOpen(ip, port: p, timeout: 0.8) ? p : nil } }
                var s: [Int] = []; for await p in g { if let p { s.append(p) } }; return s.sorted()
            }
        }
    }
}
