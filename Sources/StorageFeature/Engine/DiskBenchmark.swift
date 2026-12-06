import Foundation
import CheckupCore

/// Pure statistics used by the benchmark and drive tests (unit-tested).
public enum BenchStats {
    /// Nearest-rank percentile of `values` (0…100). nil for an empty list.
    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let rank = Int((p / 100 * Double(s.count)).rounded(.up))
        return s[min(s.count - 1, max(0, rank - 1))]
    }
    public static func iops(ops: Int, seconds: Double) -> Double { seconds > 0 ? Double(ops) / seconds : 0 }
    public static func mbps(bytes: Double, seconds: Double) -> Double { seconds > 0 ? bytes / 1_048_576 / seconds : 0 }
    /// Average of passes, skipping the first (SLC cache warm-up) when there are more than one.
    public static func passAverage(_ passes: [Double]) -> Double? {
        guard !passes.isEmpty else { return nil }
        let use = passes.count > 1 ? Array(passes.dropFirst()) : passes
        return use.reduce(0, +) / Double(use.count)
    }
    /// Average without the worst `drop` share (access time: worst 2 % dropped).
    public static func trimmedMean(_ values: [Double], drop: Double = 0.02) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let keep = max(1, Int(Double(s.count) * (1 - drop)))
        return s.prefix(keep).reduce(0, +) / Double(keep)
    }
}

public struct LatencyStats: Codable, Equatable, Sendable {
    public var p50: Double, p95: Double, p99: Double, min: Double, avg: Double, max: Double   // µs
    public static func from(micros: [Double]) -> LatencyStats? {
        guard !micros.isEmpty, let p50 = BenchStats.percentile(micros, 50), let p95 = BenchStats.percentile(micros, 95),
              let p99 = BenchStats.percentile(micros, 99) else { return nil }
        return LatencyStats(p50: p50, p95: p95, p99: p99, min: micros.min() ?? 0, avg: micros.reduce(0, +) / Double(micros.count), max: micros.max() ?? 0)
    }
}

public struct BenchResult: Codable, Equatable, Identifiable, Sendable {
    public enum Mode: String, Codable, Sendable { case quick, full }
    public var id = UUID()
    public var date = Date()
    public var diskKey: String
    public var diskTitle: String
    public var kind: String           // DiskKind raw value
    public var mode: Mode
    public var seqReadMBps: Double?
    public var seqWriteMBps: Double?
    public var rndReadMBps: Double?
    public var rndWriteMBps: Double?
    public var rndReadIOPS: Double?
    public var rndWriteIOPS: Double?
    public var qd8ReadMBps: Double?
    public var q32ReadIOPS: Double?
    public var q32WriteIOPS: Double?
    public var latency: LatencyStats?
    public var writePasses: [Double] = []
    public var readPasses: [Double] = []
    public var reducedBecauseSlow = false
}

public enum BenchStage: String, CaseIterable, Sendable {
    case prepare, write, read, random, latency, queue, done
    var title: String {
        switch self {
        case .prepare: return L.s("storage.bench.stage.prepare", "Preparing")
        case .write: return L.s("storage.bench.stage.write", "Write")
        case .read: return L.s("storage.bench.stage.read", "Read")
        case .random: return L.s("storage.bench.stage.random", "Random 4K")
        case .latency: return L.s("storage.bench.stage.latency", "Latency")
        case .queue: return L.s("storage.bench.stage.queue", "Queue depth")
        case .done: return L.s("storage.bench.stage.done", "Done")
        }
    }
}

/// Reference "typical ranges" per drive class (MB/s sequential read, write). Pure table.
public enum BenchReference {
    public static func range(kind: DiskKind) -> (read: ClosedRange<Double>, write: ClosedRange<Double>) {
        switch kind {
        case .appleInternal: return (2000...7500, 1500...7000)
        case .internalSSD, .externalNVMe: return (700...3200, 600...3000)
        case .externalSSD: return (300...1050, 250...1000)
        case .hdd: return (80...260, 80...250)
        case .sdCard: return (20...300, 10...260)
        case .usbStick: return (20...450, 5...400)
        case .unknown: return (20...3000, 10...3000)
        }
    }
    /// Pure: where a value sits in its class range, 0…100.
    public static func percentile(_ v: Double, in r: ClosedRange<Double>) -> Int {
        Int((min(1, max(0, (v - r.lowerBound) / (r.upperBound - r.lowerBound))) * 100).rounded())
    }
}

/// Sequential, 4K random, queue-depth and latency tests on a temp file of the chosen volume.
@MainActor
public final class DiskBenchmark: ObservableObject {
    public static let shared = DiskBenchmark()

