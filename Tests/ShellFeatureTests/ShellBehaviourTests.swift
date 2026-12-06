import XCTest
import CheckupCore
@testable import ShellFeature

final class SettingsBackupTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testExportImportRoundTrip() throws {
        let a = SettingsStore(url: TestSupport.temporaryFile("settings-a.json"))
        a.update { $0.theme = .dark; $0.cpuTempLimit = 95; $0.accent = "#123456"; $0.workshopName = "Shop, \"Quoted\"" }
        a.setValue("shell-settings.menubar.enabled", true)
        a.flush()
        let file = TestSupport.temporaryFile("export.json")
        try a.export(to: file)
        let data = try Data(contentsOf: file)
        XCTAssertTrue(SettingsBackup.isSettingsFile(data))

        let b = SettingsStore(url: TestSupport.temporaryFile("settings-b.json"))
        try b.importSettings(from: file)
        XCTAssertEqual(b.settings, a.settings)
        XCTAssertEqual(b.value("shell-settings.menubar.enabled", default: false), true)
    }

    func testRejectsForeignFiles() throws {
        XCTAssertFalse(SettingsBackup.isSettingsFile(Data("{}".utf8)))
        XCTAssertFalse(SettingsBackup.isSettingsFile(Data("{\"appID\":\"SMDWin\",\"schemaVersion\":1}".utf8)))
        XCTAssertFalse(SettingsBackup.isSettingsFile(Data("{\"appID\":\"com.maccheckup.settings\"}".utf8)))
        XCTAssertFalse(SettingsBackup.isSettingsFile(Data("garbage".utf8)))
        XCTAssertTrue(SettingsBackup.isSettingsFile(Data("{\"appID\":\"com.maccheckup.settings\",\"schemaVersion\":1}".utf8)))
    }

    func testBackupBeforeImport() throws {
        let store = SettingsStore(url: TestSupport.temporaryFile("settings-c.json"))
        let url = try XCTUnwrap(SettingsBackup.backupCurrent(store: store))
        XCTAssertTrue(SettingsBackup.isSettingsFile(try Data(contentsOf: url)))
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, AppPaths.backups.standardizedFileURL)
    }

    func testExportFileName() {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 6; c.hour = 9
        XCTAssertEqual(SettingsBackup.exportFileName(date: Calendar.current.date(from: c)!), "MacCheckup-settings-2026-12-06.json")
    }
}

final class CloseBehaviorTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDecisionTable() {
        XCTAssertEqual(CloseBehavior.decide(action: .quit, otherVisibleWindows: 0), .quit)
        XCTAssertEqual(CloseBehavior.decide(action: .quit, otherVisibleWindows: 2), .keepRunning)
        XCTAssertEqual(CloseBehavior.decide(action: .keepInMenuBar, otherVisibleWindows: 0), .hideToMenuBar)
        XCTAssertEqual(CloseBehavior.decide(action: .keepInMenuBar, otherVisibleWindows: 1), .keepRunning)
    }
}

