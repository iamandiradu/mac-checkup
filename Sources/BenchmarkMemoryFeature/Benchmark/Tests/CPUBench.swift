import Foundation
import Compression
import os

/// Thread-safe stop flag checked by the hot loops (Esc / Cmd-. stops a test within a second).
final class StopFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { lock.withLock { $0 } }
    func set() { lock.withLock { $0 = true } }
}

/// Runs `body(threadIndex)` on `threads` threads at user-initiated QoS (so one-thread work lands on a Performance core)
/// without blocking a Swift concurrency thread.
func runParallel(threads: Int, _ body: @escaping @Sendable (Int) -> Void) async {
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            if threads <= 1 { body(0) } else { DispatchQueue.concurrentPerform(iterations: threads, execute: body) }
            c.resume()
        }
    }
}

/// Small deterministic PRNG (SplitMix64) so workloads and patterns are identical on every Mac.
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextDouble() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func next(below n: Int) -> Int { Int(next() % UInt64(n)) }
}

/// Processor tests ported from SMD Win (StressCpu.cs): Mandelbrot work, radix-2 FFT of 4096 points with an energy
/// check (calculation errors), and zlib compression of text-like data. Plain Swift (no vDSP) so the workload is the
/// same on every machine.
enum CPUBench {
    // Normalisation: what one Intel i5-4570 core does (SMD Win CpuMbNorm / CpuFftNorm).
    static let mandelbrotNorm = 400_000_000.0
    static let fftNorm = 5_500.0
    static let width = 1024, height = 1024, maxIter = 256, fftSize = 4096

    /// Processor value: geometric mean of Mandelbrot work and FFT, each divided by one i5-4570 core.
    static func points(mandelbrotWork: Double, fftPerSecond: Double) -> Double {
        (max(0, mandelbrotWork / mandelbrotNorm) * max(0, fftPerSecond / fftNorm)).squareRoot()
    }

    // MARK: Mandelbrot

    /// Work (iterations + 1 per pixel) of one row. Deterministic.
    @inline(__always)
    static func mandelbrotRow(_ py: Int) -> Int {
        let cy = -2.0 + Double(py) * 4.0 / Double(height)
        var work = 0
        for px in 0..<width {
            let cx = -2.5 + Double(px) * 4.0 / Double(width)
            var x = 0.0, y = 0.0, iter = 0
            while x * x + y * y <= 4.0 && iter < maxIter {
                let xt = x * x - y * y + cx
                y = 2.0 * x * y + cy
                x = xt
                iter += 1
            }
            work += iter + 1
        }
        return work
    }

    /// Mandelbrot work per second on `threads` threads (interleaved rows, time checked after every row).
    /// `perSecond` collects the work done in each second for "keeps N % of its speed".
    static func mandelbrotWork(duration: Double, threads: Int, stop: StopFlag, perSecond: PerSecondCounter? = nil) async -> Double {
        let total = PerSecondCounter(seconds: 0)
        let start = DispatchTime.now().uptimeNanoseconds
        await runParallel(threads: threads) { idx in
            var py = idx, work = 0
            while true {
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                if elapsed >= duration || stop.isSet { break }
                let w = mandelbrotRow(py)
                work += w
                perSecond?.add(w, at: elapsed)
                py += threads
                if py >= height { py = idx }
            }
            total.addTotal(work)
        }
        let secs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        return secs > 0 ? Double(total.total) / secs : 0
    }

    // MARK: FFT

    /// In-place radix-2 FFT of `n` complex points. Returns false when the energy check (Parseval) fails:
    /// a calculation error, not a rounding difference (tolerance 1e-6).
    @discardableResult
    static func fft(_ re: UnsafeMutableBufferPointer<Double>, _ im: UnsafeMutableBufferPointer<Double>) -> Bool {
        let n = re.count
        var before = 0.0
        for k in 0..<n { before += re[k] * re[k] + im[k] * im[k] }
        var h = n >> 1
        var j = 1
        while j < n - 1 {
            if j < h { re.swapAt(j, h); im.swapAt(j, h) }
            var mask = n >> 1
            while h & mask != 0 { h ^= mask; mask >>= 1 }
            h ^= mask
            j += 1
        }
        var len = 2
        while len <= n {
            let ang = -2.0 * Double.pi / Double(len)
            let wRe = cos(ang), wIm = sin(ang)
            var i = 0
            while i < n {
                var uRe = 1.0, uIm = 0.0
                for k in 0..<(len / 2) {
                    let a = i + k, b = i + k + len / 2
                    let tRe = uRe * re[b] - uIm * im[b]
                    let tIm = uRe * im[b] + uIm * re[b]
                    re[b] = re[a] - tRe; im[b] = im[a] - tIm
                    re[a] += tRe; im[a] += tIm
                    let nu = uRe * wRe - uIm * wIm
                    uIm = uRe * wIm + uIm * wRe
                    uRe = nu
                }
                i += len
            }
            len <<= 1
        }
        var after = 0.0
        for k in 0..<n { after += re[k] * re[k] + im[k] * im[k] }
        let expected = Double(n) * before
        return !(expected > 1e-9 && abs(after - expected) / expected > 1e-6)
    }

    static func fillFFTInput(_ re: UnsafeMutableBufferPointer<Double>, _ im: UnsafeMutableBufferPointer<Double>, rng: inout SplitMix64) {
        for k in 0..<re.count { re[k] = rng.nextDouble(); im[k] = 0 }
    }

