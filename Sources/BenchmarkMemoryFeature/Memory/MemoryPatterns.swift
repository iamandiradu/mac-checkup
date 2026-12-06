import Foundation

/// One memory error: which pattern found it, where (byte offset in the tested block), what was written and read.
struct MemoryError: Codable, Equatable, Hashable, Sendable {
    var pattern: String
    var offset: UInt64
    var expected: UInt64
    var actual: UInt64

    /// Bits that differ.
    var flippedBits: [Int] { (0..<64).filter { (expected ^ actual) & (1 << UInt64($0)) != 0 } }
}

/// Classic user-space memory test patterns. Each writes a pattern, reads it back and returns the number of
/// mismatching words. Pure apart from the buffer they are given.
/// - `between`: called after each write phase, before the verify phase (tests use it to inject a bit flip).
/// - `report`: called for each mismatch with (word index, expected, actual) so the caller can record pattern + offset
///   (the caller limits the flood).
enum MemoryPatterns {
    typealias Hook = (UnsafeMutableBufferPointer<UInt64>) -> Void
    typealias Report = (_ index: Int, _ expected: UInt64, _ actual: UInt64) -> Void

    static let checker: UInt64 = 0xAAAA_AAAA_AAAA_AAAA

    @inline(__always)
    private static func verify(_ b: UnsafeMutableBufferPointer<UInt64>, report: Report?, expected: (Int) -> UInt64) -> Int {
        var errors = 0
        for i in 0..<b.count {
            let e = expected(i)
            let a = b[i]
            if a != e { errors += 1; report?(i, e, a) }
        }
        return errors
    }

    /// A single 1 bit walks through all 64 positions (`bits` limits the positions, e.g. every 4th for a quick pass).
    static func walkingOnes(_ b: UnsafeMutableBufferPointer<UInt64>) -> Int { walkingOnes(b, bitStride: 1) }

    static func walkingOnes(_ b: UnsafeMutableBufferPointer<UInt64>, bitStride: Int, between: Hook? = nil, report: Report? = nil) -> Int {
        var errors = 0
        var bit = 0
        while bit < 64 {
            let v: UInt64 = 1 << UInt64(bit)
            for i in 0..<b.count { b[i] = v }
            between?(b)
            errors += verify(b, report: report) { _ in v }
            bit += max(1, bitStride)
        }
        return errors
    }

    /// Every word holds its own address (finds address-line faults and aliasing).
    static func addressInAddress(_ b: UnsafeMutableBufferPointer<UInt64>) -> Int { addressInAddress(b, between: nil, report: nil) }

    static func addressInAddress(_ b: UnsafeMutableBufferPointer<UInt64>, between: Hook?, report: Report?) -> Int {
        guard let base = b.baseAddress else { return 0 }
        let start = UInt64(UInt(bitPattern: base))
        for i in 0..<b.count { b[i] = start &+ UInt64(i * 8) }
        between?(b)
        return verify(b, report: report) { start &+ UInt64($0 * 8) }
    }

    /// 1010… / 0101… alternating per word, then the complement.
    static func checkerboard(_ b: UnsafeMutableBufferPointer<UInt64>) -> Int { checkerboard(b, between: nil, report: nil) }

    static func checkerboard(_ b: UnsafeMutableBufferPointer<UInt64>, between: Hook?, report: Report?) -> Int {
        var errors = 0
        for phase in 0..<2 {
            let even = phase == 0 ? checker : ~checker
            for i in 0..<b.count { b[i] = i & 1 == 0 ? even : ~even }
            between?(b)
            errors += verify(b, report: report) { $0 & 1 == 0 ? even : ~even }
        }
        return errors
    }

    /// Seeded pseudo-random data, regenerated for the check.
    static func randomFill(_ b: UnsafeMutableBufferPointer<UInt64>, seed: UInt64) -> Int { randomFill(b, seed: seed, between: nil, report: nil) }

    static func randomFill(_ b: UnsafeMutableBufferPointer<UInt64>, seed: UInt64, between: Hook?, report: Report?) -> Int {
        var rng = SplitMix64(seed: seed)
        for i in 0..<b.count { b[i] = rng.next() }
        between?(b)
        var check = SplitMix64(seed: seed)
        var errors = 0
        for i in 0..<b.count {
            let e = check.next()
            let a = b[i]
            if a != e { errors += 1; report?(i, e, a) }
        }
        return errors
    }

    /// Moving inversions: fill with `pattern`; ascending: check pattern, write the complement; descending: check the
    /// complement, write the pattern; final check. Finds coupling faults between neighbouring cells.
    static func movingInversions(_ b: UnsafeMutableBufferPointer<UInt64>, pattern: UInt64) -> Int {
        movingInversions(b, pattern: pattern, between: nil, report: nil)
    }

    static func movingInversions(_ b: UnsafeMutableBufferPointer<UInt64>, pattern: UInt64, between: Hook?, report: Report?) -> Int {
        let inv = ~pattern
        for i in 0..<b.count { b[i] = pattern }
        between?(b)
        var errors = 0
        for i in 0..<b.count {
            let a = b[i]
            if a != pattern { errors += 1; report?(i, pattern, a) }
            b[i] = inv
        }
        var i = b.count - 1
        while i >= 0 {
            let a = b[i]
            if a != inv { errors += 1; report?(i, inv, a) }
            b[i] = pattern
            i -= 1
        }
        errors += verify(b, report: report) { _ in pattern }
        return errors
    }

    /// Solid fill (all zeros / all ones) and check.
    static func solid(_ b: UnsafeMutableBufferPointer<UInt64>, value: UInt64, between: Hook? = nil, report: Report? = nil) -> Int {
        for i in 0..<b.count { b[i] = value }
        between?(b)
        return verify(b, report: report) { _ in value }
    }

    /// The integrity sequence of the Basic test (the 6 classic patterns).
    enum Kind: String, CaseIterable, Codable, Sendable {
        case zeros, ones, checkerboard, address, random, inversions, walking

        func run(_ b: UnsafeMutableBufferPointer<UInt64>, seed: UInt64, between: Hook? = nil, report: Report? = nil) -> Int {
            switch self {
            case .zeros: return MemoryPatterns.solid(b, value: 0, between: between, report: report)
            case .ones: return MemoryPatterns.solid(b, value: ~0, between: between, report: report)
            case .checkerboard: return MemoryPatterns.checkerboard(b, between: between, report: report)
            case .address: return MemoryPatterns.addressInAddress(b, between: between, report: report)
            case .random: return MemoryPatterns.randomFill(b, seed: seed, between: between, report: report)
            case .inversions: return MemoryPatterns.movingInversions(b, pattern: 0x5555_5555_5555_5555, between: between, report: report)
            case .walking: return MemoryPatterns.walkingOnes(b, bitStride: 4, between: between, report: report)
            }
        }

        static let integrity: [Kind] = [.zeros, .ones, .checkerboard, .address, .random, .inversions]
    }
}

/// Collects errors from worker threads, keeping at most `limit` details (error flood limited) but counting all.
final class MemoryErrorLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [MemoryError] = []
    private var total = 0
    let limit: Int
    init(limit: Int = 50) { self.limit = limit }

    func add(_ e: MemoryError) {
        lock.lock(); total += 1; if list.count < limit { list.append(e) }; lock.unlock()
    }
    var errors: [MemoryError] { lock.lock(); defer { lock.unlock() }; return list }
    var count: Int { lock.lock(); defer { lock.unlock() }; return total }
}
