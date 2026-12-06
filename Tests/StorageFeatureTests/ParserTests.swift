import XCTest
import CheckupCore
@testable import StorageFeature

/// Fixtures mirror real `diskutil … -plist` output captured on an Apple Silicon Mac (trimmed to the keys we read),
/// plus an external exFAT stick and a locked, encrypted external APFS volume.
enum Fixtures {
    static func plist(_ any: Any) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: any, format: .xml, options: 0)
    }

    /// `diskutil list -plist`: internal SSD (disk0) with ISC, system and recovery containers; sealed system volume
    /// with its snapshot; an MBR exFAT USB stick (disk4); an external APFS disk with a locked volume (disk5 → disk6).
    static var diskutilList: Data {
        plist(["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk0", "Content": "GUID_partition_scheme", "Size": 500_277_792_768, "OSInternal": false,
             "Partitions": [
                ["DeviceIdentifier": "disk0s1", "Content": "Apple_APFS_ISC", "Size": 524_288_000],
                ["DeviceIdentifier": "disk0s2", "Content": "Apple_APFS", "Size": 494_384_795_648],
                ["DeviceIdentifier": "disk0s3", "Content": "Apple_APFS_Recovery", "Size": 5_368_664_064],
             ]],
            ["DeviceIdentifier": "disk1", "Content": "Apple_APFS_Container", "Size": 524_288_000, "OSInternal": true,
             "APFSPhysicalStores": [["DeviceIdentifier": "disk0s1"]], "Partitions": [] as [Any],
             "APFSVolumes": [
                ["DeviceIdentifier": "disk1s1", "VolumeName": "iSCPreboot", "MountPoint": "/System/Volumes/iSCPreboot",
                 "OSInternal": true, "CapacityInUse": 6_127_616, "MountedSnapshots": [] as [Any]],
             ]],
            ["DeviceIdentifier": "disk3", "Content": "Apple_APFS_Container", "Size": 494_384_795_648, "OSInternal": false,
             "APFSPhysicalStores": [["DeviceIdentifier": "disk0s2"]], "Partitions": [] as [Any],
             "APFSVolumes": [
                ["DeviceIdentifier": "disk3s1", "VolumeName": "Macintosh HD", "OSInternal": false, "CapacityInUse": 13_761_261_568,
                 "MountedSnapshots": [["SnapshotMountPoint": "/", "SnapshotBSD": "disk3s1s1", "Sealed": "Yes",
                                       "SnapshotName": "com.apple.os.update-5EAEB3CC"]]],
                ["DeviceIdentifier": "disk3s1s1", "VolumeName": "Macintosh HD", "MountPoint": "/", "OSInternal": false,
                 "CapacityInUse": 13_761_261_568, "MountedSnapshots": [] as [Any]],
                ["DeviceIdentifier": "disk3s2", "VolumeName": "Preboot", "MountPoint": "/System/Volumes/Preboot",
                 "CapacityInUse": 9_669_963_776, "MountedSnapshots": [] as [Any]],
                ["DeviceIdentifier": "disk3s5", "VolumeName": "Macintosh HD - Data", "MountPoint": "/System/Volumes/Data",
                 "CapacityInUse": 307_959_910_400, "MountedSnapshots": [] as [Any]],
                ["DeviceIdentifier": "disk3s6", "VolumeName": "VM", "MountPoint": "/System/Volumes/VM",
                 "CapacityInUse": 4_294_987_776, "MountedSnapshots": [] as [Any]],
             ]],
            ["DeviceIdentifier": "disk4", "Content": "FDisk_partition_scheme", "Size": 31_004_295_168,
             "Partitions": [
                ["DeviceIdentifier": "disk4s1", "Content": "Windows_NTFS", "Size": 31_003_246_592,
                 "VolumeName": "STICK", "MountPoint": "/Volumes/STICK"],
             ]],
            ["DeviceIdentifier": "disk5", "Content": "GUID_partition_scheme", "Size": 1_000_204_886_016,
             "Partitions": [
                ["DeviceIdentifier": "disk5s1", "Content": "EFI", "Size": 209_715_200, "VolumeName": "EFI"],
                ["DeviceIdentifier": "disk5s2", "Content": "Apple_APFS", "Size": 999_995_129_856],
             ]],
            ["DeviceIdentifier": "disk6", "Content": "Apple_APFS_Container", "Size": 999_995_129_856,
             "APFSPhysicalStores": [["DeviceIdentifier": "disk5s2"]], "Partitions": [] as [Any],
             "APFSVolumes": [
                ["DeviceIdentifier": "disk6s1", "VolumeName": "Vault", "CapacityInUse": 120_000_000_000, "MountedSnapshots": [] as [Any]],
             ]],
        ]])
    }

    /// `diskutil info -plist disk0` on an M-series Mac (real values).
    static var infoDisk0: [String: Any] {
        ["DeviceIdentifier": "disk0", "MediaName": "APPLE SSD AP0512Z", "IORegistryEntryName": "APPLE SSD AP0512Z Media",
         "TotalSize": 500_277_792_768, "Size": 500_277_792_768, "Internal": true, "SolidState": true, "BusProtocol": "Apple Fabric",
         "Removable": false, "RemovableMedia": false, "VirtualOrPhysical": "Unknown", "Content": "GUID_partition_scheme",
         "SMARTStatus": "Verified",
         "DeviceTreePath": "IODeviceTree:/arm-io@10F00000/ans@9600000/iop-ans-nub/AppleANS3CGv2Controller",
         "SMARTDeviceSpecificKeysMayVaryNotGuaranteed": [
            "AVAILABLE_SPARE_THRESHOLD": 99, "AVAILABLE_SPARE": 100, "PERCENTAGE_USED": 1, "TEMPERATURE": 306,
            "HOST_READ_COMMANDS_0": 2_295_418_468, "HOST_READ_COMMANDS_1": 0,
            "HOST_WRITE_COMMANDS_0": 847_841_238, "HOST_WRITE_COMMANDS_1": 0,
            "DATA_UNITS_READ_0": 96_134_100, "DATA_UNITS_READ_1": 0,
            "DATA_UNITS_WRITTEN_0": 64_730_470, "DATA_UNITS_WRITTEN_1": 0,
            "POWER_CYCLES_0": 298, "POWER_CYCLES_1": 0, "POWER_ON_HOURS_0": 722, "POWER_ON_HOURS_1": 0,
            "UNSAFE_SHUTDOWNS_0": 8, "UNSAFE_SHUTDOWNS_1": 0, "MEDIA_ERRORS_0": 0, "MEDIA_ERRORS_1": 0,
            "CONTROLLER_BUSY_TIME_0": 0, "CONTROLLER_BUSY_TIME_1": 0,
            "NUM_ERROR_INFO_LOG_ENTRIES_0": 0, "NUM_ERROR_INFO_LOG_ENTRIES_1": 0,
         ]]
    }

    static var infoStick: [String: Any] {
        ["DeviceIdentifier": "disk4", "MediaName": "SanDisk Ultra", "TotalSize": 31_004_295_168, "Internal": false,
         "SolidState": false, "BusProtocol": "USB", "Removable": true, "VirtualOrPhysical": "Physical",
         "Content": "FDisk_partition_scheme", "SMARTStatus": "Not Supported"]
    }

    static var infoDiskImage: [String: Any] {
        ["DeviceIdentifier": "disk7", "MediaName": "Disk Image", "TotalSize": 104_857_600, "Internal": false,
         "BusProtocol": "Disk Image", "VirtualOrPhysical": "Virtual"]
    }

    /// `diskutil apfs list -plist` (trimmed).
    static var apfsList: Data {
        plist(["Containers": [
            ["ContainerReference": "disk3", "CapacityCeiling": 494_384_795_648, "CapacityFree": 150_000_000_000,
             "PhysicalStores": [["DeviceIdentifier": "disk0s2", "Size": 494_384_795_648]],
             "Volumes": [
                ["DeviceIdentifier": "disk3s1", "Name": "Macintosh HD", "Roles": ["System"], "CapacityInUse": 13_761_261_568,
                 "Encryption": false, "FileVault": true, "Locked": false, "CryptoMigrationOn": false],
                ["DeviceIdentifier": "disk3s5", "Name": "Macintosh HD - Data", "Roles": ["Data"], "CapacityInUse": 307_959_910_400,
                 "Encryption": true, "FileVault": true, "Locked": false, "CryptoMigrationOn": false],
                ["DeviceIdentifier": "disk3s6", "Name": "VM", "Roles": ["VM"], "CapacityInUse": 4_294_987_776,
                 "Encryption": false, "FileVault": false, "Locked": false],
             ]],
            ["ContainerReference": "disk6", "CapacityCeiling": 999_995_129_856, "CapacityFree": 879_000_000_000,
             "PhysicalStores": [["DeviceIdentifier": "disk5s2"]],
             "Volumes": [
                ["DeviceIdentifier": "disk6s1", "Name": "Vault", "Roles": [] as [String], "CapacityInUse": 120_000_000_000,
                 "Encryption": true, "FileVault": false, "Locked": true, "CryptoMigrationOn": false],
             ]],
        ]])
    }
}

