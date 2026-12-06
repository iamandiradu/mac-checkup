import Foundation
import CheckupCore

/// Pure helpers for the speed tests (unit-tested).
enum SpeedMath {
    static func mbps(bytes: Int, seconds: Double) -> Double {
        seconds > 0 ? Double(bytes) * 8 / seconds / 1_000_000 : 0
    }

    /// RFC 3550 style: mean absolute difference of consecutive pings.
    static func jitter(_ pings: [Double]) -> Double {
        guard pings.count > 1 else { return 0 }
        let d = zip(pings, pings.dropFirst()).map { abs($1 - $0) }
        return d.reduce(0, +) / Double(d.count)
    }

    /// Sustained peak = best mean of 3 consecutive samples.
    static func sustainedPeak(_ v: [Double]) -> Double {
        guard v.count >= 3 else { return v.max() ?? 0 }
        return (0...(v.count - 3)).map { (v[$0] + v[$0 + 1] + v[$0 + 2]) / 3 }.max() ?? 0
    }

    /// Gauge ticks 0-50-100-300-500-750-1000 Mbps, extended above 1 Gbps.
    static func ticks(for value: Double) -> [Double] {
        var t: [Double] = [0, 50, 100, 300, 500, 750, 1000]
        guard value.isFinite else { return t }        // never loop forever on inf/NaN
        while let last = t.last, value > last, t.count < 40 { t.append(last * 2) }
        return t
    }

    /// Position 0...1 on the pseudo-log gauge: equal space between ticks, linear inside.
    static func gaugeFraction(_ value: Double, ticks: [Double]) -> Double {
        guard value > 0, ticks.count > 1 else { return 0 }
        let seg = 1.0 / Double(ticks.count - 1)
        for i in 1..<ticks.count where value <= ticks[i] {
            return seg * (Double(i - 1) + (value - ticks[i - 1]) / (ticks[i] - ticks[i - 1]))
        }
        return 1
    }

    /// Moving average over the last `window` samples.
    static func smooth(_ v: [Double], window: Int) -> [Double] {
        v.indices.map { i in
            let lo = max(0, i - window + 1)
            let s = v[lo...i]
            return s.reduce(0, +) / Double(s.count)
        }
    }

    /// networkQuality -c JSON -> (down Mbps, up Mbps, RPM).
    static func parseNetworkQuality(_ json: String) -> (down: Double?, up: Double?, rpm: Int?)? {
        guard let d = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let dl = (o["dl_throughput"] as? NSNumber)?.doubleValue
        let ul = (o["ul_throughput"] as? NSNumber)?.doubleValue
        let rpm = (o["responsiveness"] as? NSNumber)?.intValue ?? (o["dl_responsiveness"] as? NSNumber)?.intValue
        return (dl.map { $0 / 1_000_000 }, ul.map { $0 / 1_000_000 }, rpm)
    }
}

/// Last results kept for the report (speed tests are user-started; nothing runs on its own).
struct SpeedRecord: Codable, Equatable {
    var date: Date
    var kind: String            // "internet" / "lan"
    var downMbps: Double?
    var upMbps: Double?
    var pingMs: Double?
    var jitterMs: Double?
    var server: String?
    var bytesUsed: Int64?

    static func url(_ kind: String) -> URL { AppPaths.folder("Network").appendingPathComponent("last-\(kind)-speed.json") }
    static func load(_ kind: String) -> SpeedRecord? { AppPaths.readJSON(SpeedRecord.self, from: url(kind)) }
    func save() { try? AppPaths.writeJSON(self, to: Self.url(kind)) }
}
