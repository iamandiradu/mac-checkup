import XCTest
import CheckupCore
@testable import StorageFeature

/// Tests for the review round: NVMe error log, ATA SMART plug-in decoders, Thunderbolt link check, helper argument
/// validation and block size, admin/optional clean-up items, space map extra blocks, the shared verdict.
final class NVMeErrorLogTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    static func put(_ b: inout [UInt8], _ o: Int, _ v: UInt64, bytes: Int) {
        for i in 0..<bytes { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) }
    }

    func testParseErrorLog() {
        var b = [UInt8](repeating: 0, count: 64 * 4)
        // Entry 0: error count 7, SQ 1, CID 0x22, status SCT 2 / SC 0x81 (unrecovered read), LBA 123456, NSID 1
        Self.put(&b, 0, 7, bytes: 8)
        Self.put(&b, 8, 1, bytes: 2)
        Self.put(&b, 10, 0x22, bytes: 2)
        Self.put(&b, 12, UInt64((2 << 9) | (0x81 << 1) | 1), bytes: 2)   // phase tag set
        Self.put(&b, 16, 123_456, bytes: 8)
        Self.put(&b, 24, 1, bytes: 4)
        // Entry 1: error count 9, invalid field (SCT 0 / SC 0x02), no LBA, broadcast NSID
        Self.put(&b, 64, 9, bytes: 8)
        Self.put(&b, 64 + 12, UInt64(0x02 << 1), bytes: 2)
        Self.put(&b, 64 + 24, 0xFFFF_FFFF, bytes: 4)
        // Entries 2–3: empty
        let log = NVMeLogParser.parseErrorLog(b)
        XCTAssertEqual(log.count, 2)
        XCTAssertEqual(log[0].errorCount, 9, "newest first")
        XCTAssertEqual(log[0].statusCodeType, 0)
        XCTAssertEqual(log[0].statusCode, 0x02)
        XCTAssertNil(log[0].lba)
        XCTAssertNil(log[0].namespace)
        XCTAssertFalse(log[0].isMediaError)
        XCTAssertEqual(log[1].errorCount, 7)
        XCTAssertEqual(log[1].submissionQueue, 1)
        XCTAssertEqual(log[1].commandID, 0x22)
        XCTAssertEqual(log[1].statusCodeType, 2)
        XCTAssertEqual(log[1].statusCode, 0x81)
        XCTAssertEqual(log[1].lba, 123_456)
        XCTAssertEqual(log[1].namespace, 1)
        XCTAssertTrue(log[1].isMediaError)
        XCTAssertTrue(NVMeLogParser.parseErrorLog([UInt8](repeating: 0, count: 1024)).isEmpty)
        XCTAssertTrue(NVMeLogParser.parseErrorLog([1, 2, 3]).isEmpty, "short buffer: nothing, no crash")
    }

    func testErrorEntryExplanations() {
        let media = NVMeErrorEntry(errorCount: 1, submissionQueue: 0, commandID: 0, statusCodeType: 2, statusCode: 0x81, lba: 42)
        let harmless = NVMeErrorEntry(errorCount: 2, submissionQueue: 0, commandID: 0, statusCodeType: 0, statusCode: 0x02)
        XCTAssertNotEqual(SmartExplain.errorEntry(media), SmartExplain.errorEntry(harmless))
        XCTAssertTrue(SmartExplain.errorEntryDetail(media).contains("LBA 42"))
        XCTAssertTrue(SmartExplain.errorEntryDetail(harmless).contains("SC 0x02"))
    }

    func testSmartctlErrorLog() {
        let json = """
        {"device": {"protocol": "NVMe"},
         "nvme_smart_health_information_log": {"critical_warning": 0, "available_spare": 100, "available_spare_threshold": 10,
            "percentage_used": 3, "media_errors": 0, "num_err_log_entries": 2},
         "nvme_error_information_log": {"size": 64, "read": 16, "unread": 0, "table": [
            {"error_count": 2, "submission_queue_id": 0, "command_id": 12,
             "status_field": {"value": 8194, "do_not_retry": true, "status_code_type": 0, "status_code": 2, "string": "Invalid Field in Command"},
             "phase_tag": false, "parm_error_location": 40, "lba": {"value": 0}, "nsid": 0},
            {"error_count": 1, "submission_queue_id": 3, "command_id": 7,
             "status_field": {"value": 1282, "status_code_type": 2, "status_code": 129, "string": "Unrecovered Read Error"},
             "lba": {"value": 5000}, "nsid": 1}
         ]}}
        """
        let s = SmartctlParser.parse(Data(json.utf8))!
        let log = s.errorLog!
        XCTAssertEqual(log.count, 2)
        XCTAssertEqual(log[0].errorCount, 2)
        XCTAssertNil(log[0].lba)
        XCTAssertEqual(log[1].statusCode, 0x81)
        XCTAssertEqual(log[1].lba, 5000)
        XCTAssertTrue(log[1].isMediaError)
    }
}

