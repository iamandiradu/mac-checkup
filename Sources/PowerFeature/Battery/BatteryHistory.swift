import Foundation
import CheckupCore

/// One stored battery sample (battery-history.json).
struct BatteryHistorySample: Codable, Equatable, Sendable {
    var date: Date
    var percent: Double
    var onAC: Bool
    var healthPercent: Double?
    var fullChargeCapacity: Double?
    var cycleCount: Int?
    var watts: Double?
}

/// Own long-term battery history: a sample every 5 minutes while Mac Checkup runs, kept for 90 days.
/// Older than 7 days is thinned to one sample per hour so the file stays small.
final class BatteryHistoryStore: @unchecked Sendable {
    static let shared = BatteryHistoryStore(url: AppPaths.file("battery-history.json"))
    static let interval: TimeInterval = 300
    static let keepDays = 90.0
    static let fineDays = 7.0

    let url: URL
    private let lock = NSLock()
    private var samples: [BatteryHistorySample]
    private var timer: DispatchSourceTimer?

    init(url: URL) {
        self.url = url
        self.samples = AppPaths.readJSON([BatteryHistorySample].self, from: url) ?? []
    }

    var all: [BatteryHistorySample] { lock.lock(); defer { lock.unlock() }; return samples }
    var firstDate: Date? { all.first?.date }

    func append(_ s: BatteryHistorySample, now: Date = Date()) {
        lock.lock()
        samples.append(s)
        samples = Self.compact(samples, now: now)
        let copy = samples
        lock.unlock()
        try? AppPaths.writeJSON(copy, to: url)
    }

    /// Pure trimming rule (unit-tested): drop older than 90 days, one per hour older than 7 days, sorted.
    static func compact(_ list: [BatteryHistorySample], now: Date) -> [BatteryHistorySample] {
        let drop = now.addingTimeInterval(-keepDays * 86400)
        let fine = now.addingTimeInterval(-fineDays * 86400)
        var out: [BatteryHistorySample] = []
        var lastHour: Int?
        for s in list.sorted(by: { $0.date < $1.date }) where s.date >= drop && s.date <= now.addingTimeInterval(60) {
            if s.date < fine {
                let hour = Int(s.date.timeIntervalSince1970 / 3600)
                if hour == lastHour { continue }
                lastHour = hour
            }
            out.append(s)
        }
        return out
    }

    static func sample(from b: BatteryInfo, date: Date = Date()) -> BatteryHistorySample {
        BatteryHistorySample(date: date, percent: b.percent, onAC: b.externalConnected, healthPercent: b.healthPercent,
                             fullChargeCapacity: b.fullChargeCapacity, cycleCount: b.cycleCount, watts: b.watts)
    }

    /// Starts the 5-minute sampler (laptops only). Safe to call more than once.
    func start() {
        guard timer == nil, BatteryPresence.hasInternalBattery() else { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let last = all.last?.date ?? .distantPast
        let firstDelay = max(5, Self.interval - Date().timeIntervalSince(last))
        t.schedule(deadline: .now() + firstDelay, repeating: Self.interval, leeway: .seconds(30))
        t.setEventHandler { [weak self] in
            guard let b = BatteryParser.read() else { return }
            self?.append(Self.sample(from: b))
        }
        t.resume()
        timer = t
    }
}

/// Discharge-rate estimates from macOS's own power log charge samples (works without Mac Checkup having run).
enum BatteryUsage {
    struct Stretch: Equatable, Sendable {
        var start: Date
        var end: Date
        var fromPercent: Int
        var toPercent: Int
        var percentPerHour: Double { Double(fromPercent - toPercent) / max(end.timeIntervalSince(start) / 3600, 0.01) }
    }

    /// On-battery stretches (charge falling, no AC in between) of at least 30 minutes and 3 %.
    static func dischargeStretches(_ samples: [ChargeSample]) -> [Stretch] {
        var out: [Stretch] = []
        var start: ChargeSample?
        var prev: ChargeSample?
        func close() {
            if let s = start, let p = prev, p.date.timeIntervalSince(s.date) >= 1800, s.percent - p.percent >= 3 {
                out.append(Stretch(start: s.date, end: p.date, fromPercent: s.percent, toPercent: p.percent))
            }
            start = nil
        }
        for s in samples.sorted(by: { $0.date < $1.date }) {
            if s.onAC { close(); prev = s; continue }
            if let p = prev, !p.onAC, s.percent > p.percent { close() }
            if let p = prev, s.date.timeIntervalSince(p.date) > 4 * 3600 { close() }
            if start == nil { start = s }
            prev = s
        }
        close()
        return out
    }

    /// Average discharge rate (%/h) weighted by duration.
    static func averageRate(_ stretches: [Stretch]) -> Double? {
        let hours = stretches.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 3600 }
        guard hours > 0 else { return nil }
        let pct = stretches.reduce(0) { $0 + Double($1.fromPercent - $1.toPercent) }
        return pct / hours
    }
}
