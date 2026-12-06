import Foundation
import CheckupCore

public enum ScanTarget: Equatable, Sendable {
    /// Raw read of the whole device /dev/rdiskN (root helper).
    case device(bsdName: String)
    /// Unprivileged read of every readable file on a mounted volume.
    case volumeFiles(URL)
}

/// Response-time class of one block (SMD Win bins: <10, 10–30, 30–120, 120–500, >500 ms, read error).
public enum BlockSpeed: Int, CaseIterable, Codable, Sendable {
    case fast, ok, moderate, slow, verySlow, failed
    public var label: String {
        switch self {
        case .fast: return "< 10 ms"
        case .ok: return "10–30 ms"
        case .moderate: return "30–120 ms"
        case .slow: return "120–500 ms"
        case .verySlow: return "> 500 ms"
        case .failed: return L.s("storage.scan.read-error", "Read error")
        }
    }
}

public struct ScanProblem: Identifiable, Equatable, Sendable {
    public var id: String { "\(start)-\(item ?? "")" }
    /// First and last block index (device) or byte offset order (files).
    public var start: Int
    public var end: Int
    public var worst: BlockSpeed
    /// File path (file scan) — shown with the home folder abbreviated.
    public var item: String?
}

public struct ScanProgress: Equatable, Sendable {
    public var fraction: Double = 0
    public var mbps: Double = 0
    public var bytesDone: Double = 0
    public var bytesTotal: Double = 0
    public var blocksDone = 0
    public var histogram = [Int](repeating: 0, count: BlockSpeed.allCases.count)
    public var currentItem: String?
    public var pausedHot: Double?
    public var elapsed: TimeInterval = 0
    public var skippedFiles = 0
    public var slowBlocks: Int { histogram[BlockSpeed.slow.rawValue] + histogram[BlockSpeed.verySlow.rawValue] }
    public var errors: Int { histogram[BlockSpeed.failed.rawValue] }
}

public struct ScanResult: Equatable, Sendable {
    public enum Mode: String, Sendable { case device, files }
    public var mode: Mode
    public var diskID: String
    public var title: String
    public var progress: ScanProgress
    public var problems: [ScanProblem]
    /// Block classes in scan order, downsampled for the map (worst class per cell).
    public var map: [BlockSpeed]
    /// MB/s along the drive.
    public var curve: [Double]
    public var stoppedReason: String?
    public var completed: Bool
}

public enum ScanState: Equatable, Sendable {
    case idle
    case running(ScanProgress)
    case finished(ScanResult)
    case stopped(ScanResult?)
    case failed(String)
}

/// Read test of a whole device or of a volume's files. Read-only in both modes.
@MainActor
public final class SurfaceScan: ObservableObject {
    public static let shared = SurfaceScan()

    @Published public private(set) var state: ScanState = .idle
    @Published public private(set) var diskID: String?
    /// Live map and curve while running.
    @Published public private(set) var liveMap: [BlockSpeed] = []
    @Published public private(set) var liveCurve: [Double] = []

    public var isRunning: Bool { if case .running = state { return true }; return false }

    private var stopFlag = StopFlag()
    private var task: Task<Void, Never>?
    private var classes: [BlockSpeed] = []
    private var speeds: [Double] = []
    private var problems: [ScanProblem] = []
    private var progress = ScanProgress()
    private var startTime = Date()
    private var lastProgress = Date()
    private var watchdog: ScanWatchdog?
    private var stopReason: String?
    private var mode: ScanResult.Mode = .files
    private var title = ""
    private let keepAwake = KeepAwake(reason: "Mac Checkup surface scan")

    public static let mapCells = 2400

    /// Pure classification of one block's read time.
    public nonisolated static func classify(blockMillis: Double) -> BlockSpeed {
        guard blockMillis.isFinite, blockMillis >= 0 else { return .failed }
        switch blockMillis {
        case ..<10: return .fast
        case ..<30: return .ok
        case ..<120: return .moderate
        case ..<500: return .slow
        default: return .verySlow
        }
    }

    /// Pure: worst class per cell when downsampling to `cells`.
    public nonisolated static func downsample(_ c: [BlockSpeed], cells: Int) -> [BlockSpeed] {
        guard c.count > cells, cells > 0 else { return c }
        return (0..<cells).map { i in
            let a = i * c.count / cells, b = max(a + 1, (i + 1) * c.count / cells)
            return c[a..<b].max { $0.rawValue < $1.rawValue } ?? .fast
        }
    }

