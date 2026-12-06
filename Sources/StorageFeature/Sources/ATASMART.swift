import Foundation
import IOKit

/// Pure decoders for the ATA SMART structures the IOATASMARTInterface plug-in returns (unit-tested with synthetic
/// buffers): SMART READ DATA (512 bytes), SMART READ THRESHOLDS (512 bytes) and IDENTIFY DEVICE (512 bytes).
public enum ATASmartParser {
    static let entryBytes = 12
    static let entries = 30

    /// Standard attribute names (smartmontools default table), used when the drive is read without smartctl.
    static let names: [Int: String] = [
        0x01: "Raw_Read_Error_Rate", 0x02: "Throughput_Performance", 0x03: "Spin_Up_Time", 0x04: "Start_Stop_Count",
        0x05: "Reallocated_Sector_Ct", 0x07: "Seek_Error_Rate", 0x08: "Seek_Time_Performance", 0x09: "Power_On_Hours",
        0x0A: "Spin_Retry_Count", 0x0B: "Calibration_Retry_Count", 0x0C: "Power_Cycle_Count", 0xAA: "Available_Reservd_Space",
        0xAB: "Program_Fail_Count", 0xAC: "Erase_Fail_Count", 0xAD: "Wear_Leveling_Count", 0xAE: "Unexpect_Power_Loss_Ct",
        0xB1: "Wear_Leveling_Count", 0xB3: "Used_Rsvd_Blk_Cnt_Tot", 0xB5: "Program_Fail_Cnt_Total", 0xB6: "Erase_Fail_Count_Total",
        0xB7: "Runtime_Bad_Block", 0xB8: "End-to-End_Error", 0xBB: "Reported_Uncorrect", 0xBC: "Command_Timeout",
        0xBD: "High_Fly_Writes", 0xBE: "Airflow_Temperature_Cel", 0xBF: "G-Sense_Error_Rate", 0xC0: "Power-Off_Retract_Count",
        0xC1: "Load_Cycle_Count", 0xC2: "Temperature_Celsius", 0xC3: "Hardware_ECC_Recovered", 0xC4: "Reallocated_Event_Count",
        0xC5: "Current_Pending_Sector", 0xC6: "Offline_Uncorrectable", 0xC7: "UDMA_CRC_Error_Count", 0xC8: "Multi_Zone_Error_Rate",
        0xDC: "Disk_Shift", 0xDF: "Load_Retry_Count", 0xE7: "SSD_Life_Left", 0xE8: "Available_Reservd_Space",
        0xE9: "Media_Wearout_Indicator", 0xF0: "Head_Flying_Hours", 0xF1: "Total_LBAs_Written", 0xF2: "Total_LBAs_Read",
    ]

    /// Attribute table from SMART READ DATA, with thresholds when available. Empty slots (id 0) are skipped.
    public static func attributes(data: [UInt8], thresholds: [UInt8]?) -> [SmartAttribute] {
        guard data.count >= 2 + entries * entryBytes else { return [] }
        var thr: [Int: Int] = [:]
        if let t = thresholds, t.count >= 2 + entries * entryBytes {
            for i in 0..<entries {
                let o = 2 + i * entryBytes
                if t[o] != 0 { thr[Int(t[o])] = Int(t[o + 1]) }
            }
        }
        var out: [SmartAttribute] = []
        for i in 0..<entries {
            let o = 2 + i * entryBytes
            let id = Int(data[o])
            guard id != 0 else { continue }
            var raw: Int64 = 0
            for k in 0..<6 { raw |= Int64(data[o + 5 + k]) << (8 * k) }
            var rawString: String?
            if id == 0xC2 || id == 0xBE {
                // Temperature: low byte is the current value, the other bytes often hold min/max.
                raw &= 0xFF
                rawString = String(raw)
            }
            out.append(SmartAttribute(id: id, name: names[id] ?? "Unknown_Attribute", value: Int(data[o + 3]), worst: Int(data[o + 4]),
                                      threshold: thr[id], raw: raw, rawString: rawString))
        }
        return out
    }

    /// Self-test execution status (byte 363) and capability (byte 367 bit 4) from SMART READ DATA.
    public static func selfTest(data: [UInt8]) -> SelfTestInfo? {
        guard data.count >= 368 else { return nil }
        let status = Int(data[363])
        var info = SelfTestInfo(supported: data[367] & 0x10 != 0)
        let code = status >> 4
        if code == 0xF {
            info.running = true
            info.percentRemaining = (status & 0x0F) * 10
        } else {
            info.lastResultPassed = code == 0 ? true : (code == 1 || code == 2) ? nil : false
            info.lastResult = selfTestResultText(code)
        }
        return info
    }

