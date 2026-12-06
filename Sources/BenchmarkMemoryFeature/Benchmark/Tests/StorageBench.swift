import Foundation
import DiskArbitration
import CheckupCore

/// One volume the storage test can use.
struct BenchVolume: Identifiable, Hashable, Sendable {
    var url: URL
    var name: String
    var isInternal: Bool
    var isBoot: Bool
    var freeBytes: UInt64
    var totalBytes: UInt64
    var protocolName: String?
    var id: String { url.path }
}

enum VolumeInfo {
    static func freeBytes(_ url: URL) -> UInt64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let i = v?.volumeAvailableCapacityForImportantUsage, i > 0 { return UInt64(i) }
        return v?.volumeAvailableCapacity.map { UInt64($0) }
    }

    static func totalBytes(_ url: URL) -> UInt64? {
        (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity.map { UInt64($0) }
    }

    /// Writable local volumes, boot volume first, then internal, then external (fixed ready drives as in SMD Win).
    static func benchVolumes() -> [BenchVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsReadOnlyKey, .volumeIsLocalKey,
                                      .volumeIsBrowsableKey, .volumeTotalCapacityKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var list: [BenchVolume] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            if v.volumeIsReadOnly == true || v.volumeIsLocal == false || v.volumeIsBrowsable == false { continue }
            let isBoot = v.volumeIsRootFileSystem == true || u.path == "/"
            let total = UInt64(v.volumeTotalCapacity ?? 0)
            if total == 0 { continue }
            list.append(BenchVolume(url: u, name: v.volumeName ?? u.lastPathComponent, isInternal: v.volumeIsInternal ?? false,
                                    isBoot: isBoot, freeBytes: freeBytes(u) ?? 0, totalBytes: total, protocolName: deviceProtocol(u)))
        }
        return sortVolumes(list)
    }

    /// Pure ordering: boot first, then internal, then by name.
    static func sortVolumes(_ list: [BenchVolume]) -> [BenchVolume] {
        list.sorted {
            if $0.isBoot != $1.isBoot { return $0.isBoot }
            if $0.isInternal != $1.isInternal { return $0.isInternal }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Device protocol (Apple Fabric, PCI-Express, USB, Thunderbolt) from DiskArbitration.
    static func deviceProtocol(_ url: URL) -> String? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let desc = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
        return desc[kDADiskDescriptionDeviceProtocolKey as String] as? String
    }
}

/// Quick storage test of a chosen volume with a temporary file opened with F_NOCACHE (no page cache):
/// sequential write and read, 4K random read and write one request at a time. Own implementation; the Storage page
/// has a deeper disk benchmark.
enum StorageBench {
    struct Plan: Equatable, Sendable {
        var fileBytes: UInt64
        var neededBytes: UInt64
        var fits: Bool
    }

    struct Result: Equatable, Sendable {
        var seqWriteMBps: Double
        var seqReadMBps: Double
        var randReadIOPS: Double
        var randWriteIOPS: Double
        /// Last quarter ÷ first quarter of the sequential write (writing slows down once the cache is full).
        var writeHoldRatio: Double?
    }

    enum Failure: Error, Equatable {
        case notEnoughSpace(free: UInt64, needed: UInt64)
        case cannotCreate(String)
        case io(String)
        case stopped
    }

    static let smallFile: UInt64 = 256 * 1024 * 1024
    static let largeFile: UInt64 = 1024 * 1024 * 1024
    static let gib: UInt64 = 1024 * 1024 * 1024

    /// Pure size selection: reserve = max(1 GB, 2 % of the volume) (SMD Win). A 1 GB file when there is plenty of room
    /// (fast SSDs finish 256 MB too quickly to measure), else 256 MB; skipped when even that does not fit.
    static func plan(free: UInt64, total: UInt64) -> Plan {
        let reserve = max(gib, total / 50)
        if free >= largeFile + reserve + 4 * gib { return Plan(fileBytes: largeFile, neededBytes: largeFile + reserve, fits: true) }
        let needed = smallFile + reserve
        return Plan(fileBytes: smallFile, neededBytes: needed, fits: free >= needed)
    }

    /// Where the temporary file goes: the app cache folder on the boot volume, a hidden file at the root of other volumes.
    static func tempFileURL(volume: BenchVolume, id: UUID = UUID()) -> URL {
        let name = ".maccheckup-bench-\(id.uuidString).tmp"
        if volume.isBoot { return AppPaths.cache.appendingPathComponent(name) }
        return volume.url.appendingPathComponent(name)
    }

    // MARK: Leftover files

    private static var pendingURL: URL { AppPaths.benchmark.appendingPathComponent("pending-temp-files.json") }

    static func registerPending(_ url: URL) {
        var list = AppPaths.readJSON([String].self, from: pendingURL) ?? []
        list.append(url.path)
        try? AppPaths.writeJSON(list, to: pendingURL)
    }

    static func unregisterPending(_ url: URL) {
        var list = AppPaths.readJSON([String].self, from: pendingURL) ?? []
        list.removeAll { $0 == url.path }
        try? AppPaths.writeJSON(list, to: pendingURL)
    }

