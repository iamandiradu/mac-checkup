import Foundation

/// Facts about a whole disk from `diskutil info -plist diskN`.
public struct WholeDiskFacts: Equatable, Sendable {
    public var id: String
    public var model: String
    public var sizeBytes: UInt64
    public var isInternal: Bool
    public var isSolidState: Bool
    public var busProtocol: String
    public var removable: Bool
    public var isVirtual: Bool
    public var smartStatus: String?
    public var partitionScheme: String?
    public var smart: SmartData?
    public var deviceTreePath: String?
}

/// Pure parsers for diskutil property lists (unit-tested with captured fixtures).
public enum DiskutilParser {

    static func plist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    static func u64(_ v: Any?) -> UInt64? {
        switch v {
        case let n as NSNumber: return n.int64Value >= 0 ? UInt64(n.int64Value) : nil
        case let s as String: return UInt64(s)
        default: return nil
        }
    }
    static func dbl(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    /// Physical disks from `diskutil list -plist`. Synthesized APFS containers are folded into the disk
    /// that holds their physical store (disk3 → disk0 via APFSPhysicalStores). Disk-level facts (model, bus,
    /// internal) are filled later from `info`.
    public static func list(_ data: Data) -> [PhysicalDisk] {
        guard let root = plist(data), let all = root["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        var disks: [PhysicalDisk] = []
        var storeOwner: [String: String] = [:]     // disk0s2 → disk0
        // Pass 1: real whole disks (no APFSPhysicalStores key)
        for entry in all where entry["APFSPhysicalStores"] == nil {
            guard let id = entry["DeviceIdentifier"] as? String else { continue }
            var d = PhysicalDisk(id: id, model: "", sizeBytes: u64(entry["Size"]) ?? 0, isInternal: false, isSolidState: false,
                                 busProtocol: "", removable: false)
            let content = entry["Content"] as? String ?? ""
            d.partitionScheme = scheme(content)
            for p in entry["Partitions"] as? [[String: Any]] ?? [] {
                guard let pid = p["DeviceIdentifier"] as? String else { continue }
                storeOwner[pid] = id
                let pContent = p["Content"] as? String ?? ""
                d.partitions.append(PartitionEntry(id: pid, content: pContent, sizeBytes: u64(p["Size"]) ?? 0, volumeName: p["VolumeName"] as? String))
                // Non-APFS partitions with a file system become volumes directly.
                if !pContent.hasPrefix("Apple_APFS") && pContent != "EFI" && pContent != "Apple_Boot" {
                    if p["VolumeName"] != nil || p["MountPoint"] != nil {
                        var v = VolumeInfo(id: pid, name: p["VolumeName"] as? String ?? pid, mountPoint: p["MountPoint"] as? String,
                                           fileSystem: fsName(content: pContent), sizeBytes: u64(p["Size"]) ?? 0)
                        v.isOSInternal = (p["OSInternal"] as? Bool) ?? false
                        d.volumes.append(v)
                    }
                }
            }
            // Whole disk formatted without a partition map (some sticks): the disk itself is the volume.
            if (entry["Partitions"] as? [[String: Any]] ?? []).isEmpty, entry["VolumeName"] != nil || entry["MountPoint"] != nil {
                d.volumes.append(VolumeInfo(id: id, name: entry["VolumeName"] as? String ?? id, mountPoint: entry["MountPoint"] as? String,
                                            fileSystem: fsName(content: content), sizeBytes: d.sizeBytes))
            }
            disks.append(d)
        }
        // Pass 2: synthesized APFS containers → owner disk
        for entry in all {
            guard let stores = entry["APFSPhysicalStores"] as? [[String: Any]],
                  let cid = entry["DeviceIdentifier"] as? String else { continue }
            let storeIDs = stores.compactMap { $0["DeviceIdentifier"] as? String }
            guard let owner = storeIDs.compactMap({ storeOwner[$0] }).first,
                  let idx = disks.firstIndex(where: { $0.id == owner }) else { continue }
            let containerSize = u64(entry["Size"]) ?? 0
            let vols = entry["APFSVolumes"] as? [[String: Any]] ?? []
            let snapshotIDs = Set(vols.flatMap { ($0["MountedSnapshots"] as? [[String: Any]] ?? []).compactMap { $0["SnapshotBSD"] as? String } })
            for v in vols {
                guard let vid = v["DeviceIdentifier"] as? String, !snapshotIDs.contains(vid) else { continue }
                var vol = VolumeInfo(id: vid, name: v["VolumeName"] as? String ?? vid, mountPoint: v["MountPoint"] as? String,
                                     fileSystem: "APFS", sizeBytes: containerSize, usedBytes: u64(v["CapacityInUse"]))
                vol.containerID = cid
                vol.isOSInternal = (v["OSInternal"] as? Bool) ?? false
                let snaps = v["MountedSnapshots"] as? [[String: Any]] ?? []
                if let s = snaps.first {
                    if vol.mountPoint == nil { vol.mountPoint = s["SnapshotMountPoint"] as? String }
                    vol.isSealedSystem = (s["Sealed"] as? String)?.lowercased() == "yes"
                }
                if vol.isSealedSystem { vol.writable = false }
                disks[idx].volumes.append(vol)
            }
            if disks[idx].partitionScheme == nil { disks[idx].partitionScheme = "APFS" }
        }
        return disks
    }

    static func scheme(_ content: String) -> String? {
        switch content {
        case "GUID_partition_scheme": return "GUID"
        case "FDisk_partition_scheme": return "MBR"
        case "Apple_partition_scheme": return "APM"
        default: return nil
        }
    }

    static func fsName(content: String) -> String? {
        switch content {
        case "Apple_HFS", "Apple_HFSX": return "HFS+"
        case "Apple_APFS": return "APFS"
        case "Windows_NTFS": return "NTFS"
        case "Windows_FAT_32", "DOS_FAT_32": return "FAT32"
        case "Microsoft Basic Data", "Windows_FAT_16", "DOS_FAT_16": return nil   // exFAT or FAT: read from info
        default: return nil
        }
    }

    /// Disk-level facts from `diskutil info -plist diskN`.
    public static func wholeDisk(_ data: Data) -> WholeDiskFacts? {
        guard let d = plist(data), let id = d["DeviceIdentifier"] as? String else { return nil }
        let bus = d["BusProtocol"] as? String ?? ""
        let virtual = (d["VirtualOrPhysical"] as? String) == "Virtual" || bus == "Disk Image" || (d["MediaName"] as? String) == "Disk Image"
        var model = (d["MediaName"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if model.isEmpty { model = (d["IORegistryEntryName"] as? String ?? id).replacingOccurrences(of: " Media", with: "") }
        let status = d["SMARTStatus"] as? String
        var smart: SmartData?
        if let dict = d["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] {
            smart = smartFromDiskutil(dict, status: status)
        } else if let status, status != "Not Supported" {
            var s = SmartData(source: .systemProfiler)
            s.overallOK = status == "Verified" ? true : status == "Failing" ? false : nil
            s.limitation = "basic"
            smart = s
        }
        return WholeDiskFacts(id: id, model: model, sizeBytes: u64(d["TotalSize"]) ?? u64(d["Size"]) ?? 0,
                              isInternal: (d["Internal"] as? Bool) ?? false, isSolidState: (d["SolidState"] as? Bool) ?? false,
                              busProtocol: bus, removable: (d["Removable"] as? Bool) ?? (d["RemovableMedia"] as? Bool) ?? false,
                              isVirtual: virtual, smartStatus: status, partitionScheme: scheme(d["Content"] as? String ?? ""),
                              smart: smart, deviceTreePath: d["DeviceTreePath"] as? String)
    }

    /// The NVMe SMART / Health log macOS exposes in `diskutil info` (128-bit counters split into _0 / _1 halves,
    /// temperature in Kelvin, data units of 512 000 bytes).
    public static func smartFromDiskutil(_ d: [String: Any], status: String?) -> SmartData? {
        func counter(_ key: String) -> Double? {
            guard let lo = dbl(d[key + "_0"]) else { return dbl(d[key]) }
            let hi = dbl(d[key + "_1"]) ?? 0
            return lo + hi * 18446744073709551616.0
        }
        guard !d.isEmpty else { return nil }
        var s = SmartData(source: .diskutil)
        s.isNVMe = true
        s.overallOK = status == "Verified" ? true : status == "Failing" ? false : nil
        if let k = dbl(d["TEMPERATURE"]), k > 200, k < 400 { s.temperatureC = k - 273.15 }
        s.percentageUsed = dbl(d["PERCENTAGE_USED"])
        s.availableSparePercent = dbl(d["AVAILABLE_SPARE"])
        s.spareThresholdPercent = dbl(d["AVAILABLE_SPARE_THRESHOLD"])
        s.dataReadBytes = counter("DATA_UNITS_READ").map { $0 * 512_000 }
        s.dataWrittenBytes = counter("DATA_UNITS_WRITTEN").map { $0 * 512_000 }
        s.hostReadCommands = counter("HOST_READ_COMMANDS")
        s.hostWriteCommands = counter("HOST_WRITE_COMMANDS")
        s.controllerBusyMinutes = counter("CONTROLLER_BUSY_TIME")
        s.powerCycles = counter("POWER_CYCLES")
        s.powerOnHours = counter("POWER_ON_HOURS")
        s.unsafeShutdowns = counter("UNSAFE_SHUTDOWNS")
        s.mediaErrors = counter("MEDIA_ERRORS")
        s.errorLogEntries = counter("NUM_ERROR_INFO_LOG_ENTRIES")
        if let cw = dbl(d["CRITICAL_WARNING"]) { s.criticalWarning = Int(cw) }
        else if s.availableSparePercent != nil { s.criticalWarning = nil }
        return s
    }

    /// One volume from `diskutil info -plist <id or mount point>`.
    public static func info(_ data: Data) -> VolumeInfo? {
        guard let d = plist(data), let id = d["DeviceIdentifier"] as? String else { return nil }
        let size = u64(d["TotalSize"]) ?? u64(d["Size"]) ?? 0
        let mount = (d["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var v = VolumeInfo(id: id, name: d["VolumeName"] as? String ?? id, mountPoint: mount,
                           fileSystem: d["FilesystemUserVisibleName"] as? String ?? d["FilesystemName"] as? String,
                           sizeBytes: u64(d["APFSContainerSize"]) ?? size)
        if let cfree = u64(d["APFSContainerFree"]) { v.freeBytes = cfree }
        else if let free = u64(d["FreeSpace"]), free > 0 { v.freeBytes = free }
        v.usedBytes = u64(d["CapacityInUse"]) ?? (v.freeBytes.map { size > $0 ? size - $0 : 0 })
        v.containerID = d["APFSContainerReference"] as? String
        v.isSealedSystem = (d["Sealed"] as? String)?.lowercased() == "yes"
        v.isLocked = (d["Locked"] as? Bool) ?? false
        v.fileVault = (d["FileVault"] as? Bool) ?? false
        v.isEncrypted = (d["Encryption"] as? Bool) ?? v.fileVault
        v.writable = (d["WritableVolume"] as? Bool) ?? true
        v.isOSInternal = (d["OSInternalMedia"] as? Bool) ?? false
        if let r = d["APFSRoles"] as? [String] { v.roles = r }
        return v
    }

    /// Containers from `diskutil apfs list -plist`.
    public static func apfs(_ data: Data) -> [APFSContainer] {
        guard let root = plist(data), let list = root["Containers"] as? [[String: Any]] else { return [] }
        return list.compactMap { c in
            guard let id = c["ContainerReference"] as? String else { return nil }
            let stores = (c["PhysicalStores"] as? [[String: Any]] ?? []).compactMap { $0["DeviceIdentifier"] as? String }
            let vols: [APFSVolumeEntry] = (c["Volumes"] as? [[String: Any]] ?? []).compactMap { v in
                guard let vid = v["DeviceIdentifier"] as? String else { return nil }
                return APFSVolumeEntry(id: vid, name: v["Name"] as? String ?? vid, roles: v["Roles"] as? [String] ?? [],
                                       usedBytes: u64(v["CapacityInUse"]) ?? 0, locked: (v["Locked"] as? Bool) ?? false,
                                       encrypted: (v["Encryption"] as? Bool) ?? false, fileVault: (v["FileVault"] as? Bool) ?? false,
                                       cryptoMigration: (v["CryptoMigrationOn"] as? Bool) ?? false)
            }
            return APFSContainer(id: id, physicalStores: stores, capacityBytes: u64(c["CapacityCeiling"]) ?? 0,
                                 freeBytes: u64(c["CapacityFree"]) ?? 0, volumes: vols)
        }
    }

    /// Merges disk facts and APFS container facts into the disks from `list`. Disk images and virtual disks are dropped.
    public static func merge(disks: [PhysicalDisk], facts: [String: WholeDiskFacts], containers: [APFSContainer]) -> [PhysicalDisk] {
        var out: [PhysicalDisk] = []
        let volumeFacts = Dictionary(containers.flatMap { c in c.volumes.map { ($0.id, ($0, c)) } }, uniquingKeysWith: { a, _ in a })
        for var d in disks {
            if let f = facts[d.id] {
                if f.isVirtual { continue }
                d.model = f.model; d.isInternal = f.isInternal; d.isSolidState = f.isSolidState
                d.busProtocol = f.busProtocol; d.removable = f.removable; d.smartStatus = f.smartStatus
                if d.sizeBytes == 0 { d.sizeBytes = f.sizeBytes }
                if d.partitionScheme == nil { d.partitionScheme = f.partitionScheme }
                d.smart = f.smart
            } else if d.model.isEmpty {
                d.model = d.id
            }
            for i in d.volumes.indices {
                guard let (vf, c) = volumeFacts[d.volumes[i].id] else { continue }
                d.volumes[i].roles = vf.roles
                d.volumes[i].isLocked = vf.locked
                d.volumes[i].isEncrypted = vf.encrypted
                d.volumes[i].fileVault = vf.fileVault
                d.volumes[i].encryptionInProgress = vf.cryptoMigration
                d.volumes[i].usedBytes = vf.usedBytes
                d.volumes[i].sizeBytes = c.capacityBytes
                d.volumes[i].freeBytes = c.freeBytes
                d.volumes[i].containerID = c.id
            }
            out.append(d)
        }
        return out
    }

    /// TRIM support per BSD name from `system_profiler -json SPNVMeDataType SPSerialATADataType`.
    public static func trimSupport(systemProfilerJSON data: Data) -> [String: Bool] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Bool] = [:]
        func walk(_ any: Any) {
            if let d = any as? [String: Any] {
                if let bsd = d["bsd_name"] as? String {
                    let t = (d["spnvme_trim_support"] ?? d["spsata_trim_support"]) as? String
                    if let t { out[bsd] = t.lowercased().hasPrefix("y") }
                }
                for v in d.values { walk(v) }
            } else if let a = any as? [Any] { a.forEach(walk) }
        }
        walk(root)
        return out
    }

    /// "disk0" → true, "disk0s2" / "rdisk0" / "../disk0" → false. Used to validate every BSD name we pass on.
    public static func isWholeDiskName(_ s: String) -> Bool {
        guard s.hasPrefix("disk"), s.count > 4, s.count < 10 else { return false }
        return s.dropFirst(4).allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Serial / firmware per BSD name from system_profiler storage JSON.
    public static func identities(systemProfilerJSON data: Data) -> [String: (serial: String?, firmware: String?)] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: (String?, String?)] = [:]
        func walk(_ any: Any) {
            if let d = any as? [String: Any] {
                if let bsd = d["bsd_name"] as? String, isWholeDiskName(bsd) {
                    let serial = (d["device_serial"] ?? d["serial_num"]) as? String
                    let fw = (d["device_revision"] ?? d["bcd_device"]) as? String
                    if serial != nil || fw != nil { out[bsd] = (serial?.trimmingCharacters(in: .whitespaces), fw) }
                }
                for v in d.values { walk(v) }
            } else if let a = any as? [Any] { a.forEach(walk) }
        }
        walk(root)
        return out
    }
}
