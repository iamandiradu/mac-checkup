import XCTest
import CheckupCore
@testable import DiagnosticsFeature

final class ToolsTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testSystemExtensionsParser() {
        let text = """
        2 extension(s)
        --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\t4AYE5J54KN\tcom.sentinelone.network-monitoring (26.2.2/9016)\tcom.sentinelone.network-monitoring\t[activated enabled]
        --- com.apple.system_extension.driver_extension
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        \t\tABCDE12345\tcom.vendor.dext (1.0/1)\tVendor Driver\t[activated waiting for user]
        """
        let rows = ExtensionParsers.systemExtensions(text)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].bundleID, "com.sentinelone.network-monitoring")
        XCTAssertEqual(rows[0].version, "26.2.2/9016")
        XCTAssertEqual(rows[0].teamID, "4AYE5J54KN")
        XCTAssertTrue(rows[0].enabled && rows[0].active)
        XCTAssertEqual(rows[0].state, "activated enabled")
        XCTAssertEqual(rows[0].category, "com.apple.system_extension.network_extension")
        XCTAssertTrue(rows[1].needsApproval)
        XCTAssertFalse(rows[1].enabled)
        XCTAssertEqual(ExtensionCollector.status(rows[1]), .waitingApproval)
        XCTAssertEqual(ExtensionCollector.kind(category: rows[1].category), .driverKit)
        XCTAssertEqual(ExtensionCollector.kind(category: rows[0].category), .network)
        XCTAssertTrue(ExtensionParsers.systemExtensions("0 extension(s)\n").isEmpty)
    }

    func testKmutilParser() {
        let text = """
        No variant specified, falling back to release
        Index Refs Address            Size       Wired      Name (Version) UUID <Linked Against>
            3  239 0                  0          0          com.apple.kpi.bsd (27.2.0) BA25FDD8-FC20-3CC5-9606-996FED0E1891 <>
          212    0 0xfffffe0011110000 0x5000     0x5000     com.vendor.UsbSerialDriver (2.1.0) 0A1B2C3D-0000-1111-2222-333344445555 <45 12 6 5 3>
        """
        let k = ExtensionParsers.loadedKexts(text)
        XCTAssertEqual(k.count, 2)
        XCTAssertEqual(k[0].bundleID, "com.apple.kpi.bsd")
        XCTAssertFalse(k[0].isThirdParty)
        XCTAssertEqual(k[1].bundleID, "com.vendor.UsbSerialDriver")
        XCTAssertEqual(k[1].version, "2.1.0")
        XCTAssertEqual(k[1].index, 212)
        XCTAssertTrue(k[1].isThirdParty)
    }

    func testMachOArchitectures() {
        var fat = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2])
        fat += Data([0x01, 0x00, 0x00, 0x07, 0, 0, 0, 3]) + Data(count: 12)
        fat += Data([0x01, 0x00, 0x00, 0x0C, 0, 0, 0, 2]) + Data(count: 12)
        XCTAssertEqual(ExtensionParsers.architectures(fat), ["x86_64", "arm64e"])
        let thin = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01, 0x03, 0, 0, 0])
        XCTAssertEqual(ExtensionParsers.architectures(thin), ["x86_64"])
        XCTAssertEqual(ExtensionParsers.architectures(Data([1, 2])), [])
    }

    func testDeviceParsers() {
        let json: [String: Any] = [
            "SPUSBHostDataType": [["_name": "USB 3.1 Bus", "Driver": "AppleT8132USBXHCI", "USBKeyLocationID": "0x00000000",
                                   "_items": [["_name": "Hub", "USBDeviceKeyVendorID": "0x05e3", "USBDeviceKeyProductID": "0x0610",
                                               "_items": [["_name": "Disk", "USBDeviceKeyVendorID": "0x0781", "USBDeviceKeyProductID": "0x5581",
                                                           "USBDeviceKeyCurrentRequired": "896", "USBDeviceKeyCurrentAvailable": "500"]]]]]],
            "SPThunderboltDataType": [["_name": "bus0", "device_name_key": "MacBook Pro",
                                       "receptacle_1_tag": ["receptacle_id_key": "1", "receptacle_status_key": "receptacle_link_error"]]],
            "SPBluetoothDataType": [["device_connected": [["Keyboard": ["device_address": "AA:BB", "device_minorType": "Keyboard"]]]]],
        ]
        let usb = ExtensionParsers.usbDevices(json)
        XCTAssertEqual(usb.map(\.name), ["Hub", "Disk"])
        XCTAssertEqual(usb[1].vendorID, "0x0781")
        XCTAssertEqual(usb[1].problem, .overCurrent)
        XCTAssertNil(usb[0].problem)
        let tb = ExtensionParsers.thunderbolt(json)
        XCTAssertEqual(tb.count, 1)
        XCTAssertNotNil(tb.first?.problem)
        let bt = ExtensionParsers.bluetooth(json)
        XCTAssertEqual(bt.first?.name, "Keyboard")
        XCTAssertTrue(bt.first?.connected ?? false)
    }

    func testAutoCleanAllowList() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("acl-\(UUID().uuidString)").resolvingSymlinksInPath()
        let caches = home.appendingPathComponent("Library/Caches/com.vendor.app")
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        let outside = home.appendingPathComponent("Documents/secret")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/escape"), withDestinationURL: outside)
        // The fake home lives in the real temp folder: point the temp root elsewhere for this test.
        let savedTemp = AutoClean.temporaryRoot
        AutoClean.temporaryRoot = { home.appendingPathComponent("tmp") }
        defer { try? fm.removeItem(at: home); AutoClean.temporaryRoot = savedTemp }

        XCTAssertTrue(AutoClean.isAllowed(caches.appendingPathComponent("file.db"), home: home))
        XCTAssertTrue(AutoClean.isAllowed(home.appendingPathComponent("Library/Logs/app.log"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Library/Caches"), home: home), "the root itself")
        XCTAssertFalse(AutoClean.isAllowed(home, home: home), "home root")
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Documents/a.txt"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Desktop/a.txt"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Library/Caches/escape/file"), home: home), "symlink escape")
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Library/Caches/../../Documents/a"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Library/Logs/DiagnosticReports/x.ips"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Library/Preferences/com.apple.dock.plist"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(URL(fileURLWithPath: "/System/Library/Caches/x"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(URL(fileURLWithPath: "/etc/hosts"), home: home))
        XCTAssertTrue(AutoClean.isAllowed(URL(fileURLWithPath: "/Applications/Install macOS Sequoia.app"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(URL(fileURLWithPath: "/Applications/Safari.app"), home: home))
        XCTAssertFalse(AutoClean.isAllowed(home.appendingPathComponent("Library/Caches/\(AppPaths.bundleID)/x"), home: home))

        // Files scan respects the age rule and never follows the link.
        try Data(repeating: 1, count: 10).write(to: caches.appendingPathComponent("new.bin"))
        let old = caches.appendingPathComponent("old.bin")
        try Data(repeating: 1, count: 10).write(to: old)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86400), .creationDate: Date(timeIntervalSinceNow: -30 * 86400)], ofItemAtPath: old.path)
        try Data(repeating: 1, count: 10).write(to: outside.appendingPathComponent("keep.txt"))
        let items = AutoClean.files(in: home.appendingPathComponent("Library/Caches"), home: home, olderThan: 7 * 86400, now: Date())
        XCTAssertEqual(items.map { $0.url.lastPathComponent }, ["old.bin"])
        XCTAssertEqual(items.first?.topLevel, "com.vendor.app")
    }

    func testBrewPreviewAndSnapshots() {
        XCTAssertEqual(AutoClean.parseBrewPreview("==> This operation would free approximately 1.5GB of disk space."), 1_500_000_000)
        XCTAssertEqual(AutoClean.parseBrewPreview("nothing"), 0)
        let s = SystemLeftovers.parseSnapshots("Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-06-101500.local\ncom.apple.os.update-ABC\n")
        XCTAssertEqual(s.count, 2)
        XCTAssertNotNil(s[0].date)
        XCTAssertNil(s[1].date)
    }

    func testTweakRoundTripRestoresOriginal() async {
        let prefs = InMemoryPreferences()
        prefs.store["com.apple.dock|launchanim"] = .bool(true)   // existed
        // mineffect and NSAutomaticWindowAnimationsEnabled did not exist
        let tweaks = OptimizeTweaks.make(backend: prefs, includeSystem: false)
        let t = tweaks.first { $0.id == "faster-animations" }!
        let original = await t.read()
        let wasApplied = await t.isApplied()
        XCTAssertFalse(wasApplied)
        let applied = await t.apply()
        XCTAssertTrue(applied)
        let nowApplied = await t.isApplied()
        XCTAssertTrue(nowApplied)
        XCTAssertEqual(prefs.store["com.apple.dock|mineffect"], .string("scale"))
        let reverted = await t.revert(original)
        XCTAssertTrue(reverted)
        XCTAssertEqual(prefs.store["com.apple.dock|launchanim"], .bool(true))
        XCTAssertNil(prefs.store["com.apple.dock|mineffect"], "key that did not exist is deleted again")
        XCTAssertNil(prefs.store["NSGlobalDomain|NSAutomaticWindowAnimationsEnabled"])

        // Types are kept exactly (double stays double, int stays int).
        prefs.store["com.apple.dock|expose-animation-duration"] = .double(0.25)
        let mc = tweaks.first { $0.id == "faster-mission-control" }!
        let orig2 = await mc.read()
        _ = await mc.apply()
        _ = await mc.revert(orig2)
        XCTAssertEqual(prefs.store["com.apple.dock|expose-animation-duration"], .double(0.25))

        // A refused write is reported as not applied.
        prefs.refuseWrites = ["com.apple.universalaccess"]
        let rm = tweaks.first { $0.id == "reduce-motion" }!
        let ok = await rm.apply()
        XCTAssertFalse(ok)
        XCTAssertGreaterThanOrEqual(tweaks.count, 12)
        XCTAssertEqual(Set(tweaks.map(\.id)).count, tweaks.count)
    }

    func testPowerModeParser() {
        let text = "Battery Power:\n lowpowermode 0\n powermode 0\nAC Power:\n powermode 2\n hibernatemode 3\n"
        XCTAssertEqual(OptimizeTweaks.parsePowerModes(text), ["battery": 0, "ac": 2])
        XCTAssertEqual(Hibernate.parseMode(" hibernatemode        3\n"), 3)
        XCTAssertNil(Hibernate.parseMode("nothing"))
    }

    func testShutdownTimerMaths() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let fire = ShutdownTimer.fireDate(now: now, minutes: 30)
        XCTAssertEqual(fire.timeIntervalSince(now), 1800)
        XCTAssertEqual(ShutdownTimer.fireDate(now: now, minutes: 0).timeIntervalSince(now), 60, "at least one minute")
        XCTAssertEqual(ShutdownTimer.remaining(until: fire, now: now.addingTimeInterval(1799.2)), 1)
        XCTAssertEqual(ShutdownTimer.remaining(until: fire, now: now.addingTimeInterval(5000)), 0)
        XCTAssertEqual(ShutdownTimer.severity(remaining: 1200), .info)
        XCTAssertEqual(ShutdownTimer.severity(remaining: 599), .warning)
        XCTAssertEqual(ShutdownTimer.severity(remaining: 179), .critical)
        XCTAssertEqual(ShutdownTimer.shutdownMinutes(until: fire, now: now.addingTimeInterval(61)), 29)
        XCTAssertTrue(ShutdownTimer.shouldRestore(ShutdownPlan(action: .shutDown, fireDate: now.addingTimeInterval(600), force: false), now: now))
        XCTAssertFalse(ShutdownTimer.shouldRestore(ShutdownPlan(action: .shutDown, fireDate: now.addingTimeInterval(-1), force: false), now: now))
        XCTAssertEqual(ShutdownTimer.appleScript(for: .restart), "tell application \"System Events\" to restart")
    }

    func testShellCatalogueSanity() {
        let c = ShellActions.catalogue
        XCTAssertGreaterThanOrEqual(c.count, 8)
        for a in c {
            XCTAssertTrue(ShellActions.isSafe(a), a.id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: a.executable) || a.executable == "/usr/sbin/purge", a.executable)
            if a.changesSystem && !a.needsAdmin { XCTAssertNotNil(a.inverse, "\(a.id) changes the system without an inverse") }
        }
        XCTAssertFalse(ShellActions.isSafe(ShellAction(id: "x", title: "", explanation: "", executable: "ls", arguments: [], needsAdmin: false, changesSystem: false)))
        XCTAssertFalse(ShellActions.isSafe(ShellAction(id: "x", title: "", explanation: "", executable: "/bin/ls", arguments: ["a; rm -rf ~"], needsAdmin: false, changesSystem: false)))
    }

    func testRepairInterpreters() {
        XCTAssertEqual(Repair.interpretIntegrity(csrutil: "System Integrity Protection status: enabled.", authenticatedRoot: "Authenticated Root status: enabled", diskInfo: "   Sealed:                    Yes").0, .ok)
        XCTAssertEqual(Repair.interpretIntegrity(csrutil: "System Integrity Protection status: disabled.", authenticatedRoot: "Authenticated Root status: enabled", diskInfo: "Sealed: Yes").0, .warning)
        XCTAssertEqual(Repair.interpretIntegrity(csrutil: "status: enabled", authenticatedRoot: "status: enabled", diskInfo: "Sealed: Broken").0, .critical)
        XCTAssertEqual(Repair.interpretVerify("Checking file system\nThe volume Macintosh HD appears to be OK", exitCode: 0).0, .ok)
        XCTAssertEqual(Repair.interpretVerify("error: invalid inode\nFile system check exit code is 8.", exitCode: 1).0, .critical)
        XCTAssertEqual(Repair.progress(in: "Progress: 45%"), 45)
        XCTAssertNil(Repair.progress(in: "no number"))
    }

    func testPermissionsAutomationCodes() {
        XCTAssertEqual(PermissionsProbe.automationState(osStatus: 0), .granted)
        XCTAssertEqual(PermissionsProbe.automationState(osStatus: -1743), .denied)
        XCTAssertEqual(PermissionsProbe.automationState(osStatus: -1744), .notAsked)
        XCTAssertEqual(PermissionsProbe.automationState(osStatus: -600), .unknown)
    }
}
