import Foundation
import CheckupCore

/// Deterministic data for the capacity test: one 64-bit word per position (SplitMix64 of position + seed).
public enum SplitMix64 {
    public static func word(position: UInt64, seed: UInt64) -> UInt64 {
        var z = position &+ seed &* 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    /// Fills `count` words starting at word index `start`.
    public static func fill(_ p: UnsafeMutablePointer<UInt64>, count: Int, start: UInt64, seed: UInt64) {
        for i in 0..<count { p[i] = word(position: start + UInt64(i), seed: seed) }
    }
    /// Index of the first word that does not match, nil when all match.
    public static func firstMismatch(_ p: UnsafePointer<UInt64>, count: Int, start: UInt64, seed: UInt64) -> Int? {
        for i in 0..<count where p[i] != word(position: start + UInt64(i), seed: seed) { return i }
        return nil
    }
}

/// Pure logic of the "real capacity" test, independent of files (unit-tested on a simulated fake stick).
public enum CapacityCheck {
    /// Verifies `total` bytes read back in `chunk`-byte pieces. Returns the number of bytes that read back correctly
    /// before the first wrong data (== total when everything matched).
    public static func verifiedBytes(total: Int, chunk: Int, seed: UInt64, read: (_ offset: Int, _ count: Int) -> [UInt64]) -> Int {
        var off = 0
        while off < total {
            let n = min(chunk, total - off)
            let words = read(off, n)
            let mismatch: Int? = words.withUnsafeBufferPointer { b in
                guard let base = b.baseAddress, b.count == n / 8 else { return 0 }
                return SplitMix64.firstMismatch(base, count: b.count, start: UInt64(off / 8), seed: seed)
            }
            if let m = mismatch { return off + m * 8 }
            off += n
        }
        return total
    }
}

/// Pure: SLC-cache detection from per-second write speeds.
public enum SustainedWrite {
    public struct Sample: Equatable { public var bytes: Double; public var mbps: Double
        public init(bytes: Double, mbps: Double) { self.bytes = bytes; self.mbps = mbps } }
    /// The cache ends where speed stays below half of the early median for at least 5 seconds.
    public static func detectCache(_ s: [Sample]) -> (cacheBytes: Double?, afterMBps: Double?, earlyMBps: Double?) {
        guard s.count >= 8 else { return (nil, nil, nil) }
        let early = BenchStats.percentile(Array(s.prefix(5)).map(\.mbps), 50) ?? 0
        guard early > 0 else { return (nil, nil, nil) }
        var i = 5
        while i + 5 <= s.count {
            if s[i..<(i + 5)].allSatisfy({ $0.mbps < early * 0.5 }) {
                let after = BenchStats.percentile(s[i...].map(\.mbps), 50)
                return (s[i].bytes, after, early)
            }
            i += 1
        }
        return (nil, BenchStats.percentile(s.map(\.mbps), 50), early)
    }
}

/// The three extra drive tests (Storage → Benchmark → More drive tests). Temp files are always removed.
@MainActor
public final class MoreTests: ObservableObject {
    public static let shared = MoreTests()

    public enum Kind: String, CaseIterable, Identifiable, Sendable { case capacity, sustained, access; public var id: String { rawValue } }
    public enum State: Equatable {
        case idle
        case running(Kind, fraction: Double, detail: String)
        case finished(Kind, verdict: Severity, text: String)
        case failed(Kind, String)
    }
    @Published public private(set) var state: State = .idle
    @Published public private(set) var speeds: [Double] = []
    public var isRunning: Bool { if case .running = state { return true }; return false }
    private var flag = StopFlag()

    public func stop() { flag.stop() }

    func report(_ k: Kind, _ f: Double, _ d: String, speed: Double? = nil) {
        guard isRunning else { return }
        state = .running(k, fraction: f, detail: d)
        if let speed { speeds.append(speed) }
    }