    /// Pure: merges neighbouring slow / failed blocks into zones (gap of up to 2 blocks).
    public nonisolated static func zones(_ c: [(index: Int, speed: BlockSpeed)]) -> [ScanProblem] {
        var out: [ScanProblem] = []
        for (i, s) in c where s.rawValue >= BlockSpeed.slow.rawValue {
            if var last = out.last, i - last.end <= 3 {
                last.end = i; if s.rawValue > last.worst.rawValue { last.worst = s }
                out[out.count - 1] = last
            } else {
                out.append(ScanProblem(start: i, end: i, worst: s))
            }
        }
        return out
    }

    public func start(target: ScanTarget, diskID: String) {
        guard !isRunning else { return }
        reset()
        self.diskID = diskID
        let disk = StorageStore.shared.disk(diskID)
        watchdog = ScanWatchdog(baseline: disk?.smart, isRotational: disk?.isRotational ?? false)
        startTime = Date(); lastProgress = Date()
        state = .running(progress)
        AppRouter.shared.setTestRunning(true, on: .storage)
        SensorHub.shared.beginBoost()
        keepAwake.begin()
        ActivityMonitor.shared.retain()
        let flag = stopFlag
        switch target {
        case .volumeFiles(let url):
            mode = .files
            title = url.path
            let total = Double(disk.flatMap { StorageStore.mainVolume(of: $0) }?.usedBytes ?? 0)
            progress.bytesTotal = total
            task = Task.detached(priority: .utility) { await FileScanEngine.run(root: url, flag: flag) }
        case .device(let bsd):
            mode = .device
            title = "/dev/r" + bsd
            let chunkMiB = disk.map(DeviceScanEngine.chunkMiB(for:)) ?? 4
            task = Task { await DeviceScanEngine.run(bsd: bsd, startBlock: 0, chunkMiB: chunkMiB, flag: flag) }
        }
        Task { await watchLoop() }
    }

    public func stop() {
        guard isRunning else { return }
        stopReason = stopReason ?? L.s("storage.scan.stopped-user", "Scan stopped by user")
        stopFlag.stop()
    }

    private func reset() {
        stopFlag = StopFlag()
        classes = []; speeds = []; problems = []; progress = ScanProgress(); stopReason = nil
        liveMap = []; liveCurve = []
    }

    // Called by the engines (main actor)
    func setTotal(bytes: Double) { progress.bytesTotal = bytes }

    func record(blockMillis: Double, bytes: Int, item: String?, error: Bool) {
        let cls = error ? BlockSpeed.failed : Self.classify(blockMillis: blockMillis)
        classes.append(cls)
        progress.histogram[cls.rawValue] += 1
        progress.blocksDone += 1
        progress.bytesDone += Double(bytes)
        if !error, blockMillis > 0 { speeds.append(Double(bytes) / 1_048_576 / (blockMillis / 1000)) }
        if cls.rawValue >= BlockSpeed.slow.rawValue {
            if let last = problems.last, item == nil, classes.count - 1 - last.end <= 3 {
                problems[problems.count - 1].end = classes.count - 1
                if cls.rawValue > last.worst.rawValue { problems[problems.count - 1].worst = cls }
            } else if problems.count < 500 {
                problems.append(ScanProblem(start: classes.count - 1, end: classes.count - 1, worst: cls, item: item))
            }
        }
        progress.currentItem = item
        lastProgress = Date()
    }

    func skipped() { progress.skippedFiles += 1 }

    /// Applies a batch of engine events and publishes once (keeps main-actor hops to a few per second).
    func ingest(_ events: [ScanEvent]) {
        for e in events {
            switch e {
            case .block(let ms, let bytes, let item, let error): record(blockMillis: ms, bytes: bytes, item: item, error: error)
            case .skipped: skipped()
            }
        }
        publish()
    }

    func publish() {
        progress.elapsed = Date().timeIntervalSince(startTime)
        if progress.bytesTotal > 0 { progress.fraction = min(1, progress.bytesDone / progress.bytesTotal) }
        progress.mbps = speeds.suffix(20).reduce(0, +) / Double(max(1, min(20, speeds.count)))
        if isRunning { state = .running(progress) }
        liveMap = Self.downsample(classes, cells: Self.mapCells)
        liveCurve = Self.curve(speeds, points: 300)
    }

