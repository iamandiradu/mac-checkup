import XCTest
import CheckupCore
@testable import ShellFeature

final class SettingsIndexTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder(); _ = ShellModule.descriptor }

    private func translate(_ code: String) -> (String) -> String {
        { key in LanguageStore.shared.rawText(key, language: code) ?? key }
    }

    func testEmptyQueryReturnsEverything() {
        XCTAssertEqual(SettingsIndex.search("  ", in: SettingsIndex.entries, translate: translate("en")).count, SettingsIndex.entries.count)
    }

    func testSearchInAllFourLanguages() {
        let cases: [(String, String, String)] = [
            ("en", "temperature unit", "temperatureUnit"),
            ("ro", "limbă", "language"),
            ("de", "Sprache", "language"),
            ("fr", "langue", "language"),
            ("de", "Menüleiste", "menuBar"),
            ("fr", "barre des menus", "menuBar"),
            ("ro", "bara de meniu", "menuBar"),
        ]
        for (code, query, id) in cases {
            let ids = SettingsIndex.search(query, in: SettingsIndex.entries, translate: translate(code)).map(\.id)
            XCTAssertTrue(ids.contains(id), "\(code): '\(query)' should find \(id), got \(ids)")
        }
    }

    func testSearchIsDiacriticAndCaseInsensitive() {
        let ro = translate("ro")
        XCTAssertTrue(SettingsIndex.search("LIMBA", in: SettingsIndex.entries, translate: ro).map(\.id).contains("language"))
        XCTAssertTrue(SettingsIndex.search("menuleiste", in: SettingsIndex.entries, translate: translate("de")).map(\.id).contains("menuBar"))
        XCTAssertTrue(SettingsIndex.search("theme", in: SettingsIndex.entries, translate: translate("fr")).map(\.id).contains("theme"))
    }

    func testSearchMatchesKeywordsAndSectionTitles() {
        let en = translate("en")
        XCTAssertTrue(SettingsIndex.search("fahrenheit", in: SettingsIndex.entries, translate: en).map(\.id).contains("temperatureUnit"))
        let alerts = SettingsIndex.search("alerts", in: SettingsIndex.entries, translate: en)
        XCTAssertTrue(alerts.contains { $0.id == "cpuLimit" })
        XCTAssertTrue(SettingsIndex.search("zzzz nothing", in: SettingsIndex.entries, translate: en).isEmpty)
    }

    func testEveryEntryHasATranslatedTitleInEveryLanguage() {
        for code in LanguageStore.builtIn {
            for e in SettingsIndex.entries {
                XCTAssertNotNil(LanguageStore.shared.rawText(e.titleKey, language: code), "\(code) misses \(e.titleKey)")
            }
            for s in SettingsSection.allCases {
                XCTAssertNotNil(LanguageStore.shared.rawText(s.titleKey, language: code), "\(code) misses \(s.titleKey)")
            }
        }
        XCTAssertEqual(Set(SettingsIndex.entries.map(\.id)).count, SettingsIndex.entries.count, "ids must be unique")
    }

    func testDefaultMarkers() {
        var s = AppSettings()
        XCTAssertTrue(SettingsIndex.isDefault(\.theme, in: s))
        XCTAssertTrue(SettingsIndex.isDefault(\.cpuTempLimit, in: s))
        s.theme = .dark
        s.cpuTempLimit = 95
        XCTAssertFalse(SettingsIndex.isDefault(\.theme, in: s))
        XCTAssertFalse(SettingsIndex.isDefault(\.cpuTempLimit, in: s))
        XCTAssertTrue(SettingsIndex.isDefault(\.sounds, in: s))
    }
}

