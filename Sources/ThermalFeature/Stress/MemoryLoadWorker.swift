import Foundation
import CheckupCore

/// RAM load for the full-system test: writes a pattern over a bounded buffer and reads it back, counting
/// every word that does not match. Sized min(512 MB, 25 % of free + cached memory) and skipped when memory
/// pressure is not normal. Backs off (stops) if the system reports memory pressure during the run.
final class MemoryLoadWorker: @unchecked Sendable {
    let counters = StressCounters()
    let bytes: Int
    private let stopFlag = StopFlag()
    private let finished = DispatchGroup()
    private var pressureSource: DispatchSourceMemoryPressure?

    /// Pure sizing rule; nil = skip (pressure not normal or too little free memory).
    static func plannedBytes(freeBytes: UInt64, cachedBytes: UInt64, pressure: MemoryPressure) -> Int? {
        guard pressure == .normal else { return nil }
        let quarter = (freeBytes + cachedBytes) / 4
        let size = min(UInt64(512 << 20), quarter)
        guard size >= 64 << 20 else { return nil }
        return Int(size / 8 * 8)
    }

    init(bytes: Int) { self.bytes = bytes }

    func start() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        src.setEventHandler { [weak self] in
            self?.counters.addFault("memory pressure")
            self?.stopFlag.stop()
        }
        src.resume()
        pressureSource = src
        finished.enter()
        let t = Thread { [self] in
            self.run()
            self.finished.leave()
        }
        t.qualityOfService = .userInitiated
        t.name = "maccheckup.stress.memory"
        t.start()
    }

    @discardableResult
    func stop(timeout: TimeInterval = 1) -> Bool {
        stopFlag.stop()
        pressureSource?.cancel(); pressureSource = nil
        return finished.wait(timeout: .now() + timeout) == .success
    }

    private func run() {
        let words = bytes / 8
        guard let raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED else {
            counters.addFault("allocation")
            return
        }
        defer { munmap(raw, bytes) }
        let p = raw.bindMemory(to: UInt64.self, capacity: words)
        let chunk = 1 << 20   // words per stop check (8 MB)
        var pass: UInt64 = 1
        while !stopFlag.isStopped {
            var i = 0
            while i < words && !stopFlag.isStopped {
                let end = min(words, i + chunk)
                for w in i..<end { p[w] = Integrity.pattern(index: w, pass: pass) }
                i = end
            }
            i = 0
            var bad = 0
            while i < words && !stopFlag.isStopped {
                let end = min(words, i + chunk)
                bad += Self.verify(p, range: i..<end, pass: pass)
                i = end
            }
            if bad > 0 { counters.addError(bad) }
            counters.addWork(1)
            pass &+= 1
        }
    }

    /// Words in `range` that differ from the pattern of `pass`.
    static func verify(_ p: UnsafeMutablePointer<UInt64>, range: Range<Int>, pass: UInt64) -> Int {
        var bad = 0
        for w in range where p[w] != Integrity.pattern(index: w, pass: pass) { bad += 1 }
        return bad
    }
}