    nonisolated static func curve(_ s: [Double], points: Int) -> [Double] {
        guard s.count > points else { return s }
        return (0..<points).map { i in
            let a = i * s.count / points, b = max(a + 1, (i + 1) * s.count / points)
            return s[a..<b].reduce(0, +) / Double(b - a)
        }
    }

    func finish(error: String? = nil) {
        task = nil
        AppRouter.shared.setTestRunning(false, on: .storage)
        SensorHub.shared.endBoost()
        keepAwake.end()
        ActivityMonitor.shared.release()
        publish()
        if let error, progress.blocksDone == 0 {
            state = stopFlag.isStopped ? .stopped(nil) : .failed(error)
            StorageStore.shared.unfreeze()
            return
        }
        let completed = !stopFlag.isStopped
        let r = ScanResult(mode: mode, diskID: diskID ?? "", title: title, progress: progress, problems: problems,
                           map: Self.downsample(classes, cells: Self.mapCells), curve: Self.curve(speeds, points: 300),
                           stoppedReason: completed ? nil : stopReason, completed: completed)
        state = completed ? .finished(r) : .stopped(r)
        if let id = diskID, progress.blocksDone > 0 {
            StorageStore.shared.recordScan(diskID: id, badBlocks: progress.errors)
            TestResultStore.shared.save(TestRecord(kind: "surface-scan", durationSeconds: progress.elapsed, passed: progress.errors == 0,
                                                   integrityErrors: progress.errors,
                                                   note: "\(mode.rawValue) \(id) \(completed ? "complete" : "partial") slow=\(progress.slowBlocks)"))
            if completed {
                NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: progress.errors > 0 ? .critical : .ok,
                    title: L.s("storage.scan.done.title", "Surface scan finished"),
                    body: progress.errors > 0 ? L.s("storage.scan.done.bad", "{0} unreadable blocks found.", progress.errors)
                                              : L.s("storage.scan.done.ok", "No unreadable blocks found."), page: .storage))
            }
        }
        StorageStore.shared.unfreeze()
    }

    /// Re-reads SMART every minute; pauses when hot, stops when the drive starts failing or the scan stalls.
    private func watchLoop() async {
        var lastCheck = Date()
        while isRunning {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard isRunning else { break }
            if ScanWatchdog.isStalled(lastProgress: lastProgress, now: Date(), paused: stopFlag.isPaused) {
                stopReason = L.s("storage.scan.stalled", "The drive stopped answering for two minutes. The scan was stopped.")
                stopFlag.stop(); break
            }
            if Date().timeIntervalSince(lastCheck) >= ScanWatchdog.interval, let id = diskID, var wd = watchdog {
                lastCheck = Date()
                let disk = StorageStore.shared.disk(id)
                let current = disk?.smart
                let usb = disk?.busProtocol.lowercased().contains("usb") ?? false
                // Fresh reading from the disk's own source; nil (no SMART) keeps the watchdog on temperature only.
                let smart = await Task.detached(priority: .utility) { () -> SmartData? in
                    SmartReader.readFresh(bsd: id, current: current, usb: usb)
                }.value
                let temp = (disk?.kind == .appleInternal ? SensorHub.shared.latest?.ssdTemp : nil) ?? smart?.temperatureC
                switch wd.evaluate(smart: smart, temperature: temp) {
                case .proceed: break
                case .pause(let t): progress.pausedHot = t; stopFlag.pause()
                case .resume: progress.pausedHot = nil; stopFlag.resume()
                case .stop(let reason):
                    stopReason = Self.text(reason)
                    stopFlag.stop()
                }
                watchdog = wd
            }
        }
    }

    static func text(_ r: ScanWatchdog.Reason) -> String {
        switch r {
        case .mediaErrorsGrew(let n): return L.s("storage.scan.stop-media", "{0} new read errors during the scan. Stopped: copy your data off this drive first.", n)
        case .reallocatedGrew(let n): return L.s("storage.scan.stop-realloc", "{0} sectors were replaced during the scan. Stopped: copy your data off this drive first.", n)
        case .spareDropped: return L.s("storage.scan.stop-spare", "Spare blocks dropped during the scan. Stopped: copy your data off this drive first.")
        case .criticalWarning: return L.s("storage.scan.stop-cw", "The drive raised a critical warning. Stopped: copy your data off this drive first.")
        case .stalled: return L.s("storage.scan.stalled", "The drive stopped answering for two minutes. The scan was stopped.")
        }
    }
}