final class DataFolderTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func makeTree() throws -> URL {
        let root = TestSupport.temporaryFile("tree")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Logs/sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Reports"), withIntermediateDirectories: true)
        try Data(count: 3000).write(to: root.appendingPathComponent("Logs/a.log"))
        try Data(count: 1000).write(to: root.appendingPathComponent("Logs/sub/b.log"))
        try Data(count: 500).write(to: root.appendingPathComponent("Reports/r.pdf"))
        try Data(count: 10).write(to: root.appendingPathComponent("settings.json"))
        return root
    }

    func testSizeSummary() throws {
        let root = try makeTree()
        let s = DataFolder.sizeSummary(root: root)
        XCTAssertEqual(s.map(\.name), ["Logs", "Reports", "settings.json"])
        XCTAssertEqual(s[0].bytes, 4000)
        XCTAssertEqual(s[0].files, 2)
        XCTAssertEqual(s[1].bytes, 500)
        XCTAssertEqual(s[2].bytes, 10)
        XCTAssertTrue(DataFolder.missingFolders(root: root).contains("Screenshots"))
        XCTAssertFalse(DataFolder.missingFolders(root: root).contains("Logs"))
    }

    func testOldFiles() throws {
        let root = try makeTree()
        let old = root.appendingPathComponent("Logs/a.log")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-10 * 86_400)], ofItemAtPath: old.path)
        let recentReport = root.appendingPathComponent("Reports/r.pdf")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-10 * 86_400)], ofItemAtPath: recentReport.path)
        let list = DataFolder.oldFiles(root: root)
        XCTAssertEqual(list.map { $0.url.lastPathComponent }, ["a.log"], "logs expire after 7 days, reports after 90")
    }

    func testMigrationNeverOverwrites() throws {
        let fm = FileManager.default
        let src = TestSupport.temporaryFile("legacy"), dst = TestSupport.temporaryFile("current")
        try fm.createDirectory(at: src.appendingPathComponent("Logs"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dst.appendingPathComponent("Logs"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: src.appendingPathComponent("settings.json"))
        try Data("new".utf8).write(to: dst.appendingPathComponent("settings.json"))
        try Data("x".utf8).write(to: src.appendingPathComponent("Logs/old.log"))
        try Data("y".utf8).write(to: src.appendingPathComponent("notes.txt"))
        let r = DataFolder.migrate(from: src, to: dst)
        XCTAssertEqual(r.moved, 2)
        XCTAssertEqual(r.skipped, 1)
        XCTAssertEqual(try String(contentsOf: dst.appendingPathComponent("settings.json"), encoding: .utf8), "new")
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("Logs/old.log").path))
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("notes.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: src.appendingPathComponent("settings.json").path), "skipped files stay in the old folder")
    }
}

final class SelfTestTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testAggregation() {
        func item(_ s: Severity) -> SelfTestItem { SelfTestItem(id: UUID().uuidString, title: "t", severity: s, detail: "") }
        XCTAssertEqual(SelfTest.summary([]), .notTested)
        XCTAssertEqual(SelfTest.summary([item(.notTested)]), .notTested)
        XCTAssertEqual(SelfTest.summary([item(.ok), item(.notTested)]), .ok)
        XCTAssertEqual(SelfTest.summary([item(.ok), item(.info), item(.warning)]), .warning)
        XCTAssertEqual(SelfTest.summary([item(.critical), item(.ok)]), .critical)
        XCTAssertEqual(SelfTest.counts([item(.ok), item(.ok), item(.warning)])[.ok], 2)
        XCTAssertTrue(SelfTest.text([item(.critical)]).contains("Result: FAIL"))
    }

    func testModuleSanity() {
        let good = [SelfTest.ModuleShape(id: "a", pages: ["dashboard"], windows: ["w1"], toolbar: ["t"], healthChecks: ["h"]),
                    SelfTest.ModuleShape(id: "b", pages: ["settings"], windows: ["w2"], toolbar: [], healthChecks: [])]
        XCTAssertEqual(SelfTest.summary(SelfTest.moduleItems(good)), .ok)
        let bad = good + [SelfTest.ModuleShape(id: "c", pages: ["settings"], windows: ["w1"], toolbar: [], healthChecks: [])]
        let items = SelfTest.moduleItems(bad)
        XCTAssertEqual(items.first { $0.id == "modules.pages" }?.severity, .critical)
        XCTAssertTrue(items.first { $0.id == "modules.windows" }?.detail.contains("w1") == true)
    }

    func testSensorExpectations() {
        let all = SelfTest.sensorItems(TestFixtures.sources(fans: 1, battery: true), hasBattery: true, hasFans: true)
        XCTAssertEqual(SelfTest.summary(all), .ok)
        let missingFans = SelfTest.sensorItems(TestFixtures.sources(fans: 0), hasBattery: false, hasFans: true)
        XCTAssertEqual(SelfTest.summary(missingFans), .warning)
        let desktop = SelfTest.sensorItems(TestFixtures.sources(), hasBattery: false, hasFans: false)
        XCTAssertFalse(desktop.contains { $0.id == "sensor.battery" || $0.id == "sensor.fans" })
    }

    func testSwallowedAndSettingsRoundTrip() async {
        XCTAssertEqual(SelfTest.swallowed([:]).severity, .ok)
        XCTAssertEqual(SelfTest.swallowed(["a.swift:1": 60]).severity, .info)
        XCTAssertEqual(SelfTest.settingsRoundTrip().severity, .ok)
        XCTAssertEqual(SelfTest.dataFolder().severity, .ok)
        let runner = await SelfTest.commandRunner()
        XCTAssertEqual(runner.severity, .ok)
    }
}