    public func start(_ kind: Kind, disk: PhysicalDisk, volume: VolumeInfo?) {
        guard !isRunning else { return }
        flag = StopFlag(); speeds = []
        state = .running(kind, fraction: 0, detail: "")
        AppRouter.shared.setTestRunning(true, on: .storage)
        let f = flag
        let mount = volume?.mountPoint
        let free = volume?.freeBytes ?? 0, total = volume?.sizeBytes ?? 0
        let fat32 = (volume?.fileSystem ?? "").uppercased().contains("FAT32") || (volume?.fileSystem ?? "").uppercased().contains("MS-DOS")
        Task.detached(priority: .userInitiated) {
            let outcome: State
            switch kind {
            case .capacity: outcome = Self.capacity(mount: mount, free: free, fat32: fat32, flag: f)
            case .sustained: outcome = Self.sustained(mount: mount, free: free, total: total, flag: f)
            case .access: outcome = Self.access(mount: mount, flag: f)
            }
            await MainActor.run {
                MoreTests.shared.state = f.isStopped ? .failed(kind, L.s("storage.more.stopped", "Stopped. Test files were removed.")) : outcome
                AppRouter.shared.setTestRunning(false, on: .storage)
                StorageStore.shared.unfreeze()
            }
        }
    }

    nonisolated static func ui(_ k: Kind, _ f: Double, _ d: String, speed: Double? = nil) {
        DispatchQueue.main.async { MoreTests.shared.report(k, f, d, speed: speed) }
    }

    nonisolated static func folder(_ mount: String?) -> URL? {
        guard let mount, let dir = DiskBenchmark.testFolder(mountPoint: mount) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent(".metadata_never_index").path, contents: nil)
        return dir
    }

    // MARK: Real capacity

    nonisolated static func capacity(mount: String?, free: UInt64, fat32: Bool, flag: StopFlag) -> State {
        guard let dir = folder(mount) else { return .failed(.capacity, L.s("storage.bench.not-writable", "This volume cannot be written to. Choose another volume.")) }
        let reserve: UInt64 = 64 << 20
        guard free > reserve * 2 else { return .failed(.capacity, L.s("storage.more.no-space", "Not enough free space for this test.")) }
        let total = Int(free - reserve) / (8 << 20) * (8 << 20)
        let perFile = fat32 ? 1 << 30 : 2 << 30        // ≤ 4 GB on FAT32
        let chunk = 8 << 20
        let seed = UInt64.random(in: 1...UInt64.max)
        var files: [URL] = []
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        let buf = UnsafeMutablePointer<UInt64>.allocate(capacity: chunk / 8)
        defer { buf.deallocate() }
        var written = 0
        // Fill
        while written < total && !flag.isStopped {
            let url = dir.appendingPathComponent("mctest-cap-\(files.count).bin")
            files.append(url)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { break }
            _ = fcntl(fd, F_NOCACHE, 1)
            var inFile = 0
            while inFile < perFile && written < total && !flag.isStopped {
                SplitMix64.fill(buf, count: chunk / 8, start: UInt64(written / 8), seed: seed)
                guard write(fd, buf, chunk) == chunk else { break }
                inFile += chunk; written += chunk
                if written % (256 << 20) == 0 { ui(.capacity, Double(written) / Double(total) * 0.5, L.s("storage.more.writing", "Writing {0}", Format.bytes(UInt64(written)))) }
            }
            _ = fcntl(fd, F_FULLFSYNC)
            close(fd)
            if inFile == 0 { break }
        }
        if flag.isStopped { return .idle }
        // Verify
        var fileIndex = 0
        var fd: Int32 = -1
        var fileStart = 0
        let good = CapacityCheck.verifiedBytes(total: written, chunk: chunk, seed: seed) { off, n in
            if fd < 0 || off - fileStart >= perFile {
                if fd >= 0 { close(fd) }
                fileStart = off / perFile * perFile
                fileIndex = off / perFile
                fd = fileIndex < files.count ? open(files[fileIndex].path, O_RDONLY) : -1
                if fd >= 0 { _ = fcntl(fd, F_NOCACHE, 1) }
            }
            if flag.isStopped || fd < 0 { return [] }
            var words = [UInt64](repeating: 0, count: n / 8)
            let r = words.withUnsafeMutableBytes { pread(fd, $0.baseAddress, n, off_t(off - fileStart)) }
            if off % (256 << 20) == 0 { ui(.capacity, 0.5 + Double(off) / Double(max(1, written)) * 0.5, L.s("storage.more.verifying", "Checking {0}", Format.bytes(UInt64(off)))) }
            return r == n ? words : []
        }
        if fd >= 0 { close(fd) }
        if flag.isStopped { return .idle }
        if good >= written {
            return .finished(.capacity, verdict: .ok, text: L.s("storage.more.cap-ok", "All {0} written read back correctly. The capacity is real.", Format.bytes(UInt64(written))))
        }
        return .finished(.capacity, verdict: .critical, text: L.s("storage.more.cap-fake", "Data stops being correct after {0} of {1}. This drive is fake or faulty: it reports more space than it really stores. Do not keep data on it beyond that point.", Format.bytes(UInt64(good)), Format.bytes(UInt64(written))))
    }