    public enum State: Equatable {
        case idle
        case running(stage: BenchStage, readMBps: Double, writeMBps: Double)
        case finished(BenchResult)
        case failed(String)
        case stopped
    }

    @Published public private(set) var state: State = .idle
    /// (MB transferred, MB/s) samples for the live chart.
    @Published public private(set) var chartRead: [Double] = []
    @Published public private(set) var chartWrite: [Double] = []
    @Published public private(set) var warnings: [String] = []
    public var isRunning: Bool { if case .running = state { return true }; return false }

    private var flag = StopFlag()
    private let keepAwake = KeepAwake(reason: "Mac Checkup disk benchmark")
    public nonisolated static let folderName = ".MacCheckupBench"
    public nonisolated static let watchdogLimit: TimeInterval = 300

    /// Test folder on the volume of `mountPoint` (hidden folder at the root, or the user's temp folder on the boot volume).
    public nonisolated static func testFolder(mountPoint: String) -> URL? {
        let fm = FileManager.default
        if mountPoint == "/" || mountPoint == "/System/Volumes/Data" {
            return fm.temporaryDirectory.appendingPathComponent("MacCheckupBench", isDirectory: true)
        }
        let url = URL(fileURLWithPath: mountPoint).appendingPathComponent(folderName, isDirectory: true)
        if fm.isWritableFile(atPath: mountPoint) { return url }
        return nil
    }

    /// Pure pre-check: never on a volume with less than 10 % or 5 GB free, and enough room for the file plus a reserve.
    public nonisolated static func preCheck(freeBytes: UInt64, totalBytes: UInt64, fileBytes: UInt64) -> Bool {
        guard totalBytes > 0 else { return false }
        let free = Double(freeBytes), total = Double(totalBytes)
        if free < total * 0.10 || free < 5e9 { return false }
        let reserve = max(total * 0.02, 1e9)
        return free >= Double(fileBytes) + reserve
    }

    /// Removes test files left by a crash or a stop (older than one hour), also on the boot volume.
    public nonisolated static func cleanLeftovers(mountPoints: [String]) {
        let fm = FileManager.default
        for mp in mountPoints + ["/"] {
            guard let dir = testFolder(mountPoint: mp), let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for f in items where f.lastPathComponent.hasPrefix("mcbench-") || f.lastPathComponent.hasPrefix("mctest-") {
                let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if Date().timeIntervalSince(d) > 3600 { try? fm.removeItem(at: f) }
            }
        }
    }

    public func start(disk: PhysicalDisk, volume: VolumeInfo, mode: BenchResult.Mode) {
        guard !isRunning, let mp = volume.mountPoint, let folder = Self.testFolder(mountPoint: mp) else {
            state = .failed(L.s("storage.bench.not-writable", "This volume cannot be written to. Choose another volume."))
            return
        }
        let fileBytes: UInt64 = mode == .full ? 512 << 20 : 128 << 20
        guard Self.preCheck(freeBytes: volume.freeBytes ?? 0, totalBytes: volume.sizeBytes, fileBytes: fileBytes) else {
            state = .failed(L.s("storage.bench.no-space", "Not enough free space. The benchmark needs at least 10 % and 5 GB free on the volume."))
            return
        }
        flag = StopFlag()
        warnings = []; chartRead = []; chartWrite = []
        state = .running(stage: .prepare, readMBps: 0, writeMBps: 0)
        AppRouter.shared.setTestRunning(true, on: .storage)
        SensorHub.shared.beginBoost()
        keepAwake.begin()
        let f = flag
        let base = BenchResult(diskKey: disk.historyKey, diskTitle: disk.title, kind: disk.kind.rawValue, mode: mode)
        Task.detached(priority: .userInitiated) {
            let outcome = BenchEngine.run(folder: folder, fileBytes: Int(fileBytes), mode: mode, base: base, flag: f)
            await MainActor.run { DiskBenchmark.shared.finish(outcome) }
        }
    }

    public func stop() { flag.stop() }

    func update(stage: BenchStage, read: Double?, write: Double?) {
        guard case .running(_, let r, let w) = state else { return }
        state = .running(stage: stage, readMBps: read ?? r, writeMBps: write ?? w)
        if let read { chartRead.append(read) }
        if let write { chartWrite.append(write) }
    }

    func warn(_ s: String) { if !warnings.contains(s) { warnings.append(s) } }