final class ATASmartParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    /// SMART READ DATA with the given (id, value, worst, raw) attributes and a self-test status byte.
    static func smartData(_ attrs: [(Int, Int, Int, Int64)], selfTestStatus: UInt8 = 0, selfTestCapable: Bool = true) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 512)
        b[0] = 0x10
        for (i, a) in attrs.enumerated() {
            let o = 2 + i * 12
            b[o] = UInt8(a.0); b[o + 1] = 0x33; b[o + 3] = UInt8(a.1); b[o + 4] = UInt8(a.2)
            for k in 0..<6 { b[o + 5 + k] = UInt8((a.3 >> (8 * Int64(k))) & 0xFF) }
        }
        b[363] = selfTestStatus
        b[367] = selfTestCapable ? 0x7B : 0x00
        return b
    }

    static func thresholds(_ t: [(Int, Int)]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 512)
        for (i, e) in t.enumerated() { b[2 + i * 12] = UInt8(e.0); b[2 + i * 12 + 1] = UInt8(e.1) }
        return b
    }

    static func identify(model: String, serial: String, firmware: String) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 512)
        func put(_ s: String, at o: Int, width: Int) {
            let bytes = Array(s.utf8) + [UInt8](repeating: 0x20, count: max(0, width - s.utf8.count))
            var i = 0
            while i < width { b[o + i] = bytes[i + 1]; b[o + i + 1] = bytes[i]; i += 2 }   // ATA byte-swapped words
        }
        put(serial, at: 20, width: 20)
        put(firmware, at: 46, width: 8)
        put(model, at: 54, width: 40)
        return b
    }

    func testAttributesAndThresholds() {
        let data = Self.smartData([(0x05, 100, 100, 8), (0x09, 98, 98, 12_345), (0xC2, 64, 50, 0x2D_0014_0024), (0xC5, 100, 100, 0)])
        let attrs = ATASmartParser.attributes(data: data, thresholds: Self.thresholds([(0x05, 36), (0xC5, 0)]))
        XCTAssertEqual(attrs.map(\.id), [0x05, 0x09, 0xC2, 0xC5])
        XCTAssertEqual(attrs[0].name, "Reallocated_Sector_Ct")
        XCTAssertEqual(attrs[0].value, 100)
        XCTAssertEqual(attrs[0].threshold, 36)
        XCTAssertEqual(attrs[0].raw, 8)
        XCTAssertNil(attrs[1].threshold)
        XCTAssertEqual(attrs[1].raw, 12_345)
        XCTAssertEqual(attrs[2].raw, 0x24, "temperature keeps the current byte only")
        XCTAssertTrue(ATASmartParser.attributes(data: [1, 2], thresholds: nil).isEmpty)
    }

    func testSmartDataAndVerdictInput() {
        let data = Self.smartData([(0x05, 100, 100, 0), (0x09, 98, 98, 20_000), (0x0C, 100, 100, 1500), (0xC2, 64, 50, 38),
                                   (0xF1, 100, 100, 2_000_000_000), (0xE7, 93, 93, 0)])
        let s = ATASmartParser.smartData(data: data, thresholds: nil,
                                         identify: Self.identify(model: "Samsung SSD 870 EVO 1TB", serial: "S6PTNX0R123456", firmware: "SVT02B6Q"),
                                         thresholdExceeded: false)!
        XCTAssertEqual(s.source, .ataInterface)
        XCTAssertFalse(s.isNVMe)
        XCTAssertEqual(s.overallOK, true)
        XCTAssertEqual(s.temperatureC, 38)
        XCTAssertEqual(s.powerOnHours, 20_000)
        XCTAssertEqual(s.powerCycles, 1500)
        XCTAssertEqual(s.dataWrittenBytes!, 2_000_000_000 * 512, accuracy: 1)
        XCTAssertEqual(s.percentageUsed, 7)
        XCTAssertEqual(s.model, "Samsung SSD 870 EVO 1TB")
        XCTAssertEqual(s.serial, "S6PTNX0R123456")
        XCTAssertEqual(s.firmware, "SVT02B6Q")
        XCTAssertTrue(s.hasDetail)
        XCTAssertEqual(ATASmartParser.smartData(data: data, thresholds: nil, identify: nil, thresholdExceeded: true)?.overallOK, false)
        XCTAssertNil(ATASmartParser.smartData(data: [UInt8](repeating: 0, count: 512), thresholds: nil, identify: nil, thresholdExceeded: nil),
                     "no attributes: no data, never invented values")
        // The verdict reads plug-in data like smartctl data.
        let disk = PhysicalDisk(id: "disk4", model: "Samsung SSD 870 EVO 1TB", sizeBytes: 1_000_204_886_016, isInternal: false, isSolidState: true,
                                busProtocol: "SATA", removable: false, smart: s)
        XCTAssertEqual(DriveVerdict.evaluate(disk: disk, history: [], freeFraction: nil).level, .good)
    }

    func testSelfTestStatusByte() {
        let running = ATASmartParser.selfTest(data: Self.smartData([(0x05, 100, 100, 0)], selfTestStatus: 0xF3))!
        XCTAssertTrue(running.supported)
        XCTAssertTrue(running.running)
        XCTAssertEqual(running.percentRemaining, 30)
        let passed = ATASmartParser.selfTest(data: Self.smartData([(0x05, 100, 100, 0)], selfTestStatus: 0x00))!
        XCTAssertFalse(passed.running)
        XCTAssertEqual(passed.lastResultPassed, true)
        let readFail = ATASmartParser.selfTest(data: Self.smartData([(0x05, 100, 100, 0)], selfTestStatus: 0x79))!
        XCTAssertEqual(readFail.lastResultPassed, false)
        XCTAssertEqual(readFail.lastResult, "Completed: read failure")
        let aborted = ATASmartParser.selfTest(data: Self.smartData([(0x05, 100, 100, 0)], selfTestStatus: 0x10))!
        XCTAssertNil(aborted.lastResultPassed, "aborted by host is neither pass nor fail")
        XCTAssertFalse(ATASmartParser.selfTest(data: Self.smartData([], selfTestCapable: false))!.supported)
        XCTAssertNil(ATASmartParser.selfTest(data: [0, 1]))
    }

    func testPlugInSelfTestNeedsNoSmartctl() {
        var s = SmartData(source: .ataInterface)
        s.selfTest = SelfTestInfo(supported: true)
        XCTAssertTrue(SmartReader.usesPlugInSelfTest(s))
        s.selfTest = SelfTestInfo(supported: false)
        XCTAssertFalse(SmartReader.usesPlugInSelfTest(s))
        var n = SmartData(source: .nvmeInterface)
        n.selfTest = SelfTestInfo(supported: true)
        XCTAssertFalse(SmartReader.usesPlugInSelfTest(n), "NVMe self-tests still go through smartctl")
    }

    func testIdentifyRejectsGarbage() {
        var b = Self.identify(model: "WDC WD40EFZX", serial: "WD-1234", firmware: "81.00A81")
        XCTAssertEqual(ATASmartParser.identify(b)?.model, "WDC WD40EFZX")
        b[54] = 0x01
        XCTAssertEqual(ATASmartParser.identify(b)?.model, "", "non-printable model is dropped")
        XCTAssertEqual(ATASmartParser.identify(b)?.serial, "WD-1234")
        XCTAssertNil(ATASmartParser.identify([0, 1, 2]))
    }
}

