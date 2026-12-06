import XCTest
import CheckupCore
@testable import DashboardFeature

/// Parsers of tool output, tested with output captured on real Macs.
final class ParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testFileVault() {
        XCTAssertEqual(OwnChecks.parseFileVault("FileVault is On.\n"), true)
        XCTAssertEqual(OwnChecks.parseFileVault("FileVault is Off.\n"), false)
        XCTAssertEqual(OwnChecks.parseFileVault("Encryption in progress: Percent completed = 12.3\nFileVault is On."), true)
        XCTAssertNil(OwnChecks.parseFileVault("fdesetup: command failed"))
        XCTAssertEqual(OwnChecks.fileVaultResult(on: false, laptop: true).severity, .warning)
        XCTAssertEqual(OwnChecks.fileVaultResult(on: false, laptop: false).severity, .info)
        XCTAssertEqual(OwnChecks.fileVaultResult(on: true, laptop: true).severity, .ok)
        XCTAssertEqual(OwnChecks.fileVaultResult(on: nil, laptop: true).severity, .notTested)
    }

    func testCsrutil() {
        XCTAssertEqual(OwnChecks.parseSIP("System Integrity Protection status: enabled.\n"), .enabled)
        XCTAssertEqual(OwnChecks.parseSIP("System Integrity Protection status: disabled.\n"), .disabled)
        let custom = """
        System Integrity Protection status: unknown (Custom Configuration).

        Configuration:
        \tApple Internal: disabled
        \tKext Signing: disabled
        """
        XCTAssertEqual(OwnChecks.parseSIP(custom), .custom)
        XCTAssertNil(OwnChecks.parseSIP(""))
        XCTAssertEqual(OwnChecks.sipResult(sip: .enabled, secureBoot: "Full Security").severity, .ok)
        XCTAssertEqual(OwnChecks.sipResult(sip: .enabled, secureBoot: "Reduced Security").severity, .info)
        XCTAssertEqual(OwnChecks.sipResult(sip: .enabled, secureBoot: "Permissive Security").severity, .warning)
        XCTAssertEqual(OwnChecks.sipResult(sip: .disabled, secureBoot: nil).severity, .warning)
    }

    func testSpctl() {
        XCTAssertEqual(OwnChecks.parseGatekeeper("assessments enabled\n"), true)
        XCTAssertEqual(OwnChecks.parseGatekeeper("assessments disabled\n"), false)
        XCTAssertNil(OwnChecks.parseGatekeeper("error"))
        XCTAssertEqual(OwnChecks.gatekeeperResult(enabled: false, xprotectVersion: "5287", xprotectDate: Date()).severity, .warning)
        XCTAssertEqual(OwnChecks.gatekeeperResult(enabled: true, xprotectVersion: "5287", xprotectDate: Date()).severity, .ok)
        XCTAssertEqual(OwnChecks.gatekeeperResult(enabled: true, xprotectVersion: "5287", xprotectDate: Date().addingTimeInterval(-200 * 86400)).severity, .info)
        XCTAssertEqual(OwnChecks.gatekeeperResult(enabled: true, xprotectVersion: nil, xprotectDate: nil).severity, .warning)
    }

    func testSocketfilterfw() {
        XCTAssertEqual(OwnChecks.parseFirewall("Firewall is enabled. (State = 1)\n"), .on)
        XCTAssertEqual(OwnChecks.parseFirewall("Firewall is disabled. (State = 0)\n"), .off)
        XCTAssertEqual(OwnChecks.parseFirewall("Firewall is blocking all non-essential incoming connections. (State = 2)\n"), .blockAll)
        XCTAssertEqual(OwnChecks.parseFirewall("Firewall is enabled.\n"), .on)
        XCTAssertNil(OwnChecks.parseFirewall(""))
        XCTAssertEqual(OwnChecks.firewallResult(.off, laptop: true).severity, .warning)
        XCTAssertEqual(OwnChecks.firewallResult(.off, laptop: false).severity, .info)
        XCTAssertEqual(OwnChecks.firewallResult(.off, laptop: true).action, .url(SettingsPane.firewall))
    }

    func testTmutil() {
        XCTAssertEqual(OwnChecks.parseTimeMachine(destinationInfo: "tmutil: No destinations configured.\n", latest: "", latestError: ""), .notConfigured)
        let path = "/Volumes/.timemachine/ABC/2026-11-30-101530.backup/2026-11-30-101530.backup\n"
        guard case .last(let d) = OwnChecks.parseTimeMachine(destinationInfo: "Name : Backup\nKind : Local\n", latest: path, latestError: "") else {
            return XCTFail("expected a date")
        }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: d)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute], [2026, 11, 30, 10, 15])
        XCTAssertEqual(OwnChecks.parseTimeMachine(destinationInfo: "Name : X", latest: "", latestError: "tmutil: latestbackup requires Full Disk Access privileges.\n"),
                       .needsFullDiskAccess)
        // Captured on a Mac whose backup disk is not connected: exit code 0 and no path.
        let unmounted = "Failed to mount backup destination, error: Error Domain=com.apple.backupd.ErrorDomain Code=17 \"Failed to mount destination.\"\n"
        if case .unreadable = OwnChecks.parseTimeMachine(destinationInfo: "Name : X", latest: unmounted, latestError: "") {} else { XCTFail("expected unreadable") }
        let old = Date().addingTimeInterval(-20 * 86400)
        XCTAssertEqual(OwnChecks.timeMachineResult(.last(old)).severity, .warning)
        XCTAssertEqual(OwnChecks.timeMachineResult(.last(Date())).severity, .ok)
        XCTAssertEqual(OwnChecks.timeMachineResult(.notConfigured).severity, .warning)
        XCTAssertEqual(OwnChecks.timeMachineResult(.needsFullDiskAccess).severity, .notTested)
    }

    func testSoftwareUpdatePlist() {
        let none: [String: Any] = ["RecommendedUpdates": [], "AutomaticCheckEnabled": true, "LastFullSuccessfulDate": Date()]
        let u0 = OwnChecks.parseSoftwareUpdate(none)
        XCTAssertEqual(u0.pending, 0)
        XCTAssertEqual(OwnChecks.updateResult(u0).severity, .ok)
        let pending: [String: Any] = ["LastRecommendedUpdatesAvailable": 1,
                                      "RecommendedUpdates": [["Display Name": "macOS Tahoe", "Display Version": "27.2.2", "Identifier": "x"]]]
        let u1 = OwnChecks.parseSoftwareUpdate(pending)
        XCTAssertEqual(u1.pending, 1)
        XCTAssertEqual(u1.names, ["macOS Tahoe 27.2.2"])
        XCTAssertEqual(OwnChecks.updateResult(u1).severity, .warning)
        let security: [String: Any] = ["RecommendedUpdates": [["Display Name": "Background Security Improvement"]]]
        XCTAssertEqual(OwnChecks.updateResult(OwnChecks.parseSoftwareUpdate(security)).severity, .critical)
        XCTAssertEqual(OwnChecks.updateResult(OwnChecks.parseSoftwareUpdate(["AutomaticCheckEnabled": false])).severity, .warning)
        let stale: [String: Any] = ["LastFullSuccessfulDate": Date().addingTimeInterval(-60 * 86400)]
        XCTAssertEqual(OwnChecks.updateResult(OwnChecks.parseSoftwareUpdate(stale)).severity, .info)
    }

    func testNetstat() {
        let out = """
        Name       Mtu   Network       Address            Ipkts Ierrs    Opkts Oerrs  Coll
        lo0        16384 <Link#1>                       3020534     0  3020534     0     0
        gif0*      1280  <Link#2>                             0     0        0     0     0
        en0        1500  <Link#11>   a6:29:7a:58:90:47   100000   900    50000     0     0
        en0        1500  192.168.1     192.168.1.20       100000     -    50000     -     -
        en1        1500  <Link#12>   36:b5:b2:d3:11:c0        0     0        0     0     0
        utun0      1380  <Link#20>                          10     0       10     0     0
        """
        let list = OwnChecks.parseNetstat(out)
        XCTAssertEqual(list.map(\.name), ["en0", "en1"])
        XCTAssertEqual(list.first?.inErrors, 900)
        let r = OwnChecks.networkErrorsResult(list)
        XCTAssertEqual(r.severity, .warning)
        XCTAssertEqual(OwnChecks.networkErrorsResult([]).severity, .ok)
        XCTAssertEqual(OwnChecks.networkErrorsResult(nil).severity, .notTested)
    }

    func testSntp() {
        XCTAssertEqual(OwnChecks.parseSntpOffset("+0.000616 +/- 0.013497 time.apple.com 17.253.38.35\n")!, 0.000616, accuracy: 1e-9)
        XCTAssertEqual(OwnChecks.parseSntpOffset("-12.5 +/- 0.01 time.apple.com 17.253.38.35")!, -12.5, accuracy: 1e-9)
        XCTAssertNil(OwnChecks.parseSntpOffset("sntp: Exchange failed: Timeout\n"))
        XCTAssertEqual(OwnChecks.timeSyncResult(offset: 0.1).severity, .ok)
        XCTAssertEqual(OwnChecks.timeSyncResult(offset: -12.5).severity, .warning)
        XCTAssertEqual(OwnChecks.timeSyncResult(offset: 120).severity, .critical)
        XCTAssertEqual(OwnChecks.timeSyncResult(offset: nil).severity, .notTested)
    }

    func testPmsetTherm() {
        let none = "Note: No thermal warning level has been recorded\nNote: No performance warning level has been recorded\nNote: No CPU power status has been recorded\n"
        XCTAssertNil(OwnChecks.parseSpeedLimit(none))
        let limited = "CPU Power notify\n\tCPU_Scheduler_Limit \t= 100\n\tCPU_Available_CPUs \t= 12\n\tCPU_Speed_Limit \t= 70\n"
        XCTAssertEqual(OwnChecks.parseSpeedLimit(limited), 70)
        XCTAssertEqual(OwnChecks.throttlingResult(thermal: .nominal, speedLimit: nil).severity, .ok)
        XCTAssertEqual(OwnChecks.throttlingResult(thermal: .nominal, speedLimit: 70).severity, .warning)
        XCTAssertEqual(OwnChecks.throttlingResult(thermal: .serious, speedLimit: nil).severity, .warning)
        XCTAssertEqual(OwnChecks.throttlingResult(thermal: .critical, speedLimit: nil).severity, .critical)
    }

    func testLogFaults() {
        let out = """
        Timestamp               Ty Process[PID:TID]
        2026-12-06 01:52:58.220 F  apsd[581:13ed] [com.apple.defaults:User Defaults] Couldn't write values
        2026-12-06 01:52:58.390 F  apsd[581:13ed] [com.apple.apsd:connectionServer] Unexpected nilling
        2026-12-06 01:53:00.001 F  WindowServer[400:1] [com.apple.SkyLight] something
        """
        let p = OwnChecks.parseLogFaults(out)
        XCTAssertEqual(p.count, 3)
        XCTAssertEqual(p.top.first?.name, "apsd")
        XCTAssertEqual(p.top.first?.count, 2)
        XCTAssertEqual(OwnChecks.logFaultsResult(admin: true, output: out, timedOut: false).severity, .info)
        XCTAssertEqual(OwnChecks.logFaultsResult(admin: true, output: "Timestamp  Ty Process\n", timedOut: false).severity, .ok)
        XCTAssertEqual(OwnChecks.logFaultsResult(admin: false, output: nil, timedOut: false).severity, .notTested)
        XCTAssertEqual(OwnChecks.logFaultsResult(admin: true, output: "", timedOut: true).severity, .notTested)
    }

    func testHardwareErrorReports() {
        let now = Date()
        let files: [(name: String, date: Date)] = [
            ("GPURestart_2026-12-01-101010_Mac.gpuRestart", now.addingTimeInterval(-86400)),
            ("Safari-2026-12-01-101010.ips", now),
            ("GPURestart_2026-01-01.gpuRestart", now.addingTimeInterval(-90 * 86400)),
        ]
        XCTAssertEqual(OwnChecks.hardwareErrorReports(files, since: now.addingTimeInterval(-30 * 86400)).count, 1)
        XCTAssertEqual(OwnChecks.hardwareErrorsResult(reports: []).severity, .ok)
        XCTAssertEqual(OwnChecks.hardwareErrorsResult(reports: ["x"]).severity, .warning)
        XCTAssertEqual(OwnChecks.hardwareErrorsResult(reports: nil).severity, .notTested)
    }

    func testUptimeAndManagement() {
        XCTAssertEqual(OwnChecks.uptimeResult(uptime: 3600).severity, .ok)
        XCTAssertEqual(OwnChecks.uptimeResult(uptime: 20 * 86400).severity, .info)
        XCTAssertEqual(OwnChecks.managementResult(activationLock: false, mdm: true).severity, .info)
        XCTAssertEqual(OwnChecks.managementResult(activationLock: nil, mdm: nil).severity, .notTested)
        XCTAssertEqual(SystemFactsReader.parseMDM("Enrolled via DEP: Yes\nMDM enrollment: Yes (User Approved)\nMDM server: https://example\n"), true)
        XCTAssertEqual(SystemFactsReader.parseMDM("Enrolled via DEP: No\nMDM enrollment: No\n"), false)
        XCTAssertNil(SystemFactsReader.parseMDM(""))
    }

    func testStressAndMemoryFallbacks() {
        let limits = ThermalLimits.resolve(manual: nil)
        XCTAssertEqual(OwnChecks.stressResult(kind: "cpu-stress", record: nil, limits: limits).severity, .notTested)
        let good = TestRecord(kind: "cpu-stress", durationSeconds: 60, passed: true, maxTemperature: 90)
        XCTAssertEqual(OwnChecks.stressResult(kind: "cpu-stress", record: good, limits: limits).severity, .ok)
        let warm = TestRecord(kind: "cpu-stress", durationSeconds: 60, passed: true, maxTemperature: 99)
        XCTAssertEqual(OwnChecks.stressResult(kind: "cpu-stress", record: warm, limits: limits).severity, .warning)
        let errors = TestRecord(kind: "gpu-stress", durationSeconds: 60, passed: false, integrityErrors: 3, maxTemperature: 80)
        XCTAssertEqual(OwnChecks.stressResult(kind: "gpu-stress", record: errors, limits: limits).severity, .critical)
        let old = TestRecord(kind: "cpu-stress", date: Date().addingTimeInterval(-40 * 86400), durationSeconds: 60, passed: true, maxTemperature: 80)
        XCTAssertEqual(OwnChecks.stressResult(kind: "cpu-stress", record: old, limits: limits).tag, "OLD TEST")
        XCTAssertEqual(OwnChecks.memoryTestResult(record: nil).severity, .notTested)
        XCTAssertEqual(OwnChecks.memoryTestResult(record: TestRecord(kind: "memory-test", durationSeconds: 1, passed: false, integrityErrors: 1)).severity, .critical)
    }

    // MARK: System facts

    func testEnergyMode() {
        XCTAssertEqual(SystemFactsReader.parseEnergyMode(" sleep 0\n powermode            2\n womp 1\n"), .high)
        XCTAssertEqual(SystemFactsReader.parseEnergyMode(" powermode 1\n"), .low)
        XCTAssertEqual(SystemFactsReader.parseEnergyMode(" powermode 0\n"), .automatic)
        XCTAssertEqual(SystemFactsReader.parseEnergyMode(" lowpowermode 1\n"), .low)
        XCTAssertNil(SystemFactsReader.parseEnergyMode(" sleep 1\n"))
    }

    func testSystemProfilerJSON() {
        let json = """
        {"SPHardwareDataType":[{"_name":"hardware_overview","activation_lock_status":"activation_lock_disabled","boot_rom_version":"20457.41.3",
          "chip_type":"Apple M4 Pro","machine_model":"Mac16,8","machine_name":"MacBook Pro","model_number":"MX2H3RO/A"}],
         "SPSoftwareDataType":[{"boot_mode":"normal_boot","os_version":"macOS 27.2.1 (26B131)","system_integrity":"integrity_enabled"}],
         "SPiBridgeDataType":[{"ibridge_secure_boot":"Full Security","ibridge_sb_sip":"Enabled"}]}
        """
        var f = SystemFacts()
        SystemFactsReader.applyProfiler(Data(json.utf8), to: &f)
        XCTAssertEqual(f.modelName, "MacBook Pro")
        XCTAssertEqual(f.modelNumber, "MX2H3RO/A")
        XCTAssertEqual(f.firmware, "20457.41.3")
        XCTAssertEqual(f.activationLock, false)
        XCTAssertEqual(f.osVersion, "27.2.1")
        XCTAssertEqual(f.osBuild, "26B131")
        XCTAssertEqual(f.secureBoot, "Full Security")
        XCTAssertEqual(f.sipEnabled, true)
        XCTAssertEqual(f.bootMode, "normal_boot")
    }

    func testInstallHistory() {
        let d1 = Date(timeIntervalSince1970: 1_700_000_000), d2 = d1.addingTimeInterval(86400 * 30), d3 = d1.addingTimeInterval(86400 * 60)
        let entries: [[String: Any]] = [
            ["date": d1, "displayName": "macOS 26.6.2", "processName": "softwareupdated"],
            ["date": d2, "displayName": "XProtectPlistConfigData", "processName": "softwareupdated"],
            ["date": d3, "displayName": "macOS 27.2.1", "processName": "softwareupdated"],
        ]
        let h = SystemFactsReader.parseInstallHistory(entries)
        XCTAssertEqual(h.installDate, d1)
        XCTAssertEqual(h.lastUpdate, d3)
        XCTAssertEqual(h.lastUpdateName, "macOS 27.2.1")
        var f = SystemFacts()
        f.lastUpdate = Date().addingTimeInterval(-61 * 86400)
        XCTAssertGreaterThan(f.daysSinceUpdate()!, SystemFacts.oldUpdateDays)
    }

    func testOSVersionString() {
        XCTAssertEqual(SystemFactsReader.parseOSVersion("macOS 27.2.1 (26B131)")?.version, "27.2.1")
        XCTAssertEqual(SystemFactsReader.parseOSVersion("macOS 27.2.1 (26B131)")?.build, "26B131")
    }

    // MARK: Dashboard extras

    func testPingParsing() {
        let out = "PING 8.8.8.8 (8.8.8.8): 56 data bytes\n64 bytes from 8.8.8.8: icmp_seq=0 ttl=117 time=12.345 ms\n"
        XCTAssertEqual(PingProbe.parseLatency(out)!, 12.345, accuracy: 0.0001)
        XCTAssertNil(PingProbe.parseLatency("Request timeout for icmp_seq 0\n"))
        XCTAssertTrue(PingProbe.isValidHost("8.8.8.8"))
        XCTAssertTrue(PingProbe.isValidHost("one.one.one.one"))
        XCTAssertTrue(PingProbe.isValidHost("2001:4860:4860::8888"))
        XCTAssertFalse(PingProbe.isValidHost("-f"))
        XCTAssertFalse(PingProbe.isValidHost("a b"))
        XCTAssertFalse(PingProbe.isValidHost(""))
        let st = PingProbe.stats([10, nil, 20, 30])
        XCTAssertEqual(st.average, 20)
        XCTAssertEqual(st.lossPercent, 25)
        XCTAssertEqual(st.last, 30)
        XCTAssertEqual(PingProbe.severity(PingProbe.stats([10, 12])), .ok)
        XCTAssertEqual(PingProbe.severity(PingProbe.stats([nil, nil, 10])), .critical)
        XCTAssertEqual(PingProbe.severity(PingProbe.stats([])), .notTested)
    }

    func testSMARTAndStability() {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>SMARTStatus</key><string>Verified</string></dict></plist>
        """
        XCTAssertEqual(DashboardHealthScore.parseSMART(plist), false)
        XCTAssertEqual(DashboardHealthScore.parseSMART(plist.replacingOccurrences(of: "Verified", with: "Failing")), true)
        XCTAssertNil(DashboardHealthScore.parseSMART("garbage"))
        let now = Date()
        let files: [(name: String, date: Date)] = [
            ("Kernel-2026-12-01-101010.panic", now), ("panic-full-2026-12-01.panic", now),
            ("Safari-2026-12-01-101010.ips", now), ("JetsamEvent-2026-12-05-131957.ips", now),
            ("ExcUserFault_steam_osx-2026-12-05-191210.ips", now), ("Claude_2026-12-03-214334_X.diag", now),
            ("Old-2025-01-01.ips", now.addingTimeInterval(-40 * 86400)),
        ]
        let c = DashboardHealthScore.stabilityCounts(files, now: now)
        XCTAssertEqual(c.panics, 2)
        XCTAssertEqual(c.crashes, 1)
    }

    func testLinkParsing() {
        let l = SlowFacts.parseLink(primary: "en0", global: ["PrimaryInterface": "en0", "Router": "192.168.1.1"],
                                    dns: ["ServerAddresses": ["192.168.1.1"]], interfaceIPv4: ["Addresses": ["192.168.1.20"]])
        XCTAssertEqual(l.ipv4, "192.168.1.20")
        XCTAssertEqual(l.router, "192.168.1.1")
        XCTAssertEqual(l.dns, ["192.168.1.1"])
        XCTAssertTrue(l.connected)
        XCTAssertEqual(SlowFacts.linkKind(type: "IEEE80211", displayName: "Wi-Fi", bsdName: "en0"), .wifi)
        XCTAssertEqual(SlowFacts.linkKind(type: "Ethernet", displayName: "Thunderbolt Ethernet Slot 1", bsdName: "en7"), .thunderbolt)
        XCTAssertEqual(SlowFacts.linkKind(type: "Ethernet", displayName: "USB 10/100/1000 LAN", bsdName: "en8"), .ethernet)
        let vols = [VolumeUsage(name: "B", path: "/Volumes/B", totalBytes: 1, availableBytes: 0, isInternal: false, isBoot: false),
                    VolumeUsage(name: "Macintosh HD", path: "/", totalBytes: 1, availableBytes: 0, isInternal: true, isBoot: true),
                    VolumeUsage(name: "A", path: "/Volumes/A", totalBytes: 1, availableBytes: 0, isInternal: true, isBoot: false)]
        XCTAssertEqual(SlowFacts.sortVolumes(vols).map(\.name), ["Macintosh HD", "A", "B"])
    }
}