final class DiskutilParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testListFoldsSynthesizedContainersIntoPhysicalDisk() {
        let disks = DiskutilParser.list(Fixtures.diskutilList)
        XCTAssertEqual(disks.map(\.id), ["disk0", "disk4", "disk5"], "synthesized containers are not physical disks")
        let d0 = disks[0]
        XCTAssertEqual(d0.partitionScheme, "GUID")
        XCTAssertEqual(d0.sizeBytes, 500_277_792_768)
        // The snapshot entry is not a second volume.
        XCTAssertFalse(d0.volumes.contains { $0.id == "disk3s1s1" })
        let system = d0.volumes.first { $0.id == "disk3s1" }
        XCTAssertNotNil(system)
        XCTAssertEqual(system?.mountPoint, "/", "the sealed system volume is mounted through its snapshot")
        XCTAssertEqual(system?.isSealedSystem, true)
        XCTAssertEqual(system?.writable, false)
        XCTAssertEqual(system?.containerID, "disk3")
        XCTAssertTrue(d0.isBootDisk)
        let data = d0.volumes.first { $0.id == "disk3s5" }
        XCTAssertEqual(data?.usedBytes, 307_959_910_400)
        XCTAssertEqual(data?.sizeBytes, 494_384_795_648, "APFS volumes show the container size")
        XCTAssertEqual(d0.volumes.first { $0.id == "disk1s1" }?.isOSInternal, true)
        // User-facing volumes hide Preboot/VM/iSC volumes.
        XCTAssertEqual(Set(d0.userVolumes.map(\.name)), ["Macintosh HD", "Macintosh HD - Data"])
    }

    func testListExternalStickAndLockedVolume() {
        let disks = DiskutilParser.list(Fixtures.diskutilList)
        let stick = disks.first { $0.id == "disk4" }!
        XCTAssertEqual(stick.partitionScheme, "MBR")
        XCTAssertEqual(stick.volumes.count, 1)
        XCTAssertEqual(stick.volumes[0].mountPoint, "/Volumes/STICK")
        XCTAssertNil(stick.volumes[0].containerID)
        let ext = disks.first { $0.id == "disk5" }!
        XCTAssertFalse(ext.volumes.contains { $0.name == "EFI" }, "EFI partitions are not volumes")
        let vault = ext.volumes.first { $0.id == "disk6s1" }
        XCTAssertNotNil(vault)
        XCTAssertNil(vault?.mountPoint)
    }

    func testWholeDiskFactsAndDiskutilSmart() {
        let f = DiskutilParser.wholeDisk(Fixtures.plist(Fixtures.infoDisk0))!
        XCTAssertEqual(f.model, "APPLE SSD AP0512Z")
        XCTAssertTrue(f.isInternal); XCTAssertTrue(f.isSolidState); XCTAssertFalse(f.isVirtual)
        XCTAssertEqual(f.busProtocol, "Apple Fabric")
        XCTAssertEqual(f.smartStatus, "Verified")
        let s = f.smart!
        XCTAssertEqual(s.source, .diskutil)
        XCTAssertEqual(s.overallOK, true)
        XCTAssertEqual(s.temperatureC!, 32.85, accuracy: 0.01)
        XCTAssertEqual(s.percentageUsed, 1)
        XCTAssertEqual(s.availableSparePercent, 100)
        XCTAssertEqual(s.spareThresholdPercent, 99)
        XCTAssertEqual(s.dataWrittenBytes!, 64_730_470 * 512_000, accuracy: 1)
        XCTAssertEqual(s.dataReadBytes!, 96_134_100 * 512_000, accuracy: 1)
        XCTAssertEqual(s.powerOnHours, 722)
        XCTAssertEqual(s.powerCycles, 298)
        XCTAssertEqual(s.unsafeShutdowns, 8)
        XCTAssertEqual(s.mediaErrors, 0)
        XCTAssertTrue(s.hasDetail)
    }

    func testDiskutilSmart128BitCounter() {
        let s = DiskutilParser.smartFromDiskutil(["DATA_UNITS_WRITTEN_0": 5, "DATA_UNITS_WRITTEN_1": 1], status: nil)!
        XCTAssertEqual(s.dataWrittenBytes!, (5 + 18446744073709551616.0) * 512_000, accuracy: 1e10)
        XCTAssertNil(s.overallOK)
        XCTAssertNil(DiskutilParser.smartFromDiskutil([:], status: "Verified"))
    }

    func testStickHasNoSmartAndDiskImageIsVirtual() {
        let stick = DiskutilParser.wholeDisk(Fixtures.plist(Fixtures.infoStick))!
        XCTAssertNil(stick.smart, "'Not Supported' gives no SMART data, never an invented value")
        XCTAssertTrue(stick.removable)
        let img = DiskutilParser.wholeDisk(Fixtures.plist(Fixtures.infoDiskImage))!
        XCTAssertTrue(img.isVirtual)
        XCTAssertNil(DiskutilParser.wholeDisk(Data("garbage".utf8)))
    }

    func testApfsAndMerge() {
        let containers = DiskutilParser.apfs(Fixtures.apfsList)
        XCTAssertEqual(containers.map(\.id), ["disk3", "disk6"])
        XCTAssertEqual(containers[0].physicalStores, ["disk0s2"])
        XCTAssertEqual(containers[0].freeBytes, 150_000_000_000)
        XCTAssertEqual(containers[1].volumes.first?.locked, true)

        var facts: [String: WholeDiskFacts] = [:]
        facts["disk0"] = DiskutilParser.wholeDisk(Fixtures.plist(Fixtures.infoDisk0))
        facts["disk4"] = DiskutilParser.wholeDisk(Fixtures.plist(Fixtures.infoStick))
        var img = Fixtures.infoDiskImage; img["DeviceIdentifier"] = "disk5"
        facts["disk5"] = DiskutilParser.wholeDisk(Fixtures.plist(img))
        let merged = DiskutilParser.merge(disks: DiskutilParser.list(Fixtures.diskutilList), facts: facts, containers: containers)
        XCTAssertEqual(merged.map(\.id), ["disk0", "disk4"], "disk images are dropped")
        let d0 = merged[0]
        XCTAssertEqual(d0.model, "APPLE SSD AP0512Z")
        XCTAssertEqual(d0.kind, .appleInternal)
        let data = d0.volumes.first { $0.id == "disk3s5" }!
        XCTAssertEqual(data.roles, ["Data"])
        XCTAssertEqual(data.freeBytes, 150_000_000_000, "APFS free space is the container's")
        XCTAssertTrue(data.isEncrypted)
        XCTAssertEqual(merged[1].kind, .usbStick)
    }

    func testLockedEncryptedVolumeMerge() {
        let merged = DiskutilParser.merge(disks: DiskutilParser.list(Fixtures.diskutilList), facts: [:],
                                          containers: DiskutilParser.apfs(Fixtures.apfsList))
        let vault = merged.first { $0.id == "disk5" }!.volumes.first { $0.id == "disk6s1" }!
        XCTAssertTrue(vault.isLocked)
        XCTAssertTrue(vault.isEncrypted)
    }

    func testVolumeInfo() {
        let d: [String: Any] = ["DeviceIdentifier": "disk3s5", "VolumeName": "Macintosh HD - Data", "MountPoint": "/System/Volumes/Data",
                                "FilesystemUserVisibleName": "APFS", "TotalSize": 494_384_795_648, "APFSContainerSize": 494_384_795_648,
                                "APFSContainerFree": 150_000_000_000, "CapacityInUse": 307_959_910_400, "APFSContainerReference": "disk3",
                                "FileVault": true, "Encryption": true, "Locked": false, "WritableVolume": true, "APFSRoles": ["Data"]]
        let v = DiskutilParser.info(Fixtures.plist(d))!
        XCTAssertEqual(v.freeBytes, 150_000_000_000)
        XCTAssertEqual(v.containerID, "disk3")
        XCTAssertTrue(v.fileVault)
        XCTAssertEqual(v.roles, ["Data"])
        XCTAssertEqual(v.freeFraction!, 150_000_000_000 / 494_384_795_648, accuracy: 0.001)

        let locked: [String: Any] = ["DeviceIdentifier": "disk6s1", "VolumeName": "Vault", "MountPoint": "", "TotalSize": 999_995_129_856,
                                     "Locked": true, "Encryption": true, "FilesystemName": "apfs"]
        let lv = DiskutilParser.info(Fixtures.plist(locked))!
        XCTAssertNil(lv.mountPoint, "an empty mount point means not mounted")
        XCTAssertTrue(lv.isLocked)
        XCTAssertTrue(lv.isEncrypted)
    }

    func testSystemProfilerTrimAndIdentity() {
        let json = """
        {"SPNVMeDataType":[{"_items":[{"bsd_name":"disk4","device_serial":"S5GXNX0R  ","device_revision":"3B2QGXA7","spnvme_trim_support":"Yes"}]}],
         "SPSerialATADataType":[{"_items":[{"bsd_name":"disk5","spsata_trim_support":"No","device_serial":"WD-1234"}]}]}
        """
        let t = DiskutilParser.trimSupport(systemProfilerJSON: Data(json.utf8))
        XCTAssertEqual(t["disk4"], true)
        XCTAssertEqual(t["disk5"], false)
        let ids = DiskutilParser.identities(systemProfilerJSON: Data(json.utf8))
        XCTAssertEqual(ids["disk4"]?.serial, "S5GXNX0R")
        XCTAssertEqual(ids["disk4"]?.firmware, "3B2QGXA7")
    }

    func testWholeDiskNameValidation() {
        XCTAssertTrue(DiskutilParser.isWholeDiskName("disk0"))
        XCTAssertTrue(DiskutilParser.isWholeDiskName("disk12"))
        for bad in ["disk0s2", "rdisk0", "../disk0", "disk", "disk0;rm", "disk٣", "Disk0", ""] {
            XCTAssertFalse(DiskutilParser.isWholeDiskName(bad), bad)
        }
    }
}

