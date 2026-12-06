import XCTest
import CheckupCore
@testable import SystemInfoFeature

/// Facts parsers, tables, "To check" rules, cards, drawings and the health check.
final class LogicTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    static func sampleInventory() -> HardwareInventory {
        var inv = HardwareInventory()
        for (t, j) in [("SPHardwareDataType", Fixtures.hardware), ("SPMemoryDataType", Fixtures.memory), ("SPDisplaysDataType", Fixtures.displays),
                       ("SPStorageDataType", Fixtures.storage), ("SPNVMeDataType", Fixtures.nvme), ("SPThunderboltDataType", Fixtures.thunderbolt),
                       ("SPBluetoothDataType", Fixtures.bluetooth), ("SPAudioDataType", Fixtures.audio), ("SPCameraDataType", Fixtures.camera),
                       ("SPPowerDataType", Fixtures.power), ("SPAirPortDataType", Fixtures.airport), ("SPNetworkDataType", Fixtures.network),
                       ("SPSoftwareDataType", Fixtures.software), ("SPiBridgeDataType", Fixtures.ibridge)] {
            InventoryCollector.apply(t, json: Data(j.utf8), to: &inv)
        }
        inv.machine.formFactor = "macBookPro"
        inv.memory.totalBytes = 24 * 1_073_741_824
        inv.chip.name = "Apple M4 Pro"
        inv.chip.efficiencyCores = 4
        inv.os.productVersion = "27.2.1"
        inv.os.build = "26B131"
        inv.protection.sip = true; inv.protection.fileVault = true; inv.protection.firewall = false; inv.protection.gatekeeper = true
        return inv
    }

    func testProtectionParsers() {
        XCTAssertEqual(ProtectionParser.sip("System Integrity Protection status: enabled."), true)
        XCTAssertEqual(ProtectionParser.sip("System Integrity Protection status: disabled."), false)
        XCTAssertNil(ProtectionParser.sip("command not found"))
        XCTAssertEqual(ProtectionParser.fileVault("FileVault is On."), true)
        XCTAssertEqual(ProtectionParser.fileVault("FileVault is Off."), false)
        XCTAssertEqual(ProtectionParser.firewall("Firewall is enabled. (State = 1)"), true)
        XCTAssertEqual(ProtectionParser.firewall("Firewall is disabled. (State = 0)"), false)
        XCTAssertEqual(ProtectionParser.gatekeeper("assessments enabled"), true)
        XCTAssertEqual(ProtectionParser.gatekeeper("assessments disabled"), false)
        var p = ProtectionInfo()
        XCTAssertEqual(p.score.known, 0)
        p.sip = true; p.secureBoot = "Full Security"; p.fileVault = false
        XCTAssertEqual(p.score.active, 2); XCTAssertEqual(p.score.known, 3)
    }

    func testInstallHistory() throws {
        let f = ISO8601DateFormatter()
        let list: [[String: Any]] = [
            ["displayName": "macOS 27.2", "date": f.date(from: "2026-11-02T09:25:35Z")!, "processName": "softwareupdated"],
            ["displayName": "Google Chrome", "date": f.date(from: "2026-11-30T09:25:35Z")!, "processName": "installer"],
            ["displayName": "macOS 27.2.1", "date": f.date(from: "2026-11-19T07:30:21Z")!, "processName": "softwareupdated"],
            ["displayName": "XProtectPlistConfigData", "date": f.date(from: "2026-12-01T07:30:21Z")!, "processName": "softwareupdated"],
            ["displayName": "broken"],
        ]
        let last = try XCTUnwrap(InstallHistory.lastMacOSUpdate(list))
        XCTAssertEqual(last.name, "macOS 27.2.1")
        XCTAssertNil(InstallHistory.lastMacOSUpdate([]))
    }

    func testMacOSSupportAndModelTable() {
        XCTAssertEqual(MacOSSupport.status(major: 27), .current)
        XCTAssertEqual(MacOSSupport.status(major: 15), .supported)
        XCTAssertEqual(MacOSSupport.status(major: 14), .unsupported)
        XCTAssertEqual(MacOSSupport.status(major: 28), .newer)
        XCTAssertEqual(ModelTable.marketingName(identifier: "Mac16,1", productName: nil, machineName: "MacBook Pro"), "MacBook Pro (14-inch, M4, 2024)")
        XCTAssertEqual(ModelTable.marketingName(identifier: "Mac16,1", productName: "MacBook Pro (14-inch, Nov 2024)", machineName: nil), "MacBook Pro (14-inch, Nov 2024)")
        XCTAssertEqual(ModelTable.marketingName(identifier: "Mac99,9", productName: nil, machineName: "Mac mini"), "Mac mini (Mac99,9)")
        XCTAssertEqual(ModelTable.marketingName(identifier: "Mac99,9", productName: nil, machineName: nil), "Mac99,9")
        XCTAssertEqual(ChipFacts.neuralEngineCores(chipName: "Apple M2 Ultra"), 32)
        XCTAssertEqual(ChipFacts.shortName("Apple M4 Pro"), "M4 Pro")
    }

    func testHealthCheckResult() {
        XCTAssertEqual(SystemInfoModule.macOSSupportResult(version: "27.2").severity, .ok)
        XCTAssertEqual(SystemInfoModule.macOSSupportResult(version: "26.4").severity, .info)
        XCTAssertEqual(SystemInfoModule.macOSSupportResult(version: "13.6").severity, .warning)
        XCTAssertEqual(SystemInfoModule.macOSSupportResult(version: nil).severity, .notTested)
        XCTAssertEqual(SystemInfoModule.descriptor.healthChecks.first?.id, "system-info.macos-supported")
    }

    func testAttentionItems() {
        var inv = Self.sampleInventory()
        let now = Date()
        inv.os.lastUpdate = now.addingTimeInterval(-90 * 86_400)
        let ids = Attention.items(inv, now: now).map(\.id)
        XCTAssertTrue(ids.contains("disk.Backup"))
        XCTAssertFalse(ids.contains("disk.Macintosh HD"))
        XCTAssertTrue(ids.contains("os.stale"))
        XCTAssertTrue(ids.contains("protection"), "firewall off and reduced Secure Boot")
        XCTAssertTrue(ids.contains("battery"))
        XCTAssertEqual(Attention.items(inv, now: now).first?.severity, .critical, "most severe first")

        var clean = HardwareInventory()
        clean.os.productVersion = "27.2"
        clean.os.lastUpdate = now.addingTimeInterval(-3 * 86_400)
        XCTAssertTrue(Attention.items(clean, now: now).isEmpty)
        clean.os.productVersion = "13.6"
        XCTAssertEqual(Attention.items(clean, now: now).map(\.id), ["os.unsupported"])
    }

    func testCardsHideEmptyValuesAndFilter() {
        let inv = Self.sampleInventory()
        let cards = InfoCards.all(inv)
        XCTAssertTrue(cards.allSatisfy { $0.facts.allSatisfy { !$0.value.isEmpty } })
        XCTAssertTrue(cards.allSatisfy { $0.items.allSatisfy { $0.facts.allSatisfy { !$0.value.isEmpty } } })
        XCTAssertNotNil(cards.first { $0.id == "chip" })
        XCTAssertEqual(cards.first { $0.id == "storage" }?.severity, .critical)
        XCTAssertEqual(InfoCards.filter(cards, query: "").count, cards.count)
        XCTAssertEqual(InfoCards.filter(cards, query: "lpddr5").map(\.id), ["memory"])
        XCTAssertTrue(InfoCards.filter(cards, query: "zzzz-no-match").isEmpty)
        // A Mac without battery, Wi-Fi or Bluetooth still gets the core cards.
        let bare = InfoCards.all(HardwareInventory())
        XCTAssertEqual(Set(bare.map(\.id)), ["chip", "memory", "storage", "protection", "macos"])
    }

    func testTimeline() {
        var os = OSInfo()
        let now = Date()
        os.setupDate = now.addingTimeInterval(-100 * 86_400)
        os.lastUpdate = now.addingTimeInterval(-25 * 86_400)
        let t = InfoCards.timeline(os, now: now)
        XCTAssertEqual(t.count, 3)
        XCTAssertEqual(t[0].fraction, 0, accuracy: 0.001)
        XCTAssertEqual(t[1].fraction, 0.75, accuracy: 0.01)
        XCTAssertEqual(t[2].fraction, 1, accuracy: 0.001)
        XCTAssertEqual(InfoCards.daysSinceUpdate(os, now: now), 25)
    }

    func testDrawingSelectionPerFormFactor() {
        XCTAssertEqual(Catalog.machineKey(formFactor: "macBookAir"), "mac.macbook-air")
        XCTAssertEqual(Catalog.machineKey(formFactor: "macBookPro"), "mac.macbook-pro")
        XCTAssertEqual(Catalog.machineKey(formFactor: "macMini"), "mac.mini")
        XCTAssertEqual(Catalog.machineKey(formFactor: "iMac"), "mac.imac")
        XCTAssertEqual(Catalog.machineKey(formFactor: "macStudio"), "mac.studio")
        XCTAssertEqual(Catalog.machineKey(formFactor: "macPro"), "mac.pro")
        XCTAssertEqual(Catalog.machineKey(formFactor: nil), "mac.mini")
        for f in ["macBookAir", "macBookPro", "macMini", "iMac", "macStudio", "macPro", "unknown"] {
            XCTAssertTrue(Catalog.allKeys.contains(Catalog.machineKey(formFactor: f)))
        }
    }

    /// Walks the whole catalog: every drawing has shapes inside its box, renders to SVG and into a bitmap context.
    func testCatalogWalk() throws {
        let inv = Self.sampleInventory()
        XCTAssertEqual(Set(Catalog.allKeys).count, Catalog.allKeys.count)
        for key in Catalog.allKeys {
            let ill = Catalog.illustration(key, inventory: inv)
            XCTAssertEqual(ill.key, key)
            XCTAssertFalse(ill.shapes.isEmpty, key)
            let box = CGRect(origin: .zero, size: ill.size).insetBy(dx: -1, dy: -1)
            for s in ill.shapes { XCTAssertTrue(box.contains(s.bounds), "\(key) shape outside its box: \(s.bounds)") }
            let svg = ill.svg(width: 120)
            XCTAssertTrue(svg.hasPrefix("<svg") && svg.hasSuffix("</svg>"), key)
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ill.draw(in: ctx, rect: CGRect(x: 0, y: 0, width: 120, height: 80))
        }
        // Chip drawing carries the chip name.
        let chip = Catalog.illustration(Catalog.chipKey, inventory: inv)
        XCTAssertTrue(chip.svg().contains("M4 Pro"))
    }

    func testOverlayUsesCacheOnlyForSameBuild() {
        var cached = Self.sampleInventory(); cached.osBuild = "26B131"
        var fast = HardwareInventory(); fast.osBuild = "26B131"; fast.machine.computerName = "Fresh"
        fast.slow = ["SPHardwareDataType": .pending]
        let merged = InventoryStore.overlay(fast: fast, cached: cached)
        XCTAssertEqual(merged.drives.count, 1)
        XCTAssertEqual(merged.machine.computerName, "Fresh")
        XCTAssertEqual(merged.slow["SPHardwareDataType"], .pending)
        fast.osBuild = "27A1"
        XCTAssertTrue(InventoryStore.overlay(fast: fast, cached: cached).drives.isEmpty)
        XCTAssertEqual(InventoryStore.mask("FAKESER123"), "FAKE••••••")
    }

    func testInventoryCodableRoundTrip() throws {
        let inv = Self.sampleInventory()
        let data = try JSONEncoder().encode(inv)
        XCTAssertEqual(try JSONDecoder().decode(HardwareInventory.self, from: data), inv)
    }
}
