import Foundation

/// One answer record from a raw DNS query.
struct DNSRecord: Equatable {
    var name: String
    var type: UInt16
    var ttl: UInt32
    var value: String
    var priority: Int? = nil   // MX
}

enum DNSType: UInt16 {
    case a = 1, ns = 2, cname = 5, ptr = 12, mx = 15, txt = 16, aaaa = 28
}

struct DNSResponse: Equatable {
    var id: UInt16
    var rcode: Int
    var truncated: Bool
    var answers: [DNSRecord]
}

/// Tiny RFC 1035 client (port of SMD Win MiniDns): query builder/parser with EDNS0 (4096) and TCP retry on truncation.
enum MiniDNS {
    /// Builds a query packet. Pure.
    static func query(id: UInt16, name: String, type: DNSType, edns: Bool = true) -> Data {
        var d = Data()
        func u16(_ v: UInt16) { d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xFF)) }
        u16(id); u16(0x0100)            // RD
        u16(1); u16(0); u16(0); u16(edns ? 1 : 0)
        for label in name.split(separator: ".") where !label.isEmpty {
            let bytes = Array(label.utf8.prefix(63))
            d.append(UInt8(bytes.count)); d.append(contentsOf: bytes)
        }
        d.append(0)
        u16(type.rawValue); u16(1)
        if edns { d.append(0); u16(41); u16(4096); d.append(contentsOf: [0, 0, 0, 0]); u16(0) }
        return d
    }

    /// in-addr.arpa / ip6.arpa name for a PTR query. Pure.
    static func reverseName(_ ip: String) -> String? {
        if let v4 = NetAddress.ipv4Bytes(ip) { return v4.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa" }
        var a = in6_addr()
        guard inet_pton(AF_INET6, ip, &a) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: a) { Array($0) }
        let nibbles = bytes.flatMap { [String($0 >> 4, radix: 16), String($0 & 0x0F, radix: 16)] }
        return nibbles.reversed().joined(separator: ".") + ".ip6.arpa"
    }

    /// Parses a response packet. Pure.
    static func parse(_ data: Data) -> DNSResponse? {
        let b = [UInt8](data)
        guard b.count >= 12 else { return nil }
        func u16(_ i: Int) -> Int { i + 1 < b.count ? Int(b[i]) << 8 | Int(b[i + 1]) : 0 }
        func u32(_ i: Int) -> UInt32 { i + 3 < b.count ? UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3]) : 0 }
        func name(_ start: Int) -> (String, Int) {
            var labels: [String] = []
            var i = start, end = -1, jumps = 0
            while i < b.count {
                let len = Int(b[i])
                if len == 0 { i += 1; break }
                if len & 0xC0 == 0xC0 {
                    guard i + 1 < b.count, jumps < 20 else { break }
                    if end < 0 { end = i + 2 }
                    i = (len & 0x3F) << 8 | Int(b[i + 1]); jumps += 1; continue
                }
                guard i + 1 + len <= b.count else { break }
                labels.append(String(decoding: b[(i + 1)..<(i + 1 + len)], as: UTF8.self))
                i += 1 + len
            }
            return (labels.joined(separator: "."), end >= 0 ? end : i)
        }
        let flags = u16(2)
        let qd = u16(4), an = u16(6)
        var p = 12
        for _ in 0..<qd { p = name(p).1 + 4 }
        var answers: [DNSRecord] = []
        for _ in 0..<an {
            guard p < b.count else { break }
            let (n, after) = name(p)
            p = after
            guard p + 10 <= b.count else { break }
            let type = UInt16(u16(p)), ttl = u32(p + 4), rdlen = u16(p + 8)
            let rd = p + 10
            guard rd + rdlen <= b.count else { break }
            var rec = DNSRecord(name: n, type: type, ttl: ttl, value: "")
            switch DNSType(rawValue: type) {
            case .a where rdlen == 4: rec.value = b[rd..<rd + 4].map(String.init).joined(separator: ".")
            case .aaaa where rdlen == 16:
                var a = in6_addr()
                withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: b[rd..<rd + 16]) }
                var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                inet_ntop(AF_INET6, &a, &buf, socklen_t(buf.count))
                rec.value = String(cString: buf)
            case .cname, .ns, .ptr: rec.value = name(rd).0
            case .mx: rec.priority = u16(rd); rec.value = name(rd + 2).0
            case .txt:
                var i = rd, parts: [String] = []
                while i < rd + rdlen { let l = Int(b[i]); parts.append(String(decoding: b[(i + 1)..<min(i + 1 + l, rd + rdlen)], as: UTF8.self)); i += 1 + l }
                rec.value = parts.joined()
            default: rec.value = ""
            }
            answers.append(rec)
            p = rd + rdlen
        }
        return DNSResponse(id: UInt16(u16(0)), rcode: flags & 0x0F, truncated: flags & 0x0200 != 0, answers: answers)
    }

    /// Sends a query to `server` (UDP, TCP retry on truncation). Returns the response and the time in ms. Blocking.
    static func ask(_ name: String, type: DNSType, server: String, timeout: TimeInterval = 2) -> (DNSResponse, Double)? {
        let id = UInt16.random(in: 1...UInt16.max)
        let q = query(id: id, name: name, type: type)
        let t0 = Date()
        guard let raw = udp(q, server: server, timeout: timeout), var r = parse(raw), r.id == id else { return nil }
        if r.truncated, let tr = tcp(q, server: server, timeout: timeout), let rr = parse(tr) { r = rr }
        return (r, Date().timeIntervalSince(t0) * 1000)
    }

    private static func address(_ server: String, port: UInt16) -> (sockaddr_storage, socklen_t, Int32)? {
        var ss = sockaddr_storage()
        if let v4 = NetAddress.ipv4Bytes(server) {
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_port = port.bigEndian
            sin.sin_addr.s_addr = UInt32(v4[0]) | UInt32(v4[1]) << 8 | UInt32(v4[2]) << 16 | UInt32(v4[3]) << 24
            withUnsafeMutableBytes(of: &ss) { d in withUnsafeBytes(of: sin) { d.copyMemory(from: $0) } }
            return (ss, socklen_t(MemoryLayout<sockaddr_in>.size), AF_INET)
        }
        var sin6 = sockaddr_in6()
        let host = server.split(separator: "%").first.map(String.init) ?? server
        guard inet_pton(AF_INET6, host, &sin6.sin6_addr) == 1 else { return nil }
        sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); sin6.sin6_family = sa_family_t(AF_INET6); sin6.sin6_port = port.bigEndian
        if let scope = server.split(separator: "%").dropFirst().first { sin6.sin6_scope_id = if_nametoindex(String(scope)) }
        withUnsafeMutableBytes(of: &ss) { d in withUnsafeBytes(of: sin6) { d.copyMemory(from: $0) } }
        return (ss, socklen_t(MemoryLayout<sockaddr_in6>.size), AF_INET6)
    }

    private static func setTimeout(_ fd: Int32, _ timeout: TimeInterval) {
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func udp(_ q: Data, server: String, timeout: TimeInterval) -> Data? {
        guard let addr = address(server, port: 53) else { return nil }
        var ss = addr.0; let len = addr.1, fam = addr.2
        let fd = socket(fam, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        setTimeout(fd, timeout)
        let sent = q.withUnsafeBytes { p in withUnsafePointer(to: &ss) { sp in sp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, p.baseAddress, q.count, 0, $0, len) } } }
        guard sent == q.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &buf, buf.count, 0)
        return n > 0 ? Data(buf[0..<n]) : nil
    }

    private static func tcp(_ q: Data, server: String, timeout: TimeInterval) -> Data? {
        guard let addr = address(server, port: 53) else { return nil }
        var ss = addr.0; let len = addr.1, fam = addr.2
        let fd = socket(fam, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        setTimeout(fd, timeout)
        let c = withUnsafePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard c == 0 else { return nil }
        var framed = Data([UInt8(q.count >> 8), UInt8(q.count & 0xFF)]); framed.append(q)
        guard framed.withUnsafeBytes({ send(fd, $0.baseAddress, framed.count, 0) }) == framed.count else { return nil }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
            if out.count >= 2, out.count - 2 >= Int(out[0]) << 8 | Int(out[1]) { break }
        }
        return out.count > 2 ? out.dropFirst(2) : nil
    }
}

