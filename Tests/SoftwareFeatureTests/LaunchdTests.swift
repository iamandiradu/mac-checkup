import XCTest
import CheckupCore
@testable import SoftwareFeature

final class LaunchdParsingTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func plist(_ d: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }

    func testPlistProgramArgumentsOnlyAndDictKeepAlive() {
        let data = plist(["Label": "com.vendor.agent",
                          "ProgramArguments": ["/Applications/Vendor.app/Contents/MacOS/agent", "--background"],
                          "RunAtLoad": true,
                          "KeepAlive": ["SuccessfulExit": false],
                          "StartInterval": 3600,
                          "WatchPaths": ["/tmp/x"],
                          "MachServices": ["com.vendor.b": true, "com.vendor.a": true],
                          "AssociatedBundleIdentifiers": "com.vendor.app"])
        let item = LaunchPlist.parse(data, url: URL(fileURLWithPath: "/Library/LaunchAgents/com.vendor.agent.plist"), domain: .globalAgent)
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.label, "com.vendor.agent")
        XCTAssertNil(item?.program)
        XCTAssertEqual(item?.executable, "/Applications/Vendor.app/Contents/MacOS/agent")
        XCTAssertEqual(item?.arguments.count, 2)
        XCTAssertEqual(item?.runAtLoad, true)
        XCTAssertEqual(item?.keepAlive, true)
        XCTAssertEqual(item?.startInterval, 3600)
        XCTAssertEqual(item?.watchPaths, ["/tmp/x"])
        XCTAssertEqual(item?.machServices, ["com.vendor.a", "com.vendor.b"])
        XCTAssertEqual(item?.associatedBundleIDs, ["com.vendor.app"])
        XCTAssertEqual(item?.isApple, false)
        XCTAssertEqual(item?.owningApp, "/Applications/Vendor.app")
    }

    func testPlistBoolKeepAliveDisabledAndEmptyDict() {
        let a = LaunchPlist.parse(plist(["Label": "x.y", "Program": "/usr/local/bin/x", "KeepAlive": true, "Disabled": true]),
                                  url: URL(fileURLWithPath: "/tmp/x.plist"), domain: .userAgent)
        XCTAssertEqual(a?.keepAlive, true)
        XCTAssertEqual(a?.disabled, true)
        XCTAssertEqual(a?.plistDisabledKey, true)
        XCTAssertEqual(a?.executable, "/usr/local/bin/x")
        let b = LaunchPlist.parse(plist(["Label": "x.z", "KeepAlive": [String: Any]()]), url: URL(fileURLWithPath: "/tmp/z.plist"), domain: .userAgent)
        XCTAssertEqual(b?.keepAlive, false)
        XCTAssertNil(LaunchPlist.parse(plist(["Program": "/bin/ls"]), url: URL(fileURLWithPath: "/tmp/n.plist"), domain: .userAgent))
        XCTAssertNil(LaunchPlist.parse(Data("not a plist".utf8), url: URL(fileURLWithPath: "/tmp/n.plist"), domain: .userAgent))
        let apple = LaunchPlist.parse(plist(["Label": "com.apple.thing"]), url: URL(fileURLWithPath: "/tmp/a.plist"), domain: .globalDaemon)
        XCTAssertEqual(apple?.isApple, true)
    }

    func testLaunchctlList() {
        let text = "PID\tStatus\tLabel\n123\t0\tcom.vendor.running\n-\t78\tcom.vendor.failed\n-\t0\tcom.vendor.idle\n-\t-9\tcom.vendor.killed\n"
        let rows = LaunchctlParser.list(text)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0].pid, 123)
        XCTAssertEqual(rows[0].label, "com.vendor.running")
        XCTAssertNil(rows[1].pid)
        XCTAssertEqual(rows[1].status, 78)
        XCTAssertEqual(rows[3].status, -9)
    }

    func testPrintDisabled() {
        let text = """
        disabled services = {
        \t"com.vendor.off" => disabled
        \t"com.vendor.on" => enabled
        \t"com.old.style" => true
        \t"com.old.on" => false
        }
        login item associations = {
        }
        """
        let d = LaunchctlParser.printDisabled(text)
        XCTAssertEqual(d["com.vendor.off"], true)
        XCTAssertEqual(d["com.vendor.on"], false)
        XCTAssertEqual(d["com.old.style"], true)
        XCTAssertEqual(d["com.old.on"], false)
        XCTAssertEqual(d.count, 4)
    }

    func testPrintServiceSkipsNestedBlocks() {
        let text = """
        gui/501/com.vendor.agent = {
        \tactive count = 1
        \tpath = /Users/me/Library/LaunchAgents/com.vendor.agent.plist
        \ttype = LaunchAgent
        \tstate = running
        \tprogram = /Applications/Vendor.app/Contents/MacOS/agent
        \tenvironment = {
        \t\tSECRET_TOKEN = abc
        \t\tstate = bogus
        \t}
        \truns = 7
        \tpid = 4242
        \tlast exit code = 78: EX_CONFIG
        \tspawn type = interactive (4)
        }
        """
        let r = LaunchctlParser.printService(text)
        XCTAssertEqual(r.state, "running")
        XCTAssertEqual(r.pid, 4242)
        XCTAssertEqual(r.runs, 7)
        XCTAssertEqual(r.lastExitCode, 78)
        XCTAssertEqual(r.program, "/Applications/Vendor.app/Contents/MacOS/agent")
        XCTAssertEqual(r.spawnType, "interactive (4)")
    }

    func testDomainServices() {
        let text = """
        system = {
        \ttype = system
        \tservices = {
        \t\t      123      -  com.apple.foo
        \t\t        0     78  com.vendor.bad
        \t\t        0      -  com.vendor.idle
        \t}
        }
        """
        let rows = LaunchctlParser.domainServices(text)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].pid, 123)
        XCTAssertNil(rows[0].status)
        XCTAssertNil(rows[1].pid)
        XCTAssertEqual(rows[1].status, 78)
    }
}

