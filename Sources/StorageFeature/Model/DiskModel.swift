import Foundation
import CheckupCore

/// One mounted or unmounted volume carried by a physical disk (APFS volume, HFS+/exFAT/FAT partition).
public struct VolumeInfo: Identifiable, Codable, Equatable, Hashable, Sendable {
    /// BSD name, e.g. "disk3s5".
    public var id: String
    public var name: String
    public var mountPoint: String?
    /// "APFS", "ExFAT", "MS-DOS FAT32", "HFS+"…
    public var fileSystem: String?
    /// Size of the volume. For APFS this is the container size (volumes share it).
    public var sizeBytes: UInt64
    /// Space this volume uses (APFS CapacityInUse, else size − free).
    public var usedBytes: UInt64?
    /// Free space. For APFS this is the container free space, never summed per volume.
    public var freeBytes: UInt64?
    /// Free space for important use (includes purgeable), from URL resource values when mounted.
    public var importantFreeBytes: UInt64?
    /// APFS roles ("System", "Data", "Preboot", "Recovery", "VM", "Update").
    public var roles: [String] = []
    /// APFS container reference (disk3) when the volume lives in a container.
    public var containerID: String?
    public var isSealedSystem: Bool = false
    public var isLocked: Bool = false
    public var isEncrypted: Bool = false
    public var fileVault: Bool = false
    /// FileVault conversion in progress (CryptoMigrationOn).
    public var encryptionInProgress: Bool = false
    /// Volume macOS hides (iSCPreboot, xART, Hardware…).
    public var isOSInternal: Bool = false
    public var snapshotCount: Int = 0
    public var writable: Bool = true

    public init(id: String, name: String, mountPoint: String? = nil, fileSystem: String? = nil, sizeBytes: UInt64,
                usedBytes: UInt64? = nil, freeBytes: UInt64? = nil) {
        self.id = id; self.name = name; self.mountPoint = mountPoint; self.fileSystem = fileSystem
        self.sizeBytes = sizeBytes; self.usedBytes = usedBytes; self.freeBytes = freeBytes
    }

    /// Purgeable space = important-use free − plain free.
    public var purgeableBytes: UInt64? {
        guard let imp = importantFreeBytes, let free = freeBytes, imp > free else { return nil }
        return imp - free
    }
    /// 0…1, nil when unknown.
    public var freeFraction: Double? {
        guard sizeBytes > 0, let f = freeBytes else { return nil }
        return min(1, Double(f) / Double(sizeBytes))
    }
    public var isAPFS: Bool { containerID != nil || (fileSystem ?? "").uppercased().contains("APFS") }
    /// Volumes the user sees (Macintosh HD, Data, external volumes), not Preboot/VM/Update.
    public var isUserFacing: Bool {
        if isOSInternal { return false }
        let hidden: Set<String> = ["Preboot", "Recovery", "VM", "Update", "Hardware", "xART", "Installer", "Prelinked"]
        if roles.contains(where: { hidden.contains($0) }) { return false }
        if roles.isEmpty, ["Preboot", "Recovery", "VM", "Update"].contains(name) { return false }
        return true
    }
}

/// APFS container (synthesized disk) with its physical store(s).
public struct APFSContainer: Identifiable, Codable, Equatable, Sendable {
    public var id: String                 // disk3
    public var physicalStores: [String]   // disk0s2
    public var capacityBytes: UInt64
    public var freeBytes: UInt64
    public var volumes: [APFSVolumeEntry]
    public init(id: String, physicalStores: [String], capacityBytes: UInt64, freeBytes: UInt64, volumes: [APFSVolumeEntry]) {
        self.id = id; self.physicalStores = physicalStores; self.capacityBytes = capacityBytes; self.freeBytes = freeBytes; self.volumes = volumes
    }
}

public struct APFSVolumeEntry: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var roles: [String]
    public var usedBytes: UInt64
    public var locked: Bool
    public var encrypted: Bool
    public var fileVault: Bool
    public var cryptoMigration: Bool
}

public enum SmartSource: String, Codable, Sendable {
    /// IONVMeSMARTInterface plug-in (internal Apple SSD, Thunderbolt NVMe).
    case nvmeInterface
    /// `diskutil info` SMART dictionary (the same NVMe log, exposed by macOS).
    case diskutil
    /// IOATASMARTInterface plug-in (SATA drives on an AHCI controller, e.g. in a Thunderbolt enclosure).
    case ataInterface
    /// smartctl JSON (external SATA via SAT, USB bridges, self-tests).
    case smartctl
    /// Only the pass/fail SMART status from system_profiler / diskutil.
    case systemProfiler
    case none
}