final class ReportFolderTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testPureDecision() {
        let exists: (String) -> Bool = { $0 != "/missing" && $0 != "/Volumes/NAS/missing" }
        XCTAssertEqual(ReportFolder.validate("", fileExists: exists, mountedVolumes: [], probe: { _ in true }), .missing)
        XCTAssertEqual(ReportFolder.validate("/missing", fileExists: exists, mountedVolumes: [], probe: { _ in true }), .missing)
        XCTAssertEqual(ReportFolder.validate("/Users/x/Reports", fileExists: exists, mountedVolumes: [], probe: { _ in true }), .ok)
        XCTAssertEqual(ReportFolder.validate("/Users/x/Reports", fileExists: exists, mountedVolumes: [], probe: { _ in false }), .notWritable)
        XCTAssertEqual(ReportFolder.validate("/Volumes/NAS/Reports", fileExists: exists, mountedVolumes: ["Macintosh HD"], probe: { _ in true }), .networkUnavailable)
        XCTAssertEqual(ReportFolder.validate("/Volumes/NAS/Reports", fileExists: exists, mountedVolumes: ["NAS"], probe: { _ in true }), .ok)
        XCTAssertEqual(ReportFolder.validate("/Volumes/NAS/missing", fileExists: exists, mountedVolumes: ["NAS"], probe: { _ in true }), .missing)
    }

    func testVolumeName() {
        XCTAssertEqual(ReportFolder.volumeName(of: "/Volumes/Share/Reports"), "Share")
        XCTAssertEqual(ReportFolder.volumeName(of: "/Volumes/My Share"), "My Share")
        XCTAssertNil(ReportFolder.volumeName(of: "/Users/me/Reports"))
        XCTAssertNil(ReportFolder.volumeName(of: "/Volumes"))
    }

    func testRealFolders() throws {
        let dir = TestSupport.temporaryFile("reports-ok")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(ReportFolder.validate(dir.path), .ok)
        XCTAssertEqual(ReportFolder.validate(dir.appendingPathComponent("nope").path), .missing)
        XCTAssertEqual(ReportFolder.validate("/Volumes/__mac_checkup_not_mounted__/Reports"), .networkUnavailable)
    }
}

final class SensorLoggerTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func sample() -> SensorSnapshot {
        var s = SensorSnapshot()
        s.time = Date(timeIntervalSince1970: 1_765_000_000)
        s.cpuLoad = 12.345
        s.eClusterLoad = 20; s.pClusterLoad = 5
        s.cpuTemp = 50; s.gpuTemp = 45.5
        s.cpuPower = 1.234; s.gpuPower = 0.5
        s.memory.totalBytes = 16 << 30; s.memory.usedBytes = 8 << 30; s.memory.swapUsedBytes = 1 << 20
        s.netDownBps = 2048
        s.fans = [TestFixtures.fan(rpm: 1234)]
        s.thermalPressure = .fair
        return s
    }

    func testHeaderAndRowHaveSameWidth() {
        let s = sample()
        let h = SensorLogger.header(for: s, unit: .celsius)
        let r = SensorLogger.row(for: s, unit: .celsius)
        XCTAssertEqual(h.count, r.count)
        XCTAssertTrue(h.contains("Fan 1 RPM"))
        XCTAssertEqual(h.last, "Thermal pressure")
        XCTAssertEqual(r.last, "fair")
        XCTAssertEqual(r[1], "12.3")
        XCTAssertEqual(r[4], "50.0")
        XCTAssertEqual(r[6], "", "missing SSD temperature stays empty")
        XCTAssertEqual(r[10], "1.23")
        XCTAssertTrue(h[4].contains("°C"))
    }

    func testFahrenheit() {
        let s = sample()
        XCTAssertEqual(SensorLogger.row(for: s, unit: .fahrenheit)[4], "122.0")
        XCTAssertTrue(SensorLogger.header(for: s, unit: .fahrenheit)[4].contains("°F"))
    }

    func testCSVEscaping() {
        let line = ReportExporter.csvLine(["a,b", "say \"hi\"", "plain"])
        XCTAssertEqual(line, "\"a,b\",\"say \"\"hi\"\"\",plain")
        // Logged values never need quoting (invariant decimal point).
        let row = ReportExporter.csvLine(SensorLogger.row(for: sample(), unit: .celsius))
        XCTAssertFalse(row.contains("\""))
    }

    func testShouldRun() {
        XCTAssertTrue(SensorLogger.shouldRun(settingOn: true, testsRunning: false, autoDuringTests: false))
        XCTAssertTrue(SensorLogger.shouldRun(settingOn: false, testsRunning: true, autoDuringTests: true))
        XCTAssertFalse(SensorLogger.shouldRun(settingOn: false, testsRunning: true, autoDuringTests: false))
        XCTAssertFalse(SensorLogger.shouldRun(settingOn: false, testsRunning: false, autoDuringTests: true))
    }

    func testFileURL() {
        var c = DateComponents(); c.year = 2026; c.month = 3; c.day = 7; c.hour = 12
        let d = Calendar.current.date(from: c)!
        let url = SensorLogger.fileURL(for: d)
        XCTAssertEqual(url.lastPathComponent, "sensors-2026-03-07.csv")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, AppPaths.logs.standardizedFileURL)
    }

    func testRetention() {
        var c = DateComponents(); c.year = 2026; c.month = 3; c.day = 31; c.hour = 10
        let now = Calendar.current.date(from: c)!
        let names = ["sensors-2026-01-01.csv", "sensors-2026-03-01.csv", "sensors-2026-03-30.csv", "maccheckup-2026-01-01.log", "sensors-bad.csv"]
        XCTAssertEqual(SensorLogger.expiredFiles(names, now: now), ["sensors-2026-01-01.csv"])
    }
}