final class ServiceProblemsTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func item(_ label: String = "com.vendor.agent", exe: String = "/Applications/V.app/Contents/MacOS/v") -> LaunchItem {
        var i = LaunchItem(label: label, domain: .userAgent, plistURL: URL(fileURLWithPath: "/tmp/\(label).plist"))
        i.program = exe
        return i
    }

    func testCleanItemHasNoProblems() {
        XCTAssertTrue(ServiceProblems.evaluate(item(), fileExists: { _ in true }).isEmpty)
    }

    func testMissingProgram() {
        let p = ServiceProblems.evaluate(item(), fileExists: { _ in false })
        XCTAssertEqual(p.count, 1)
        XCTAssertTrue(p[0].id.hasPrefix("soft.bg.missing."))
    }

    func testCrashLoopNeedsKeepAlive() {
        var i = item(); i.lastExitStatus = 1; i.keepAlive = true
        XCTAssertTrue(ServiceProblems.evaluate(i, fileExists: { _ in true }).contains { $0.id.hasPrefix("soft.bg.loop.") })
        i.keepAlive = false
        let p = ServiceProblems.evaluate(i, fileExists: { _ in true })
        XCTAssertFalse(p.contains { $0.id.hasPrefix("soft.bg.loop.") })
        XCTAssertTrue(p.contains { $0.id.hasPrefix("soft.bg.failed.") })
    }

    func testUnsignedAndWritable() {
        var i = item(); i.signature = .unsigned; i.plistWorldWritable = true
        let ids = ServiceProblems.evaluate(i, fileExists: { _ in true }).map(\.id)
        XCTAssertTrue(ids.contains { $0.hasPrefix("soft.bg.unsigned.") })
        XCTAssertTrue(ids.contains { $0.hasPrefix("soft.bg.writable.") })
        // Apple items are never flagged as unsigned.
        var a = item("com.apple.x"); a.isApple = true; a.signature = .unsigned
        XCTAssertTrue(ServiceProblems.evaluate(a, fileExists: { _ in true }).isEmpty)
    }

    func testIncidentParsing() {
        let nd = """
        {"timestamp":"2026-12-01 10:00:00.000000+0100","subsystem":"gui/501/com.vendor.agent [123]","eventMessage":"exited due to SIGSEGV | sent by exc handler[123]"}
        {"timestamp":"2026-12-02 10:00:00.000000+0100","subsystem":"gui/501/com.vendor.agent [124]","eventMessage":"exited due to exit(1)"}
        {"timestamp":"2026-12-02 11:00:00.000000+0100","subsystem":"gui/501/com.vendor.ok [125]","eventMessage":"exited due to exit(0)"}
        {"timestamp":"2026-12-02 12:00:00.000000+0100","subsystem":"system/com.vendor.daemon","eventMessage":"Could not find and/or execute program specified by service: 2"}
        {"timestamp":"2026-12-02 13:00:00.000000+0100","subsystem":"gui/501/com.vendor.term [126]","eventMessage":"exited due to SIGTERM"}
        not json
        """
        let inc = ServiceIncidents.parse(nd)
        XCTAssertEqual(inc.count, 2)
        XCTAssertEqual(inc[0].label, "com.vendor.daemon")
        XCTAssertEqual(inc[0].kind, .didNotStart)
        XCTAssertEqual(inc[1].label, "com.vendor.agent")
        XCTAssertEqual(inc[1].count, 2)
        XCTAssertEqual(inc[1].kind, .crashed)
    }

    func testIncidentHelpers() {
        XCTAssertEqual(ServiceIncidents.labelFromServiceName("pid/42/x.y [7]"), "x.y")
        XCTAssertEqual(ServiceIncidents.labelFromServiceName("system/x.y"), "x.y")
        XCTAssertNil(ServiceIncidents.labelFromServiceName("x.y"))
        XCTAssertEqual(ServiceIncidents.extractLabel("[gui/501/com.v.a [9]:] exited due to SIGABRT"), "com.v.a")
        XCTAssertEqual(ServiceIncidents.classify("Service only ran for 2 seconds. Pushing respawn out by 8 seconds."), .crashed)
        XCTAssertNil(ServiceIncidents.classify("exited due to SIGKILL"))
        XCTAssertEqual(ServiceIncidents.reportProcessName("Spotify-2026-12-01-101010.ips"), "Spotify")
        XCTAssertEqual(ServiceIncidents.reportProcessName("my_agent_2026-12-01-101010.crash"), "my_agent")
        XCTAssertNil(ServiceIncidents.reportProcessName("random.ips"))
    }
}