    // MARK: Sustained write

    nonisolated static func sustained(mount: String?, free: UInt64, total: UInt64, flag: StopFlag) -> State {
        guard let dir = folder(mount) else { return .failed(.sustained, L.s("storage.bench.not-writable", "This volume cannot be written to. Choose another volume.")) }
        let keep = Double(total) * 0.10 + 5e9
        let limit = min(Double(free) - keep, 64e9)
        guard limit > 2e9 else { return .failed(.sustained, L.s("storage.more.no-space", "Not enough free space for this test.")) }
        let url = dir.appendingPathComponent("mctest-sustained.bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let chunk = 8 << 20
        guard let buf = UnsafeMutableRawPointer.allocateAligned(chunk) else { return .idle }
        defer { buf.deallocate() }
        arc4random_buf(buf, chunk)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return .failed(.sustained, String(cString: strerror(errno))) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var samples: [SustainedWrite.Sample] = []
        var written = 0.0, secBytes = 0.0
        var secStart = Date()
        let start = Date()
        while written < limit && !flag.isStopped && Date().timeIntervalSince(start) < 600 {
            guard write(fd, buf, chunk) == chunk else { break }
            written += Double(chunk); secBytes += Double(chunk)
            let dt = Date().timeIntervalSince(secStart)
            if dt >= 1 {
                _ = fcntl(fd, F_BARRIERFSYNC)
                let mbps = secBytes / 1_048_576 / dt
                samples.append(.init(bytes: written, mbps: mbps))
                ui(.sustained, written / limit, L.s("storage.more.written", "{0} written · {1}", Format.bytes(written), Format.rate(mbps * 1_048_576)), speed: mbps)
                secBytes = 0; secStart = Date()
            }
        }
        if flag.isStopped { return .idle }
        let d = SustainedWrite.detectCache(samples)
        if let cache = d.cacheBytes, let after = d.afterMBps, let early = d.earlyMBps {
            return .finished(.sustained, verdict: .info, text: L.s("storage.more.sus-cache", "Fast cache of about {0} ({1}), then {2} for long writes. Normal for SSDs with an SLC cache.",
                                                               Format.bytes(cache), Format.rate(early * 1_048_576), Format.rate(after * 1_048_576)))
        }
        return .finished(.sustained, verdict: .ok, text: L.s("storage.more.sus-steady", "Steady at about {0} for {1}. No cache drop found.",
                                                         Format.rate((d.afterMBps ?? 0) * 1_048_576), Format.bytes(written)))
    }

    // MARK: Access time

    nonisolated static func access(mount: String?, flag: StopFlag) -> State {
        guard let mount else { return .failed(.access, L.s("storage.more.no-volume", "Choose a mounted volume.")) }
        // Random uncached 4 KiB reads across existing files of the volume (read-only).
        let fm = FileManager.default
        var files: [(URL, Int)] = []
        let root = URL(fileURLWithPath: mount)
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsPackageDescendants], errorHandler: { _, _ in true }) {
            while let u = en.nextObject() as? URL, files.count < 3000, !flag.isStopped {
                if let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), rv.isRegularFile == true, let s = rv.fileSize, s > 1 << 20 {
                    files.append((u, s))
                }
            }
        }
        guard files.count >= 5 else { return .failed(.access, L.s("storage.more.access-few", "Too few large files on this volume to measure access time.")) }
        guard let buf = UnsafeMutableRawPointer.allocateAligned(4096) else { return .idle }
        defer { buf.deallocate() }
        var ms: [Double] = []
        for i in 0..<400 where !flag.isStopped {
            let (u, size) = files.randomElement()!
            let fd = open(u.path, O_RDONLY)
            guard fd >= 0 else { continue }
            _ = fcntl(fd, F_NOCACHE, 1)
            let off = off_t(Int.random(in: 0..<(size / 4096)) * 4096)
            let a = DispatchTime.now().uptimeNanoseconds
            if pread(fd, buf, 4096, off) == 4096 { ms.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6) }
            close(fd)
            if i % 20 == 0 { ui(.access, Double(i) / 400, L.s("storage.more.reads", "{0} reads", i)) }
        }
        if flag.isStopped { return .idle }
        guard let avg = BenchStats.trimmedMean(ms) else { return .failed(.access, L.s("storage.more.access-few", "Too few large files on this volume to measure access time.")) }
        return .finished(.access, verdict: avg > 25 ? .warning : .ok, text: accessText(avg))
    }

    /// Whole-device access time through the root helper (random 4 KiB reads across the whole disk, read-only).
    public func startDeviceAccess(disk: PhysicalDisk) {
        guard !isRunning, DiskutilParser.isWholeDiskName(disk.id) else { return }
        flag = StopFlag(); speeds = []
        state = .running(.access, fraction: 0, detail: L.s("storage.more.waiting-password", "Waiting for the password…"))
        AppRouter.shared.setTestRunning(true, on: .storage)
        let script = PrivilegedHelper.command(module: StorageModule.id, arguments: ["access", disk.id, "400"])
        Task {
            let r = await CommandRunner.runAdmin(script: script, prompt: L.s("storage.scan.admin-prompt", "Mac Checkup needs your password to read the whole disk (read-only)."), timeout: 600)
            let ms = r.stdout.split(separator: "\n").compactMap { HelperLine.parse(String($0)) }.compactMap { l -> Double? in
                if case .block(_, let m, let ok) = l, ok { return m }; return nil
            }
            if r.cancelledByUser { state = .idle }
            else if let avg = BenchStats.trimmedMean(ms) { state = .finished(.access, verdict: avg > 25 ? .warning : .ok, text: Self.accessText(avg)) }
            else { state = .failed(.access, L.s("storage.scan.device-failed", "The disk could not be read: {0}", r.stderr)) }
            AppRouter.shared.setTestRunning(false, on: .storage)
        }
    }

    nonisolated static func accessText(_ avg: Double) -> String {
        let v = Format.number(avg, decimals: 2) + " ms"
        if avg < 1 { return L.s("storage.more.access-ssd", "Average access time {0} (worst 2 % left out): solid-state speed.", v) }
        if avg <= 25 { return L.s("storage.more.access-hdd", "Average access time {0} (worst 2 % left out): normal for a hard disk.", v) }
        return L.s("storage.more.access-slow", "Average access time {0} (worst 2 % left out): slow. The disk may be struggling to read, or very busy.", v)
    }
}
