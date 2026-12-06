import Foundation
import IOKit
import CheckupCore

/// Raw counters of one disk from IOBlockStorageDriver "Statistics".
public struct DiskCounters: Equatable, Sendable {
    public var bytesRead: UInt64 = 0
    public var bytesWritten: UInt64 = 0
    public var opsRead: UInt64 = 0
    public var opsWritten: UInt64 = 0
    /// Nanoseconds.
    public var timeRead: UInt64 = 0
    public var timeWrite: UInt64 = 0
    public var errorsRead: UInt64 = 0
    public var errorsWrite: UInt64 = 0
    public var retries: UInt64 = 0

    public init() {}

    /// Pure: parses the "Statistics" dictionary.
    public static func parse(_ d: [String: Any]) -> DiskCounters {
        func v(_ k: String) -> UInt64 { (d[k] as? NSNumber)?.uint64Value ?? 0 }
        var c = DiskCounters()
        c.bytesRead = v("Bytes (Read)"); c.bytesWritten = v("Bytes (Write)")
        c.opsRead = v("Operations (Read)"); c.opsWritten = v("Operations (Write)")
        c.timeRead = v("Total Time (Read)"); c.timeWrite = v("Total Time (Write)")
        c.errorsRead = v("Errors (Read)"); c.errorsWrite = v("Errors (Write)")
        c.retries = v("Retries (Read)") + v("Retries (Write)")
        return c
    }
}

/// One activity point of one disk.
public struct DiskActivityPoint: Equatable, Sendable {
    public var readBps: Double
    public var writeBps: Double
    /// Average response time in ms (Δtime / Δops), nil when there were no operations.
    public var responseMs: Double?
    /// 0…100.
    public var busyPercent: Double

    /// Pure: rates from two counter readings `dt` seconds apart (wrap-safe: a counter that went down gives 0).
    public static func delta(_ a: DiskCounters, _ b: DiskCounters, dt: TimeInterval) -> DiskActivityPoint {
        func d(_ x: UInt64, _ y: UInt64) -> Double { y >= x ? Double(y - x) : 0 }
        let dt = max(dt, 0.001)
        let ops = d(a.opsRead, b.opsRead) + d(a.opsWritten, b.opsWritten)
        let time = d(a.timeRead, b.timeRead) + d(a.timeWrite, b.timeWrite)   // ns
        return DiskActivityPoint(readBps: d(a.bytesRead, b.bytesRead) / dt, writeBps: d(a.bytesWritten, b.bytesWritten) / dt,
                                 responseMs: ops > 0 ? time / ops / 1_000_000 : nil,
                                 busyPercent: min(100, time / (dt * 1e9) * 100))
    }
}

public enum DiskCollector {

    /// Collects every physical disk with volumes, SMART data, capacity and link facts. Blocking: call off the main thread.
    public static func collect() -> Result<[PhysicalDisk], CollectError> {
        let list = CommandRunner.runSync("/usr/sbin/diskutil", ["list", "-plist"], timeout: 20)
        guard list.ok else { return .failure(.diskutil(list.stderr.isEmpty ? list.stdout : list.stderr)) }
        var disks = DiskutilParser.list(Data(list.stdout.utf8))
        let apfsRun = CommandRunner.runSync("/usr/sbin/diskutil", ["apfs", "list", "-plist"], timeout: 20)
        let containers = apfsRun.ok ? DiskutilParser.apfs(Data(apfsRun.stdout.utf8)) : []
        var facts: [String: WholeDiskFacts] = [:]
        for d in disks where DiskutilParser.isWholeDiskName(d.id) {
            let r = CommandRunner.runSync("/usr/sbin/diskutil", ["info", "-plist", d.id], timeout: 10)
            if r.ok, let f = DiskutilParser.wholeDisk(Data(r.stdout.utf8)) { facts[d.id] = f }
        }
        disks = DiskutilParser.merge(disks: disks, facts: facts, containers: containers)

        // TRIM and identity from system_profiler (cached: slow and does not change while the disk stays attached)
        let sp = systemProfilerCached(diskIDs: disks.map(\.id))
        let trims = DiskutilParser.trimSupport(systemProfilerJSON: sp)
        let ids = DiskutilParser.identities(systemProfilerJSON: sp)
        for i in disks.indices {
            disks[i].trimSupported = trims[disks[i].id]
            if let id = ids[disks[i].id] { disks[i].serial = id.serial; disks[i].firmware = id.firmware }
            if let link = linkSpeed(bsd: disks[i].id) { disks[i].linkSpeed = link.text; disks[i].linkSlow = link.slow }
            for v in disks[i].volumes.indices { fillCapacity(&disks[i].volumes[v]) }
        }
        SmartReader.enrich(&disks)
        // Internal first, then by id
        disks.sort { ($0.isInternal ? 0 : 1, $0.id.count, $0.id) < ($1.isInternal ? 0 : 1, $1.id.count, $1.id) }
        return .success(disks)
    }

