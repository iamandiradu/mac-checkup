import Foundation

/// Wraps a non-Sendable value (raw buffers) that worker threads use on disjoint ranges.
struct UnsafeBox<T>: @unchecked Sendable {
    let value: T
    init(_ v: T) { value = v }
}

/// Memory tests: read / write / copy throughput on large buffers (all threads) and random-access latency by pointer
/// chasing over a 64 MB single-cycle permutation (SMD Win RamBandwidthService / RamLatencyService).
enum MemoryBench {
    struct Bandwidth: Equatable, Sendable {
        var readGBps: Double
        var writeGBps: Double
        var copyGBps: Double
    }

    /// Buffer size for the throughput test: 256 MB, smaller on Macs with little memory (1/16 of RAM, at least 64 MB).
    static func bufferBytes(physicalMemory: UInt64) -> Int {
        let cap = 256 * 1024 * 1024
        guard physicalMemory > 0 else { return cap }
        return max(64 * 1024 * 1024, min(cap, Int(physicalMemory / 16)))
    }

    /// Sum of a slice with four accumulators (vectorised by the compiler in release builds).
    @inline(__always)
    static func readSum(_ p: UnsafeBufferPointer<UInt64>) -> UInt64 {
        var a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0, d: UInt64 = 0
        var i = 0
        let n = p.count & ~3
        while i < n {
            a &+= p[i]; b &+= p[i + 1]; c &+= p[i + 2]; d &+= p[i + 3]
            i += 4
        }
        while i < p.count { a &+= p[i]; i += 1 }
        return a &+ b &+ c &+ d
    }

    /// Measures read, write (memset) and copy (memcpy, counted as read + write) throughput.
    static func bandwidth(bytes: Int, threads: Int, secondsPerTest: Double, stop: StopFlag) async -> Bandwidth? {
        let words = bytes / 8
        guard words > 0, let raw = malloc(bytes) else { return nil }
        defer { free(raw) }
        let base = raw.bindMemory(to: UInt64.self, capacity: words)
        // touch every page so the timings measure memory, not page faults
        memset(raw, 0x5A, bytes)
        let buffer = UnsafeMutableBufferPointer(start: base, count: words)
        let slice = words / max(1, threads)
        let sink = PerSecondCounter(seconds: 0)

        func timed(_ body: @escaping @Sendable (Int) -> Int) async -> Double {
            let moved = PerSecondCounter(seconds: 0)
            let start = DispatchTime.now().uptimeNanoseconds
            await runParallel(threads: threads) { idx in
                var total = 0
                while Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < secondsPerTest && !stop.isSet {
                    total += body(idx)
                }
                moved.addTotal(total)
            }
            let secs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            return secs > 0 ? Double(moved.total) / 1e9 / secs : 0
        }

        let box = UnsafeBox(buffer)
        let read = await timed { idx in
            let buf = box.value
            let part = UnsafeBufferPointer(rebasing: buf[(idx * slice)..<((idx + 1) * slice)])
            sink.addTotal(Int(truncatingIfNeeded: readSum(part) & 1))
            return slice * 8
        }
        if stop.isSet { return nil }
        let write = await timed { idx in
            memset(UnsafeMutableRawPointer(box.value.baseAddress! + idx * slice), Int32(idx & 0xFF), slice * 8)
            return slice * 8
        }
        if stop.isSet { return nil }
        let half = slice / 2
        let copy = await timed { idx in
            let p = box.value.baseAddress! + idx * slice
            memcpy(p + half, p, half * 8)
            return half * 8 * 2
        }
        if stop.isSet { return nil }
        return Bandwidth(readGBps: read, writeGBps: write, copyGBps: copy)
    }

    // MARK: Latency

    /// Builds a single random cycle over `count` slots (Sattolo's algorithm), so a chase visits every slot.
    static func makeChain(count: Int, seed: UInt64) -> [Int] {
        var next = Array(0..<count)
        var rng = SplitMix64(seed: seed)
        var i = count - 1
        while i > 0 {
            let j = rng.next(below: i)
            next.swapAt(i, j)
            i -= 1
        }
        return next
    }

    /// True when `chain` is one cycle through every slot.
    static func isSingleCycle(_ chain: [Int]) -> Bool {
        var seen = 0, p = 0
        repeat { p = chain[p]; seen += 1 } while p != 0 && seen <= chain.count
        return seen == chain.count
    }

    /// Random-access latency in ns: median of several passes of pointer chasing over 64 MB.
    static func latency(bytes: Int = 64 * 1024 * 1024, passes: Int = 5, stepsPerPass: Int = 2_000_000, stop: StopFlag) async -> Double? {
        await withCheckedContinuation { (c: CheckedContinuation<Double?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let count = bytes / MemoryLayout<Int>.stride
                let chain = makeChain(count: count, seed: 0xC0FFEE)
                var results: [Double] = []
                chain.withUnsafeBufferPointer { p in
                    var idx = 0
                    for _ in 0..<passes where !stop.isSet {
                        let t0 = DispatchTime.now().uptimeNanoseconds
                        for _ in 0..<stepsPerPass { idx = p[idx] }
                        let dt = Double(DispatchTime.now().uptimeNanoseconds - t0)
                        results.append(dt / Double(stepsPerPass))
                    }
                    if idx == -1 { results.append(0) }   // keeps the chase from being optimised away
                }
                c.resume(returning: results.isEmpty || stop.isSet ? nil : median(results))
            }
        }
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
