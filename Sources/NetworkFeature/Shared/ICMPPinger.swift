import Foundation
import Darwin
import CheckupCore

/// Result of one echo request.
enum PingOutcome: Equatable, Sendable {
    case reply(ms: Double, from: String)
    case timeout
    case unreachable(from: String)
    case error(String)

    var ms: Double? { if case .reply(let ms, _) = self { return ms }; return nil }
}

/// Unprivileged ICMP echo through a SOCK_DGRAM / IPPROTO_ICMP socket (supported by macOS for normal users),
/// own monotonic clock for the round trip. Falls back to /sbin/ping when the socket cannot be created.
enum ICMPPinger {
    private static let identifier = UInt16(truncatingIfNeeded: getpid())
    private static var sequence: UInt16 = 0
    private static let seqLock = NSLock()

    private static func nextSequence() -> UInt16 {
        seqLock.lock(); defer { seqLock.unlock() }
        sequence &+= 1
        return sequence
    }

    /// Resolves a host name or literal to a sockaddr (first IPv4, else IPv6).
    static func resolve(_ host: String) -> (storage: sockaddr_storage, len: socklen_t, family: Int32, text: String)? {
        var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        var pick: UnsafeMutablePointer<addrinfo>? = first
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let cur = p { if cur.pointee.ai_family == AF_INET { pick = cur; break }; p = cur.pointee.ai_next }
        guard let a = pick, let sa = a.pointee.ai_addr else { return nil }
        var storage = sockaddr_storage()
        memcpy(&storage, sa, Int(a.pointee.ai_addrlen))
        return (storage, a.pointee.ai_addrlen, a.pointee.ai_family, numericHost(sa, a.pointee.ai_addrlen))
    }