final class ServiceKnowledgeTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testLookupExactAndPrefix() {
        XCTAssertEqual(ServiceKnowledge.lookup("com.apple.metadata.mds")?.nameKey, "soft.kb.spotlight")
        XCTAssertEqual(ServiceKnowledge.lookup("com.apple.mdworker.shared")?.nameKey, "soft.kb.spotlight")
        XCTAssertEqual(ServiceKnowledge.lookup("com.google.keystone.agent")?.risk, .safe)
        XCTAssertNil(ServiceKnowledge.lookup("com.unknown.thing"))
    }

    func testProtection() {
        var apple = LaunchItem(label: "com.apple.backupd", domain: .globalDaemon)
        apple.isApple = true
        XCTAssertTrue(ServiceKnowledge.isProtected(apple))
        XCTAssertTrue(ServiceKnowledge.isProtected(LaunchItem(label: "com.vendor.x", domain: .systemDaemon)))
        XCTAssertTrue(ServiceKnowledge.isProtected(LaunchItem(label: "com.crowdstrike.falcon", domain: .globalDaemon)))
        XCTAssertFalse(ServiceKnowledge.isProtected(LaunchItem(label: "com.google.keystone.agent", domain: .userAgent)))
        XCTAssertEqual(ServiceKnowledge.risk(for: LaunchItem(label: "com.jamf.agent", domain: .globalDaemon)), .keep)
        XCTAssertEqual(ServiceKnowledge.risk(for: LaunchItem(label: "com.other.x", domain: .userAgent)), .caution)
    }

    func testNamesAndVendor() {
        var i = LaunchItem(label: "com.vendor.helper", domain: .userAgent)
        XCTAssertEqual(ServiceKnowledge.friendlyName(for: i), "com.vendor.helper")
        i.owningApp = "/Applications/Vendor Tool.app"
        XCTAssertEqual(ServiceKnowledge.friendlyName(for: i), "Vendor Tool")
        XCTAssertEqual(ServiceKnowledge.vendor(fromLabel: "com.google.keystone.agent"), "google")
        XCTAssertNil(ServiceKnowledge.vendor(fromLabel: "localhost.thing"))
    }

    func testEveryKnownServiceHasTranslatedKeys() {
        for k in ServiceKnowledge.all {
            XCTAssertTrue(k.nameKey.hasPrefix("soft.kb."))
            XCTAssertEqual(k.descKey, k.nameKey + ".d")
        }
    }
}