    /// Checksum of one FFT of a seeded input (determinism test).
    static func fftChecksum(seed: UInt64) -> Double {
        var re = [Double](repeating: 0, count: fftSize), im = [Double](repeating: 0, count: fftSize)
        var rng = SplitMix64(seed: seed)
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                fillFFTInput(r, i, rng: &rng)
                fft(r, i)
            }
        }
        return zip(re, im).reduce(0) { $0 + $1.0 * 0.5 + $1.1 * 0.25 }
    }

    /// FFTs per second on `threads` threads and the number of calculation errors.
    static func fftRate(duration: Double, threads: Int, stop: StopFlag) async -> (perSecond: Double, mismatches: Int) {
        let total = PerSecondCounter(seconds: 0)
        let errors = PerSecondCounter(seconds: 0)
        let start = DispatchTime.now().uptimeNanoseconds
        await runParallel(threads: threads) { idx in
            let re = UnsafeMutableBufferPointer<Double>.allocate(capacity: fftSize)
            let im = UnsafeMutableBufferPointer<Double>.allocate(capacity: fftSize)
            defer { re.deallocate(); im.deallocate() }
            var rng = SplitMix64(seed: UInt64(idx) &* 31337 &+ 1)
            fillFFTInput(re, im, rng: &rng)
            var c = 0, bad = 0
            while Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < duration && !stop.isSet {
                if !fft(re, im) { bad += 1 }
                c += 1
                if c % 100 == 0 { fillFFTInput(re, im, rng: &rng) }
                else { // keep values bounded: rescale by 1/sqrt(n) so the energy stays comparable
                    let s = 1.0 / Double(fftSize).squareRoot()
                    for k in 0..<fftSize { re[k] *= s; im[k] *= s }
                }
            }
            total.addTotal(c); errors.addTotal(bad)
        }
        let secs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        return (secs > 0 ? Double(total.total) / secs : 0, errors.total)
    }

    // MARK: Compression

    /// 4 MB of text-like data (words, numbers, punctuation), compresses about 3:1 like documents and logs.
    static func compressionSample(size: Int = 4 * 1024 * 1024) -> [UInt8] {
        let words = ["the", "system", "driver", "update", "memory", "disk", "error", "service", "network", "macos", "file",
                     "temperature", "processor", "battery", "report", "version", "device", "user", "time", "status", "and", "of",
                     "to", "in", "is", "for", "with", "on", "ok", "warning", "data", "value", "read", "write", "start", "stop"]
        var rng = SplitMix64(seed: 1987)
        var out = [UInt8](); out.reserveCapacity(size + 64)
        let a = UInt8(ascii: "a")
        while out.count < size {
            let k = rng.next(below: 100)
            if k < 70 { out.append(contentsOf: Array(words[rng.next(below: words.count)].utf8)) }
            else if k < 85 { out.append(contentsOf: Array(String(rng.next(below: 100_000)).utf8)) }
            else { for _ in 0..<3 { out.append(a + UInt8(rng.next(below: 26))) } }
            if rng.next(below: 12) == 0 { out.append(contentsOf: [46, 10]) }
            else if rng.next(below: 8) == 0 { out.append(contentsOf: [44, 32]) }
            else { out.append(32) }
        }
        return Array(out.prefix(size))
    }

    /// zlib-compresses one piece; returns the compressed size (0 on failure). Deterministic.
    static func compress(_ src: UnsafeBufferPointer<UInt8>, into dst: UnsafeMutableBufferPointer<UInt8>) -> Int {
        compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
    }

    /// MB of input compressed per second, all threads together (256 KB pieces so the time is checked often).
    static func compressionRate(duration: Double, threads: Int, stop: StopFlag, sample: [UInt8]) async -> Double {
        let total = PerSecondCounter(seconds: 0)
        let start = DispatchTime.now().uptimeNanoseconds
        let piece = 256 * 1024
        await runParallel(threads: threads) { _ in
            let dst = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: piece + 4096)
            defer { dst.deallocate() }
            var bytes = 0
            sample.withUnsafeBufferPointer { all in
                var off = 0
                while Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < duration && !stop.isSet {
                    let n = min(piece, all.count - off)
                    _ = compress(UnsafeBufferPointer(rebasing: all[off..<(off + n)]), into: dst)
                    bytes += n
                    off += n
                    if off >= all.count { off = 0 }
                }
            }
            total.addTotal(bytes)
        }
        let secs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        return secs > 0 ? Double(total.total) / 1e6 / secs : 0
    }

    /// "Under load it keeps N % of its speed": late all-cores rate ÷ the first 2 s of the all-cores test.
    static func sustainedRatio(early: Double, late: Double) -> Double? {
        guard early > 0, late > 0 else { return nil }
        return min(1.2, late / early)
    }
}

/// Lock-protected counters shared by worker threads.
final class PerSecondCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var buckets: [Int]
    private var sum = 0
    init(seconds: Int) { buckets = Array(repeating: 0, count: seconds) }
    func add(_ v: Int, at elapsed: Double) {
        let s = Int(elapsed)
        lock.lock(); if s >= 0 && s < buckets.count { buckets[s] += v }; lock.unlock()
    }
    func addTotal(_ v: Int) { lock.lock(); sum += v; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return sum }
    var perSecond: [Int] { lock.lock(); defer { lock.unlock() }; return buckets }
}
