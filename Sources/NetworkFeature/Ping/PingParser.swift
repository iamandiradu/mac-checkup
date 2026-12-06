import Foundation

/// One line of /sbin/ping output.
enum PingReply: Equatable {
    case reply(ms: Double, from: String, seq: Int?, ttl: Int?)
    case timeout(seq: Int?)
    case unreachable(from: String)
}

struct PingSummary: Equatable {
    var transmitted: Int
    var received: Int
    var lossPercent: Double
    var min: Double?
    var avg: Double?
    var max: Double?
    var stddev: Double?
}

/// Pure parser of `/sbin/ping` output (unit-tested).
enum PingParser {
    private static func value(after key: String, in line: String) -> String? {
        guard let r = line.range(of: key) else { return nil }
        let rest = line[r.upperBound...]
        return String(rest.prefix { !$0.isWhitespace })
    }

    static func reply(_ line: String) -> PingReply? {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("Request timeout for icmp_seq") {
            return .timeout(seq: Int(l.split(separator: " ").last ?? ""))
        }
        if l.contains("bytes from"), let t = value(after: "time=", in: l), let ms = Double(t) {
            var from = ""
            if let r = l.range(of: "bytes from ") {
                from = String(l[r.upperBound...].prefix { $0 != ":" && !$0.isWhitespace })
            }
            return .reply(ms: ms, from: from, seq: value(after: "icmp_seq=", in: l).flatMap(Int.init), ttl: value(after: "ttl=", in: l).flatMap(Int.init))
        }
        if l.contains("Destination Host Unreachable") || l.contains("Destination Net Unreachable") || l.contains("No route to host") {
            var from = ""
            if let r = l.range(of: "bytes from ") { from = String(l[r.upperBound...].prefix { $0 != ":" && !$0.isWhitespace }) }
            return .unreachable(from: from)
        }
        return nil
    }

    static func summary(_ text: String) -> PingSummary? {
        var s: PingSummary?
        for raw in text.split(separator: "\n") {
            let l = String(raw)
            if l.contains("packets transmitted") {
                let nums = l.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0.replacingOccurrences(of: "%", with: "")) }
                guard nums.count >= 2 else { continue }
                var loss = nums.count >= 3 ? nums[2] : 0
                if let r = l.range(of: #"([\d.]+)% packet loss"#, options: .regularExpression) {
                    loss = Double(l[r].replacingOccurrences(of: "% packet loss", with: "")) ?? loss
                }
                s = PingSummary(transmitted: Int(nums[0]), received: Int(nums[1]), lossPercent: loss)
            }
            if l.contains("round-trip") || l.contains("rtt "), let eq = l.firstIndex(of: "=") {
                let parts = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces).split(separator: " ").first?.split(separator: "/").compactMap { Double($0) } ?? []
                if parts.count >= 3 { s?.min = parts[0]; s?.avg = parts[1]; s?.max = parts[2]; if parts.count >= 4 { s?.stddev = parts[3] } }
            }
        }
        return s
    }
}