    /// The ATA self-test execution status codes (English, like smartctl's own strings; shown as secondary text).
    static func selfTestResultText(_ code: Int) -> String {
        switch code {
        case 0: return "Completed without error"
        case 1: return "Aborted by host"
        case 2: return "Interrupted by host reset"
        case 3: return "Fatal error, test not completed"
        case 4: return "Completed with an unknown failure"
        case 5: return "Completed: electrical failure"
        case 6: return "Completed: servo/seek failure"
        case 7: return "Completed: read failure"
        case 8: return "Completed: handling damage"
        default: return "Status \(code)"
        }
    }

    public struct Identify: Equatable, Sendable {
        public var model: String
        public var serial: String
        public var firmware: String
    }

    /// IDENTIFY DEVICE strings (byte-swapped ATA words).
    public static func identify(_ b: [UInt8]) -> Identify? {
        guard b.count >= 94 else { return nil }
        func str(_ o: Int, _ n: Int) -> String {
            var bytes: [UInt8] = []
            var i = o
            while i + 1 < o + n { bytes.append(b[i + 1]); bytes.append(b[i]); i += 2 }
            guard bytes.allSatisfy({ $0 == 0 || (0x20...0x7E).contains($0) }) else { return "" }
            return String(decoding: bytes.filter { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        let id = Identify(model: str(54, 40), serial: str(20, 20), firmware: str(46, 8))
        return id.model.isEmpty && id.serial.isEmpty ? nil : id
    }

    /// SmartData from the three structures and the SMART RETURN STATUS result.
    public static func smartData(data: [UInt8], thresholds: [UInt8]?, identify: [UInt8]?, thresholdExceeded: Bool?) -> SmartData? {
        let attrs = attributes(data: data, thresholds: thresholds)
        guard !attrs.isEmpty else { return nil }
        var s = SmartData(source: .ataInterface, attributes: attrs)
        s.isNVMe = false
        s.overallOK = thresholdExceeded.map { !$0 }
        if let t = s.attribute(0xC2) ?? s.attribute(0xBE), t.raw > 0, t.raw < 120 { s.temperatureC = Double(t.raw) }
        if let p = s.attribute(9) { s.powerOnHours = Double(p.raw & 0xFFFF_FFFF) }
        if let p = s.attribute(12) { s.powerCycles = Double(p.raw) }
        if let w = s.attribute(0xF1) { s.dataWrittenBytes = Double(w.raw) * 512 }
        if let r = s.attribute(0xF2) { s.dataReadBytes = Double(r.raw) * 512 }
        if let wear = s.attribute(0xE7) ?? s.attribute(0xB1) ?? s.attribute(0xAD), let v = wear.value, v > 0, v <= 100 {
            s.percentageUsed = Double(100 - v)
        }
        s.selfTest = selfTest(data: data)
        if let ident = identify.flatMap(Self.identify) {
            s.model = ident.model.isEmpty ? nil : ident.model
            s.serial = ident.serial.isEmpty ? nil : ident.serial
            s.firmware = ident.firmware.isEmpty ? nil : ident.firmware
        }
        return s
    }
}

/// Reads ATA SMART data through Apple's ATASMARTLib plug-in (IOATASMARTInterface) for drives that publish
/// "SMART Capable" (SATA drives on an AHCI controller, for example in a Thunderbolt enclosure). Unprivileged.
/// Private interface: every step fails soft. USB enclosures do not publish it; smartctl covers those when installed.
enum ATASMARTReader {
    // kIOATASMARTUserClientTypeID 24514B7A-2804-11D6-8A02-003065704866
    static let userClientType = CFUUIDGetConstantUUIDWithBytes(nil, 0x24, 0x51, 0x4B, 0x7A, 0x28, 0x04, 0x11, 0xD6,
                                                               0x8A, 0x02, 0x00, 0x30, 0x65, 0x70, 0x48, 0x66)
    // kIOATASMARTInterfaceID 08ABE21C-20D4-11D6-8DF6-0003935A76B2
    static let interfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0x08, 0xAB, 0xE2, 0x1C, 0x20, 0xD4, 0x11, 0xD6,
                                                            0x8D, 0xF6, 0x00, 0x03, 0x93, 0x5A, 0x76, 0xB2)

    // Vtable after IUNKNOWN_C_GUTS (reserved, QueryInterface, AddRef, Release) and version/revision:
    // 40 SMARTEnableDisableOperations, 48 SMARTEnableDisableAutosave, 56 SMARTReturnStatus,
    // 64 SMARTExecuteOffLineImmediate, 72 SMARTReadData, 80 SMARTValidateReadData, 88 SMARTReadDataThresholds,
    // 96 SMARTReadLogDirectory, 104 SMARTReadLogAtAddress, 112 SMARTWriteLogAtAddress, 120 GetATAIdentifyData.
    typealias ReleaseFn = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    typealias StatusFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt8>?) -> Int32
    typealias ExecFn = @convention(c) (UnsafeMutableRawPointer?, UInt8) -> Int32
    typealias ReadFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32
    typealias IdentifyFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UInt32, UnsafeMutablePointer<UInt32>?) -> Int32

