import Foundation
import IOKit

/// Wear facts of the internal NVMe SSD for the Dashboard health score (critical warning, available spare,
/// percentage used). Read through Apple's NVMeSMARTLib plug-in (IONVMeSMARTInterface), which works
/// unprivileged on Apple silicon. Private interface: every step fails soft and returns nil.
/// (The Storage module has its own full SMART reader; modules do not depend on each other.)
struct NVMeHealth: Equatable, Codable {
    var criticalWarning: Int
    var availableSparePercent: Double
    var spareThresholdPercent: Double
    var percentageUsed: Double

    /// Pure: decodes the 512-byte NVMe SMART / Health Information log (log page 0x02).
    static func parse(_ b: [UInt8]) -> NVMeHealth? {
        guard b.count >= 6 else { return nil }
        // An all-zero buffer means the read did not fill it.
        guard b.prefix(64).contains(where: { $0 != 0 }) else { return nil }
        return NVMeHealth(criticalWarning: Int(b[0]), availableSparePercent: Double(b[3]),
                          spareThresholdPercent: Double(b[4]), percentageUsed: Double(b[5]))
    }

    /// Health score penalty (0…100 points) for the storage sub-score.
    var scorePenalty: Int {
        var p = 0
        if criticalWarning != 0 { p += 60 }
        if spareThresholdPercent > 0, availableSparePercent < spareThresholdPercent { p += 40 }
        if percentageUsed >= 100 { p += 40 } else if percentageUsed >= 90 { p += 25 } else if percentageUsed >= 70 { p += 10 }
        return min(100, p)
    }

    /// True when the drive reports a problem on its own (critical warning or spare below threshold).
    var failing: Bool {
        criticalWarning != 0 || (spareThresholdPercent > 0 && availableSparePercent < spareThresholdPercent)
    }
}

enum NVMeHealthReader {
    // kIONVMeSMARTUserClientTypeID AA0FA6F9-C2D6-457F-B10B-59A13253292F
    private static let userClientType = CFUUIDGetConstantUUIDWithBytes(nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F,
                                                                       0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
    // kIONVMeSMARTInterfaceID CCD1DB19-FD9A-4DAF-BF95-12454B230AB6
    private static let interfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF,
                                                                    0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)
    // kIOCFPlugInInterfaceID C244E858-109C-11D4-91D4-0050E4C6426F
    private static let plugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
                                                                          0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)

    private typealias ReleaseFn = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    private typealias ReadFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32

    /// Health log of the first internal NVMe SMART capable device (the built-in SSD). Call off the main thread.
    static func readInternal() -> NVMeHealth? {
        guard let matching = IOServiceMatching("IOService") as NSMutableDictionary? else { return nil }
        matching["IOPropertyMatch"] = ["NVMe SMART Capable": true]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var first: NVMeHealth?
        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            guard let h = read(service: service) else { continue }
            if isInternal(service) { return h }
            if first == nil { first = h }
        }
        return first
    }

    private static func isInternal(_ service: io_service_t) -> Bool {
        guard let chars = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "Protocol Characteristics" as CFString,
                                                          kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
                as? [String: Any],
              let location = chars["Physical Interconnect Location"] as? String else { return true }
        return location == "Internal"
    }

    private static func read(service: io_service_t) -> NVMeHealth? {
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, userClientType, plugInInterfaceID, &plugin, &score) == KERN_SUCCESS,
              let plugin, let pluginVT = plugin.pointee else { return nil }
        defer { _ = pluginVT.pointee.Release(plugin) }
        var ifcRaw: UnsafeMutableRawPointer?
        let hr = withUnsafeMutablePointer(to: &ifcRaw) { p -> Int32 in
            pluginVT.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), UnsafeMutablePointer(OpaquePointer(p)))
        }
        guard hr == 0, let ifc = ifcRaw else { return nil }
        // Vtable: reserved, QueryInterface, AddRef, Release, (version, revision), SMARTReadData, …
        let vt = ifc.load(as: UnsafeRawPointer.self)
        let release = unsafeBitCast(vt.load(fromByteOffset: 24, as: UnsafeRawPointer.self), to: ReleaseFn.self)
        defer { _ = release(ifc) }
        let readFn = unsafeBitCast(vt.load(fromByteOffset: 40, as: UnsafeRawPointer.self), to: ReadFn.self)
        var log = [UInt8](repeating: 0, count: 512)
        let rr = log.withUnsafeMutableBytes { readFn(ifc, $0.baseAddress) }
        guard rr == KERN_SUCCESS else { return nil }
        return NVMeHealth.parse(log)
    }
}
