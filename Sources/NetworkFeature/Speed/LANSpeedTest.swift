import SwiftUI
import CheckupCore

/// SMD Win compatible LAN throughput protocol on TCP 15099: the client sends 0x01 (server streams data to the
/// client = download) or 0x02 (client streams data to the server = upload).
enum LANSpeedProtocol {
    static let port: UInt16 = 15099
    static let download: UInt8 = 0x01
    static let upload: UInt8 = 0x02
    static let block = 65536
}

/// Temporary listener (BSD sockets on background threads). Runs only while the LAN speed page asks for it.
final class LANSpeedServer: @unchecked Sendable {
    static let shared = LANSpeedServer()
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var clients: Set<Int32> = []
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return fd >= 0 }

    /// Returns nil on success or an error text.
    func start() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard fd < 0 else { return nil }
        let s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard s >= 0 else { return String(cString: strerror(errno)) }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = LANSpeedProtocol.port.bigEndian; addr.sin_addr.s_addr = INADDR_ANY
        let b = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard b == 0, listen(s, 8) == 0 else { let e = String(cString: strerror(errno)); close(s); return e }
        fd = s
        Thread.detachNewThread { [weak self] in self?.acceptLoop(s) }
        return nil
    }

    func stop() {
        lock.lock()
        let s = fd; fd = -1
        let cs = clients; clients = []
        lock.unlock()
        if s >= 0 { shutdown(s, SHUT_RDWR); close(s) }
        cs.forEach { shutdown($0, SHUT_RDWR) }
    }

    private func acceptLoop(_ s: Int32) {
        while true {
            let c = accept(s, nil, nil)
            if c < 0 { if isRunning && errno == EINTR { continue }; return }
            lock.lock(); clients.insert(c); lock.unlock()
            Thread.detachNewThread { [weak self] in self?.serve(c) }
        }
    }

    private func serve(_ c: Int32) {
        defer { lock.lock(); clients.remove(c); lock.unlock(); close(c) }
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var big: Int32 = 1 << 20
        setsockopt(c, SOL_SOCKET, SO_SNDBUF, &big, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(c, SOL_SOCKET, SO_RCVBUF, &big, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 120, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var cmd: UInt8 = 0
        guard recv(c, &cmd, 1, 0) == 1 else { return }
        var buf = [UInt8](repeating: 0, count: LANSpeedProtocol.block)
        if cmd == LANSpeedProtocol.download {
            for i in 0..<buf.count { buf[i] = UInt8.random(in: 0...255) }
            while isRunning { if send(c, buf, buf.count, 0) <= 0 { break } }
        } else {
            while isRunning { if recv(c, &buf, buf.count, 0) <= 0 { break } }
        }
    }
}

/// Client side: blocking, run off the main thread. Returns Mbps or nil.
enum LANSpeedClient {
    static func measure(_ host: String, command: UInt8, seconds: Double, cancelled: @escaping () -> Bool) -> (mbps: Double, bytes: Int)? {
        guard let r = ICMPPinger.resolve(host), r.family == AF_INET else { return nil }
        var ss = r.storage
        withUnsafeMutableBytes(of: &ss) { $0.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_port = LANSpeedProtocol.port.bigEndian }
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1, big: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, command == LANSpeedProtocol.download ? SO_RCVBUF : SO_SNDBUF, &big, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard withUnsafePointer(to: &ss, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, r.len) } }) == 0 else { return nil }
        var cmd = command
        guard send(fd, &cmd, 1, 0) == 1 else { return nil }
        var buf = [UInt8](repeating: 0, count: LANSpeedProtocol.block)
        if command == LANSpeedProtocol.upload { for i in 0..<buf.count { buf[i] = UInt8.random(in: 0...255) } }
        let start = DispatchTime.now().uptimeNanoseconds
        var total = 0
        func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }
        while elapsed() < seconds && !cancelled() {
            let n = command == LANSpeedProtocol.download ? recv(fd, &buf, buf.count, 0) : send(fd, buf, buf.count, 0)
            if n <= 0 { break }
            total += n
        }
        let t = elapsed()
        return total > 0 ? (SpeedMath.mbps(bytes: total, seconds: t), total) : nil
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}

@MainActor
final class LANSpeedStore: ObservableObject {
    static let shared = LANSpeedStore()
    @Published var target = ""
    @Published var duration = 5
    @Published private(set) var log: [String] = []
    @Published private(set) var down: Double?
    @Published private(set) var up: Double?
    @Published private(set) var gatewayPing: Double?
    @Published private(set) var running = false
    @Published private(set) var serverOn = false
    private var task: Task<Void, Never>?
    private var flag = CancelFlag()

    private func add(_ s: String) { log.append(s) }

    func selfTest() {
        guard !running else { return }
        reset()
        if let e = LANSpeedServer.shared.start() { add(L.s("net.lanspeed.serverFailed", "Could not open port 15099: {0}", e)); return }
        serverOn = true
        add(L.s("net.lanspeed.serverOn", "Server listening on port 15099 — other Macs (or PCs with SMD Win) can now test against this one."))
        run(host: "127.0.0.1", selfTest: true)
    }

    func runTest() {
        guard !running else { return }
        let t = target.trimmingCharacters(in: .whitespaces)
        reset()
        if t.isEmpty { add(L.s("net.lanspeed.noTarget", "No target: only the gateway ping runs. Enter the IP of another Mac running Mac Checkup (after it pressed Self-test).")) }
        run(host: t.isEmpty ? nil : t, selfTest: false)
    }

