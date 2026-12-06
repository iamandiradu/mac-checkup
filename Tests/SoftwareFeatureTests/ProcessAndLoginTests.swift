import XCTest
import CheckupCore
@testable import SoftwareFeature

final class ProcessLogicTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func row(_ pid: Int32, _ ppid: Int32, _ name: String, _ path: String, cpu: Double = 1, mem: UInt64 = 100) -> ProcRow {
        ProcRow(pid: pid, ppid: ppid, uid: getuid(), name: name, path: path, cpu: cpu, footprint: mem)
    }

    func testIsProtected() {
        XCTAssertTrue(ProcessActions.isProtected(pid: 0, name: "kernel_task", path: ""))
        XCTAssertTrue(ProcessActions.isProtected(pid: 1, name: "launchd", path: "/sbin/launchd"))
        XCTAssertTrue(ProcessActions.isProtected(pid: 400, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"))
        XCTAssertTrue(ProcessActions.isProtected(pid: 401, name: "x", path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"))
        XCTAssertTrue(ProcessActions.isProtected(pid: 999, name: "Mac Checkup", path: "/x", ownPID: 999))
        XCTAssertFalse(ProcessActions.isProtected(pid: 1234, name: "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", ownPID: 5))
    }

    func testAdminKillScriptIsQuoted() {
        let force = ProcessActions.adminKillScript(pid: 42, force: true)
        XCTAssertTrue(force.contains("/bin/kill") && force.contains("-9") && force.contains("42"))
        XCTAssertTrue(ProcessActions.adminKillScript(pid: 42, force: false).contains("-15"))
    }

    func testPausedProcessesIdentityAndCounts() {
        let url = TestSupport.temporaryFile("paused-\(UUID().uuidString).json")
        let p = PausedProcesses(url: url)
        // Use a pid that surely does not exist so no real process is signalled.
        let pid: Int32 = 99_999_9
        p.add(pid: pid, start: 100, name: "x")
        p.add(pid: pid, start: 100, name: "x")
        XCTAssertTrue(p.isPaused(pid))
        XCTAssertEqual(PausedProcesses(url: url).entries.first?.count, 2, "persisted with pause count")
        XCTAssertEqual(p.remove(pid: pid), 2)
        XCTAssertFalse(p.isPaused(pid))
        p.add(pid: pid, start: 100, name: "x")
        // A reused PID (different start time) is never touched.
        XCTAssertEqual(p.resumeAll(startTime: { _ in 200 }), 0)
        XCTAssertTrue(p.entries.isEmpty)
        XCTAssertTrue(PausedProcesses.sameProcess(recorded: 1.0, current: 1.0))
        XCTAssertFalse(PausedProcesses.sameProcess(recorded: 1.0, current: nil))
    }

    func testGroupingAdoptsHelpersByBundleAndParent() {
        let rows = [
            row(1, 0, "launchd", "/sbin/launchd"),
            row(100, 1, "Safari", "/Applications/Safari.app/Contents/MacOS/Safari", cpu: 10, mem: 1000),
            row(101, 1, "com.apple.WebKit.WebContent", "/Applications/Safari.app/Contents/XPCServices/W.xpc/Contents/MacOS/W", cpu: 5, mem: 500),
            row(200, 1, "Terminal", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            row(201, 200, "login", "/usr/bin/login"),
            row(202, 201, "zsh", "/bin/zsh"),
            row(203, 202, "python3", "/usr/bin/python3"),
            row(300, 1, "Editor", "/Applications/Editor.app/Contents/MacOS/Editor", cpu: 1),
            row(301, 300, "tool", "/usr/local/bin/tool", cpu: 2),
        ]
        let apps: [Int32: String] = [100: "Safari", 200: "Terminal", 300: "Editor"]
        let own = ProcessGrouping.owners(rows: rows, appPIDs: apps)
        XCTAssertEqual(own[101], 100, "XPC helper inside the bundle joins its app")
        XCTAssertEqual(own[301], 300, "windowless child joins its app ancestor")
        XCTAssertNil(own[203], "shells never adopt programs started in them")
        XCTAssertNil(own[1])
        let groups = ProcessGrouping.appGroups(rows: rows, appPIDs: apps)
        let safari = groups.first { $0.mainPID == 100 }
        XCTAssertEqual(safari?.pids.sorted(), [100, 101])
        XCTAssertEqual(safari?.cpu, 15)
        XCTAssertEqual(safari?.footprint, 1500)
        XCTAssertEqual(groups.first?.mainPID, 100, "sorted by CPU")
    }

    func testTreeFlattening() {
        let rows = [row(1, 0, "launchd", "/sbin/launchd"), row(10, 1, "a", "/a"), row(11, 10, "b", "/b"), row(12, 1, "c", "/c"), row(50, 49, "orphan", "/o")]
        let flat = ProcessGrouping.flattenTree(rows)
        XCTAssertEqual(flat.map(\.row.pid), [1, 10, 11, 12, 50])
        XCTAssertEqual(flat.map(\.depth), [0, 1, 2, 1, 0])
        XCTAssertEqual(ProcessGrouping.tree(rows)[1], [10, 12])
    }

    func testKnownProcessesSeedingIsSilent() {
        let url = TestSupport.temporaryFile("known-\(UUID().uuidString).json")
        let k = KnownProcesses(url: url)
        XCTAssertFalse(k.seeded)
        XCTAssertFalse(k.observe("/a", seeding: true))
        k.save()
        let k2 = KnownProcesses(url: url)
        XCTAssertTrue(k2.seeded)
        XCTAssertFalse(k2.observe("/a", seeding: false))
        XCTAssertTrue(k2.observe("/b", seeding: false))
    }

    func testDetailParsers() {
        let lsof = "p123\nfcwd\ntDIR\nn/Users/me\nftxt\ntREG\nn/usr/lib/dyld\nf4\ntIPv4\nn127.0.0.1:5000->127.0.0.1:6000\nf5\ntREG\n"
        let files = LsofParser.parse(lsof)
        XCTAssertEqual(files.count, 3)
        XCTAssertTrue(files[1].isLibrary)
        XCTAssertTrue(files[2].isSocket)
        let net = NettopParser.parse("time,,bytes_in,bytes_out,\nSafari.100,2000,300,\nSafari.100,10,5,\nmDNSResponder.200,1,2,\n")
        XCTAssertEqual(net[100]?.input, 2010)
        XCTAssertEqual(net[100]?.output, 305)
        XCTAssertEqual(net[200]?.input, 1)
        let cs = CodesignParser.parse("Executable=/A.app/Contents/MacOS/A\nIdentifier=com.a\nTeamIdentifier=ABCDE12345\n")
        XCTAssertEqual(cs.first { $0.key == "TeamIdentifier" }?.value, "ABCDE12345")
    }

    func testProcArgsParsing() {
        var d = Data()
        var argc: Int32 = 2
        d.append(Data(bytes: &argc, count: 4))
        d.append(Data("/bin/tool\0\0\0/bin/tool\0--flag\0HOME=/x\0".utf8))
        XCTAssertEqual(ProcInfo.parseProcArgs(d), ["/bin/tool", "--flag"])
    }
}

final class LoginAndBootTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func entry(size: UInt64? = nil, broken: Bool = false, enabled: Bool = true) -> LoginEntry {
        var e = LoginEntry(id: "x", name: "X", kind: .userAgent)
        e.bundleSize = size; e.broken = broken; e.enabled = enabled
        return e
    }

    func testImpactFromMeasurement() {
        XCTAssertEqual(LoginImpact.estimate(entry(), sample: nil, cpuSeconds: 40), .high)
        XCTAssertEqual(LoginImpact.estimate(entry(), sample: nil, cpuSeconds: 6), .medium)
        XCTAssertEqual(LoginImpact.estimate(entry(), sample: nil, cpuSeconds: 1, footprintBytes: 10_000_000), .low)
        XCTAssertEqual(LoginImpact.estimate(entry(), sample: nil, footprintBytes: 600_000_000), .high)
    }

    func testImpactFallsBackToSize() {
        XCTAssertEqual(LoginImpact.estimate(entry(), sample: nil), .unknown)
        XCTAssertEqual(LoginImpact.estimate(entry(size: 600_000_000), sample: nil), .high)
        XCTAssertEqual(LoginImpact.estimate(entry(size: 200_000_000), sample: nil), .medium)
        XCTAssertEqual(LoginImpact.estimate(entry(size: 2_000_000), sample: nil), .low)
        XCTAssertEqual(LoginImpact.estimate(entry(size: 900_000_000, broken: true), sample: nil), .low)
        XCTAssertEqual(LoginImpact.estimate(entry(size: 900_000_000, enabled: false), sample: nil), .low)
    }

    func testEntryHelpers() {
        var e = entry()
        e.created = Date().addingTimeInterval(-3 * 86400)
        XCTAssertTrue(e.isNew(now: Date()))
        e.managed = true
        XCTAssertFalse(e.isSwitchable)
        var d = LoginEntry(id: "d", name: "D", kind: .daemon)
        d.label = "com.v.d"; d.plistPath = "/Library/LaunchDaemons/com.v.d.plist"; d.enabled = false
        XCTAssertEqual(d.launchItem?.domain, .globalDaemon)
        XCTAssertEqual(d.launchItem?.disabled, true)
    }

    func testBTMParser() {
        let text = """
        ========================
         Records for UID 501 : 1234-ABCD
        ========================
         #1:
                         UUID: 1111
                         Name: Vendor Helper
               Developer Name: Vendor Inc
              Team Identifier: ABCDE12345
                         Type: agent (0x8)
                  Disposition: [enabled, allowed, visible, notified] (0xb)
                   Identifier: com.vendor.helper
                          URL: file:///Library/LaunchAgents/com.vendor.helper.plist
              Executable Path: /Applications/Vendor.app/Contents/MacOS/helper
         #2:
                         Name: Other
                  Disposition: [disabled, allowed, visible, notified] (0xa)
                   Identifier: com.other
        """
        let items = BTMParser.parse(text)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].name, "Vendor Helper")
        XCTAssertEqual(items[0].developer, "Vendor Inc")
        XCTAssertEqual(items[0].teamID, "ABCDE12345")
        XCTAssertEqual(items[0].enabled, true)
        XCTAssertEqual(items[1].enabled, false)
    }

    func testLoginParsers() {
        let se = LoginParsers.systemEvents("Spotify\t/Applications/Spotify.app\tfalse\nNotes\t/System/Applications/Notes.app\ttrue\n\n")
        XCTAssertEqual(se.count, 2)
        XCTAssertEqual(se[1].hidden, true)
        let cron = LoginParsers.crontab("# comment\nSHELL=/bin/sh\n\n*/5 * * * * /usr/local/bin/job\n@reboot /x\n")
        XCTAssertEqual(cron, ["*/5 * * * * /usr/local/bin/job", "@reboot /x"])
        XCTAssertTrue(LoginParsers.isAutomationDenied(CommandResult(exitCode: 1, stderr: "execution error: Not authorized to send Apple events to System Events. (-1743)")))
        XCTAssertFalse(LoginParsers.isAutomationDenied(CommandResult(exitCode: 0)))
    }

    func testBootEventParsing() {
        let nd = """
        {"bootUUID":"A","timestamp":"2026-12-01 08:00:00.000000+0100","eventMessage":"Darwin Kernel Version 27.2.0: ...","processImagePath":"/kernel"}
        {"bootUUID":"A","timestamp":"2026-12-01 08:00:25.500000+0100","eventMessage":"loginwindow starting","processImagePath":"/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"}
        {"bootUUID":"A","timestamp":"2026-12-01 08:00:40.000000+0100","eventMessage":"later line","processImagePath":"/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"}
        {"bootUUID":"B","timestamp":"2026-12-03 09:00:00.000000+0100","eventMessage":"Darwin Kernel Version 27.2.0: ...","processImagePath":"/kernel"}
        {"bootUUID":"B","timestamp":"2026-12-03 09:00:40.000000+0100","eventMessage":"x","processImagePath":"/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"}
        {"bootUUID":"C","timestamp":"2026-12-04 09:00:00.000000+0100","eventMessage":"Darwin Kernel Version 27.2.0: ...","processImagePath":"/kernel"}
        """
        let r = BootHistory.parseBootEvents(nd)
        XCTAssertEqual(r.count, 2, "a boot without a login window line is left out")
        XCTAssertEqual(r[0].loginWindowSeconds ?? 0, 25.5, accuracy: 0.01)
        XCTAssertEqual(r[0].source, "log")
        XCTAssertEqual(BootHistory.slowest(r)?.loginWindowSeconds ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(BootHistory.average(r) ?? 0, 32.75, accuracy: 0.01)
        XCTAssertNil(BootHistory.slowest([]))
    }

    func testBootMergePrefersMeasured() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var log = BootRecord(bootTime: t, loginWindowSeconds: 30, source: "log")
        log.loginItems = nil
        let measured = BootRecord(bootTime: t.addingTimeInterval(0.2), loginWindowSeconds: nil, desktopSeconds: 8, loginItems: 5, source: "measured")
        let merged = BootHistory.merge([log], [measured])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].source, "measured")
        XCTAssertEqual(merged[0].loginWindowSeconds, 30)
        XCTAssertEqual(merged[0].desktopSeconds, 8)
        XCTAssertEqual(merged[0].total, 38)
        let many = (0..<80).map { BootRecord(bootTime: t.addingTimeInterval(Double($0) * 3600), loginWindowSeconds: 10) }
        XCTAssertEqual(BootHistory.merge([], many).count, BootHistory.limit)
    }
}