/// Records every command instead of running it.
final class FakeRunner: SoftCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var runs: [[String]] = []
    private(set) var adminScripts: [String] = []
    var printDisabledOutput = ""
    var adminResult = CommandResult()

    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        lock.withLock { runs.append([executable] + arguments) }
        if arguments.first == "print-disabled" { return CommandResult(stdout: printDisabledOutput) }
        return CommandResult()
    }
    func runAdmin(script: String, prompt: String?) async -> CommandResult {
        lock.withLock { adminScripts.append(script) }
        return adminResult
    }
}

@MainActor
final class ServiceControllerTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func journal() -> ChangeJournal { ChangeJournal(url: TestSupport.temporaryFile("journal-\(UUID().uuidString).json")) }

    func testCommandsForUserAgent() {
        let c = ServiceController(runner: FakeRunner(), journal: journal(), uid: 501)
        var item = LaunchItem(label: "com.v.a", domain: .userAgent, plistURL: URL(fileURLWithPath: "/Users/me/Library/LaunchAgents/com.v.a.plist"))
        XCTAssertEqual(c.target(item), "gui/501/com.v.a")
        XCTAssertEqual(c.enableCommands(item, enabled: false), [["/bin/launchctl", "disable", "gui/501/com.v.a"], ["/bin/launchctl", "bootout", "gui/501/com.v.a"]])
        XCTAssertEqual(c.enableCommands(item, enabled: true).last, ["/bin/launchctl", "bootstrap", "gui/501", "/Users/me/Library/LaunchAgents/com.v.a.plist"])
        item.loaded = true
        XCTAssertEqual(c.startCommands(item), [["/bin/launchctl", "kickstart", "gui/501/com.v.a"]])
        let daemon = LaunchItem(label: "com.v.d", domain: .globalDaemon)
        XCTAssertEqual(c.target(daemon), "system/com.v.d")
    }

    func testDisableRecordsJournalBeforeApplying() async {
        let runner = FakeRunner()
        runner.printDisabledOutput = "\"com.v.a\" => disabled\n"
        let j = journal()
        let c = ServiceController(runner: runner, journal: j, uid: 501)
        var item = LaunchItem(label: "com.v.a", domain: .userAgent, plistURL: URL(fileURLWithPath: "/tmp/com.v.a.plist"))
        item.loaded = true
        let outcome = await c.setEnabled(item, enabled: false)
        XCTAssertEqual(outcome, .done)
        let rec = j.record(forKey: ServiceController.journalKey(item))
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.kind, "software.launchd")
        XCTAssertEqual(rec?.module, "software")
        XCTAssertEqual(rec?.original["enabled"]?.boolValue, true)
        XCTAssertEqual(rec?.original["loaded"]?.boolValue, true)
        XCTAssertEqual(rec?.original["label"]?.stringValue, "com.v.a")
        XCTAssertEqual(runner.runs.first, ["/bin/launchctl", "disable", "gui/501/com.v.a"])
        XCTAssertTrue(runner.adminScripts.isEmpty, "user agents never prompt for a password")
    }

    func testFailedVerificationForgetsRecord() async {
        let runner = FakeRunner()
        runner.printDisabledOutput = "\"com.v.a\" => enabled\n"
        let j = journal()
        let c = ServiceController(runner: runner, journal: j, uid: 501)
        let item = LaunchItem(label: "com.v.a", domain: .userAgent, plistURL: URL(fileURLWithPath: "/tmp/com.v.a.plist"))
        let outcome = await c.setEnabled(item, enabled: false)
        if case .failed = outcome {} else { XCTFail("expected failure, got \(outcome)") }
        XCTAssertNil(j.record(forKey: ServiceController.journalKey(item)))
    }

    func testDaemonUsesOneAdminPromptAndCancelLeavesNothing() async {
        let runner = FakeRunner()
        runner.adminResult = CommandResult(exitCode: 1, cancelledByUser: true)
        let j = journal()
        let c = ServiceController(runner: runner, journal: j, uid: 501)
        let item = LaunchItem(label: "com.v.d", domain: .globalDaemon, plistURL: URL(fileURLWithPath: "/Library/LaunchDaemons/com.v.d.plist"))
        let outcome = await c.setEnabled(item, enabled: false)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(runner.adminScripts.count, 1)
        XCTAssertTrue(runner.adminScripts[0].contains("'disable' 'system/com.v.d'"))
        XCTAssertNil(j.record(forKey: ServiceController.journalKey(item)))
    }

    func testProtectedAndSystemItemsAreRefused() async {
        let runner = FakeRunner()
        let c = ServiceController(runner: runner, journal: journal(), uid: 501)
        var apple = LaunchItem(label: "com.apple.backupd", domain: .globalDaemon); apple.isApple = true
        if case .refused = await c.setEnabled(apple, enabled: false) {} else { XCTFail() }
        if case .refused = await c.stop(apple) {} else { XCTFail() }
        if case .refused = await c.start(LaunchItem(label: "com.apple.x", domain: .systemAgent)) {} else { XCTFail() }
        XCTAssertTrue(runner.runs.isEmpty)
        XCTAssertTrue(runner.adminScripts.isEmpty)
    }

    func testRemoveMovesPlistToBackupAndRevertRestoresIt() async throws {
        let runner = FakeRunner()
        let j = journal()
        let c = ServiceController(runner: runner, journal: j, uid: 501)
        let dir = TestSupport.temporaryFile("agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plist = dir.appendingPathComponent("com.v.r.plist")
        try Data("x".utf8).write(to: plist)
        var item = LaunchItem(label: "com.v.r", domain: .userAgent, plistURL: plist)
        item.loaded = true
        let backup = TestSupport.temporaryFile("backup-\(UUID().uuidString)")
        let outcome = await c.remove(item, backupFolder: backup)
        XCTAssertEqual(outcome, .done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("com.v.r.plist").path))
        let rec = try XCTUnwrap(j.record(forKey: ServiceController.removalKey(item)))
        XCTAssertEqual(rec.original["action"]?.stringValue, "remove")
        let ok = await c.revert(rec)
        XCTAssertTrue(ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path))
        XCTAssertEqual(runner.runs.last, ["/bin/launchctl", "bootstrap", "gui/501", plist.path])
    }

    func testScriptQuotingAndTolerance() {
        let s = ServiceController.script([["/bin/launchctl", "disable", "gui/501/a b"], ["/bin/launchctl", "bootout", "gui/501/a b"]], tolerant: [1])
        XCTAssertTrue(s.contains("'gui/501/a b'"))
        XCTAssertTrue(s.hasSuffix("|| true)"))
    }
}