/// ATA SMART attribute (external SATA drives through smartctl).
public struct SmartAttribute: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var name: String
    public var value: Int?
    public var worst: Int?
    public var threshold: Int?
    public var raw: Int64
    public var rawString: String?
    public var whenFailed: String?
    public init(id: Int, name: String, value: Int? = nil, worst: Int? = nil, threshold: Int? = nil, raw: Int64 = 0, rawString: String? = nil, whenFailed: String? = nil) {
        self.id = id; self.name = name; self.value = value; self.worst = worst; self.threshold = threshold; self.raw = raw; self.rawString = rawString; self.whenFailed = whenFailed
    }
}

/// Self-test capabilities and the last log entry (smartctl only).
public struct SelfTestInfo: Codable, Equatable, Sendable {
    public var supported: Bool
    public var running: Bool = false
    public var percentRemaining: Int?
    public var lastResult: String?
    public var lastResultPassed: Bool?
    public var lastResultHours: Int?
}

/// One entry of the NVMe error information log (log page 0x01, 64 bytes per entry).
public struct NVMeErrorEntry: Codable, Equatable, Sendable {
    /// Running error count of the controller (unique per entry).
    public var errorCount: UInt64
    public var submissionQueue: Int
    public var commandID: Int
    /// Status Code Type (bits 9–11 of the status field).
    public var statusCodeType: Int
    /// Status Code (bits 1–8 of the status field).
    public var statusCode: Int
    public var lba: UInt64?
    public var namespace: Int?
    public init(errorCount: UInt64, submissionQueue: Int, commandID: Int, statusCodeType: Int, statusCode: Int, lba: UInt64? = nil, namespace: Int? = nil) {
        self.errorCount = errorCount; self.submissionQueue = submissionQueue; self.commandID = commandID
        self.statusCodeType = statusCodeType; self.statusCode = statusCode; self.lba = lba; self.namespace = namespace
    }
    /// Media and data integrity errors (status code type 2): the entries that point at the flash itself.
    public var isMediaError: Bool { statusCodeType == 2 }
}

/// Health data of one disk. Every field is optional: unreadable values are hidden, never invented.
public struct SmartData: Codable, Equatable, Sendable {
    public var source: SmartSource
    public var isNVMe: Bool = true
    /// SMART overall status (Verified = true, Failing = false).
    public var overallOK: Bool?
    public var temperatureC: Double?
    public var percentageUsed: Double?
    public var availableSparePercent: Double?
    public var spareThresholdPercent: Double?
    public var dataWrittenBytes: Double?
    public var dataReadBytes: Double?
    public var hostReadCommands: Double?
    public var hostWriteCommands: Double?
    public var controllerBusyMinutes: Double?
    public var powerOnHours: Double?
    public var powerCycles: Double?
    public var unsafeShutdowns: Double?
    public var mediaErrors: Double?
    public var errorLogEntries: Double?
    public var warningTempMinutes: Double?
    public var criticalTempMinutes: Double?
    public var throttleLightCount: Double?
    public var throttleHeavyCount: Double?
    public var criticalWarning: Int?
    public var attributes: [SmartAttribute] = []
    // Identify data
    public var model: String?
    public var serial: String?
    public var firmware: String?
    public var nvmeVersion: String?
    public var selfTest: SelfTestInfo?
    /// NVMe error information log (log page 0x01), newest first, when the drive returns it.
    public var errorLog: [NVMeErrorEntry]?
    /// Why only part of the data is available (smartctl's own message, "basic status only").
    public var limitation: String?

    public init(source: SmartSource, attributes: [SmartAttribute] = []) {
        self.source = source; self.attributes = attributes
    }

    public var hasDetail: Bool {
        percentageUsed != nil || availableSparePercent != nil || mediaErrors != nil || !attributes.isEmpty || criticalWarning != nil
    }
    public func attribute(_ id: Int) -> SmartAttribute? { attributes.first { $0.id == id } }
}

public enum DiskKind: String, Codable, Sendable {
    case appleInternal, internalSSD, externalNVMe, externalSSD, hdd, usbStick, sdCard, unknown
    public var symbol: String {
        switch self {
        case .appleInternal, .internalSSD: return "internaldrive"
        case .externalNVMe, .externalSSD: return "externaldrive"
        case .hdd: return "externaldrive.badge.timemachine"
        case .usbStick: return "mediastick"
        case .sdCard: return "sdcard"
        case .unknown: return "externaldrive"
        }
    }
}

public struct PhysicalDisk: Identifiable, Codable, Equatable, Sendable {
    /// Whole-disk BSD name, e.g. "disk0".
    public var id: String
    public var model: String
    public var sizeBytes: UInt64
    public var isInternal: Bool
    public var isSolidState: Bool
    /// "Apple Fabric", "PCI-Express", "USB", "Thunderbolt", "SATA", "Secure Digital".
    public var busProtocol: String
    public var removable: Bool
    public var volumes: [VolumeInfo]
    public var smart: SmartData?
    public var serial: String?
    public var firmware: String?
    /// "GUID", "MBR", "APFS".
    public var partitionScheme: String?
    /// diskutil SMARTStatus ("Verified", "Failing", "Not Supported").
    public var smartStatus: String?
    /// "Yes"/"No" from system_profiler, nil when unknown.
    public var trimSupported: Bool?
    /// Negotiated link (USB "5 Gb/s", Thunderbolt "40 Gb/s").
    public var linkSpeed: String?
    public var linkSlow: Bool = false
    public var partitions: [PartitionEntry] = []