final class LinkAndHelperTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testThunderboltLink() {
        XCTAssertEqual(DiskCollector.thunderboltLink(speedCode: 4, width: 2)?.gbps, 40)
        XCTAssertEqual(DiskCollector.thunderboltLink(speedCode: 4, width: 2)?.text, "Thunderbolt 40 Gb/s")
        XCTAssertEqual(DiskCollector.thunderboltLink(speedCode: 8, width: 2)?.gbps, 20)
        XCTAssertEqual(DiskCollector.thunderboltLink(speedCode: 2, width: 2)?.gbps, 80)
        XCTAssertNil(DiskCollector.thunderboltLink(speedCode: 4, width: 0), "no lanes: not connected")
        XCTAssertNil(DiskCollector.thunderboltLink(speedCode: 0, width: 2))
        XCTAssertFalse(DiskCollector.isSlowThunderbolt(speedCode: 4, width: 2, supportedSpeedMask: 14, supportedWidth: 2))
        XCTAssertTrue(DiskCollector.isSlowThunderbolt(speedCode: 4, width: 1, supportedSpeedMask: 14, supportedWidth: 2), "one lane of two")
        XCTAssertTrue(DiskCollector.isSlowThunderbolt(speedCode: 8, width: 2, supportedSpeedMask: 12, supportedWidth: 2), "10 Gb/s lanes on a 20 Gb/s port")
        XCTAssertFalse(DiskCollector.isSlowThunderbolt(speedCode: 8, width: 2, supportedSpeedMask: 8, supportedWidth: 2), "old Thunderbolt 1 port")
        XCTAssertFalse(DiskCollector.isSlowThunderbolt(speedCode: 4, width: 2, supportedSpeedMask: nil, supportedWidth: nil))
    }

    func testThunderboltLinkExplanation() {
        var d = PhysicalDisk(id: "disk6", model: "OWC Envoy Pro", sizeBytes: 2_000_398_934_016, isInternal: false, isSolidState: true,
                             busProtocol: "PCI-Express", removable: false)
        d.linkSpeed = "Thunderbolt 20 Gb/s"
        d.linkSlow = true
        let p = ExtraChecks.evaluate(disk: d, input: .init()).first { $0.id.hasPrefix("storage.extra.link") }
        XCTAssertNotNil(p)
        XCTAssertTrue(p!.title.contains("Thunderbolt 20 Gb/s"))
        XCTAssertFalse(p!.explanation.contains("USB 2"), "Thunderbolt gets its own explanation")
    }

    func testHelperValidation() {
        XCTAssertEqual(StorageHelper.validate(["scan", "disk4", "0"])?.chunk, 4 << 20)
        XCTAssertEqual(StorageHelper.validate(["scan", "disk4", "10", "1"])?.chunk, 1 << 20)
        XCTAssertEqual(StorageHelper.validate(["scan", "disk4", "10", "4"])?.n, 10)
        XCTAssertNil(StorageHelper.validate(["scan", "disk4", "0", "2"]), "only 1 or 4 MiB")
        XCTAssertNil(StorageHelper.validate(["scan", "disk4", "0", "-1"]))
        XCTAssertNil(StorageHelper.validate(["access", "disk4", "400", "1"]), "access takes no block size")
        XCTAssertNil(StorageHelper.validate(["access", "disk4", "1000000"]), "bounded number of reads")
        XCTAssertNil(StorageHelper.validate(["scan", "disk4s1", "0"]))
        XCTAssertNil(StorageHelper.validate(["scan", "disk4", "0", "4", "x"]))
        XCTAssertNil(StorageHelper.validate(["write", "disk4", "0"]))
        XCTAssertEqual(StorageHelper.main(["scan", "disk0", "0", "8"]), 64)
    }

    func testRawScanBlockSize() {
        let ssd = PhysicalDisk(id: "disk0", model: "APPLE SSD", sizeBytes: 500_000_000_000, isInternal: true, isSolidState: true,
                               busProtocol: "Apple Fabric", removable: false)
        let hdd = PhysicalDisk(id: "disk5", model: "WDC WD40EFZX", sizeBytes: 4_000_787_030_016, isInternal: false, isSolidState: false,
                               busProtocol: "USB", removable: false)
        let stick = PhysicalDisk(id: "disk6", model: "SanDisk Ultra", sizeBytes: 32_000_000_000, isInternal: false, isSolidState: false,
                                 busProtocol: "USB", removable: true)
        let tb = PhysicalDisk(id: "disk7", model: "Samsung 990", sizeBytes: 2_000_000_000_000, isInternal: false, isSolidState: true,
                              busProtocol: "PCI-Express", removable: false)
        XCTAssertEqual(DeviceScanEngine.chunkMiB(for: ssd), 4)
        XCTAssertEqual(DeviceScanEngine.chunkMiB(for: hdd), 1)
        XCTAssertEqual(DeviceScanEngine.chunkMiB(for: stick), 1)
        XCTAssertEqual(DeviceScanEngine.chunkMiB(for: tb), 4)
    }
}

