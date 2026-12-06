import Foundation
import IOKit
import CryptoKit

/// Static facts about this Mac that many modules need. Read once (cheap sysctl/IORegistry calls only).
public struct MachineInfo: Sendable {
    public enum FormFactor: String, Sendable { case macBookAir, macBookPro, macMini, iMac, macStudio, macPro, unknown }

    public let modelIdentifier: String      // "Mac16,1"
    public let chipName: String             // "Apple M4 Pro"
    public let marketingName: String?       // IODeviceTree product-name when present
    public let physicalMemoryBytes: UInt64
    public let performanceCores: Int        // hw.perflevel0.logicalcpu
    public let efficiencyCores: Int         // hw.perflevel1.logicalcpu (0 when the chip has one level)
    public let logicalCores: Int
    public let hasBattery: Bool
    public let formFactor: FormFactor
    /// SHA-256 (first 16 hex chars) of IOPlatformUUID. Never the raw UUID or serial.
    public let machineID: String
    public let bootTime: Date?

    public static let current = MachineInfo.read()

    public var isLaptop: Bool { formFactor == .macBookAir || formFactor == .macBookPro || hasBattery }
    public var hasFans: Bool { formFactor != .macBookAir }
    public var uptime: TimeInterval { bootTime.map { Date().timeIntervalSince($0) } ?? ProcessInfo.processInfo.systemUptime }

    static func read() -> MachineInfo {
        let model = Sysctl.string("hw.model") ?? "Mac"
        let chip = Sysctl.string("machdep.cpu.brand_string") ?? "Apple silicon"
        let levels = Sysctl.int("hw.nperflevels") ?? 1
        let p = Sysctl.int("hw.perflevel0.logicalcpu") ?? (Sysctl.int("hw.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount)
        let e = levels > 1 ? (Sysctl.int("hw.perflevel1.logicalcpu") ?? 0) : 0
        let logical = Sysctl.int("hw.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount
        let mem = UInt64(Sysctl.int64("hw.memsize") ?? Int64(ProcessInfo.processInfo.physicalMemory))
        let product = IORegistry.stringProperty(path: "IODeviceTree:/product", key: "product-name")
        let uuid = IORegistry.platformExpertString("IOPlatformUUID") ?? model
        let digest = SHA256.hash(data: Data(uuid.utf8)).map { String(format: "%02x", $0) }.joined()
        let battery = IORegistry.serviceExists(className: "AppleSmartBattery")
        var boot: Date?
        var tv = timeval(); var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0, tv.tv_sec > 0 {
            boot = Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))
        }
        return MachineInfo(modelIdentifier: model, chipName: chip, marketingName: product, physicalMemoryBytes: mem,
                           performanceCores: p, efficiencyCores: e, logicalCores: logical, hasBattery: battery,
                           formFactor: formFactor(model: model, product: product, hasBattery: battery),
                           machineID: String(digest.prefix(16)), bootTime: boot)
    }

    /// Pure helper (unit-tested): derives the form factor from the model identifier / marketing name.
    public static func formFactor(model: String, product: String?, hasBattery: Bool) -> FormFactor {
        let text = ((product ?? "") + " " + model).lowercased()
        if text.contains("macbook air") || text.contains("macbookair") { return .macBookAir }
        if text.contains("macbook pro") || text.contains("macbookpro") { return .macBookPro }
        if text.contains("mac mini") || text.contains("macmini") { return .macMini }
        if text.contains("imac") { return .iMac }
        if text.contains("mac studio") { return .macStudio }
        if text.contains("mac pro") || text.contains("macpro") { return .macPro }
        return hasBattery ? .macBookPro : .unknown
    }
}

/// Small sysctl helpers.
public enum Sysctl {
    public static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }
    public static func int64(_ name: String) -> Int64? {
        var value: Int64 = 0; var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        if size == 4 { return Int64(Int32(truncatingIfNeeded: value)) }
        return value
    }
    public static func int(_ name: String) -> Int? { int64(name).map(Int.init) }
}

/// Small IORegistry helpers shared by modules (read-only).
public enum IORegistry {
    public static func serviceExists(className: String) -> Bool {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        guard s != 0 else { return false }
        IOObjectRelease(s)
        return true
    }

    /// All properties of the first service matching an IOKit class name.
    public static func properties(className: String) -> [String: Any]? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        return properties(of: s)
    }

    /// Properties of every service matching a class name.
    public static func allProperties(className: String) -> [[String: Any]] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var out: [[String: Any]] = []
        while case let s = IOIteratorNext(iter), s != 0 {
            if let p = properties(of: s) { out.append(p) }
            IOObjectRelease(s)
        }
        return out
    }

    /// Properties of every service whose registry NAME matches (e.g. "pmgr").
    public static func allProperties(named name: String) -> [[String: Any]] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching(name), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var out: [[String: Any]] = []
        while case let s = IOIteratorNext(iter), s != 0 {
            if let p = properties(of: s) { out.append(p) }
            IOObjectRelease(s)
        }
        return out
    }

    public static func properties(of entry: io_registry_entry_t) -> [String: Any]? {
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = unmanaged?.takeRetainedValue() as? [String: Any] else { return nil }
        return dict
    }

    /// Property of a registry path such as "IODeviceTree:/product". Data values are decoded as C strings.
    public static func stringProperty(path: String, key: String) -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        if let s = value as? String { return s }
        if let d = value as? Data {
            return String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
        }
        return nil
    }

    public static func platformExpertString(_ key: String) -> String? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }
}