    func stop() { flag.set(); task?.cancel(); running = false; add(L.s("net.speed.cancelled", "Cancelled.")) }

    func leave() {
        if running { stop() }
        if serverOn { LANSpeedServer.shared.stop(); serverOn = false }
    }

    private func reset() { log = []; down = nil; up = nil; gatewayPing = nil; flag = CancelFlag() }

    private func run(host: String?, selfTest: Bool) {
        running = true
        let secs = Double(max(1, min(60, duration)))
        let f = flag
        task = Task { [weak self] in
            guard let self else { return }
            let gw = SystemNetwork.globalIPv4().router
            self.add(L.s("net.lanspeed.step1", "[1/3] Ping to the gateway ({0})…", gw ?? "—"))
            if let gw { self.gatewayPing = await ICMPPinger.medianAsync(gw) }
            self.add("  " + (self.gatewayPing.map { NetUtil.ms($0) } ?? L.s("net.path.noReply", "no reply")))
            if let h = host {
                self.add(L.s("net.lanspeed.step2", "[2/3] TCP download from {0}:15099 ({1} s)…", h, Int(secs)))
                let d = await Task.detached { LANSpeedClient.measure(h, command: LANSpeedProtocol.download, seconds: secs) { f.value } }.value
                if Task.isCancelled { return }
                self.down = d?.mbps
                self.add("  " + (d.map { L.s("net.lanspeed.result", "{0} MB in {1} s = {2}", String(format: "%.1f", Double($0.bytes) / 1_048_576), Int(secs), NetUtil.mbps($0.mbps)) } ?? L.s("net.lanspeed.connectFailed", "Could not connect — is Mac Checkup's Self-test running on that Mac, and is the port allowed?")))
                self.add(L.s("net.lanspeed.step3", "[3/3] TCP upload to {0}:15099 ({1} s)…", h, Int(secs)))
                let u = await Task.detached { LANSpeedClient.measure(h, command: LANSpeedProtocol.upload, seconds: secs) { f.value } }.value
                if Task.isCancelled { return }
                self.up = u?.mbps
                self.add("  " + (u.map { L.s("net.lanspeed.result", "{0} MB in {1} s = {2}", String(format: "%.1f", Double($0.bytes) / 1_048_576), Int(secs), NetUtil.mbps($0.mbps)) } ?? "—"))
            }
            if selfTest { self.add(L.s("net.lanspeed.selfNote", "Self-test complete. This shows this Mac's TCP stack speed, NOT the actual LAN speed.")) }
            else {
                self.add(L.s("net.lanspeed.done", "Done. Down {0} · Up {1} · Ping {2}", self.down.map { NetUtil.mbps($0) } ?? "—", self.up.map { NetUtil.mbps($0) } ?? "—", NetUtil.ms(self.gatewayPing)))
                SpeedRecord(date: Date(), kind: "lan", downMbps: self.down, upMbps: self.up, pingMs: self.gatewayPing, jitterMs: nil, server: host, bytesUsed: nil).save()
            }
            ActivityLog.shared.add(tool: L.s("net.tab.lanSpeed", "LAN speed"), note: self.log.last ?? "", kind: .info)
            self.running = false
        }
    }
}

struct LANSpeedTool: View {
    @ObservedObject private var store = LANSpeedStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.lanspeed.title", "LAN Speed Test"), text: L.s("net.lanspeed.intro", "Gateway latency · LAN TCP throughput between two computers.")) {
                if store.running { Button(L.s("net.stop", "Stop")) { store.stop() } }
                else {
                    Button(L.s("net.lanspeed.self", "Self-test")) { store.selfTest() }
                    Button(L.s("net.lanspeed.run", "Run Test")) { store.runTest() }.keyboardShortcut(.defaultAction)
                }
            }
            HStack {
                TextField(L.s("net.lanspeed.target", "IP of another Mac running Mac Checkup (empty = gateway ping only)"), text: $store.target)
                    .textFieldStyle(.roundedBorder)
                Stepper(L.s("net.lanspeed.duration", "Duration: {0} s", store.duration), value: $store.duration, in: 2...60).frame(width: 170)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L.s("net.lanspeed.info1", "The gateway ping works on any network. LAN throughput needs Mac Checkup (or SMD Win) on BOTH computers: press Self-test on computer B, then enter B's IP on computer A."))
                Text(L.s("net.lanspeed.info2", "A temporary TCP server opens on port 15099 while this page is open. macOS may ask to allow incoming connections and Local Network access."))
            }.font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                StatTile(label: L.s("net.lanspeed.down", "Download (LAN)"), value: store.down.map { NetUtil.mbps($0) } ?? "—")
                StatTile(label: L.s("net.lanspeed.up", "Upload (LAN)"), value: store.up.map { NetUtil.mbps($0) } ?? "—")
                StatTile(label: L.s("net.lanspeed.ping", "Ping to gateway"), value: NetUtil.ms(store.gatewayPing))
            }
            if store.serverOn { Label(L.s("net.lanspeed.listening", "Listening on port 15099"), systemImage: "antenna.radiowaves.left.and.right").font(.callout) }
            ScrollView {
                Text(store.log.joined(separator: "\n")).font(.callout.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .frame(minHeight: 160).padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        }
        .onDisappear { store.leave() }
    }
}