final class SmartctlParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    static let nvmeJSON = """
    {"json_format_version":[1,0],"smartctl":{"version":[7,4],"exit_status":0},
     "device":{"name":"/dev/disk4","type":"nvme","protocol":"NVMe"},
     "model_name":"Samsung SSD 990 PRO 2TB","serial_number":"S6Z2NF0W123456","firmware_version":"4B2QJXD7",
     "nvme_version":{"string":"2.0","value":131072},
     "nvme_optional_admin_commands":{"value":95,"security_send_receive":true,"format_nvm":true,"firmware_download":true,"self_test":true},
     "smart_status":{"passed":true,"nvme":{"value":0}},
     "nvme_smart_health_information_log":{"critical_warning":0,"temperature":41,"available_spare":100,"available_spare_threshold":10,
       "percentage_used":3,"data_units_read":23718472,"data_units_written":31234567,"host_reads":312345678,"host_writes":412345678,
       "controller_busy_time":1234,"power_cycles":412,"power_on_hours":2087,"unsafe_shutdowns":23,"media_errors":0,
       "num_err_log_entries":0,"warning_temp_time":0,"critical_comp_time":0,"thermal_temp1_transition_count":5,"thermal_temp2_transition_count":0},
     "temperature":{"current":41},"power_cycle_count":412,"power_on_time":{"hours":2087},
     "nvme_self_test_log":{"current_self_test_operation":{"value":1,"string":"Short self-test in progress"},"current_self_test_completion_percent":40,
       "table":[{"self_test_code":{"value":1},"self_test_result":{"value":0,"string":"Completed without error"},"power_on_hours":2000}]}}
    """

    static let ataJSON = """
    {"smartctl":{"version":[7,4],"exit_status":0},"device":{"name":"/dev/disk5","type":"sat","protocol":"ATA"},
     "model_name":"WDC WD40EFAX-68JH4N1","serial_number":"WD-WX12D123","firmware_version":"83.00A83","logical_block_size":512,
     "smart_status":{"passed":true},
     "ata_smart_data":{"self_test":{"status":{"value":249,"string":"in progress, 90% of test remaining","remaining_percent":90}},
       "capabilities":{"self_tests_supported":true}},
     "ata_smart_attributes":{"table":[
       {"id":1,"name":"Raw_Read_Error_Rate","value":200,"worst":200,"thresh":51,"when_failed":"","raw":{"value":0,"string":"0"}},
       {"id":5,"name":"Reallocated_Sector_Ct","value":200,"worst":200,"thresh":140,"when_failed":"","raw":{"value":3,"string":"3"}},
       {"id":9,"name":"Power_On_Hours","value":90,"worst":90,"thresh":0,"when_failed":"","raw":{"value":7890,"string":"7890"}},
       {"id":12,"name":"Power_Cycle_Count","value":100,"worst":100,"thresh":0,"when_failed":"","raw":{"value":120,"string":"120"}},
       {"id":194,"name":"Temperature_Celsius","value":112,"worst":100,"thresh":0,"when_failed":"","raw":{"value":176094330918,"string":"38 (Min/Max 21/41)"}},
       {"id":197,"name":"Current_Pending_Sector","value":200,"worst":200,"thresh":0,"when_failed":"","raw":{"value":0,"string":"0"}},
       {"id":198,"name":"Offline_Uncorrectable","value":100,"worst":253,"thresh":0,"when_failed":"","raw":{"value":0,"string":"0"}}]},
     "ata_smart_self_test_log":{"standard":{"table":[{"type":{"value":1,"string":"Short offline"},"status":{"value":0,"string":"Completed without error","passed":true},"lifetime_hours":7800}]}}}
    """

    static let usbBridgeFailure = """
    {"smartctl":{"version":[7,4],"messages":[{"string":"/dev/disk6: Unknown USB bridge [0x152d:0x0578 (0x214)]","severity":"error"},
     {"string":"Please specify device type with the -d option.","severity":"information"}],"exit_status":1},
     "device":{"name":"/dev/disk6","type":"usb"}}
    """

    func testNVMe() {
        let s = SmartctlParser.parse(Data(Self.nvmeJSON.utf8))!
        XCTAssertEqual(s.source, .smartctl)
        XCTAssertTrue(s.isNVMe)
        XCTAssertEqual(s.overallOK, true)
        XCTAssertEqual(s.model, "Samsung SSD 990 PRO 2TB")
        XCTAssertEqual(s.nvmeVersion, "2.0")
        XCTAssertEqual(s.criticalWarning, 0)
        XCTAssertEqual(s.temperatureC, 41)
        XCTAssertEqual(s.percentageUsed, 3)
        XCTAssertEqual(s.spareThresholdPercent, 10)
        XCTAssertEqual(s.dataWrittenBytes!, 31_234_567 * 512_000, accuracy: 1)
        XCTAssertEqual(s.unsafeShutdowns, 23)
        XCTAssertEqual(s.throttleLightCount, 5)
        XCTAssertEqual(s.selfTest?.supported, true)
        XCTAssertEqual(s.selfTest?.running, true)
        XCTAssertEqual(s.selfTest?.percentRemaining, 60)
        XCTAssertEqual(s.selfTest?.lastResultPassed, true)
        XCTAssertEqual(s.selfTest?.lastResultHours, 2000)
    }

    func testATA() {
        let s = SmartctlParser.parse(Data(Self.ataJSON.utf8))!
        XCTAssertFalse(s.isNVMe)
        XCTAssertEqual(s.attributes.count, 7)
        XCTAssertEqual(s.attribute(5)?.raw, 3)
        XCTAssertEqual(s.attribute(5)?.threshold, 140)
        XCTAssertNil(s.attribute(5)?.whenFailed, "empty when_failed means never failed")
        XCTAssertEqual(s.temperatureC, 38, "low byte of the raw temperature")
        XCTAssertEqual(s.powerOnHours, 7890)
        XCTAssertEqual(s.powerCycles, 120)
        XCTAssertEqual(s.selfTest?.supported, true)
        XCTAssertEqual(s.selfTest?.running, true)
        XCTAssertEqual(s.selfTest?.percentRemaining, 90)
        XCTAssertEqual(s.selfTest?.lastResult, "Completed without error")
    }

    func testUSBBridgeFailure() {
        let data = Data(Self.usbBridgeFailure.utf8)
        XCTAssertNil(SmartctlParser.parse(data))
        XCTAssertTrue(SmartctlParser.failureMessage(data)?.contains("Unknown USB bridge") == true)
        XCTAssertNil(SmartctlParser.parse(Data("not json".utf8)))
    }
}

