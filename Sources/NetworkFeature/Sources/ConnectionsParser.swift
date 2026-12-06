import Foundation

/// A listening socket and its owner.
struct ListeningSocket: Equatable, Sendable, Identifiable {
    var command: String
    var pid: Int32
    var user: String?
    var proto: String          // "TCP" / "UDP"
    var ipv6: Bool
    var address: String        // "*", "127.0.0.1"…
    var port: Int
    var id: String { "\(pid)|\(proto)|\(address)|\(port)|\(ipv6)" }
    var isLoopback: Bool { address.hasPrefix("127.") || address == "[::1]" || address == "::1" || address == "localhost" }
}

/// One line of `netstat -anv`.
struct NetstatEntry: Equatable, Sendable {
    var proto: String
    var localHost: String
    var localPort: Int?
    var remoteHost: String
    var remotePort: Int?
    var state: String
    var rxBytes: UInt64?
    var txBytes: UInt64?
    var processName: String?
    var pid: Int32?
}

/// Pure parsers for `lsof -nP -i…` and `netstat -anv -p tcp` (unit-tested).
enum ConnectionsParser {
    /// `lsof -nP -iTCP -sTCP:LISTEN` (and `-iUDP`). Columns: COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME.
    static func lsofListening(_ text: String) -> [ListeningSocket] {
        var out: [ListeningSocket] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            if line.hasPrefix("COMMAND") { continue }
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 9, let pid = Int32(f[1]) else { continue }
            guard let protoIdx = f.firstIndex(where: { $0 == "TCP" || $0 == "UDP" }), protoIdx + 1 < f.count else { continue }
            let proto = String(f[protoIdx])
            let name = String(f[protoIdx + 1])
            let typeField = f.first(where: { $0 == "IPv4" || $0 == "IPv6" }) ?? "IPv4"
            guard let colon = name.lastIndex(of: ":"), let port = Int(name[name.index(after: colon)...]) else { continue }
            let addr = String(name[..<colon])
            if name.contains("->") { continue }   // a connection, not a listener
            out.append(ListeningSocket(command: String(f[0]).replacingOccurrences(of: "\\x20", with: " "), pid: pid, user: String(f[2]),
                                       proto: proto, ipv6: typeField == "IPv6", address: addr, port: port))
        }
        return out
    }

    private static let netstatRegex = try! NSRegularExpression(
        pattern: #"^(tcp\d*|udp\d*)\s+\d+\s+\d+\s+(\S+)\s+(\S+)\s+(?:(\S+)\s+)?(\d+)\s+(\d+)\s+\d+\s+\d+\s+(.+?):(\d+)\s+[0-9a-f]{5}\s"#)

    /// `netstat -anv -p tcp` (macOS 13+ layout with rxbytes/txbytes and process:pid). Process names may contain spaces.
    static func netstat(_ text: String) -> [NetstatEntry] {
        var out: [NetstatEntry] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("tcp") || line.hasPrefix("udp") else { continue }
            let ns = line as NSString
            if let m = netstatRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                func g(_ i: Int) -> String? { let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r) }
                let l = NetAddress.splitEndpoint(g(2) ?? ""), r = NetAddress.splitEndpoint(g(3) ?? "")
                out.append(NetstatEntry(proto: g(1) ?? "", localHost: l.host, localPort: l.port, remoteHost: r.host, remotePort: r.port,
                                        state: g(4) ?? "", rxBytes: g(5).flatMap { UInt64($0) }, txBytes: g(6).flatMap { UInt64($0) },
                                        processName: g(7)?.trimmingCharacters(in: .whitespaces), pid: g(8).flatMap { Int32($0) }))
                continue
            }
            // older / short layout: proto recv send local foreign state
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 5 else { continue }
            let l = NetAddress.splitEndpoint(String(f[3])), r = NetAddress.splitEndpoint(String(f[4]))
            out.append(NetstatEntry(proto: String(f[0]), localHost: l.host, localPort: l.port, remoteHost: r.host, remotePort: r.port,
                                    state: f.count > 5 ? String(f[5]) : "", rxBytes: nil, txBytes: nil, processName: nil, pid: nil))
        }
        return out
    }

    /// Listening TCP sockets from netstat entries (owner known for every process).
    static func listening(fromNetstat entries: [NetstatEntry]) -> [ListeningSocket] {
        entries.filter { $0.state == "LISTEN" }.compactMap { e in
            guard let port = e.localPort else { return nil }
            return ListeningSocket(command: e.processName ?? "", pid: e.pid ?? 0, user: nil, proto: "TCP",
                                   ipv6: e.proto.hasSuffix("6"), address: e.localHost, port: port)
        }
    }
}
