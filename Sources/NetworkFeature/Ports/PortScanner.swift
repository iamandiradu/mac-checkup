import SwiftUI
import CheckupCore

struct PortResult: Identifiable, Equatable, Sendable {
    var port: Int
    var open: Bool
    var id: Int { port }
}

/// Non-blocking TCP connect probe (also used by the LAN scanner). Blocking call; run off the main thread.
enum TCPProbe {
    static func isOpen(_ host: String, port: Int, timeout: TimeInterval) -> Bool {
        guard let r = ICMPPinger.resolve(host) else { return false }
        var ss = r.storage
        if r.family == AF_INET {
            withUnsafeMutableBytes(of: &ss) { $0.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_port = UInt16(port).bigEndian }
        } else {
            withUnsafeMutableBytes(of: &ss) { $0.baseAddress!.assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_port = UInt16(port).bigEndian }
        }
        let fd = socket(r.family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        let c = withUnsafePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, r.len) } }
        if c == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }
}

/// TCP connect scan with bounded concurrency.
final class PortScanner: @unchecked Sendable {
    func scan(host: String, ports: [Int], concurrency: Int = 64, timeout: TimeInterval = 1) -> AsyncStream<PortResult> {
        let list = Array(ports.prefix(PortKnowledge.maxPorts))
        return AsyncStream { cont in
            let task = Task.detached(priority: .utility) {
                await withTaskGroup(of: PortResult.self) { g in
                    var next = 0
                    func add() {
                        guard next < list.count else { return }
                        let p = list[next]; next += 1
                        g.addTask { PortResult(port: p, open: TCPProbe.isOpen(host, port: p, timeout: timeout)) }
                    }
                    for _ in 0..<min(concurrency, list.count) { add() }
                    while let r = await g.next() {
                        if Task.isCancelled { g.cancelAll(); break }
                        cont.yield(r)
                        add()
                    }
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

struct OpenPortRow: Identifiable, Equatable {
    var port: Int
    var info: PortInfo?
    var program: String?
    var id: Int { port }
    var risk: Severity { info?.risk ?? .warning }
}

@MainActor
final class PortScanStore: ObservableObject {
    static let shared = PortScanStore()
    @Published var host = "127.0.0.1"
    @Published var portsText = "1-1024"
    @Published private(set) var open: [OpenPortRow] = []
    @Published private(set) var scanned = 0
    @Published private(set) var total = 0
    @Published private(set) var running = false
    @Published private(set) var finished = false
    @Published private(set) var error: String?
    private var generation = 0
    private var task: Task<Void, Never>?

    enum Preset: CaseIterable { case thisMac, router, printerCamera, wellKnown }

    func apply(_ p: Preset) {
        switch p {
        case .thisMac: host = "127.0.0.1"; portsText = PortKnowledge.common.map(String.init).joined(separator: ", ")
        case .router: host = SystemNetwork.globalIPv4().router ?? host; portsText = PortKnowledge.common.map(String.init).joined(separator: ", ")
        case .printerCamera: portsText = PortKnowledge.printerCamera.map(String.init).joined(separator: ", ")
        case .wellKnown: portsText = "1-1024"
        }
    }

    static func title(_ p: Preset) -> String {
        switch p {
        case .thisMac: L.s("net.ports.presetMac", "This Mac · common ports")
        case .router: L.s("net.ports.presetRouter", "Router · common ports")
        case .printerCamera: L.s("net.ports.presetPrinter", "Printer / camera")
        case .wellKnown: L.s("net.ports.preset1024", "Ports 1–1024")
        }
    }

    var isThisMac: Bool {
        let h = host.trimmingCharacters(in: .whitespaces).lowercased()
        if ["127.0.0.1", "localhost", "::1"].contains(h) { return true }
        return SystemNetwork.services().contains { $0.addresses.contains(h) }
    }

    func start() {
        let ports = PortKnowledge.parsePortList(portsText)
        let h = host.trimmingCharacters(in: .whitespaces)
        error = nil
        guard !h.isEmpty, !ports.isEmpty else { error = L.s("net.ports.enter", "Enter an address and the ports to scan."); return }
        guard ports.count <= PortKnowledge.maxPorts else { error = L.s("net.ports.max", "Max 5 000 ports per scan."); return }
        task?.cancel()
        generation += 1
        let gen = generation
        open = []; scanned = 0; total = ports.count; running = true; finished = false
        let local = isThisMac
        task = Task { [weak self] in
            var owners: [Int: String] = [:]
            if local { owners = await Self.listeningOwners() }
            for await r in PortScanner().scan(host: h, ports: ports) {
                guard let self, self.generation == gen else { return }
                self.scanned += 1
                if r.open {
                    self.open.append(OpenPortRow(port: r.port, info: PortKnowledge.describe(port: r.port), program: owners[r.port]))
                    self.open.sort { $0.port < $1.port }
                }
            }
            guard let self, self.generation == gen else { return }
            self.running = false; self.finished = !Task.isCancelled
        }
    }

    func stop() { generation += 1; task?.cancel(); running = false }

    /// Listening TCP port -> process name (netstat -anv covers all processes; lsof own processes as fallback).
    nonisolated static func listeningOwners() async -> [Int: String] {
        var out: [Int: String] = [:]
        let ns = await CommandRunner.run("/usr/sbin/netstat", ["-anv", "-p", "tcp"], timeout: 10)
        for s in ConnectionsParser.listening(fromNetstat: ConnectionsParser.netstat(ns.stdout)) { out[s.port] = s.command }
        if out.isEmpty {
            let l = await CommandRunner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], timeout: 10)
            for s in ConnectionsParser.lsofListening(l.stdout) { out[s.port] = s.command }
        }
        return out
    }

    var summary: (Severity, String)? {
        guard finished else { return nil }
        if open.isEmpty {
            return (.ok, L.s("net.ports.none", "No open ports among the {0} scanned. Nothing answers on these ports.", total))
        }
        let risky = open.filter { $0.risk == .critical }.count, check = open.filter { $0.risk == .warning }.count
        let normal = open.count - risky - check
        return (risky > 0 ? .critical : check > 0 ? .warning : .ok,
                L.s("net.ports.summary", "Complete — {0} open out of {1}: {2} risky, {3} to check, {4} normal.", open.count, total, risky, check, normal))
    }
}

struct PortsTool: View {
    @ObservedObject private var store = PortScanStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.ports.title", "Port Scanner"),
                      text: L.s("net.ports.intro", "Checks which TCP ports answer on a device and what they usually mean. 1 000 ports take about 20 seconds.")) {
                if store.running { Button(L.s("net.stop", "Stop")) { store.stop() } }
                else { Button(L.s("net.ports.scan", "Scan")) { store.start() }.keyboardShortcut(.defaultAction) }
            }
            HStack {
                TextField(L.s("net.trace.host", "Name or address"), text: $store.host).textFieldStyle(.roundedBorder).frame(width: 200)
                TextField(L.s("net.ports.ports", "Ports (e.g. 22, 80, 8000-8100)"), text: $store.portsText).textFieldStyle(.roundedBorder)
            }
            HStack {
                ForEach(PortScanStore.Preset.allCases, id: \.self) { p in
                    Button(PortScanStore.title(p)) { store.apply(p) }.buttonStyle(.bordered).controlSize(.small)
                }
                Spacer()
                OwnNetworkNote()
            }
            if let e = store.error { Text(e).foregroundStyle(.orange) }
            if store.running || store.finished {
                HStack {
                    if store.running {
                        ProgressView(value: Double(store.scanned), total: Double(max(1, store.total))).frame(width: 160)
                        Text(L.s("net.ports.progress", "Scanned {0}/{1} — {2} open", store.scanned, store.total, store.open.count)).foregroundStyle(.secondary)
                    }
                }
                if let s = store.summary { VerdictLine(severity: s.0, text: s.1) }
                table.frame(minHeight: 260)
            } else {
                StateView(.empty(L.s("net.ports.empty", "Pick a preset or enter an address and ports, then press Scan.")))
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .onAppear { if let a = NetworkStore.shared.takeArgument(.ports) { store.host = a; store.apply(.router); store.host = a; store.start() } }
    }

    private var table: some View {
        Table(store.open) {
            TableColumn(L.s("net.col.port", "Port")) { r in Text("\(r.port)").monospacedDigit() }.width(60)
            TableColumn(L.s("net.col.attention", "Attention")) { r in
                Chip(text: PortKnowledge.riskTitle(r.risk), severity: r.risk)
            }.width(90)
            TableColumn(L.s("net.col.what", "What it is")) { r in
                VStack(alignment: .leading, spacing: 1) {
                    if let i = r.info { Text(i.name).fontWeight(.medium) }
                    Text(r.info?.meaning ?? PortKnowledge.unknownMeaning()).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            TableColumn(L.s("net.col.program", "Program")) { r in Text(r.program ?? "—") }.width(min: 90, ideal: 130)
            TableColumn("") { r in
                if r.info?.sharingService != nil && store.isThisMac {
                    Button(L.s("net.ports.turnOff", "Turn off…")) { turnOff(r) }.controlSize(.small)
                }
            }.width(90)
        }
    }

    private func turnOff(_ r: OpenPortRow) {
        Confirm.inform(title: L.s("net.ports.turnOffTitle", "Turn off {0}", r.info?.name ?? "\(r.port)"),
                       message: L.s("net.ports.turnOffMsg", "This port belongs to a macOS sharing service ({0}). Turn it off in System Settings › General › Sharing; Mac Checkup opens that page now. Scan again afterwards to check.", r.info?.sharingService ?? ""))
        SettingsPane.open(SettingsPane.sharing)
    }
}