/// Thread-safe stop / pause flag shared with the engines.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var paused = false
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    func pause() { lock.lock(); paused = true; lock.unlock() }
    func resume() { lock.lock(); paused = false; lock.unlock() }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return paused }
    /// Blocks while paused; returns false when stopped.
    func waitWhilePaused() -> Bool {
        while isPaused && !isStopped { Thread.sleep(forTimeInterval: 0.5) }
        return !isStopped
    }
}

/// One engine observation, batched before it reaches the main actor.
enum ScanEvent: Sendable {
    case block(ms: Double, bytes: Int, item: String?, error: Bool)
    case skipped
}

/// Collects engine events on the background thread and hands them to the main actor in batches.
final class ScanEventBatch {
    private var events: [ScanEvent] = []
    private var last = Date()
    func add(_ e: ScanEvent) { events.append(e) }
    /// Sends the batch when 0.25 s passed or many events piled up (or always when `force`).
    func flushIfDue(force: Bool = false) async {
        guard !events.isEmpty, force || events.count >= 5000 || Date().timeIntervalSince(last) >= 0.25 else { return }
        let batch = events
        events.removeAll(keepingCapacity: true)
        last = Date()
        await MainActor.run { SurfaceScan.shared.ingest(batch) }
    }
}

/// Unprivileged: reads every readable file of a volume uncached, in 4 MiB blocks, timing each block.
enum FileScanEngine {
    static let block = 4 * 1024 * 1024

    static func run(root: URL, flag: StopFlag) async {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .volumeIdentifierKey, .fileSizeKey]
        let rootVol = try? root.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            await MainActor.run { SurfaceScan.shared.finish(error: L.s("storage.scan.cannot-open", "The volume could not be opened.")) }
            return
        }
        guard let buf = UnsafeMutableRawPointer.allocateAligned(block) else { return }
        defer { buf.deallocate() }
        let batch = ScanEventBatch()
        while let url = en.nextObject() as? URL {
            if flag.isStopped { break }
            if flag.isPaused {
                await batch.flushIfDue(force: true)
                if !flag.waitWhilePaused() { break }
            }
            guard let rv = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if let vid = rv.volumeIdentifier as? NSObject, let rootVol, !vid.isEqual(rootVol) { en.skipDescendants(); continue }
            guard rv.isRegularFile == true, rv.isSymbolicLink != true, (rv.fileSize ?? 0) > 0 else { continue }
            let fd = open(url.path, O_RDONLY | O_NONBLOCK)
            if fd < 0 { batch.add(.skipped); await batch.flushIfDue(); continue }
            _ = fcntl(fd, F_NOCACHE, 1)
            var offset: off_t = 0
            while !flag.isStopped {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let n = pread(fd, buf, block, offset)
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                if n < 0 {
                    let err = errno
                    batch.add(err == EIO || err == ENXIO ? .block(ms: ms, bytes: block, item: url.path, error: true) : .skipped)
                    break
                }
                if n == 0 { break }
                let slow = SurfaceScan.classify(blockMillis: ms).rawValue >= BlockSpeed.slow.rawValue
                batch.add(.block(ms: ms, bytes: n, item: slow ? url.path : nil, error: false))
                offset += off_t(n)
                if n < block { break }
                await batch.flushIfDue()
                if flag.isPaused {
                    await batch.flushIfDue(force: true)
                    if !flag.waitWhilePaused() { break }
                }
            }
            close(fd)
            await batch.flushIfDue()
        }
        await batch.flushIfDue(force: true)
        await MainActor.run { SurfaceScan.shared.finish() }
    }
}

extension UnsafeMutableRawPointer {
    /// Page-aligned buffer for uncached I/O (nil when allocation fails).
    static func allocateAligned(_ size: Int) -> UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
    }
}

/// Raw device scan through the root helper: `MacCheckup --helper storage scan diskN <start> <chunkMiB>` writes one line
/// per block into a temp file this engine tails. Stopping = deleting that file (the helper sees its output unlinked).
enum DeviceScanEngine {
    /// Block size of the raw scan: 1 MiB on hard disks, USB and SD media (as SMD Win), 4 MiB on SSDs. Pure.
    static func chunkMiB(for d: PhysicalDisk) -> Int {
        if d.isRotational || [.usbStick, .sdCard].contains(d.kind) || d.busProtocol.lowercased().contains("usb") { return 1 }
        return 4
    }

