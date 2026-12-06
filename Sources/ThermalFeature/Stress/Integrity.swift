import Foundation
import CryptoKit

/// Pure reference computations used by the stress workers to prove the hardware computed correctly.
/// Each function is deterministic; the workers compute the same thing under load and compare.
public enum Integrity {
    /// Number of primes ≤ n (sieve). primeCount(upTo: 100_000) == 9592.
    public static func primeCount(upTo n: Int) -> Int {
        guard n >= 2 else { return 0 }
        var sieve = [Bool](repeating: true, count: n + 1)
        sieve[0] = false; sieve[1] = false
        var i = 2
        while i * i <= n {
            if sieve[i] { var j = i * i; while j <= n { sieve[j] = false; j += i } }
            i += 1
        }
        return sieve.reduce(0) { $0 + ($1 ? 1 : 0) }
    }

    /// Integer matrix multiply (wrapping UInt64 arithmetic) of two pseudo-random size×size matrices,
    /// folded into one checksum. Exercises the integer multiplier and caches.
    public static func matrixChecksum(size: Int, seed: UInt64) -> UInt64 {
        guard size > 0 else { return 0 }
        var state = seed
        func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 11 }
        let n = size
        var a = [UInt64](repeating: 0, count: n * n)
        var b = [UInt64](repeating: 0, count: n * n)
        for k in 0..<(n * n) { a[k] = next(); b[k] = next() }
        var checksum: UInt64 = 0
        for i in 0..<n {
            for j in 0..<n {
                var acc: UInt64 = 0
                for k in 0..<n { acc = acc &+ a[i * n + k] &* b[k * n + j] }
                checksum = (checksum ^ acc) &* 0x100000001B3 &+ UInt64(i * n + j)
            }
        }
        return checksum
    }

    /// SHA-256 applied `rounds` times, starting from the 8 little-endian bytes of `seed`.
    /// rounds 0 returns the seed bytes themselves.
    public static func sha256Chain(rounds: Int, seed: UInt64) -> [UInt8] {
        var bytes = withUnsafeBytes(of: seed.littleEndian) { Array($0) }
        for _ in 0..<max(0, rounds) { bytes = Array(SHA256.hash(data: bytes)) }
        return bytes
    }

    // MARK: GPU reference

    /// Rounds of the integer mixing chain run per element by the GPU verification kernel.
    public static let gpuRounds: UInt32 = 64

    /// Seed of one verification pass (changes every pass so a stale buffer cannot pass).
    public static func gpuSeed(iteration: Int) -> UInt32 {
        UInt32(truncatingIfNeeded: iteration) &* 0x9E3779B9 ^ 0xA5A5_1234
    }

    /// Value of one element of the verification grid. Must match `verify_kernel` in the Metal source exactly.
    public static func gpuElement(index: UInt32, seed: UInt32, rounds: UInt32 = gpuRounds) -> UInt32 {
        var x = index &* 0x9E3779B1 ^ seed
        for r in 0..<rounds {
            x ^= x << 13
            x ^= x >> 17
            x ^= x << 5
            x = x &* 1664525 &+ 1013904223 &+ r
        }
        return x
    }

    /// Checksum of the whole width×height verification grid for one iteration (wrapping sum of the
    /// element values, rotated by position so swapped elements are detected).
    public static func gpuReference(width: Int, height: Int, iteration: Int) -> UInt32 {
        let seed = gpuSeed(iteration: iteration)
        var sum: UInt32 = 0
        for i in 0..<(width * height) {
            sum = sum &+ fold(gpuElement(index: UInt32(i), seed: seed), index: i)
        }
        return sum
    }

    /// Checksum of values the GPU produced, for comparison with `gpuReference`.
    public static func checksum(of values: UnsafeBufferPointer<UInt32>) -> UInt32 {
        var sum: UInt32 = 0
        for (i, v) in values.enumerated() { sum = sum &+ fold(v, index: i) }
        return sum
    }

    /// Number of elements that differ from the reference (corruption count of one pass).
    public static func mismatches(in values: UnsafeBufferPointer<UInt32>, iteration: Int) -> Int {
        let seed = gpuSeed(iteration: iteration)
        var bad = 0
        for (i, v) in values.enumerated() where v != gpuElement(index: UInt32(i), seed: seed) { bad += 1 }
        return bad
    }

    private static func fold(_ v: UInt32, index: Int) -> UInt32 {
        let r = UInt32(index % 31) + 1
        return (v << r) | (v >> (32 - r))
    }

    // MARK: Memory / disk patterns

    /// 64-bit pattern of word `index` in pass `pass` (memory and disk verification).
    static func pattern(index: Int, pass: UInt64) -> UInt64 {
        var z = UInt64(truncatingIfNeeded: index) &+ pass &* 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    // MARK: Known answers for the CPU integer kernel

    /// Reference values computed once at test start (on a quiet machine) and compared under load.
    struct KnownAnswers: Sendable {
        var primes: Int
        var matrix: UInt64
        var sha: [UInt8]

        static let primeLimit = 20_000
        static let matrixSize = 24
        static let matrixSeed: UInt64 = 0x5EED
        static let shaRounds = 200
        static let shaSeed: UInt64 = 42

        static func compute() -> KnownAnswers {
            KnownAnswers(primes: Integrity.primeCount(upTo: primeLimit),
                         matrix: Integrity.matrixChecksum(size: matrixSize, seed: matrixSeed),
                         sha: Integrity.sha256Chain(rounds: shaRounds, seed: shaSeed))
        }
    }

    /// 2262 primes below 20 000 (published value); used as a fixed anchor for the integer kernel.
    static let primesBelow20000 = 2262
}