final class MenuBarTextTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testTexts() {
        var s = SensorSnapshot()
        s.cpuTemp = 61.6; s.cpuLoad = 17.6; s.gpuLoad = 4.2
        s.memory.totalBytes = 100; s.memory.usedBytes = 64
        s.netDownBps = 1_234_567; s.netUpBps = 12_000
        s.cpuPower = 3; s.gpuPower = 1.5
        XCTAssertEqual(MenuBarText.text(for: .cpuTemp, snapshot: s, unit: .celsius), "62°")
        XCTAssertEqual(MenuBarText.text(for: .cpuTemp, snapshot: s, unit: .fahrenheit), "143°F")
        XCTAssertEqual(MenuBarText.text(for: .cpuLoad, snapshot: s, unit: .celsius), "18%")
        XCTAssertEqual(MenuBarText.text(for: .gpuLoad, snapshot: s, unit: .celsius), "4%")
        XCTAssertEqual(MenuBarText.text(for: .network, snapshot: s, unit: .celsius), "↓1.2M ↑12K")
        XCTAssertEqual(MenuBarText.text(for: .power, snapshot: s, unit: .celsius), "4.5W")
        s.systemPower = 23.4
        XCTAssertEqual(MenuBarText.text(for: .power, snapshot: s, unit: .celsius), "23W")
        XCTAssertNil(MenuBarText.text(for: .fan, snapshot: s, unit: .celsius))
        XCTAssertNil(MenuBarText.text(for: .battery, snapshot: s, unit: .celsius))
    }

    func testMissingValuesAreHidden() {
        let s = SensorSnapshot()
        XCTAssertNil(MenuBarText.text(for: .cpuTemp, snapshot: s, unit: .celsius))
        XCTAssertNil(MenuBarText.text(for: .memory, snapshot: s, unit: .celsius))
        XCTAssertNil(MenuBarText.text(for: .power, snapshot: s, unit: .celsius))
    }

    func testCompactRate() {
        XCTAssertEqual(MenuBarText.compactRate(0), "0K")
        XCTAssertEqual(MenuBarText.compactRate(850_000), "850K")
        XCTAssertEqual(MenuBarText.compactRate(12_400_000), "12M")
        XCTAssertEqual(MenuBarText.compactRate(1_100_000_000), "1.1G")
    }

    func testSeverityAndApplicable() {
        var s = SensorSnapshot()
        let lim = ThermalLimits.resolve(manual: nil)
        s.cpuTemp = 80
        XCTAssertEqual(MenuBarText.severity(for: .cpuTemp, snapshot: s, cpuLimits: lim, gpuLimits: lim), .ok)
        s.cpuTemp = 100
        XCTAssertEqual(MenuBarText.severity(for: .cpuTemp, snapshot: s, cpuLimits: lim, gpuLimits: lim), .warning)
        s.cpuTemp = 80; s.thermalPressure = .critical
        XCTAssertEqual(MenuBarText.alertState(metrics: [.cpuLoad], snapshot: s, cpuLimits: lim, gpuLimits: lim), .critical)
        XCTAssertEqual(MenuBarText.applicable(MenuBarMetric.allCases, hasFans: false, hasBattery: false).count, MenuBarMetric.allCases.count - 2)
    }
}