    func finish(_ outcome: Result<BenchResult, BenchEngine.Failure>) {
        AppRouter.shared.setTestRunning(false, on: .storage)
        SensorHub.shared.endBoost()
        keepAwake.end()
        switch outcome {
        case .success(let r):
            if r.reducedBecauseSlow { warn(L.s("storage.bench.slow-write", "Writing to this drive is very slow, so a shorter test was run. Common causes: a cheap USB stick, a nearly full drive, or a USB 2 port.")) }
            if let lat = r.latency, let seq = r.seqReadMBps, seq > 400, lat.p50 > 2000 {
                warn(L.s("storage.bench.cache", "The speed looks like an SSD but the response time like a hard disk: a cache in the USB bridge or enclosure is likely inflating the speed."))
            }
            BenchmarkHistory.add(r)
            state = .finished(r)
        case .failure(.stopped): state = .stopped
        case .failure(.io(let msg)): state = .failed(L.s("storage.bench.io-failed", "The test file could not be written or read: {0}", msg))
        case .failure(.watchdog): state = .failed(L.s("storage.bench.watchdog", "The benchmark took longer than 5 minutes and was stopped. The drive may be very slow or busy."))
        }
        StorageStore.shared.unfreeze()
    }
}

/// The actual I/O (background thread). Every temp file is removed on exit.
enum BenchEngine {
    enum Failure: Error, Equatable { case stopped, io(String), watchdog }

