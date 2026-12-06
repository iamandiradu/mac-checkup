import Foundation
import CheckupCore

struct TraceHop: Identifiable, Equatable {
    var index: Int
    var address: String?           // nil = no answer ("*")
    var times: [Double?]
    var otherAddresses: [String] = []
    var host: String? = nil
    var id: Int { index }
    var answered: [Double] { times.compactMap { $0 } }
    var avg: Double? { answered.isEmpty ? nil : answered.reduce(0, +) / Double(answered.count) }
    var lossPercent: Double { times.isEmpty ? 100 : Double(times.filter { $0 == nil }.count) / Double(times.count) * 100 }
}

enum HopRoleKind: String, Equatable {
    case yourRouter, provider, providerExit, backbone, privateNetwork, destination, noAnswer

    var title: String {
        switch self {
        case .yourRouter: L.s("net.trace.role.router", "Your router")
        case .provider: L.s("net.trace.role.provider", "Your provider's network (ISP)")
        case .providerExit: L.s("net.trace.role.exit", "Provider's exit to the internet")
        case .backbone: L.s("net.trace.role.internet", "Internet")
        case .privateNetwork: L.s("net.trace.role.private", "Private network on the way")
        case .destination: L.s("net.trace.role.destination", "Destination")
        case .noAnswer: L.s("net.trace.role.noAnswer", "No answer")
        }
    }
}

/// Pure parser of `traceroute -n -q 3 -w 2` lines (unit-tested).
enum TraceParser {
    /// "traceroute to example.com (93.184.216.34), 30 hops max, 40 byte packets" -> "93.184.216.34".
    static func destination(_ line: String) -> String? {
        guard line.hasPrefix("traceroute"), let o = line.firstIndex(of: "("), let c = line[o...].firstIndex(of: ")") else { return nil }
        return String(line[line.index(after: o)..<c])
    }

    static func hop(_ line: String) -> TraceHop? {
        let tokens = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let first = tokens.first, let index = Int(first) else { return nil }
        var address: String?
        var others: [String] = []
        var times: [Double?] = []
        var i = 1
        while i < tokens.count {
            let t = tokens[i]
            if t == "*" { times.append(nil) }
            else if NetAddress.isIPAddress(t) {
                if address == nil { address = t } else if t != address && !others.contains(t) { others.append(t) }
            } else if let v = Double(t), i + 1 < tokens.count, tokens[i + 1] == "ms" {
                times.append(v); i += 1
            }
            // annotations like !H !N !X are ignored (the time before them counts)
            i += 1
        }
        return TraceHop(index: index, address: address, times: times, otherAddresses: others)
    }
}

/// Which part of the path a hop belongs to, in plain words (port of SMD Win RoleOf). Pure.
enum HopRole {
    /// Single-hop view (without the context of the hops before it).
    static func classify(index: Int, address: String, gateway: String?) -> HopRoleKind {
        if address == gateway || (index == 1 && NetAddress.isPrivate(address)) { return .yourRouter }
        if NetAddress.isPrivate(address) || NetAddress.isCarrierNat(address) { return .privateNetwork }
        return .backbone
    }

    /// Whole-route view: provider network until the first public hop (provider's exit), then internet.
    static func classifyAll(_ hops: [TraceHop], gateway: String?, destination: String?) -> [HopRoleKind] {
        var sawPublic = false
        return hops.map { h in
            guard let a = h.address else { return .noAnswer }
            if a == gateway || (h.index == 1 && NetAddress.isPrivate(a)) { return .yourRouter }
            if let d = destination, a == d { return .destination }
            if NetAddress.isPrivate(a) || NetAddress.isCarrierNat(a) { return sawPublic ? .privateNetwork : .provider }
            if !sawPublic { sawPublic = true; return .providerExit }
            return .backbone
        }
    }

    /// The biggest climb in delay between answering hops: (from hop, to hop, delta ms). Pure.
    static func biggestJump(_ hops: [TraceHop]) -> (from: Int, to: Int, delta: Double)? {
        var best: (Int, Int, Double)?
        var prev: (Int, Double)?
        for h in hops {
            guard let ms = h.avg else { continue }
            if let p = prev {
                let d = ms - p.1
                if d > (best?.2 ?? 0) { best = (p.0, h.index, d) }
            }
            prev = (h.index, ms)
        }
        return best
    }

    /// One sentence about the route.
    static func conclusion(_ hops: [TraceHop], roles: [HopRoleKind], reached: Bool) -> (Severity, String) {
        guard reached else {
            return (.info, L.s("net.trace.notReached", "The destination did not answer — it may block this test (many servers do), or the route stops at the last hop that answered."))
        }
        let last = hops.last?.avg ?? 0
        var text = last > 150 ? L.s("net.trace.slow", "The route is slow.") : L.s("net.trace.fine", "The route is fine.")
        if let j = biggestJump(hops), j.delta >= 15, let idx = hops.firstIndex(where: { $0.index == j.to }) {
            text += " " + L.s("net.trace.jump", "Most of the delay is added at hop {0} ({1}, +{2} ms).", j.to, roles[idx].title, Int(j.delta.rounded()))
        }
        return (last > 150 ? .warning : .ok, text)
    }
}