final class UpdateCheckTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    let fixture = """
    {"url":"https://api.github.com/repos/o/r/releases/1","html_url":"https://github.com/o/r/releases/tag/v1.4.0",
     "tag_name":"v1.4.0","name":"Mac Checkup 1.4","draft":false,"prerelease":false,
     "published_at":"2026-11-02T10:00:00Z","body":"Fixes and improvements."}
    """

    func testParseLatest() throws {
        let r = try XCTUnwrap(UpdateCheck.parseLatest(Data(fixture.utf8)))
        XCTAssertEqual(r.tag, "v1.4.0")
        XCTAssertEqual(r.name, "Mac Checkup 1.4")
        XCTAssertEqual(r.url, "https://github.com/o/r/releases/tag/v1.4.0")
        XCTAssertEqual(r.notes, "Fixes and improvements.")
        XCTAssertNotNil(r.published)
    }

    func testParseRejectsBadInput() {
        XCTAssertNil(UpdateCheck.parseLatest(Data("not json".utf8)))
        XCTAssertNil(UpdateCheck.parseLatest(Data("{\"message\":\"Not Found\"}".utf8)))
        XCTAssertNil(UpdateCheck.parseLatest(Data("{\"tag_name\":\"v2\",\"draft\":true}".utf8)))
        XCTAssertEqual(UpdateCheck.parseLatest(Data("{\"tag_name\":\"v2.0\",\"name\":\"\"}".utf8))?.name, "v2.0")
    }

    func testIsNewer() {
        func rel(_ t: String) -> ReleaseInfo { ReleaseInfo(tag: t, name: t, url: "", notes: "", published: nil) }
        XCTAssertTrue(UpdateCheck.isNewer(rel("v1.4.0"), than: "1.3.9"))
        XCTAssertTrue(UpdateCheck.isNewer(rel("1.10"), than: "1.9.5"))
        XCTAssertFalse(UpdateCheck.isNewer(rel("v1.4.0"), than: "1.4.0"))
        XCTAssertFalse(UpdateCheck.isNewer(rel("1.4.0-beta.2"), than: "1.4.0"))
        XCTAssertTrue(UpdateCheck.isNewer(rel("V2.0.0-rc1"), than: "1.9"))
        XCTAssertFalse(UpdateCheck.isNewer(rel("v0.9"), than: "1.0"))
    }

    func testConfigurationGuardAndSchedule() async {
        XCTAssertFalse(UpdateCheck.isConfigured(""))
        XCTAssertFalse(UpdateCheck.isConfigured("owner"))
        XCTAssertFalse(UpdateCheck.isConfigured("owner/name/extra"))
        XCTAssertTrue(UpdateCheck.isConfigured("someone/mac-checkup"))
        if AppVersion.updateRepository.isEmpty {
            let r = await UpdateCheck.check()
            XCTAssertEqual(r, .notConfigured, "an unconfigured repository must never be queried")
        }
        let now = Date()
        XCTAssertFalse(UpdateCheck.isDue(autoOn: false, last: nil, now: now))
        XCTAssertTrue(UpdateCheck.isDue(autoOn: true, last: nil, now: now))
        XCTAssertFalse(UpdateCheck.isDue(autoOn: true, last: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateCheck.isDue(autoOn: true, last: now.addingTimeInterval(-90_000), now: now))
    }
}