final class NVMeLogParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    static func put128(_ b: inout [UInt8], _ o: Int, _ v: UInt64) {
        for i in 0..<8 { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) }
    }

    func testHealthLog() {
        var b = [UInt8](repeating: 0, count: 512)
        b[0] = 0
        b[1] = 0x32; b[2] = 0x01            // 306 K
        b[3] = 100; b[4] = 99; b[5] = 1
        Self.put128(&b, 32, 96_134_100)
        Self.put128(&b, 48, 64_730_470)
        Self.put128(&b, 112, 298)
        Self.put128(&b, 128, 722)
        Self.put128(&b, 144, 8)
        b[216] = 3
        let s = NVMeLogParser.parseHealthLog(b)!
        XCTAssertEqual(s.source, .nvmeInterface)
        XCTAssertEqual(s.criticalWarning, 0)
        XCTAssertEqual(s.temperatureC!, 32.85, accuracy: 0.01)
        XCTAssertEqual(s.availableSparePercent, 100)
        XCTAssertEqual(s.spareThresholdPercent, 99)
        XCTAssertEqual(s.percentageUsed, 1)
        XCTAssertEqual(s.dataReadBytes!, 96_134_100 * 512_000, accuracy: 1)
        XCTAssertEqual(s.dataWrittenBytes!, 64_730_470 * 512_000, accuracy: 1)
        XCTAssertEqual(s.powerCycles, 298)
        XCTAssertEqual(s.powerOnHours, 722)
        XCTAssertEqual(s.unsafeShutdowns, 8)
        XCTAssertEqual(s.mediaErrors, 0)
        XCTAssertEqual(s.throttleLightCount, 3)
        XCTAssertNil(s.hostReadCommands, "zero counters Apple does not fill are 'not reported'")
        XCTAssertNil(NVMeLogParser.parseHealthLog([UInt8](repeating: 0, count: 100)))
    }

    func testIdentify() {
        var b = [UInt8](repeating: 0, count: 4096)
        func put(_ s: String, at o: Int, width: Int) {
            let bytes = Array(s.utf8) + [UInt8](repeating: 0x20, count: max(0, width - s.utf8.count))
            for i in 0..<width { b[o + i] = bytes[i] }
        }
        put("0ba01234567890", at: 4, width: 20)
        put("APPLE SSD AP0512Z", at: 24, width: 40)
        put("1161.100", at: 64, width: 8)
        b[80] = 0x00; b[81] = 0x04; b[82] = 0x01; b[83] = 0x00   // 1.4
        b[256] = 0x10
        let id = NVMeLogParser.parseIdentify(b)!
        XCTAssertEqual(id.model, "APPLE SSD AP0512Z")
        XCTAssertEqual(id.serial, "0ba01234567890")
        XCTAssertEqual(id.firmware, "1161.100")
        XCTAssertEqual(id.version, "1.4")
        XCTAssertTrue(id.supportsSelfTest)
        b[256] = 0x06
        XCTAssertFalse(NVMeLogParser.parseIdentify(b)!.supportsSelfTest)
        b[30] = 0x07
        XCTAssertNil(NVMeLogParser.parseIdentify(b), "garbage identity is rejected")
    }
}