final class CleanupAdditionsTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testUpdateLeftoverGuard() {
        let u = Cleaner.updatesFolder
        XCTAssertTrue(Cleaner.isSafeUpdateLeftover(u.appendingPathComponent("041-12345"), isSymlink: false))
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(u, isSymlink: false), "never the folder itself")
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(u.appendingPathComponent("index.plist"), isSymlink: false), "catalogue plists stay")
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(u.appendingPathComponent("041-12345"), isSymlink: true), "links are never followed")
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(u.appendingPathComponent("041-12345/sub"), isSymlink: false), "direct children only")
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(URL(fileURLWithPath: "/Library/Updates/../Caches"), isSymlink: false))
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(URL(fileURLWithPath: "/System/Library/Updates/x"), isSymlink: false))
        XCTAssertFalse(Cleaner.isSafeUpdateLeftover(u.appendingPathComponent(".hidden"), isSymlink: false))
    }

    func testUnavailableSimulators() {
        let json = """
        {"devices": {
          "com.apple.CoreSimulator.SimRuntime.iOS-16-4": [
            {"udid": "B-2", "name": "iPhone 14", "isAvailable": false, "availabilityError": "runtime profile not found",
             "dataPath": "/Users/me/Library/Developer/CoreSimulator/Devices/B-2/data"},
            {"udid": "A-1", "name": "iPad", "isAvailable": false}
          ],
          "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [
            {"udid": "C-3", "name": "iPhone 16", "isAvailable": true, "dataPath": "/x/C-3/data"}
          ]
        }}
        """
        let sims = Cleaner.unavailableSimulators(Data(json.utf8))
        XCTAssertEqual(sims.map(\.udid), ["A-1", "B-2"])
        XCTAssertNil(sims[0].folder)
        XCTAssertEqual(sims[1].folder?.path, "/Users/me/Library/Developer/CoreSimulator/Devices/B-2")
        XCTAssertTrue(Cleaner.unavailableSimulators(Data("not json".utf8)).isEmpty)
    }

    func testOptInItemsAreNotSelectedByDefaultAndShowTheirCommand() {
        let updates = CleanItem(id: "updates", title: "", explanation: "", paths: [Cleaner.updatesFolder.appendingPathComponent("041-1")],
                                bytes: 5_000, risk: .ok, toTrash: false, needsAdmin: true, optIn: true)
        let sims = CleanItem(id: "simulators", title: "", explanation: "", paths: [], bytes: 9_000, risk: .ok, toTrash: false, optIn: true)
        let caches = CleanItem(id: "caches", title: "", explanation: "", paths: [], bytes: 1_000, risk: .ok, toTrash: false)
        XCTAssertEqual(Recommendations.defaultSelection([updates, sims, caches]), ["caches"])
        XCTAssertEqual(Recommendations.groups([updates, sims, caches]).safe.count, 3, "listed with the safe items, just not ticked")
        XCTAssertEqual(Cleaner.command(for: sims), "xcrun simctl delete unavailable")
        XCTAssertTrue(Cleaner.command(for: updates)?.contains("/Library/Updates/041-1") == true)
        XCTAssertTrue(Cleaner.command(for: updates)?.contains("/bin/rm") == true)
        XCTAssertNil(Cleaner.command(for: caches))
    }
}