final class LanguagePackTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    let english = ["a.hello": "Hello {0}", "a.bye": "Bye", "a.two": "{0} of {1}"]

    private func validate(_ json: String) -> Result<LanguagePackInfo, LanguagePackError> {
        LanguagePackImport.validate(Data(json.utf8), english: english)
    }

    func testValidPack() throws {
        let r = validate(#"{"_meta":{"code":"it","name":"Italiano"},"a.hello":"Ciao {0}","a.bye":"Ciao"}"#)
        let info = try r.get()
        XCTAssertEqual(info.code, "it")
        XCTAssertEqual(info.name, "Italiano")
        XCTAssertEqual(info.keyCount, 2)
        XCTAssertEqual(info.missingKeys, 1)
    }

    func testErrors() {
        XCTAssertEqual(validate("not json").failureValue, .notJSON)
        XCTAssertEqual(validate("[1,2]").failureValue, .notObject)
        XCTAssertEqual(validate(#"{"a.bye":"Ciao"}"#).failureValue, .missingMeta)
        XCTAssertEqual(validate(#"{"_meta":{"code":"it"},"a.bye":"Ciao"}"#).failureValue, .missingMeta)
        XCTAssertEqual(validate(#"{"_meta":{"code":"italian!","name":"I"},"a.bye":"Ciao"}"#).failureValue, .invalidCode("italian!"))
        XCTAssertEqual(validate(#"{"_meta":{"code":"it","name":"I"},"a.bye":5}"#).failureValue, .nonStringValue("a.bye"))
        XCTAssertEqual(validate(#"{"_meta":{"code":"it","name":"I"},"a.hello":"Ciao","a.two":"{0} di {1}"}"#).failureValue, .placeholderMismatch(["a.hello"]))
        XCTAssertEqual(validate(#"{"_meta":{"code":"it","name":"I"}}"#).failureValue, .empty)
    }

    func testCodes() {
        XCTAssertTrue(LanguagePackImport.isValidCode("it"))
        XCTAssertTrue(LanguagePackImport.isValidCode("pt-BR"))
        XCTAssertTrue(LanguagePackImport.isValidCode("zh-Hans"))
        XCTAssertFalse(LanguagePackImport.isValidCode("x"))
        XCTAssertFalse(LanguagePackImport.isValidCode("ital"))
        XCTAssertFalse(LanguagePackImport.isValidCode("../x"))
    }

    func testBuiltInPacksPassTheirOwnValidation() throws {
        _ = ShellModule.descriptor
        for code in ["ro", "de", "fr"] {
            let url = try XCTUnwrap(ShellModule.resourceBundle.url(forResource: code, withExtension: "json", subdirectory: "Resources/Languages"))
            let data = try Data(contentsOf: url)
            var en: [String: String] = [:]
            let enURL = try XCTUnwrap(ShellModule.resourceBundle.url(forResource: "en", withExtension: "json", subdirectory: "Resources/Languages"))
            let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: enURL)) as? [String: Any])
            for (k, v) in raw { if let s = v as? String { en[k] = s } }
            let info = try LanguagePackImport.validate(data, english: en).get()
            XCTAssertEqual(info.code, code)
            XCTAssertEqual(info.missingKeys, 0)
        }
    }
}

private extension Result {
    var failureValue: Failure? { if case .failure(let e) = self { return e }; return nil }
}

enum TestFixtures {
    /// FanReading has no public memberwise init; build it through its Codable conformance.
    static func fan(rpm: Double, index: Int = 0) -> FanReading {
        let json = "{\"index\":\(index),\"rpm\":\(rpm),\"minRPM\":1000,\"maxRPM\":5000}"
        return try! JSONDecoder().decode(FanReading.self, from: Data(json.utf8))
    }

    /// SensorSources has no public init; start from the hub's current (default) value.
    static func sources(ioReport: Bool = true, hid: Int = 12, smc: Bool = true, fans: Int = 0, battery: Bool = false, safeMode: Bool = false) -> SensorSources {
        var s = SensorHub.shared.sources
        s.ioReport = ioReport; s.hidTemperatureSensors = hid; s.smc = smc; s.fans = fans; s.battery = battery; s.safeMode = safeMode
        return s
    }
}