    /// The user client is exclusive: one open at a time.
    static let lock = NSLock()

    /// SMART data per whole-disk BSD name for every "SMART Capable" ATA device.
    static func readAll() -> [String: SmartData] {
        var out: [String: SmartData] = [:]
        forEachDevice { bsd, ifc, vt in
            if let s = read(ifc: ifc, vt: vt) { out[bsd] = s }
            return false
        }
        return out
    }

    static func read(bsd: String) -> SmartData? {
        var result: SmartData?
        forEachDevice { name, ifc, vt in
            guard name == bsd else { return false }
            result = read(ifc: ifc, vt: vt)
            return true
        }
        return result
    }

    /// Starts the drive's own short or extended self-test (SMART EXECUTE OFF-LINE IMMEDIATE). Read-only for user data.
    static func startSelfTest(bsd: String, extended: Bool) -> Bool {
        var ok = false
        forEachDevice { name, ifc, vt in
            guard name == bsd else { return false }
            let exec = unsafeBitCast(vt.load(fromByteOffset: 64, as: UnsafeRawPointer.self), to: ExecFn.self)
            ok = exec(ifc, extended ? 1 : 0) == KERN_SUCCESS
            return true
        }
        return ok
    }

    private static func read(ifc: UnsafeMutableRawPointer, vt: UnsafeRawPointer) -> SmartData? {
        let status = unsafeBitCast(vt.load(fromByteOffset: 56, as: UnsafeRawPointer.self), to: StatusFn.self)
        let readData = unsafeBitCast(vt.load(fromByteOffset: 72, as: UnsafeRawPointer.self), to: ReadFn.self)
        let readThr = unsafeBitCast(vt.load(fromByteOffset: 88, as: UnsafeRawPointer.self), to: ReadFn.self)
        let ident = unsafeBitCast(vt.load(fromByteOffset: 120, as: UnsafeRawPointer.self), to: IdentifyFn.self)
        var data = [UInt8](repeating: 0, count: 512)
        guard data.withUnsafeMutableBytes({ readData(ifc, $0.baseAddress) }) == KERN_SUCCESS else { return nil }
        var thr = [UInt8](repeating: 0, count: 512)
        let thrOK = thr.withUnsafeMutableBytes { readThr(ifc, $0.baseAddress) } == KERN_SUCCESS
        var exceeded: UInt8 = 0
        let statusOK = status(ifc, &exceeded) == KERN_SUCCESS
        var idBuf = [UInt8](repeating: 0, count: 512)
        var outSize: UInt32 = 0
        let idOK = idBuf.withUnsafeMutableBytes { ident(ifc, $0.baseAddress, 512, &outSize) } == KERN_SUCCESS
        return ATASmartParser.smartData(data: data, thresholds: thrOK ? thr : nil, identify: idOK ? idBuf : nil,
                                        thresholdExceeded: statusOK ? exceeded != 0 : nil)
    }

    /// Opens the plug-in of every "SMART Capable" device and calls `body(bsd, interface, vtable)` until it returns true.
    private static func forEachDevice(_ body: (String, UnsafeMutableRawPointer, UnsafeRawPointer) -> Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let matching = IOServiceMatching("IOService") as NSMutableDictionary? else { return }
        matching["IOPropertyMatch"] = ["SMART Capable": true]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iter) }
        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            guard let bsd = NVMeSMARTReader.wholeDiskBSDName(below: service) else { continue }
            var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
            var score: Int32 = 0
            guard IOCreatePlugInInterfaceForService(service, userClientType, NVMeSMARTReader.plugInInterfaceID, &plugin, &score) == KERN_SUCCESS,
                  let plugin, let pluginVT = plugin.pointee else { continue }
            defer { _ = IODestroyPlugInInterface(plugin) }   // Release() alone keeps the exclusive user client open
            var ifcRaw: UnsafeMutableRawPointer?
            let hr = withUnsafeMutablePointer(to: &ifcRaw) { p -> Int32 in
                pluginVT.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), UnsafeMutablePointer(OpaquePointer(p)))
            }
            guard hr == 0, let ifc = ifcRaw else { continue }
            let vt = ifc.load(as: UnsafeRawPointer.self)
            let release = unsafeBitCast(vt.load(fromByteOffset: 24, as: UnsafeRawPointer.self), to: ReleaseFn.self)
            let stop = body(bsd, ifc, vt)
            _ = release(ifc)
            if stop { return }
        }
    }
}