    /// Deletes test files left behind by a crash (called at launch). Only our own file names are touched.
    static func removeLeftovers() {
        let fm = FileManager.default
        var paths = AppPaths.readJSON([String].self, from: pendingURL) ?? []
        if let names = try? fm.contentsOfDirectory(atPath: AppPaths.cache.path) {
            paths += names.filter(isOwnTempName).map { AppPaths.cache.appendingPathComponent($0).path }
        }
        for p in Set(paths) where isOwnTempName((p as NSString).lastPathComponent) {
            try? fm.removeItem(atPath: p)
        }
        try? fm.removeItem(at: pendingURL)
    }

    static func isOwnTempName(_ name: String) -> Bool {
        name.hasPrefix(".maccheckup-bench-") && name.hasSuffix(".tmp")
    }

    // MARK: Run

    /// Runs the test; the file is always deleted (also on stop and on error).
    static func run(volume: BenchVolume, stop: StopFlag, progress: @escaping @Sendable (String, Int, Double?) -> Void) async -> Swift.Result<Result, Failure> {
        let free = VolumeInfo.freeBytes(volume.url) ?? volume.freeBytes
        let p = plan(free: free, total: volume.totalBytes)
        guard p.fits else { return .failure(.notEnoughSpace(free: free, needed: p.neededBytes)) }
        let url = tempFileURL(volume: volume)
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                registerPending(url)
                defer {
                    unlink(url.path)
                    unregisterPending(url)
                }
                c.resume(returning: measure(url: url, size: Int(p.fileBytes), stop: stop, progress: progress))
            }
        }
    }

    private static func measure(url: URL, size: Int, stop: StopFlag, progress: @escaping @Sendable (String, Int, Double?) -> Void) -> Swift.Result<Result, Failure> {
        let fd = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return .failure(.cannotCreate(String(cString: strerror(errno)))) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let block = 1024 * 1024
        guard let buf = aligned(block) else { return .failure(.io("alloc")) }
        defer { free(buf) }
        var rng = SplitMix64(seed: 42)
        let words = buf.bindMemory(to: UInt64.self, capacity: block / 8)
        for i in 0..<(block / 8) { words[i] = rng.next() }   // incompressible data

        // 1 sequential write
        progress("bench.sub.seqWrite", 1, nil)
        let blocks = size / block
        var quarterTimes: [Double] = []
        let t0 = now()
        var qStart = t0
        for b in 0..<blocks {
            if stop.isSet { return .failure(.stopped) }
            words[0] = UInt64(b)
            if pwrite(fd, buf, block, off_t(b * block)) != block { return .failure(.io(String(cString: strerror(errno)))) }
            if (b + 1) % max(1, blocks / 4) == 0 && quarterTimes.count < 4 {
                let t = now(); quarterTimes.append(t - qStart); qStart = t
            }
        }
        _ = fcntl(fd, F_FULLFSYNC)
        let writeSecs = now() - t0
        let seqWrite = Double(size) / 1e6 / max(writeSecs, 1e-6)
        progress("bench.sub.seqWrite", 1, seqWrite)
        let hold = holdRatio(quarterTimes)

        // 2 sequential read (repeat for at least 1.5 s)
        progress("bench.sub.seqRead", 2, nil)
        var readBytes = 0
        let r0 = now()
        repeat {
            for b in 0..<blocks {
                if stop.isSet { return .failure(.stopped) }
                if pread(fd, buf, block, off_t(b * block)) != block { return .failure(.io(String(cString: strerror(errno)))) }
                readBytes += block
            }
        } while now() - r0 < 1.5
        let seqRead = Double(readBytes) / 1e6 / max(now() - r0, 1e-6)
        progress("bench.sub.seqRead", 2, seqRead)

        // 3 4K random read, one request at a time
        progress("bench.sub.rand4k", 3, nil)
        let pages = size / 4096
        var ops = 0
        let rr0 = now()
        while now() - rr0 < 3 {
            if stop.isSet { return .failure(.stopped) }
            let off = off_t(rng.next(below: pages) * 4096)
            if pread(fd, buf, 4096, off) != 4096 { return .failure(.io(String(cString: strerror(errno)))) }
            ops += 1
        }
        let randRead = Double(ops) / max(now() - rr0, 1e-6)
        progress("bench.sub.rand4k", 3, randRead * 4096 / 1e6)

        // 4K random write (recorded, not marked), barrier every 32 writes so the cache cannot hide it
        var wops = 0
        let rw0 = now()
        while now() - rw0 < 2 {
            if stop.isSet { return .failure(.stopped) }
            let off = off_t(rng.next(below: pages) * 4096)
            if pwrite(fd, buf, 4096, off) != 4096 { return .failure(.io(String(cString: strerror(errno)))) }
            wops += 1
            if wops % 32 == 0 { _ = fcntl(fd, F_BARRIERFSYNC) }
        }
        _ = fcntl(fd, F_FULLFSYNC)
        let randWrite = Double(wops) / max(now() - rw0, 1e-6)
        return .success(Result(seqWriteMBps: seqWrite, seqReadMBps: seqRead, randReadIOPS: randRead, randWriteIOPS: randWrite, writeHoldRatio: hold))
    }

    /// Speed of the last quarter ÷ the first (times per equal-size quarter). Pure.
    static func holdRatio(_ quarterSeconds: [Double]) -> Double? {
        guard quarterSeconds.count >= 2, let first = quarterSeconds.first, let last = quarterSeconds.last, first > 0, last > 0 else { return nil }
        return first / last
    }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private static func aligned(_ size: Int) -> UnsafeMutableRawPointer? {
        var p: UnsafeMutableRawPointer?
        return posix_memalign(&p, 16384, size) == 0 ? p : nil
    }
}
