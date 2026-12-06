import Foundation
import Darwin

/// Pure helpers about IP addresses (ported from SMD Win NetRouteInfo / NetAlerts).
enum NetAddress {
    /// Four bytes of a dotted IPv4 address, nil when the text is not one.
    static func ipv4Bytes(_ s: String) -> [UInt8]? {
        var addr = in_addr()
        guard s.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        let v = UInt32(bigEndian: addr.s_addr)
        return [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func ipv4Value(_ s: String) -> UInt32? {
        guard let b = ipv4Bytes(s) else { return nil }
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    static func ipv4String(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }

    static func isIPv6(_ s: String) -> Bool {
        var a6 = in6_addr()
        let clean = s.split(separator: "%").first.map(String.init) ?? s
        return clean.withCString { inet_pton(AF_INET6, $0, &a6) } == 1
    }

    static func isIPAddress(_ s: String) -> Bool { ipv4Bytes(s) != nil || isIPv6(s) }

    /// Private, link-local or loopback (no place on the internet).
    static func isPrivate(_ s: String) -> Bool {
        if let b = ipv4Bytes(s) {
            return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254) || b[0] == 127
        }
        let l = s.lowercased()
        guard isIPv6(l) else { return false }
        return l == "::1" || l.hasPrefix("fe80") || l.hasPrefix("fec0") || l.hasPrefix("fc") || l.hasPrefix("fd")
    }

    /// 100.64.0.0/10: addresses providers use inside their own network.
    static func isCarrierNat(_ s: String) -> Bool {
        guard let b = ipv4Bytes(s) else { return false }
        return b[0] == 100 && b[1] >= 64 && b[1] <= 127
    }

    /// A routable public address (what "used the internet" means for alerts).
    static func isPublic(_ s: String) -> Bool {
        if let b = ipv4Bytes(s) {
            return !(b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168)
                     || (b[0] == 169 && b[1] == 254) || b[0] >= 224 || b[0] == 0 || b[0] == 127
                     || (b[0] == 100 && b[1] >= 64 && b[1] <= 127))
        }
        let l = s.lowercased()
        guard isIPv6(l) else { return false }
        return !(l == "::1" || l == "::" || l.hasPrefix("fe80") || l.hasPrefix("fec0") || l.hasPrefix("ff")
                 || l.hasPrefix("fc") || l.hasPrefix("fd"))
    }

    /// Public servers most people recognise.
    static func wellKnown(_ ip: String) -> String? {
        switch ip {
        case "8.8.8.8", "8.8.4.4": return "Google Public DNS"
        case "1.1.1.1", "1.0.0.1": return "Cloudflare DNS"
        case "9.9.9.9", "149.112.112.112": return "Quad9 DNS"
        case "208.67.222.222", "208.67.220.220": return "OpenDNS (Cisco)"
        case "94.140.14.14", "94.140.15.15": return "AdGuard DNS"
        default: return nil
        }
    }

    /// Network and broadcast for an address and mask, and the host range capped to /22 (1022 hosts) as in SMD Win.
    static func hostRange(ip: String, mask: String, cap: Int = 1022) -> [String] {
        guard let a = ipv4Value(ip), let m = ipv4Value(mask), m != 0 else { return [] }
        var net = a & m
        var bcast = net | ~m
        if bcast - net - 1 > UInt32(cap) {
            // keep the /22 block that contains this address
            let m22: UInt32 = 0xFFFF_FC00
            net = a & m22
            bcast = net | ~m22
        }
        guard bcast > net + 1 else { return [] }
        return (net + 1 ..< bcast).map(ipv4String)
    }

    /// Prefix length of a dotted mask ("255.255.255.0" -> 24).
    static func prefixLength(mask: String) -> Int? {
        guard let m = ipv4Value(mask) else { return nil }
        return m.nonzeroBitCount
    }

    /// Splits "host:port" / "[v6]:port" / "v6.port" (BSD netstat/nettop style) into address and port.
    static func splitEndpoint(_ s: String) -> (host: String, port: Int?) {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") , let close = t.firstIndex(of: "]") {
            let host = String(t[t.index(after: t.startIndex)..<close])
            let rest = t[t.index(after: close)...]
            return (host, rest.hasPrefix(":") ? Int(rest.dropFirst()) : nil)
        }
        // IPv4 "a.b.c.d:p" or "*:p"
        if let colon = t.lastIndex(of: ":"), t.filter({ $0 == ":" }).count == 1 {
            return (String(t[..<colon]), Int(t[t.index(after: colon)...]))
        }
        // BSD style "a.b.c.d.p" or "fe80::1%en0.p" or "*.p"
        if let dot = t.lastIndex(of: ".") {
            let host = String(t[..<dot]); let port = String(t[t.index(after: dot)...])
            if port == "*" { return (host, nil) }
            if let p = Int(port), host == "*" || isIPAddress(host.split(separator: "%").first.map(String.init) ?? host) || host.contains(":") {
                return (host, p)
            }
        }
        if t.hasSuffix("*") { t.removeLast() }
        return (t, nil)
    }
}

/// Reverse DNS with a small cache (getnameinfo, NI_NAMEREQD). Thread-safe.
final class ReverseDNS: @unchecked Sendable {
    static let shared = ReverseDNS()
    private var cache: [String: String?] = [:]
    private let lock = NSLock()

    func cached(_ ip: String) -> String?? {
        lock.lock(); defer { lock.unlock() }
        return cache[ip]
    }

    /// Blocking lookup; call off the main thread.
    func lookup(_ ip: String) -> String? {
        if let c = cached(ip) { return c }
        let name = Self.resolve(ip)
        lock.lock(); cache[ip] = name; if cache.count > 5000 { cache.removeAll() }; lock.unlock()
        return name
    }

    func lookupAsync(_ ip: String) async -> String? {
        if let c = cached(ip) { return c }
        return await Task.detached(priority: .utility) { self.lookup(ip) }.value
    }

    private var pending = Set<String>()
    private let prefetchQueue = DispatchQueue(label: "MacCheckup.rdns", qos: .utility, attributes: .concurrent)
    private let gate = DispatchSemaphore(value: 3)

    /// Looks up a few names at a time in the background (results land in the cache).
    func prefetch(_ ips: [String]) {
        lock.lock()
        let todo = ips.filter { cache[$0] == nil && !pending.contains($0) && NetAddress.isIPAddress($0) }.prefix(12)
        todo.forEach { pending.insert($0) }
        lock.unlock()
        for ip in todo {
            prefetchQueue.async {
                self.gate.wait()
                let name = Self.resolve(ip)
                self.gate.signal()
                self.lock.lock(); self.cache[ip] = name; self.pending.remove(ip); self.lock.unlock()
            }
        }
    }

    static func resolve(_ ip: String) -> String? {
        var hints = addrinfo(ai_flags: AI_NUMERICHOST, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(ip, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(r.pointee.ai_addr, r.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        let name = String(cString: host)
        return name == ip || name.isEmpty ? nil : name
    }
}
