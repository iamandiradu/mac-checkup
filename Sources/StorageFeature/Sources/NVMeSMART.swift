import Foundation
import IOKit

/// Pure decoder of the 512-byte NVMe SMART / Health Information log (log page 0x02) and of the
/// 4096-byte Identify Controller structure. Unit-tested with synthetic buffers.
public enum NVMeLogParser {

    static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[o + $1]) << (8 * $1) } }
    /// 128-bit little-endian counter as Double (exact up to 2^53, plenty for these counters).
    static func u128(_ b: [UInt8], _ o: Int) -> Double {
        var v = 0.0
        for i in stride(from: 15, through: 0, by: -1) { v = v * 256 + Double(b[o + i]) }
        return v
    }

    public static func parseHealthLog(_ b: [UInt8]) -> SmartData? {
        guard b.count >= 232 else { return nil }
        var s = SmartData(source: .nvmeInterface)
        s.isNVMe = true
        s.criticalWarning = Int(b[0])
        let k = Double(u16(b, 1))
        if k > 200, k < 400 { s.temperatureC = k - 273.15 }
        s.availableSparePercent = Double(b[3])
        s.spareThresholdPercent = Double(b[4])
        s.percentageUsed = Double(b[5])
        s.dataReadBytes = u128(b, 32) * 512_000
        s.dataWrittenBytes = u128(b, 48) * 512_000
        s.hostReadCommands = u128(b, 64)
        s.hostWriteCommands = u128(b, 80)
        s.controllerBusyMinutes = u128(b, 96)
        s.powerCycles = u128(b, 112)
        s.powerOnHours = u128(b, 128)
        s.unsafeShutdowns = u128(b, 144)
        s.mediaErrors = u128(b, 160)
        s.errorLogEntries = u128(b, 176)
        s.warningTempMinutes = Double(u32(b, 192))
        s.criticalTempMinutes = Double(u32(b, 196))
        s.throttleLightCount = Double(u32(b, 216))
        s.throttleHeavyCount = Double(u32(b, 220))
        // Apple controllers leave some counters at 0: "not reported" rather than 0.
        if s.hostReadCommands == 0 { s.hostReadCommands = nil }
        if s.hostWriteCommands == 0 { s.hostWriteCommands = nil }
        if s.controllerBusyMinutes == 0 { s.controllerBusyMinutes = nil }
        return s
    }

    static func u64(_ b: [UInt8], _ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(b[o + $1]) << (8 * $1) } }

    /// Bytes per error-log entry and the number of entries read (16 entries = 1 KiB).
    public static let errorEntryBytes = 64
    public static let errorEntriesRead = 16

    /// Pure decoder of the NVMe Error Information log (log page 0x01). Empty entries (error count 0) are dropped;
    /// newest (highest error count) first.
    public static func parseErrorLog(_ b: [UInt8]) -> [NVMeErrorEntry] {
        var out: [NVMeErrorEntry] = []
        var o = 0
        while o + errorEntryBytes <= b.count {
            let count = u64(b, o)
            if count != 0 {
                let status = Int(u16(b, o + 12))
                let lba = u64(b, o + 16)
                let ns = Int(u32(b, o + 24))
                out.append(NVMeErrorEntry(errorCount: count, submissionQueue: Int(u16(b, o + 8)), commandID: Int(u16(b, o + 10)),
                                          statusCodeType: (status >> 9) & 0x7, statusCode: (status >> 1) & 0xFF,
                                          lba: lba == 0 || lba == UInt64.max ? nil : lba,
                                          namespace: ns == 0 || ns == 0xFFFF_FFFF ? nil : ns))
            }
            o += errorEntryBytes
        }
        return out.sorted { $0.errorCount > $1.errorCount }
    }

    public struct Identify: Equatable, Sendable {
        public var serial: String
        public var model: String
        public var firmware: String
        public var version: String?
        /// OACS bit 4 (mask 0x10): Device Self-test supported.
        public var supportsSelfTest: Bool
    }

    public static func parseIdentify(_ b: [UInt8]) -> Identify? {
        guard b.count >= 260 else { return nil }
        func str(_ o: Int, _ n: Int) -> String {
            String(decoding: b[o..<(o + n)].filter { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        // Garbage guard: identity strings are printable ASCII.
        guard b[24..<64].allSatisfy({ $0 == 0 || (0x20...0x7E).contains($0) }), b[4..<24].allSatisfy({ $0 == 0 || (0x20...0x7E).contains($0) }) else { return nil }
        let ver = u32(b, 80)
        let version = ver == 0 ? nil : "\(ver >> 16).\((ver >> 8) & 0xFF)"
        let oacs = u16(b, 256)
        return Identify(serial: str(4, 20), model: str(24, 40), firmware: str(64, 8), version: version,
                        supportsSelfTest: oacs & 0x10 != 0)
    }
}

/// Reads the NVMe SMART log through Apple's NVMeSMARTLib plug-in (IONVMeSMARTInterface). Unprivileged.
/// Private interface: every step fails soft and returns nil.
enum NVMeSMARTReader {
    // kIONVMeSMARTUserClientTypeID AA0FA6F9-C2D6-457F-B10B-59A13253292F
    static let userClientType = CFUUIDGetConstantUUIDWithBytes(nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F,
                                                               0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
    // kIONVMeSMARTInterfaceID CCD1DB19-FD9A-4DAF-BF95-12454B230AB6
    static let interfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF,
                                                            0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)
    // kIOCFPlugInInterfaceID C244E858-109C-11D4-91D4-0050E4C6426F
    static let plugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
                                                                  0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)

    typealias QueryFn = @convention(c) (UnsafeMutableRawPointer?, CFUUIDBytes, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    typealias ReleaseFn = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    typealias ReadFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32
    typealias IdentifyFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UInt32) -> Int32
    /// GetLogPage(interface, buffer, logPageID, numberOfDwords − 1). Verified on an Apple Silicon internal SSD with
    /// page 0x02 (numd 127 → 512 bytes); Apple's controller rejects page 0x01, third-party NVMe drives usually return it.
    typealias LogPageFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UInt32, UInt32) -> Int32

    struct Result { var smart: SmartData; var identify: NVMeLogParser.Identify? }

    /// SMART data per whole-disk BSD name for every NVMe SMART capable device.
    /// The plug-in's user client is exclusive: serialize every open (store reload, watchdog, health check).
    static let lock = NSLock()

    static func readAll() -> [String: Result] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: Result] = [:]
        guard let matching = IOServiceMatching("IOService") as NSMutableDictionary? else { return out }
        matching["IOPropertyMatch"] = ["NVMe SMART Capable": true]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(iter) }
        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            guard let bsd = wholeDiskBSDName(below: service) else { continue }
            if let r = read(service: service) { out[bsd] = r }
        }
        return out
    }

    /// First "BSD Name" of a whole-disk IOMedia below the device.
    static func wholeDiskBSDName(below service: io_service_t) -> String? {
        var iter: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(service, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        while case let e = IOIteratorNext(iter), e != 0 {
            defer { IOObjectRelease(e) }
            if IOObjectConformsTo(e, "IOMedia") != 0,
               let whole = IORegistryEntryCreateCFProperty(e, "Whole" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool, whole,
               let name = IORegistryEntryCreateCFProperty(e, "BSD Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                return name
            }
        }
        return nil
    }

    /// Fresh health log of one whole disk (surface-scan watchdog). nil when the plug-in does not answer.
    static func read(bsd: String) -> SmartData? {
        readAll()[bsd]?.smart
    }

    static func read(service: io_service_t) -> Result? {
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, userClientType, plugInInterfaceID, &plugin, &score) == KERN_SUCCESS,
              let plugin, let pluginVT = plugin.pointee else { return nil }
        defer { _ = IODestroyPlugInInterface(plugin) }   // Release() alone keeps the exclusive user client open
        var ifcRaw: UnsafeMutableRawPointer?
        let hr = withUnsafeMutablePointer(to: &ifcRaw) { p -> Int32 in
            pluginVT.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), UnsafeMutablePointer(OpaquePointer(p)))
        }
        guard hr == 0, let ifc = ifcRaw else { return nil }
        // ifc → pointer to vtable pointer. Layout: reserved, QueryInterface, AddRef, Release, (version, revision),
        // SMARTReadData, GetIdentifyData, GetFieldCounters, ScheduleBGRefresh, GetLogPage…
        let vt = ifc.load(as: UnsafeRawPointer.self)
        let release = unsafeBitCast(vt.load(fromByteOffset: 24, as: UnsafeRawPointer.self), to: ReleaseFn.self)
        defer { _ = release(ifc) }
        let readFn = unsafeBitCast(vt.load(fromByteOffset: 40, as: UnsafeRawPointer.self), to: ReadFn.self)
        let identFn = unsafeBitCast(vt.load(fromByteOffset: 48, as: UnsafeRawPointer.self), to: IdentifyFn.self)
        let logFn = unsafeBitCast(vt.load(fromByteOffset: 72, as: UnsafeRawPointer.self), to: LogPageFn.self)

        var log = [UInt8](repeating: 0, count: 512)
        let rr = log.withUnsafeMutableBytes { readFn(ifc, $0.baseAddress) }
        guard rr == KERN_SUCCESS, var smart = NVMeLogParser.parseHealthLog(log) else { return nil }
        var ident = [UInt8](repeating: 0, count: 4096)
        let ir = ident.withUnsafeMutableBytes { identFn(ifc, $0.baseAddress, 0) }
        let id = ir == KERN_SUCCESS ? NVMeLogParser.parseIdentify(ident) : nil
        if let id {
            smart.model = id.model.isEmpty ? nil : id.model
            smart.serial = id.serial.isEmpty ? nil : id.serial
            smart.firmware = id.firmware.isEmpty ? nil : id.firmware
            smart.nvmeVersion = id.version
        }
        // Error information log: only when the health log says there are entries (Apple's controller has none and
        // rejects the page). The buffer is four times the requested size so a misbehaving driver cannot overrun it.
        if (smart.errorLogEntries ?? 0) > 0 {
            let bytes = NVMeLogParser.errorEntryBytes * NVMeLogParser.errorEntriesRead
            var buf = [UInt8](repeating: 0, count: bytes * 4)
            let lr = buf.withUnsafeMutableBytes { logFn(ifc, $0.baseAddress, 0x01, UInt32(bytes / 4 - 1)) }
            if lr == KERN_SUCCESS { smart.errorLog = NVMeLogParser.parseErrorLog(Array(buf.prefix(bytes))) }
        }
        return Result(smart: smart, identify: id)
    }
}
