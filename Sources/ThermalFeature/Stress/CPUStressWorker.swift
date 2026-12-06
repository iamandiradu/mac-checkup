import Foundation

/// Keeps the optimiser from merging the two lockstep copies of the computation.
@inline(never) @_optimize(none)
func launder<T>(_ v: T) -> T { v }

/// CPU stress engine: one thread per logical core minus the reserved ones. Each thread runs independent
/// floating-point multiply-add chains (NEON through SIMD8<Double>) computed twice in lockstep and compared,
/// plus an integer kernel (primes, integer matrix, SHA-256) 2 s of every 30 s compared with known answers.
/// Every mismatch is counted as an integrity error, the copies are resynchronised and the test continues.
/// Work runs in 100 ms slices; endurance works 80 ms and rests 20 ms of each slice.
final class CPUStressWorker: @unchecked Sendable {
    let threadCount: Int
    let intensity: StressIntensity
    let counters = StressCounters()
    private let stopFlag = StopFlag()
    private let known: Integrity.KnownAnswers
    private let group = DispatchGroup()
    /// Seconds of each 30 s cycle spent in the integer kernel.
    static let integerWindow: Double = 2
    static let integerCycle: Double = 30

    init(threads: Int, intensity: StressIntensity, known: Integrity.KnownAnswers) {
        self.threadCount = max(1, threads)
        self.intensity = intensity
        self.known = known
    }

    func start() {
        for i in 0..<threadCount {
            group.enter()
            let t = Thread { [self] in
                self.run(index: i)
                self.group.leave()
            }
            // NOT .background: macOS confines background QoS to the efficiency cores.
            t.qualityOfService = .userInitiated
            t.name = "maccheckup.stress.cpu.\(i)"
            t.stackSize = 1 << 20
            t.start()
        }
    }

    /// Signals the threads and waits up to `timeout` seconds for them to finish their slice.
    @discardableResult
    func stop(timeout: TimeInterval = 1) -> Bool {
        stopFlag.stop()
        return group.wait(timeout: .now() + timeout) == .success
    }

    var isStopped: Bool { stopFlag.isStopped }

    private func run(index: Int) {
        let split = StressTiming.sliceSplit(intensity: intensity)
        let start = MonoClock.now()
        // Stagger the integer window per thread so not every core switches at once.
        let offset = Double(index % 5) * 0.4
        var fp = FMAState(seed: Double(index + 1))
        while !stopFlag.isStopped {
            let sliceStart = MonoClock.now()
            let sliceEnd = sliceStart + split.work
            let phase = (sliceStart - start + offset).truncatingRemainder(dividingBy: Self.integerCycle)
            var units: UInt64 = 0
            if phase < Self.integerWindow {
                while MonoClock.now() < sliceEnd && !stopFlag.isStopped {
                    counters.addError(Self.integerKernelErrors(known: known))
                    units += 1
                }
            } else {
                while MonoClock.now() < sliceEnd {
                    let errs = fp.block(iterations: 4096)
                    if errs > 0 { counters.addError(errs) }
                    units += 1
                }
            }
            counters.addWork(units)
            if split.rest > 0 && !stopFlag.isStopped { Thread.sleep(forTimeInterval: split.rest) }
        }
    }

    /// Runs the integer kernel once and returns the number of wrong answers (0…3).
    static func integerKernelErrors(known: Integrity.KnownAnswers) -> Int {
        var errors = 0
        if Integrity.primeCount(upTo: launder(Integrity.KnownAnswers.primeLimit)) != known.primes { errors += 1 }
        if Integrity.matrixChecksum(size: launder(Integrity.KnownAnswers.matrixSize), seed: launder(Integrity.KnownAnswers.matrixSeed)) != known.matrix { errors += 1 }
        if Integrity.sha256Chain(rounds: launder(Integrity.KnownAnswers.shaRounds), seed: launder(Integrity.KnownAnswers.shaSeed)) != known.sha { errors += 1 }
        return errors
    }

    /// Runs the CPU workload on the calling thread for `seconds` (unit test: proves zero errors on healthy hardware).
    static func selfCheck(seconds: Double, known: Integrity.KnownAnswers) -> (errors: Int, blocks: Int) {
        var fp = FMAState(seed: 1)
        let end = MonoClock.now() + seconds
        var errors = integerKernelErrors(known: known)
        var blocks = 0
        while MonoClock.now() < end { errors += fp.block(iterations: 4096); blocks += 1 }
        return (errors, blocks)
    }
}

/// Twelve SIMD lanes ×2 of multiply-add chains, computed twice (copy B goes through `launder`).
struct FMAState {
    var a0, a1, a2: SIMD8<Double>
    var b0, b1, b2: SIMD8<Double>
    let m: SIMD8<Double>
    let c: SIMD8<Double>

    init(seed: Double) {
        let base = SIMD8<Double>(1, 2, 3, 4, 5, 6, 7, 8) * 0.001 + seed * 0.01
        a0 = base; a1 = base + 0.1; a2 = base + 0.2
        b0 = a0; b1 = a1; b2 = a2
        m = SIMD8<Double>(repeating: 0.999_999_9)
        c = SIMD8<Double>(repeating: 1.0e-7)
    }

    /// One block: `iterations` multiply-adds on every lane of both copies, then compare. Returns 1 on mismatch.
    mutating func block(iterations: Int) -> Int {
        var x0 = a0, x1 = a1, x2 = a2
        var y0 = launder(b0), y1 = launder(b1), y2 = launder(b2)
        let mm = m, cc = c
        let my = launder(m), cy = launder(c)
        for _ in 0..<iterations {
            x0 = cc.addingProduct(x0, mm); x1 = cc.addingProduct(x1, mm); x2 = cc.addingProduct(x2, mm)
            y0 = cy.addingProduct(y0, my); y1 = cy.addingProduct(y1, my); y2 = cy.addingProduct(y2, my)
        }
        a0 = x0; a1 = x1; a2 = x2
        if x0 != y0 || x1 != y1 || x2 != y2 {
            b0 = x0; b1 = x1; b2 = x2           // resync and continue
            return 1
        }
        b0 = y0; b1 = y1; b2 = y2
        return 0
    }

    /// Test hook: corrupts copy B so the next block must report a mismatch.
    mutating func corrupt() { b1 = b1 + 1 }
}
