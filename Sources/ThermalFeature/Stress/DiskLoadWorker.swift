import Foundation
import CheckupCore

/// Disk load for the full-system test, designed for power draw, not wear: one 256 MB work file written once
/// in the app's cache folder, then uncached random 1 MB reads (F_NOCACHE) whose block headers are verified,
/// plus a rare 4 MB rewrite capped per session. Free space is checked first; any fault is surfaced once.
/// A leftover work file from a crashed session is deleted at the next launch.
final class DiskLoadWorker: @unchecked Sendable {
    static let fileSize = 256 << 20
    static let blockSize = 1 << 20
    static let rewriteSize = 4 << 20
    /// At most this many bytes are rewritten in one session.
    static let sessionWriteCap = 256 << 20
    static let rewriteEvery: Double = 15
    /// Free space that must remain after the work file is created.
    static let minimumFreeAfter: Int64 = 2 << 30

    let counters = StressCounters()
    private let stopFlag = StopFlag()
    private let finished = DispatchGroup()
    private let lock = NSLock()
    private var _bytesRead: UInt64 = 0

    static var workFile: URL { AppPaths.cache.appendingPathComponent("stress-disk-work.bin") }

    var bytesRead: UInt64 { lock.lock(); defer { lock.unlock() }; return _bytesRead }

    /// Pure: enough free space for the work file?
    static func hasRoom(availableBytes: Int64?) -> Bool {
        guard let a = availableBytes else { return false }
        return a - Int64(fileSize) >= minimumFreeAfter
    }

    static func availableBytes(at url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let i = v?.volumeAvailableCapacityForImportantUsage, i > 0 { return i }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }

    /// Deletes a work file left by a crashed session (called at launch and after each run).
    static func cleanupLeftovers() {
        try? FileManager.default.removeItem(at: workFile)
    }

    func start() {
        finished.enter()
        let t = Thread { [self] in
            self.run()
            Self.cleanupLeftovers()
            self.finished.leave()
        }
        t.qualityOfService = .utility
        t.name = "maccheckup.stress.disk"
        t.start()
    }

    @discardableResult
    func stop(timeout: TimeInterval = 1.5) -> Bool {
        stopFlag.stop()
        return finished.wait(timeout: .now() + timeout) == .success
    }

    /// Header word written at the start of every 1 MB block.
    static func header(block: Int, generation: UInt64) -> UInt64 {
        Integrity.pattern(index: block, pass: 0xD15C &+ generation)
    }

    private func run() {
        let url = Self.workFile
        guard Self.hasRoom(availableBytes: Self.availableBytes(at: url.deletingLastPathComponent())) else {
            counters.addFault("space"); return
        }
        let fd = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { counters.addFault("open"); return }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let blocks = Self.fileSize / Self.blockSize
        var generations = [UInt64](repeating: 0, count: blocks)
        var buf: UnsafeMutableRawPointer?
        guard posix_memalign(&buf, 16384, Self.rewriteSize) == 0, let mem = buf else { counters.addFault("memory"); return }
        defer { free(mem) }

        // Write the file once.
        for b in 0..<blocks {
            if stopFlag.isStopped { return }
            fill(mem, block: b, generation: 0)
            if pwrite(fd, mem, Self.blockSize, off_t(b * Self.blockSize)) != Self.blockSize { counters.addFault("write"); return }
        }
        var written = 0
        var lastRewrite = MonoClock.now()
        var rng = SystemRandomNumberGenerator()
        while !stopFlag.isStopped {
            let b = Int.random(in: 0..<blocks, using: &rng)
            let n = pread(fd, mem, Self.blockSize, off_t(b * Self.blockSize))
            if n != Self.blockSize { counters.addFault("read"); return }
            if mem.load(as: UInt64.self) != Self.header(block: b, generation: generations[b]) { counters.addError(1) }
            lock.lock(); _bytesRead &+= UInt64(n); lock.unlock()
            counters.addWork(1)
            if MonoClock.now() - lastRewrite >= Self.rewriteEvery && written + Self.rewriteSize <= Self.sessionWriteCap {
                lastRewrite = MonoClock.now()
                let first = Int.random(in: 0...(blocks - Self.rewriteSize / Self.blockSize), using: &rng)
                for k in 0..<(Self.rewriteSize / Self.blockSize) {
                    generations[first + k] &+= 1
                    fill(mem.advanced(by: k * Self.blockSize), block: first + k, generation: generations[first + k])
                }
                if pwrite(fd, mem, Self.rewriteSize, off_t(first * Self.blockSize)) != Self.rewriteSize { counters.addFault("write"); return }
                written += Self.rewriteSize
            }
        }
    }

    private func fill(_ p: UnsafeMutableRawPointer, block: Int, generation: UInt64) {
        let words = p.bindMemory(to: UInt64.self, capacity: Self.blockSize / 8)
        words[0] = Self.header(block: block, generation: generation)
        for w in 1..<(Self.blockSize / 8) { words[w] = UInt64(truncatingIfNeeded: w) &* 0x9E3779B97F4A7C15 }
    }
}