    static func run(folder: URL, fileBytes: Int, mode: BenchResult.Mode, base: BenchResult, flag: StopFlag) -> Result<BenchResult, Failure> {
        let fm = FileManager.default
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return .failure(.io(error.localizedDescription)) }
        fm.createFile(atPath: folder.appendingPathComponent(".metadata_never_index").path, contents: nil)
        let file = folder.appendingPathComponent("mcbench-\(UUID().uuidString).bin")
        defer { try? fm.removeItem(at: file) }
        let started = Date()
        var r = base
        let chunk = 8 << 20
        guard let buf = UnsafeMutableRawPointer.allocateAligned(chunk) else { return .failure(.io("memory")) }
        defer { buf.deallocate() }
        arc4random_buf(buf, chunk)
        let fd = open(file.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return .failure(.io(String(cString: strerror(errno)))) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        func elapsedOK() throws { if flag.isStopped { throw Failure.stopped }; if Date().timeIntervalSince(started) > DiskBenchmark.watchdogLimit { throw Failure.watchdog } }
        func ui(_ stage: BenchStage, _ read: Double?, _ write: Double?) {
            DispatchQueue.main.async { DiskBenchmark.shared.update(stage: stage, read: read, write: write) }
        }

        do {
            // Slow-write calibration: 32 MB first.
            var size = fileBytes
            var passes = mode == .full ? 3 : 1
            let t0 = Date()
            for i in 0..<4 { guard pwrite(fd, buf, chunk, off_t(i * chunk)) == chunk else { throw Failure.io(String(cString: strerror(errno))) } }
            _ = fcntl(fd, F_FULLFSYNC)
            let calib = BenchStats.mbps(bytes: Double(4 * chunk), seconds: Date().timeIntervalSince(t0))
            if calib < 20 { size = 64 << 20; passes = 1; r.reducedBecauseSlow = true }

            // Sequential write
            for _ in 0..<passes {
                let t = Date()
                var off = 0
                var lastUI = Date()
                while off < size {
                    try elapsedOK()
                    guard pwrite(fd, buf, chunk, off_t(off)) == chunk else { throw Failure.io(String(cString: strerror(errno))) }
                    off += chunk
                    if Date().timeIntervalSince(lastUI) > 0.25 { lastUI = Date(); ui(.write, nil, BenchStats.mbps(bytes: Double(off), seconds: Date().timeIntervalSince(t))) }
                }
                _ = fcntl(fd, F_FULLFSYNC)
                let v = BenchStats.mbps(bytes: Double(size), seconds: Date().timeIntervalSince(t))
                r.writePasses.append(v); ui(.write, nil, v)
            }
            r.seqWriteMBps = BenchStats.passAverage(r.writePasses)
            // Sequential read
            for _ in 0..<passes {
                let t = Date()
                var off = 0
                var lastUI = Date()
                while off < size {
                    try elapsedOK()
                    guard pread(fd, buf, chunk, off_t(off)) > 0 else { throw Failure.io(String(cString: strerror(errno))) }
                    off += chunk
                    if Date().timeIntervalSince(lastUI) > 0.25 { lastUI = Date(); ui(.read, BenchStats.mbps(bytes: Double(off), seconds: Date().timeIntervalSince(t)), nil) }
                }
                let v = BenchStats.mbps(bytes: Double(size), seconds: Date().timeIntervalSince(t))
                r.readPasses.append(v); ui(.read, v, nil)
            }
            r.seqReadMBps = BenchStats.passAverage(r.readPasses)

            // 4K random on the first min(size, 256 MB)
            let span = min(size, 256 << 20) / 4096
            let readOps = mode == .full ? 2000 : 500, writeOps = mode == .full ? 500 : 150
            var t = Date()
            for _ in 0..<readOps {
                try elapsedOK()
                guard pread(fd, buf, 4096, off_t(Int.random(in: 0..<span) * 4096)) == 4096 else { throw Failure.io("read") }
            }
            var secs = Date().timeIntervalSince(t)
            r.rndReadIOPS = BenchStats.iops(ops: readOps, seconds: secs)
            r.rndReadMBps = BenchStats.mbps(bytes: Double(readOps * 4096), seconds: secs)
            ui(.random, r.rndReadMBps, nil)
            t = Date()
            for _ in 0..<writeOps {
                try elapsedOK()
                guard pwrite(fd, buf, 4096, off_t(Int.random(in: 0..<span) * 4096)) == 4096 else { throw Failure.io("write") }
                _ = fcntl(fd, F_BARRIERFSYNC)
            }
            secs = Date().timeIntervalSince(t)
            r.rndWriteIOPS = BenchStats.iops(ops: writeOps, seconds: secs)
            r.rndWriteMBps = BenchStats.mbps(bytes: Double(writeOps * 4096), seconds: secs)
            ui(.random, nil, r.rndWriteMBps)

            // Latency (QD1 4K reads)
            var micros: [Double] = []
            for _ in 0..<(mode == .full ? 1000 : 300) {
                try elapsedOK()
                let a = DispatchTime.now().uptimeNanoseconds
                guard pread(fd, buf, 4096, off_t(Int.random(in: 0..<span) * 4096)) == 4096 else { throw Failure.io("read") }
                micros.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1000)
            }
            r.latency = LatencyStats.from(micros: micros)
            ui(.latency, nil, nil)

            if mode == .full {
                // Sequential Q8: 8 threads, each its own region, 1 MB blocks
                let region = size / 8
                t = Date()
                let ok = concurrent(8) { i in
                    guard let b = UnsafeMutableRawPointer.allocateAligned(1 << 20) else { return false }
                    defer { b.deallocate() }
                    var off = i * region
                    while off < (i + 1) * region { if flag.isStopped || pread(fd, b, 1 << 20, off_t(off)) <= 0 { return false }; off += 1 << 20 }
                    return true
                }
                try elapsedOK()
                if ok { r.qd8ReadMBps = BenchStats.mbps(bytes: Double(region * 8), seconds: Date().timeIntervalSince(t)); ui(.queue, r.qd8ReadMBps, nil) }
                // 4K Q32 read / write
                let per = 125
                t = Date()
                _ = concurrent(32) { _ in
                    guard let b = UnsafeMutableRawPointer.allocateAligned(4096) else { return false }
                    defer { b.deallocate() }
                    for _ in 0..<per where !flag.isStopped { _ = pread(fd, b, 4096, off_t(Int.random(in: 0..<span) * 4096)) }
                    return true
                }
                r.q32ReadIOPS = BenchStats.iops(ops: per * 32, seconds: Date().timeIntervalSince(t))
                try elapsedOK()
                t = Date()
                _ = concurrent(32) { _ in
                    guard let b = UnsafeMutableRawPointer.allocateAligned(4096) else { return false }
                    defer { b.deallocate() }
                    arc4random_buf(b, 4096)
                    for _ in 0..<(per / 2) where !flag.isStopped { _ = pwrite(fd, b, 4096, off_t(Int.random(in: 0..<span) * 4096)) }
                    return true
                }
                _ = fcntl(fd, F_FULLFSYNC)
                r.q32WriteIOPS = BenchStats.iops(ops: per / 2 * 32, seconds: Date().timeIntervalSince(t))
                try elapsedOK()
            }
            r.date = Date()
            return .success(r)
        } catch let f as Failure {
            return .failure(f)
        } catch {
            return .failure(.io(error.localizedDescription))
        }
    }

    static func concurrent(_ n: Int, _ body: @escaping @Sendable (Int) -> Bool) -> Bool {
        let results = UnsafeMutablePointer<Bool>.allocate(capacity: n)
        defer { results.deallocate() }
        results.initialize(repeating: false, count: n)
        DispatchQueue.concurrentPerform(iterations: n) { i in results[i] = body(i) }
        return (0..<n).allSatisfy { results[$0] }
    }
}