    static func run(bsd: String, startBlock: Int, chunkMiB: Int, flag: StopFlag) async {
        guard DiskutilParser.isWholeDiskName(bsd) else { return }
        var next = startBlock
        var blockBytes = chunkMiB * 1024 * 1024
        var lastError: String?
        while !flag.isStopped {
            let seg = await segment(bsd: bsd, from: next, chunkMiB: chunkMiB, flag: flag, blockBytes: &blockBytes)
            next = seg.nextBlock
            if seg.cancelled {
                flag.stop()
                await MainActor.run { SurfaceScan.shared.finish(error: L.s("storage.scan.cancelled", "No password was given; nothing was scanned.")) }
                return
            }
            if seg.done { break }
            if let e = seg.error { lastError = e; break }
            // Paused for heat: wait, then continue from the next block (a new password prompt may appear).
            if !flag.waitWhilePaused() { break }
        }
        let error = flag.isStopped ? nil : lastError
        await MainActor.run { SurfaceScan.shared.finish(error: error) }
    }

    struct Segment { var nextBlock: Int; var done: Bool; var cancelled: Bool; var error: String? }

    static func segment(bsd: String, from start: Int, chunkMiB: Int, flag: StopFlag, blockBytes: inout Int) async -> Segment {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacCheckupScan", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("scan-\(bsd)-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: out.path, contents: nil)   // user-owned, so the app can delete it to stop
        let script = PrivilegedHelper.command(module: StorageModule.id, arguments: ["scan", bsd, String(start), String(chunkMiB)])
            + " >> " + CommandRunner.shellQuote(out.path) + " 2>/dev/null"
        let prompt = L.s("storage.scan.admin-prompt", "Mac Checkup needs your password to read the whole disk (read-only).")
        let admin = Task.detached { await CommandRunner.runAdmin(script: script, prompt: prompt, timeout: 48 * 3600) }
        var consumed = 0
        var pending = ""
        var next = start
        var sawDone = false
        var finished = false
        while !finished {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if flag.isStopped || flag.isPaused { try? FileManager.default.removeItem(at: out) }
            if let h = try? FileHandle(forReadingFrom: out) {
                try? h.seek(toOffset: UInt64(consumed))
                let data = h.readDataToEndOfFile()
                try? h.close()
                consumed += data.count
                pending += String(decoding: data, as: UTF8.self)
                var lines = pending.components(separatedBy: "\n")
                pending = lines.removeLast()
                let parsed = lines.compactMap(HelperLine.parse)
                var chunk = blockBytes
                for p in parsed {
                    if case .geometry(_, _, let c) = p { chunk = c }
                    if case .block(let i, _, _) = p { next = i + 1 }
                    if p == .done { sawDone = true }
                }
                blockBytes = chunk
                let bytes = chunk
                await MainActor.run {
                    for p in parsed {
                        switch p {
                        case .geometry(let bs, let count, _):
                            SurfaceScan.shared.setTotal(bytes: Double(bs) * Double(count))
                        case .block(_, let ms, let ok):
                            SurfaceScan.shared.record(blockMillis: ms, bytes: bytes, item: nil, error: !ok)
                        case .done: break
                        }
                    }
                    SurfaceScan.shared.publish()
                }
            }
            let adminDone = await isDone(admin)
            if sawDone || adminDone { finished = true }
        }
        let result = await admin.value
        try? FileManager.default.removeItem(at: out)
        if result.cancelledByUser { return Segment(nextBlock: next, done: false, cancelled: true, error: nil) }
        let err: String? = result.ok || flag.isStopped || flag.isPaused ? nil
            : L.s("storage.scan.device-failed", "The disk could not be read: {0}", result.stderr)
        return Segment(nextBlock: next, done: sawDone, cancelled: false, error: err)
    }

    static func isDone(_ t: Task<CommandResult, Never>) async -> Bool {
        // Poll without blocking: race the task against a short sleep.
        await withTaskGroup(of: Bool.self) { g in
            g.addTask { _ = await t.value; return true }
            g.addTask { try? await Task.sleep(nanoseconds: 10_000_000); return false }
            let first = await g.next() ?? false
            g.cancelAll()
            return first
        }
    }
}

/// Lines the root helper prints. Pure parser (unit-tested).
enum HelperLine: Equatable {
    case geometry(blockSize: Int, blockCount: Int, chunk: Int)
    case block(index: Int, ms: Double, ok: Bool)
    case done