    public enum CollectError: Error, Equatable { case diskutil(String) }

    nonisolated(unsafe) static var spCache: (key: String, data: Data)?
    static let spLock = NSLock()

    static func systemProfilerCached(diskIDs: [String]) -> Data {
        let key = diskIDs.sorted().joined(separator: ",")
        spLock.lock(); defer { spLock.unlock() }
        if let c = spCache, c.key == key { return c.data }
        let r = CommandRunner.runSync("/usr/sbin/system_profiler", ["-json", "SPNVMeDataType", "SPSerialATADataType", "SPUSBDataType"], timeout: 25)
        let data = Data(r.stdout.utf8)
        if r.ok { spCache = (key, data) }
        return data
    }

    /// Capacity from URL resource values for mounted volumes (APFS: the container's free space).
    static func fillCapacity(_ v: inout VolumeInfo) {
        guard let mp = v.mountPoint, !mp.isEmpty else { return }
        let url = URL(fileURLWithPath: mp)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedFormatDescriptionKey,
                                         .volumeIsReadOnlyKey]
        guard let rv = try? url.resourceValues(forKeys: keys) else { return }
        if v.containerID == nil {
            if let t = rv.volumeTotalCapacity, t > 0 { v.sizeBytes = UInt64(t) }
            if let a = rv.volumeAvailableCapacity { v.freeBytes = UInt64(a) }
            if let f = v.freeBytes { v.usedBytes = v.sizeBytes > f ? v.sizeBytes - f : 0 }
        }
        if let imp = rv.volumeAvailableCapacityForImportantUsage, imp > 0 { v.importantFreeBytes = UInt64(imp) }
        // MBR partition types are ambiguous (type 0x07 is listed as Windows_NTFS for exFAT sticks too): for mounted
        // non-APFS volumes the file system macOS actually mounted wins.
        if v.containerID == nil, let desc = rv.volumeLocalizedFormatDescription, !desc.isEmpty { v.fileSystem = desc }
        else if v.fileSystem == nil { v.fileSystem = rv.volumeLocalizedFormatDescription }
        if rv.volumeIsReadOnly == true { v.writable = false }
    }

    // MARK: IOKit

    /// Statistics of every whole disk, keyed by BSD name.
    public static func counters() -> [String: DiskCounters] {
        var out: [String: DiskCounters] = [:]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(iter) }
        while case let drv = IOIteratorNext(iter), drv != 0 {
            defer { IOObjectRelease(drv) }
            guard let stats = IORegistryEntryCreateCFProperty(drv, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let bsd = NVMeSMARTReader.wholeDiskBSDName(below: drv) else { continue }
            out[bsd] = DiskCounters.parse(stats)
        }
        return out
    }

    /// USB negotiated speed code (IOUSBHostDevice "Device Speed") to a label. Pure.
    public static func usbSpeed(code: Int) -> (text: String, gbps: Double)? {
        switch code {
        case 0: return ("1.5 Mb/s", 0.0015)
        case 1: return ("12 Mb/s", 0.012)
        case 2: return ("480 Mb/s", 0.48)
        case 3: return ("5 Gb/s", 5)
        case 4: return ("10 Gb/s", 10)
        case 5: return ("20 Gb/s", 20)
        default: return nil
        }
    }

    /// Pure: a USB 3 device (bcdUSB ≥ 0x0300) connected at USB 2 speed or below is a slow link.
    public static func isSlowUSB(speedCode: Int, bcdUSB: Int?) -> Bool {
        guard let bcd = bcdUSB else { return false }
        return bcd >= 0x0300 && speedCode <= 2
    }

    /// Thunderbolt lane speed from an IOThunderboltPort "Current Link Speed" code (8 = 10, 4 = 20, 2 = 40 Gb/s per lane)
    /// times the link width (lanes). Pure.
    public static func thunderboltLink(speedCode: Int, width: Int) -> (text: String, gbps: Double)? {
        let lane: Double
        switch speedCode {
        case 8: lane = 10
        case 4: lane = 20
        case 2: lane = 40
        default: return nil
        }
        guard width > 0 else { return nil }
        let total = lane * Double(width)
        return ("Thunderbolt \(Int(total)) Gb/s", total)
    }

    /// Pure: a Thunderbolt link is slow when it runs on fewer lanes than both ends support, or at 10 Gb/s per lane
    /// on a port that supports 20 Gb/s per lane (supported-speed mask bit 0x4).
    public static func isSlowThunderbolt(speedCode: Int, width: Int, supportedSpeedMask: Int?, supportedWidth: Int?) -> Bool {
        if let sw = supportedWidth, sw > width { return true }
        if speedCode == 8, let mask = supportedSpeedMask, mask & 0x4 != 0 { return true }
        return false
    }

    /// Negotiated link of an external disk: USB (Device Speed vs bcdUSB) or Thunderbolt (lane speed and width of the
    /// enclosure's switch). Internal disks and unknown buses return nil.
    static func linkSpeed(bsd: String) -> (text: String, slow: Bool)? {
        guard DiskutilParser.isWholeDiskName(bsd) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, bsd))
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        let opts = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        if let speed = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Device Speed" as CFString, kCFAllocatorDefault, opts) as? NSNumber,
           let label = usbSpeed(code: speed.intValue) {
            let bcd = (IORegistryEntrySearchCFProperty(media, kIOServicePlane, "bcdUSB" as CFString, kCFAllocatorDefault, opts) as? NSNumber)?.intValue
            return ("USB " + label.text, isSlowUSB(speedCode: speed.intValue, bcdUSB: bcd))
        }
        return thunderboltLinkSpeed(media: media)
    }

    /// Walks up from the disk to the first Thunderbolt switch (the enclosure) and reads its connected lane port.
    static func thunderboltLinkSpeed(media: io_registry_entry_t) -> (text: String, slow: Bool)? {
        var entry = media
        IOObjectRetain(entry)
        var depth = 0
        while depth < 64 {
            depth += 1
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(entry)
            entry = parent
            if IOObjectConformsTo(entry, "IOThunderboltSwitch") != 0 {
                defer { IOObjectRelease(entry) }
                return bestLanePort(below: entry)
            }
        }
        IOObjectRelease(entry)
        return nil
    }

    private static func bestLanePort(below sw: io_registry_entry_t) -> (text: String, slow: Bool)? {
        var iter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(sw, kIOServicePlane, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var best: (text: String, gbps: Double, slow: Bool)?
        while case let port = IOIteratorNext(iter), port != 0 {
            defer { IOObjectRelease(port) }
            func num(_ k: String) -> Int? {
                (IORegistryEntryCreateCFProperty(port, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            }
            guard IOObjectConformsTo(port, "IOThunderboltPort") != 0, let code = num("Current Link Speed"), let width = num("Current Link Width"),
                  let link = thunderboltLink(speedCode: code, width: width) else { continue }
            let slow = isSlowThunderbolt(speedCode: code, width: width, supportedSpeedMask: num("Supported Link Speed"), supportedWidth: num("Supported Link Width"))
            if best == nil || link.gbps > best!.gbps { best = (link.text, link.gbps, slow) }
        }
        return best.map { ($0.text, $0.slow) }
    }
}