final class ShellMiscTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder(); _ = ShellModule.descriptor }

    func testWidgetPosition() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 200, height: 100)
        let def = WidgetPosition.validate(saved: nil, size: size, screens: [main], main: main)
        XCTAssertEqual(def, CGPoint(x: 1440 - 200 - 16, y: 16))
        XCTAssertEqual(WidgetPosition.validate(saved: CGPoint(x: 100, y: 100), size: size, screens: [main], main: main), CGPoint(x: 100, y: 100))
        // Saved on a monitor that is no longer connected.
        XCTAssertEqual(WidgetPosition.validate(saved: CGPoint(x: 2000, y: 100), size: size, screens: [main], main: main), def)
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(WidgetPosition.validate(saved: CGPoint(x: 2000, y: 100), size: size, screens: [main, second], main: main), CGPoint(x: 2000, y: 100))
        XCTAssertTrue(WidgetPosition.shouldShow(onlyOnAlert: false, alert: .ok))
        XCTAssertFalse(WidgetPosition.shouldShow(onlyOnAlert: true, alert: .info))
        XCTAssertTrue(WidgetPosition.shouldShow(onlyOnAlert: true, alert: .warning))
    }

    func testBackgroundCost() {
        XCTAssertNil(BackgroundCost.percent(cpuSeconds: 1, wallSeconds: 30))
        XCTAssertEqual(BackgroundCost.percent(cpuSeconds: 3, wallSeconds: 600)!, 0.5, accuracy: 0.0001)
    }

    func testColorHex() {
        XCTAssertEqual(ColorHex.hex(r: 1, g: 0, b: 0), "#FF0000")
        XCTAssertEqual(ColorHex.hex(r: 0.1843, g: 0.4824, b: 0.9647), "#2F7BF6")
        XCTAssertEqual(ColorHex.hex(r: 2, g: -1, b: 0.5), "#FF0080")
    }

    func testHealthVerdict() {
        let ok = ShellHealth.evaluate(sources: TestFixtures.sources(), hasBattery: false, hasFans: false, alertsOn: true, notificationsAuthorized: true, dataWritable: true)
        XCTAssertEqual(ok.severity, .ok)
        let safe = ShellHealth.evaluate(sources: TestFixtures.sources(safeMode: true), hasBattery: false, hasFans: false, alertsOn: true, notificationsAuthorized: nil, dataWritable: true)
        XCTAssertEqual(safe.severity, .info, "setup check is info at most")
        let denied = ShellHealth.evaluate(sources: TestFixtures.sources(), hasBattery: false, hasFans: false, alertsOn: true, notificationsAuthorized: false, dataWritable: false)
        XCTAssertEqual(denied.severity, .info)
        XCTAssertNotNil(denied.action)
        let alertsOff = ShellHealth.evaluate(sources: TestFixtures.sources(), hasBattery: false, hasFans: false, alertsOn: false, notificationsAuthorized: false, dataWritable: true)
        XCTAssertEqual(alertsOff.severity, .ok)
    }

    func testSensorSharingPayload() throws {
        var s = SensorSnapshot()
        s.cpuLoad = 10; s.cpuTemp = 55; s.memory.totalBytes = 10; s.memory.usedBytes = 5
        s.fans = [TestFixtures.fan(rpm: 1500)]
        let p = SensorSharing.payload(from: s)
        XCTAssertEqual(p.cpuTempC, 55)
        XCTAssertEqual(p.fansRPM, [1500])
        XCTAssertEqual(p.thermalPressure, "nominal")
        XCTAssertNil(p.batteryPercent)
        let url = TestSupport.temporaryFile("live.json")
        try AppPaths.writeJSON(p, to: url)
        XCTAssertEqual(AppPaths.readJSON(SensorSharing.Payload.self, from: url)?.cpuLoadPercent, 10)
    }

    func testUnknownHardwareReportHasNoSerialAndListsUnmapped() {
        let text = UnknownHardwareReport.render(machine: ("Mac16,1", "Apple M4", "MacBook Pro", 4, 6, 16 << 30), macOS: "Version 27.2",
                                                sensors: [("PMU tdie1", 50), ("Weird sensor X", 40), ("Weird sensor X", 41)],
                                                smcKeys: 1500, dvfs: (5, 18, 10, [5, 18, 10]), sources: TestFixtures.sources(),
                                                clusters: ["performance max 4512 MHz"])
        XCTAssertTrue(text.contains("Model identifier: Mac16,1"))
        XCTAssertTrue(text.contains("SMC keys: 1500"))
        XCTAssertFalse(text.lowercased().contains("serial"))
        if SensorNaming.group(for: "Weird sensor X") == .other {
            XCTAssertTrue(text.contains("unmapped: Weird sensor X"))
            XCTAssertEqual(text.components(separatedBy: "unmapped: Weird sensor X").count, 2, "listed once")
        }
    }

    func testPageReportEscapes() {
        let html = PageSnapshots.report(pages: [.init(page: "x", title: "<b>Tom & Jerry</b>", milliseconds: 12, file: "x.png")],
                                        items: [SelfTestItem(id: "a", title: "A<script>", severity: .ok, detail: "d")])
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<b>Tom"))
        XCTAssertTrue(html.contains("x.png"))
    }

    func testSensorAccessSummary() {
        let full = TestFixtures.sources(fans: 2, battery: true)
        XCTAssertEqual(SensorAccess.severity(full, hasBattery: true, hasFans: true), .ok)
        XCTAssertEqual(SensorAccess.lines(full, hasBattery: false, hasFans: false).count, 3)
        XCTAssertEqual(SensorAccess.severity(TestFixtures.sources(ioReport: false), hasBattery: false, hasFans: false), .info)
        XCTAssertEqual(SensorAccess.severity(TestFixtures.sources(safeMode: true), hasBattery: false, hasFans: false), .warning)
    }

    func testModulePrefsDefaultsAreNotStored() {
        let spec = ShellPrefs.menuBarSeparate
        spec.set(true)
        XCTAssertFalse(spec.isDefault)
        spec.set(false)
        XCTAssertTrue(spec.isDefault)
        XCTAssertNil(SettingsStore.shared.settings.module[spec.key], "storing the default removes the entry")
        ShellPrefs.widgetOrigin.set([10, 20])
        XCTAssertEqual(ShellPrefs.widgetOrigin.value ?? [], [10, 20])
        ShellPrefs.widgetOrigin.reset()
        XCTAssertNil(ShellPrefs.widgetOrigin.value)
    }

    func testDescriptorContributions() {
        let d = ShellModule.descriptor
        XCTAssertEqual(Set(d.windows.map(\.id)), ["about", "features", "licenses", "developer", "welcome"])
        XCTAssertEqual(d.toolbar.map(\.id), ["screenshot", "notifications"])
        XCTAssertEqual(d.healthChecks.map(\.id), ["shell.setup"])
        XCTAssertEqual(Set(d.diagnostics.map(\.id)), ["shell.self-test", "shell.unknown-hardware"])
        XCTAssertNotNil(d.onLaunch)
        XCTAssertNotNil(d.onTerminate)
    }

    func testAlertKindSwitchMutesOnlySwitchableKindsThatAreOff() {
        let off: Set<AlertKind> = [.lowDiskSpace, .general]
        let isOn: (AlertKind) -> Bool = { !off.contains($0) }
        XCTAssertTrue(AlertKindSwitch.isMuted(.lowDiskSpace, isOn: isOn))
        XCTAssertFalse(AlertKindSwitch.isMuted(.cpuTemperature, isOn: isOn))
        // .general is not user-switchable: it is never muted even if a stale value says off.
        XCTAssertFalse(AlertKindSwitch.isMuted(.general, isOn: isOn))
    }

    func testSensorLoggerRowUsesStableFormatting() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(SensorLogger.dayStamp(date), SensorLogger.dayStamp(date.addingTimeInterval(1)))
        XCTAssertEqual(SensorLogger.fileURL(for: date).lastPathComponent, "sensors-\(SensorLogger.dayStamp(date)).csv")
    }
}