    public init(id: String, model: String, sizeBytes: UInt64, isInternal: Bool, isSolidState: Bool, busProtocol: String,
                removable: Bool, volumes: [VolumeInfo] = [], smart: SmartData? = nil) {
        self.id = id; self.model = model; self.sizeBytes = sizeBytes; self.isInternal = isInternal; self.isSolidState = isSolidState
        self.busProtocol = busProtocol; self.removable = removable; self.volumes = volumes; self.smart = smart
    }

    public var kind: DiskKind {
        let bus = busProtocol.lowercased()
        if isInternal && bus.contains("apple fabric") { return .appleInternal }
        if isInternal { return isSolidState ? .internalSSD : .hdd }
        if bus.contains("secure digital") || model.lowercased().contains("sd card") || model.lowercased().contains("sdxc") { return .sdCard }
        if !isSolidState && (bus.contains("usb") || bus.contains("sata") || bus.contains("thunderbolt")) && sizeBytes > 300_000_000_000 && !removable { return .hdd }
        if bus.contains("pci") || bus.contains("nvme") || bus.contains("thunderbolt") { return .externalNVMe }
        if bus.contains("usb") && (removable || sizeBytes < 260_000_000_000) && !isSolidState { return .usbStick }
        if isSolidState { return .externalSSD }
        return .unknown
    }
    public var isRotational: Bool { kind == .hdd }
    /// Boot disk: carries the "/" volume.
    public var isBootDisk: Bool { volumes.contains { $0.mountPoint == "/" || $0.roles.contains("System") && $0.isSealedSystem } }
    /// Mounted, user-facing volumes.
    public var userVolumes: [VolumeInfo] { volumes.filter { $0.isUserFacing } }
    /// Short display: "APPLE SSD AP0512Z · 500 GB".
    public var title: String { "\(model) · \(Format.bytes(sizeBytes))" }
    /// History key: serial (+ model for USB, adapters share serials), else model + size.
    public var historyKey: String {
        let base: String
        if let s = serial, !s.isEmpty {
            base = busProtocol.lowercased().contains("usb") ? "\(model)-\(s)" : s
        } else {
            base = "\(model)-\(sizeBytes)"
        }
        return String(base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" })
    }
}

/// Partition entry (classic partition map for non-APFS disks, or physical store for APFS).
public struct PartitionEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var content: String
    public var sizeBytes: UInt64
    public var volumeName: String?
}

/// One saved SMART reading (SMART history).
public struct SmartSample: Codable, Equatable, Sendable {
    public var date: Date
    public var percentageUsed: Double?
    public var availableSpare: Double?
    public var mediaErrors: Double?
    public var criticalWarning: Int?
    public var dataWrittenBytes: Double?
    public var temperatureC: Double?
    public var reallocated: Double?
    public var pending: Double?
    /// Set when the sample stores a surface-scan result: unreadable blocks found.
    public var surfaceScanBadBlocks: Int?

    public init(date: Date = Date(), percentageUsed: Double? = nil, availableSpare: Double? = nil, mediaErrors: Double? = nil,
                criticalWarning: Int? = nil, dataWrittenBytes: Double? = nil, temperatureC: Double? = nil,
                reallocated: Double? = nil, pending: Double? = nil, surfaceScanBadBlocks: Int? = nil) {
        self.date = date; self.percentageUsed = percentageUsed; self.availableSpare = availableSpare; self.mediaErrors = mediaErrors
        self.criticalWarning = criticalWarning; self.dataWrittenBytes = dataWrittenBytes; self.temperatureC = temperatureC
        self.reallocated = reallocated; self.pending = pending; self.surfaceScanBadBlocks = surfaceScanBadBlocks
    }

    public init(smart s: SmartData, date: Date = Date()) {
        self.init(date: date, percentageUsed: s.percentageUsed, availableSpare: s.availableSparePercent, mediaErrors: s.mediaErrors,
                  criticalWarning: s.criticalWarning, dataWrittenBytes: s.dataWrittenBytes, temperatureC: s.temperatureC,
                  reallocated: s.attribute(5).map { Double($0.raw) }, pending: s.attribute(0xC5).map { Double($0.raw) })
    }
}

public struct EnduranceForecast: Equatable, Sendable {
    public var bytesPerDay: Double
    public var yearsLeft: Double
}