/// Parser for `dig +noall +answer` output (fallback/diagnostic path; unit-tested). Pure.
enum DigParser {
    static func parse(_ text: String) -> [DNSRecord] {
        text.split(separator: "\n").compactMap { line -> DNSRecord? in
            let l = line.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix(";") else { return nil }
            let t = l.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard t.count >= 5, let ttl = UInt32(t[1]), t[2] == "IN" else { return nil }
            let typeName = t[3]
            let map: [String: DNSType] = ["A": .a, "AAAA": .aaaa, "CNAME": .cname, "MX": .mx, "NS": .ns, "TXT": .txt, "PTR": .ptr]
            guard let type = map[typeName] else { return nil }
            var name = t[0]; if name.hasSuffix(".") { name.removeLast() }
            var rest = Array(t[4...])
            var prio: Int?
            if type == .mx, rest.count >= 2 { prio = Int(rest[0]); rest.removeFirst() }
            var value = rest.joined(separator: " ")
            if type == .txt {
                value = quotedStrings(rest.joined(separator: " "))
            } else if value.hasSuffix(".") { value.removeLast() }
            return DNSRecord(name: name, type: type.rawValue, ttl: ttl, value: value, priority: prio)
        }
    }

    /// `"v=spf1 include:a" "-all"` -> the strings joined (dig splits long TXT records into several quoted parts).
    static func quotedStrings(_ s: String) -> String {
        guard s.contains("\"") else { return s }
        var out = "", inside = false, escaped = false
        for ch in s {
            if escaped { out.append(ch); escaped = false; continue }
            if ch == "\\" && inside { escaped = true; continue }
            if ch == "\"" { inside.toggle(); continue }
            if inside { out.append(ch) }
        }
        return out
    }
}

/// SPF/DMARC presence in TXT records. Pure.
enum MailProtection {
    static func hasSPF(_ txt: [String]) -> Bool { txt.contains { $0.lowercased().hasPrefix("v=spf1") } }
    static func hasDMARC(_ txt: [String]) -> Bool { txt.contains { $0.lowercased().hasPrefix("v=dmarc1") } }
}