    static func parse(_ line: String) -> HelperLine? {
        let p = line.split(separator: " ")
        if p.first == "geometry", p.count == 4, let a = Int(p[1]), let b = Int(p[2]), let c = Int(p[3]) { return .geometry(blockSize: a, blockCount: b, chunk: c) }
        if p.first == "done" { return .done }
        if p.count == 3, let i = Int(p[0]), let ms = Double(p[1]) { return .block(index: i, ms: ms, ok: p[2] == "ok") }
        return nil
    }
}

/// Root helper body (runs as root through `CommandRunner.runAdmin`). Accepts only:
/// `scan <diskN> <startBlock> [1|4]` (sequential read of the whole device in 1 or 4 MiB blocks) and
/// `access <diskN> <count>` (random 4 KiB reads). Read-only; stops when its output file is deleted, when stdout fails
/// or on SIGTERM.
enum StorageHelper {
    static let DKIOCGETBLOCKSIZE: UInt = 0x40046418
    static let DKIOCGETBLOCKCOUNT: UInt = 0x40086419

    /// Pure argument check: the only accepted forms. Returns (mode, disk, number, chunk bytes) or nil.
    static func validate(_ args: [String]) -> (mode: String, disk: String, n: Int, chunk: Int)? {
        guard (3...4).contains(args.count), ["scan", "access"].contains(args[0]), DiskutilParser.isWholeDiskName(args[1]),
              let n = Int(args[2]), n >= 0, n < Int(Int32.max) else { return nil }
        var chunkMiB = 4
        if args.count == 4 {
            guard args[0] == "scan", let c = Int(args[3]), [1, 4].contains(c) else { return nil }
            chunkMiB = c
        }
        if args[0] == "access", n > 100_000 { return nil }
        return (args[0], args[1], n, chunkMiB * 1024 * 1024)
    }

    static func main(_ args: [String]) -> Int32 {
        guard let v = validate(args) else { return 64 }
        let n = v.n
        setvbuf(stdout, nil, _IOLBF, 0)
        let fd = open("/dev/r" + v.disk, O_RDONLY)
        guard fd >= 0 else { fputs("error open \(errno)\n", stderr); return 2 }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var bs: UInt32 = 0
        var count: UInt64 = 0
        guard ioctl(fd, DKIOCGETBLOCKSIZE, &bs) == 0, ioctl(fd, DKIOCGETBLOCKCOUNT, &count) == 0, bs > 0 else { return 3 }
        let total = UInt64(bs) * count
        func outputGone() -> Bool {
            var st = stat()
            return fstat(STDOUT_FILENO, &st) != 0 || ((st.st_mode & S_IFMT) == S_IFREG && st.st_nlink == 0)
        }
        if v.mode == "scan" {
            let chunk = v.chunk
            print("geometry \(bs) \(count) \(chunk)")
            guard let buf = UnsafeMutableRawPointer.allocateAligned(chunk) else { return 4 }
            defer { buf.deallocate() }
            let blocks = Int((total + UInt64(chunk) - 1) / UInt64(chunk))
            var i = n
            while i < blocks {
                if i % 16 == 0 && outputGone() { return 0 }
                let off = off_t(i) * off_t(chunk)
                let len = Int(min(UInt64(chunk), total - UInt64(off)))
                let t0 = DispatchTime.now().uptimeNanoseconds
                let r = pread(fd, buf, len, off)
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                if fputs("\(i) \(String(format: "%.2f", ms)) \(r == len ? "ok" : "err")\n", stdout) < 0 { return 0 }
                i += 1
            }
            print("done")
        } else {
            let chunk = Int(max(4096, bs))
            print("geometry \(bs) \(count) \(chunk)")
            guard let buf = UnsafeMutableRawPointer.allocateAligned(chunk) else { return 4 }
            defer { buf.deallocate() }
            let slots = total / UInt64(chunk)
            guard slots > 0 else { return 3 }
            for i in 0..<n {
                if i % 16 == 0 && outputGone() { return 0 }
                let off = off_t(UInt64.random(in: 0..<slots) * UInt64(chunk))
                let t0 = DispatchTime.now().uptimeNanoseconds
                let r = pread(fd, buf, chunk, off)
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                if fputs("\(i) \(String(format: "%.3f", ms)) \(r == chunk ? "ok" : "err")\n", stdout) < 0 { return 0 }
            }
            print("done")
        }
        return 0
    }
}