final class UpdateControlTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testParseState() {
        let prefs: [String: Any] = ["AutomaticDownload": false, "ConfigDataInstall": true, "CriticalUpdateInstall": NSNumber(value: true),
                                    "DDMPastDueNotificationDate": Date(),
                                    "FirstOfferDateDictionary": ["MSU_UPDATE_26A1_patch_27.1_major": Date(), "MSU_UPDATE_x_26.3_minor": Date()]]
        let s = UpdateControl.parse(prefs: prefs, commerce: ["AutoUpdate": true],
                                    scheduleText: "Automatic checking for updates is turned off",
                                    profilesText: "Enrolled via DEP: Yes\nMDM enrollment: Yes (User Approved)\n", currentMajor: 26)
        XCTAssertEqual(s.values["AutomaticDownload"], false)
        XCTAssertNil(s.values["AutomaticCheckEnabled"])
        XCTAssertEqual(s.scheduleOn, false)
        XCTAssertTrue(s.managed)
        XCTAssertTrue(s.ddmEnforced)
        XCTAssertTrue(s.isReadOnly)
        XCTAssertEqual(s.appStoreAutoUpdate, true)
        XCTAssertEqual(s.majorUpgradeOffered, "27.1")
        XCTAssertFalse(s.automaticOn)
        XCTAssertTrue(s.securityOn)
    }

    func testScheduleAndEnrollmentParsing() {
        XCTAssertEqual(UpdateControl.parseSchedule("Automatic checking for updates is turned on"), true)
        XCTAssertNil(UpdateControl.parseSchedule("garbage"))
        XCTAssertFalse(UpdateControl.parseMDMEnrolled("Enrolled via DEP: No\nMDM enrollment: No\n"))
    }

    func testSetLinesDeleteAbsentKeysAndRestoreScript() {
        let lines = UpdateControl.setLines(["AutomaticDownload": .some(true), "AutomaticCheckEnabled": Bool?.none, "schedule": .some(true)])
            .map { $0.replacingOccurrences(of: "'", with: "") }
        XCTAssertTrue(lines.contains { $0.contains("defaults delete") && $0.contains("AutomaticCheckEnabled") })
        XCTAssertTrue(lines.contains { $0.contains("defaults write") && $0.contains("AutomaticDownload") && $0.contains("true") })
        XCTAssertTrue(lines.contains { $0.contains("softwareupdate --schedule on") })
        let script = UpdateControl.restoreScript(original: ["AutomaticDownload": .some(true)])
        XCTAssertTrue(script.hasPrefix("#!/bin/bash"))
        XCTAssertTrue(script.contains("sudo /bin/sh -c"))
    }

    func testOffValuesKeepSecurityByDefault() {
        XCTAssertNil(UpdateControl.offValues(includeSecurity: false)["ConfigDataInstall"] ?? nil)
        XCTAssertEqual(UpdateControl.offValues(includeSecurity: true)["CriticalUpdateInstall"] ?? nil, false)
        let off = UpdateControl.offScript(original: ["AutomaticDownload": .some(true)], includeSecurity: false)
        XCTAssertTrue(off.contains("[ -f "), "originals are saved only once")
        XCTAssertFalse(off.contains("CriticalUpdateInstall"))
    }

    func testOriginalRoundTrip() {
        let d: [String: Bool?] = ["A": .some(true), "B": Bool?.none]
        let back = UpdateControl.decodeOriginal(UpdateControl.originalJSON(d))
        XCTAssertEqual(back["A"] ?? nil, true)
        XCTAssertTrue(back.keys.contains("B"))
        XCTAssertNil(back["B"] ?? nil)
    }

    func testSpotlightAndAnalytics() {
        XCTAssertEqual(SpotlightSwitch.parseStatus("/:\n\tIndexing enabled. \n"), true)
        XCTAssertEqual(SpotlightSwitch.parseStatus("/:\n\tIndexing disabled.\n"), false)
        XCTAssertNil(SpotlightSwitch.parseStatus(""))
        let a = AnalyticsState.parse(["AutoSubmit": true, "ThirdPartyDataSubmit": false])
        XCTAssertEqual(a.apple, true)
        XCTAssertEqual(a.developers, false)
    }
}