final class SmallParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testHelperLines() {
        XCTAssertEqual(HelperLine.parse("geometry 4096 122138132 4194304"), .geometry(blockSize: 4096, blockCount: 122_138_132, chunk: 4_194_304))
        XCTAssertEqual(HelperLine.parse("12 3.50 ok"), .block(index: 12, ms: 3.5, ok: true))
        XCTAssertEqual(HelperLine.parse("13 1.20 err"), .block(index: 13, ms: 1.2, ok: false))
        XCTAssertEqual(HelperLine.parse("done"), .done)
        XCTAssertNil(HelperLine.parse("error open 1"))
        XCTAssertNil(HelperLine.parse(""))
    }

    func testHelperRejectsUnexpectedArguments() {
        XCTAssertEqual(StorageHelper.main(["rm", "disk0", "0"]), 64)
        XCTAssertEqual(StorageHelper.main(["scan", "disk0s2", "0"]), 64)
        XCTAssertEqual(StorageHelper.main(["scan", "../disk0", "0"]), 64)
        XCTAssertEqual(StorageHelper.main(["scan", "disk0", "-1"]), 64)
        XCTAssertEqual(StorageHelper.main(["scan", "disk0"]), 64)
    }

    func testPmsetDiskSleep() {
        let out = "System-wide power settings:\nCurrently in use:\n standby              1\n disksleep            10\n sleep                1\n"
        XCTAssertEqual(Maintenance.diskSleepMinutes(out), 10)
        XCTAssertEqual(Maintenance.diskSleepMinutes(" disksleep\t0\n"), 0)
        XCTAssertNil(Maintenance.diskSleepMinutes("sleep 1\n"))
    }

    func testFirstAidSummary() {
        XCTAssertEqual(Maintenance.summarize(["Checking file system", "The volume /dev/rdisk3s5 appears to be OK", "File system check exit code is 0."]).ok, true)
        XCTAssertEqual(Maintenance.summarize(["error: btn: invalid key", "The volume /dev/rdisk4s1 could not be verified completely", "File system check exit code is 8."]).ok, false)
        XCTAssertNil(Maintenance.summarize(["Unable to unmount volume for repair"]).ok)
        XCTAssertNil(Maintenance.summarize(["Started"]).ok)
    }

    func testTrimLine() {
        var d = PhysicalDisk(id: "disk0", model: "APPLE SSD AP0512Z", sizeBytes: 500_000_000_000, isInternal: true, isSolidState: true,
                             busProtocol: "Apple Fabric", removable: false)
        XCTAssertEqual(Maintenance.trim(d)?.severity, .ok)
        d = PhysicalDisk(id: "disk4", model: "Samsung T7", sizeBytes: 1_000_000_000_000, isInternal: false, isSolidState: true,
                         busProtocol: "USB", removable: false)
        XCTAssertEqual(Maintenance.trim(d)?.severity, .notTested)
        d.trimSupported = false
        XCTAssertEqual(Maintenance.trim(d)?.severity, .info)
        d.isSolidState = false
        XCTAssertNil(Maintenance.trim(d), "hard disks have no TRIM line")
    }

    func testLogAndSnapshotParsing() {
        let log = """
        2026-12-01 10:00:01.1 E  kernel[0:1] disk4s1: I/O error.
        2026-12-01 10:00:02.1 E  kernel[0:1] apfs: disk3 error reading block 123
        2026-12-01 10:00:03.1 Df kernel[0:1] disk4: media is not present
        2026-12-01 10:00:04.1 E  kernel[0:1] some unrelated error
        """
        let c = ExtraChecks.logErrorCounts(log)
        XCTAssertEqual(c["disk4"], 1)
        XCTAssertEqual(c["disk3"], 1)
        XCTAssertEqual(c.count, 2)
        let snaps = "Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-01-101010.local\ncom.apple.TimeMachine.2026-12-02-101010.local\n"
        XCTAssertEqual(ExtraChecks.snapshotCount(snaps), 2)
        XCTAssertTrue(ExtraChecks.isSMR(model: "WDC WD40EFAX-68JH4N1"))
        XCTAssertFalse(ExtraChecks.isSMR(model: "WDC WD40EFZX-68AWUN0"))
        XCTAssertTrue(ExtraChecks.hasBadFirmware(model: "Samsung SSD 990 PRO 2TB", firmware: "0B2QJXD7"))
        XCTAssertFalse(ExtraChecks.hasBadFirmware(model: "Samsung SSD 990 PRO 2TB", firmware: "4B2QJXD7"))
    }

    func testCountersAndActivity() {
        let a = DiskCounters.parse(["Bytes (Read)": 1000, "Bytes (Write)": 0, "Operations (Read)": 10, "Total Time (Read)": 10_000_000,
                                    "Errors (Read)": 1, "Retries (Read)": 2, "Retries (Write)": 1])
        XCTAssertEqual(a.errorsRead, 1)
        XCTAssertEqual(a.retries, 3)
        var b = a
        b.bytesRead += 2_000_000; b.opsRead += 20; b.timeRead += 40_000_000   // 40 ms over 20 ops
        let p = DiskActivityPoint.delta(a, b, dt: 1)
        XCTAssertEqual(p.readBps, 2_000_000)
        XCTAssertEqual(p.responseMs!, 2, accuracy: 0.0001)
        XCTAssertEqual(p.busyPercent, 4, accuracy: 0.0001)
        b.timeRead += 5_000_000_000
        XCTAssertEqual(DiskActivityPoint.delta(a, b, dt: 1).busyPercent, 100, "busy is capped")
        XCTAssertNil(DiskActivityPoint.delta(a, a, dt: 1).responseMs, "idle disk: no response time")
        var wrapped = a; wrapped.bytesRead = 0
        XCTAssertEqual(DiskActivityPoint.delta(a, wrapped, dt: 1).readBps, 0, "a counter that went down gives 0")
    }

    func testUSBLink() {
        XCTAssertTrue(DiskCollector.isSlowUSB(speedCode: 2, bcdUSB: 0x0320))
        XCTAssertFalse(DiskCollector.isSlowUSB(speedCode: 3, bcdUSB: 0x0320))
        XCTAssertFalse(DiskCollector.isSlowUSB(speedCode: 2, bcdUSB: 0x0200), "a USB 2 stick at USB 2 speed is fine")
        XCTAssertFalse(DiskCollector.isSlowUSB(speedCode: 2, bcdUSB: nil))
        XCTAssertEqual(DiskCollector.usbSpeed(code: 4)?.text, "10 Gb/s")
        XCTAssertNil(DiskCollector.usbSpeed(code: 9))
    }
}
