import Foundation

/// Fixed-capacity ring buffer (oldest values are overwritten). Pure, unit-tested.
public struct RingBuffer<Element> {
    private var storage: [Element?]
    private var head = 0
    public private(set) var count = 0
    public let capacity: Int

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = Array(repeating: nil, count: capacity)
    }

    public mutating func append(_ value: Element) {
        storage[head] = value
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
    }

    public mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity); head = 0; count = 0
    }

    /// Oldest → newest.
    public var elements: [Element] {
        guard count > 0 else { return [] }
        let start = (head - count + capacity) % capacity
        return (0..<count).compactMap { storage[(start + $0) % capacity] }
    }

    /// Newest `n` values, oldest → newest.
    public func suffix(_ n: Int) -> [Element] {
        let k = min(max(0, n), count)
        guard k > 0 else { return [] }
        let start = (head - k + capacity) % capacity
        return (0..<k).compactMap { storage[(start + $0) % capacity] }
    }

    public var last: Element? { count == 0 ? nil : storage[(head - 1 + capacity) % capacity] }
}

/// Chart scale rules ported from SMD Win (pure, unit-tested).
public enum ChartScale {
    /// "Nice" upper bound for a rate/value axis: 1, 2, 2.5, 5 × 10ⁿ at or above `value`, never below `floor`.
    public static func niceMax(_ value: Double, floor: Double = 0) -> Double {
        let v = max(value, floor)
        guard v > 0 else { return max(floor, 1) }
        let exp = pow(10, Foundation.floor(log10(v)))
        for m in [1.0, 2.0, 2.5, 5.0, 10.0] where m * exp >= v { return m * exp }
        return 10 * exp
    }

    /// Steady temperature scale: ends are multiples of 5 °C, at least 10 °C apart, 2 °C margin.
    public static func temperatureRange(min lo: Double, max hi: Double) -> ClosedRange<Double> {
        var a = Foundation.floor((lo - 2) / 5) * 5
        var b = ceil((hi + 2) / 5) * 5
        if b - a < 10 {
            let mid = (a + b) / 2
            a = Foundation.floor((mid - 5) / 5) * 5
            b = a + 10
            if b < hi + 2 { b += 5 }
        }
        return a...b
    }

    /// Keeps a scale steady over time: grows at once, shrinks only after the data has stayed inside the
    /// smaller range for `shrinkDelay` seconds.
    public struct SteadyRange {
        public private(set) var range: ClosedRange<Double>?
        private var insideSince: Date?
        public var shrinkDelay: TimeInterval = 20
        public init() {}

        public mutating func update(min lo: Double, max hi: Double, now: Date = Date()) -> ClosedRange<Double> {
            let wanted = ChartScale.temperatureRange(min: lo, max: hi)
            guard let cur = range else { range = wanted; return wanted }
            if wanted.lowerBound < cur.lowerBound || wanted.upperBound > cur.upperBound {
                let grown = Swift.min(cur.lowerBound, wanted.lowerBound)...Swift.max(cur.upperBound, wanted.upperBound)
                range = grown; insideSince = nil
                return grown
            }
            if wanted == cur { insideSince = nil; return cur }
            if let since = insideSince {
                if now.timeIntervalSince(since) >= shrinkDelay { range = wanted; insideSince = nil; return wanted }
            } else { insideSince = now }
            return cur
        }
    }

    /// Downsamples to at most `maxPoints` buckets keeping each bucket's maximum (peaks survive).
    public static func bucketMax(_ values: [Double?], maxPoints: Int) -> [Double?] {
        guard maxPoints > 0, values.count > maxPoints else { return values }
        let size = Int(ceil(Double(values.count) / Double(maxPoints)))
        return stride(from: 0, to: values.count, by: size).map { i in
            values[i..<Swift.min(i + size, values.count)].compactMap { $0 }.max()
        }
    }
}