    static func numericHost(_ sa: UnsafePointer<sockaddr>, _ len: socklen_t) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return "" }
        return String(cString: host)
    }

    /// Internet checksum (RFC 1071). Pure.
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count { sum &+= UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1]); i += 2 }
        if i < bytes.count { sum &+= UInt32(bytes[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) &+ (sum >> 16) }
        return ~UInt16(truncatingIfNeeded: sum)
    }

    /// Builds an echo request packet. Pure.
    static func echoRequest(id: UInt16, seq: UInt16, payloadSize: Int, v6: Bool) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 8 + max(0, payloadSize))
        p[0] = v6 ? 128 : 8
        p[4] = UInt8(id >> 8); p[5] = UInt8(id & 0xFF)
        p[6] = UInt8(seq >> 8); p[7] = UInt8(seq & 0xFF)
        for i in 8..<p.count { p[i] = UInt8(truncatingIfNeeded: i) }
        if !v6 { let c = checksum(p); p[2] = UInt8(c >> 8); p[3] = UInt8(c & 0xFF) }
        return p
    }

    /// Interprets a received datagram (with or without a leading IPv4 header). Pure.
    /// Returns (type, id, seq) of the echo reply, or the type of an error message.
    static func parseReply(_ data: [UInt8], v6: Bool) -> (type: UInt8, id: UInt16, seq: UInt16)? {
        var off = 0
        if !v6, let first = data.first, first >> 4 == 4 { off = Int(first & 0x0F) * 4 }
        guard data.count >= off + 8 else { return nil }
        let type = data[off]
        let echoReply: UInt8 = v6 ? 129 : 0
        if type == echoReply {
            return (type, UInt16(data[off + 4]) << 8 | UInt16(data[off + 5]), UInt16(data[off + 6]) << 8 | UInt16(data[off + 7]))
        }
        // error messages carry the original header + 8 bytes of our echo request
        var inner = off + 8
        if !v6, data.count > inner, data[inner] >> 4 == 4 { inner += Int(data[inner] & 0x0F) * 4 }
        else if v6 { inner += 40 }
        guard data.count >= inner + 8 else { return (type, 0, 0) }
        return (type, UInt16(data[inner + 4]) << 8 | UInt16(data[inner + 5]), UInt16(data[inner + 6]) << 8 | UInt16(data[inner + 7]))
    }

    /// One echo request. Blocking (call off the main thread).
    static func ping(_ host: String, timeout: TimeInterval = 1.5, payloadSize: Int = 56, dontFragment: Bool = false) -> PingOutcome {
        guard let target = resolve(host) else { return .error("resolve") }
        let v6 = target.family == AF_INET6
        let fd = socket(target.family, SOCK_DGRAM, v6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
        guard fd >= 0 else { return processPing(host, timeout: timeout, payloadSize: payloadSize, dontFragment: dontFragment) }
        defer { close(fd) }
        if dontFragment && !v6 {
            var on: Int32 = 1
            setsockopt(fd, IPPROTO_IP, IP_DONTFRAG, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        let seq = nextSequence()
        let packet = echoRequest(id: identifier, seq: seq, payloadSize: payloadSize, v6: v6)
        var storage = target.storage
        let start = DispatchTime.now().uptimeNanoseconds
        let sent = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &storage) { sp in
                sp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, buf.baseAddress, buf.count, 0, $0, target.len) }
            }
        }
        if sent < 0 { return errno == EMSGSIZE ? .error("size") : .unreachable(from: target.text) }
        let deadline = start + UInt64(timeout * 1_000_000_000)
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { return .timeout }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&pfd, 1, Int32((deadline - now) / 1_000_000) + 1)
            if r <= 0 { return .timeout }
            var from = sockaddr_storage()
            var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = withUnsafeMutablePointer(to: &from) { fp in
                fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &fromLen) }
            }
            if n <= 0 { continue }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            guard let rep = parseReply(Array(buf[0..<n]), v6: v6) else { continue }
            let fromText = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { numericHost($0, fromLen) } }
            let echoReply: UInt8 = v6 ? 129 : 0
            if rep.type == echoReply {
                // the kernel may rewrite the identifier of DGRAM ICMP sockets; the sequence is enough
                if rep.seq == seq { return .reply(ms: max(0.01, elapsed), from: fromText) }
                continue
            }
            if rep.seq == seq || rep.seq == 0 {
                let unreachable: UInt8 = v6 ? 1 : 3
                if rep.type == unreachable { return .unreachable(from: fromText) }
            }
        }
    }

    /// Fallback through /sbin/ping (also used when ICMP sockets are refused).
    static func processPing(_ host: String, timeout: TimeInterval, payloadSize: Int, dontFragment: Bool) -> PingOutcome {
        var args = ["-n", "-c", "1", "-W", String(Int(max(100, timeout * 1000))), "-s", String(payloadSize)]
        if dontFragment { args.append("-D") }
        args.append(host)
        let r = CommandRunner.runSync("/sbin/ping", args, timeout: timeout + 2)
        for line in r.stdout.split(separator: "\n") {
            if let rep = PingParser.reply(String(line)) {
                switch rep {
                case .reply(let ms, let from, _, _): return .reply(ms: ms, from: from)
                case .timeout: return .timeout
                case .unreachable(let from): return .unreachable(from: from)
                }
            }
        }
        if r.stderr.contains("Message too long") || r.stdout.contains("Message too long") { return .error("size") }
        return .timeout
    }

    /// Typical time to an address: 4 pings, the first ignored (Wi-Fi wake), median of the rest; early exit when nothing answers.
    static func median(_ host: String, timeout: TimeInterval = 1.5) -> Double? {
        let first = ping(host, timeout: timeout).ms
        var ok: [Double] = []
        for _ in 0..<3 {
            if let ms = ping(host, timeout: timeout).ms { ok.append(ms) }
            else if first == nil && ok.isEmpty { return nil }
        }
        if ok.isEmpty { return first }
        ok.sort()
        return ok[ok.count / 2]
    }

    static func medianAsync(_ host: String, timeout: TimeInterval = 1.5) async -> Double? {
        await Task.detached(priority: .utility) { median(host, timeout: timeout) }.value
    }

    static func pingAsync(_ host: String, timeout: TimeInterval = 1.5, payloadSize: Int = 56, dontFragment: Bool = false) async -> PingOutcome {
        await Task.detached(priority: .utility) { ping(host, timeout: timeout, payloadSize: payloadSize, dontFragment: dontFragment) }.value
    }

    /// Times a system name lookup (getaddrinfo), ms; nil when it fails or times out.
    static func resolveTime(_ host: String, timeout: TimeInterval = 3) async -> (ms: Double, addresses: [String])? {
        await withTimeout(timeout) {
            let start = DispatchTime.now().uptimeNanoseconds
            let addrs = DNSResolve.addresses(host)
            guard !addrs.isEmpty else { return nil }
            return (max(1, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000), addrs)
        }
    }
}

/// Runs a blocking closure on a background queue and returns nil when it does not finish within `seconds`
/// (the closure keeps running to completion in the background; its result is dropped).
func withTimeout<T>(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> T?) async -> T? {
    let once = OnceFlag()
    return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
        DispatchQueue.global(qos: .utility).async {
            let v = work()
            if once.claim() { c.resume(returning: v) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            if once.claim() { c.resume(returning: nil) }
        }
    }
}

/// System resolver (getaddrinfo), every address of a name.
enum DNSResolve {
    static func addresses(_ host: String) -> [String] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0 else { return [] }
        defer { freeaddrinfo(res) }
        var out: [String] = []
        var p = res
        while let cur = p {
            if let sa = cur.pointee.ai_addr {
                let s = ICMPPinger.numericHost(sa, cur.pointee.ai_addrlen)
                if !s.isEmpty && !out.contains(s) { out.append(s) }
            }
            p = cur.pointee.ai_next
        }
        return out
    }
}

/// Thread-safe "first caller wins" flag.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}
