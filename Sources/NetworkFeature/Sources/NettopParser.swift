import Foundation

/// Cumulative byte counters of one process (nettop -P / process lines).
struct AppTraffic: Equatable, Sendable {
    var pid: Int32
    var name: String
    var bytesIn: UInt64
    var bytesOut: UInt64
}

/// One flow (socket) of a process, from nettop -n.
struct AppConnection: Equatable, Sendable, Identifiable {
    var pid: Int32
    var processName: String
    var proto: String              // "tcp4", "udp6"…
    var localHost: String
    var localPort: Int?
    var remoteHost: String
    var remotePort: Int?
    var state: String              // "Established", "Listen", "" for UDP
    var bytesIn: UInt64
    var bytesOut: UInt64
    var id: String { "\(pid)|\(proto)|\(localHost):\(localPort ?? 0)|\(remoteHost):\(remotePort ?? 0)" }
    var isUDP: Bool { proto.hasPrefix("udp") }
    var isListening: Bool { state.lowercased() == "listen" }
    /// Has a real remote end (not "*" and not loopback).
    var hasRemote: Bool { remoteHost != "*" && !remoteHost.isEmpty && !Self.isLoopback(remoteHost) }
    var isLoopbackOnly: Bool { Self.isLoopback(remoteHost) || (Self.isLoopback(localHost) && (remoteHost == "*" || Self.isLoopback(remoteHost))) }
    static func isLoopback(_ h: String) -> Bool { h.hasPrefix("127.") || h == "::1" || h.hasPrefix("fe80::1%lo0") }
}

/// Bytes per second of one process between two samples.
struct AppRate: Equatable, Sendable {
    var pid: Int32
    var name: String
    var downBps: Double
    var upBps: Double
}

/// Pure parsers of `/usr/bin/nettop -x -L 1 [-P|-n] -J …` CSV (unit-tested with captured output).
enum NettopParser {
    /// Splits "Google Chrome He.1309" into ("Google Chrome He", 1309).
    static func splitNamePID(_ s: String) -> (String, Int32)? {
        guard let dot = s.lastIndex(of: "."), let pid = Int32(s[s.index(after: dot)...]) else { return nil }
        return (String(s[..<dot]), pid)
    }

    private static func header(_ line: Substring) -> [String: Int] {
        var map: [String: Int] = [:]
        for (i, c) in line.split(separator: ",", omittingEmptySubsequences: false).enumerated() { map[String(c).trimmingCharacters(in: .whitespaces)] = i }
        return map
    }

    private static func isFlow(_ first: Substring) -> Bool {
        first.hasPrefix("tcp4 ") || first.hasPrefix("tcp6 ") || first.hasPrefix("udp4 ") || first.hasPrefix("udp6 ")
            || first.hasPrefix("tcp46 ") || first.hasPrefix("udp46 ")
    }

    /// Process lines (name.pid) with cumulative bytes_in / bytes_out.
    static func parseProcesses(_ csv: String) -> [AppTraffic] {
        var out: [AppTraffic] = []
        var cols: [String: Int] = ["bytes_in": 1, "bytes_out": 2]
        for line in csv.split(separator: "\n") {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = f.first else { continue }
            if first.isEmpty { cols = header(line); continue }        // header ",bytes_in,bytes_out,"
            if isFlow(first) { continue }
            guard let (name, pid) = splitNamePID(String(first)) else { continue }
            func n(_ k: String) -> UInt64 { cols[k].flatMap { $0 < f.count ? UInt64(f[$0]) : nil } ?? 0 }
            out.append(AppTraffic(pid: pid, name: name, bytesIn: n("bytes_in"), bytesOut: n("bytes_out")))
        }
        return out
    }

    /// Flow lines, each attributed to the process line above it.
    static func parseConnections(_ csv: String) -> [AppConnection] {
        var out: [AppConnection] = []
        var cols: [String: Int] = ["bytes_in": 1, "bytes_out": 2]
        var current: (String, Int32)?
        for line in csv.split(separator: "\n") {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = f.first else { continue }
            if first.isEmpty { cols = header(line); continue }
            func s(_ k: String) -> String { cols[k].flatMap { $0 < f.count ? String(f[$0]) : nil } ?? "" }
            func n(_ k: String) -> UInt64 { UInt64(s(k)) ?? 0 }
            if !isFlow(first) { current = splitNamePID(String(first)); continue }
            guard let proc = current else { continue }
            let parts = first.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let proto = String(parts[0])
            let ends = parts[1].components(separatedBy: "<->")
            guard ends.count == 2 else { continue }
            let l = NetAddress.splitEndpoint(ends[0]), r = NetAddress.splitEndpoint(ends[1])
            out.append(AppConnection(pid: proc.1, processName: proc.0, proto: proto, localHost: l.host, localPort: l.port,
                                     remoteHost: r.host, remotePort: r.port, state: s("state"), bytesIn: n("bytes_in"), bytesOut: n("bytes_out")))
        }
        return out
    }

    /// Per-process rates from two cumulative samples; a counter that went back (process restart) counts as zero.
    static func rates(previous: [AppTraffic], current: [AppTraffic], dt: TimeInterval) -> [AppRate] {
        guard dt > 0 else { return current.map { AppRate(pid: $0.pid, name: $0.name, downBps: 0, upBps: 0) } }
        var prev: [Int32: AppTraffic] = [:]
        for p in previous { prev[p.pid] = p }
        return current.map { c in
            guard let p = prev[c.pid] else { return AppRate(pid: c.pid, name: c.name, downBps: 0, upBps: 0) }
            let din = c.bytesIn >= p.bytesIn ? Double(c.bytesIn - p.bytesIn) : 0
            let dout = c.bytesOut >= p.bytesOut ? Double(c.bytesOut - p.bytesOut) : 0
            return AppRate(pid: c.pid, name: c.name, downBps: din / dt, upBps: dout / dt)
        }
    }
}