final class SpaceExtrasTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testBlocks() {
        let b = SpaceExtras.blocks(usedBytes: 300, scannedBytes: 200, purgeableBytes: 30)
        XCTAssertEqual(b, [SpaceExtra(kind: .system, bytes: 70), SpaceExtra(kind: .purgeable, bytes: 30)])
        XCTAssertEqual(SpaceExtras.blocks(usedBytes: 200, scannedBytes: 250, purgeableBytes: nil), [], "clones and hard links: no negative block")
        XCTAssertEqual(SpaceExtras.blocks(usedBytes: 230, scannedBytes: 200, purgeableBytes: 40), [SpaceExtra(kind: .purgeable, bytes: 40)])
        XCTAssertEqual(SpaceExtras.blocks(usedBytes: nil, scannedBytes: 200, purgeableBytes: nil), [], "a plain folder has no extra blocks")
    }
}

final class SharedVerdictTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    /// The health check and the report use the same verdict as the page, free space included.
    @MainActor func testHealthCheckVerdictMatchesStore() {
        var s = SmartData(source: .nvmeInterface)
        s.criticalWarning = 0; s.availableSparePercent = 100; s.spareThresholdPercent = 99; s.percentageUsed = 2; s.mediaErrors = 0
        var data = VolumeInfo(id: "disk3s5", name: "Data", mountPoint: "/System/Volumes/Data", fileSystem: "APFS", sizeBytes: 500_000_000_000,
                              usedBytes: 490_000_000_000, freeBytes: 10_000_000_000)
        data.roles = ["Data"]
        data.containerID = "disk3"
        let disk = PhysicalDisk(id: "disk0", model: "APPLE SSD", sizeBytes: 500_277_792_768, isInternal: true, isSolidState: true,
                                busProtocol: "Apple Fabric", removable: false, volumes: [data], smart: s)
        let check = StorageHealth.verdict(disk)
        XCTAssertEqual(check, StorageStore.shared.verdict(for: disk))
        XCTAssertEqual(check.level, .watch, "2 % free: nearly full counts on every screen")
    }
}
