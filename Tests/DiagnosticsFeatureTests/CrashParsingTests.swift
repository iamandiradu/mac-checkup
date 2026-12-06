import XCTest
import CheckupCore
@testable import DiagnosticsFeature

enum Fixtures {
    static let watchdogPanic = #"""
{"bug_type":"210","timestamp":"2026-11-20 09:15:02.00 +0100","os_version":"macOS 15.1 (24B83)","roots_installed":0,"incident_id":"AAAA-BBBB"}
{"build":"macOS 15.1 (24B83)","product":"Mac15,6","panicString":"panic(cpu 4 caller 0xfffffe0028f4c2a4): userspace watchdog timeout: no successful checkins from WindowServer (2 induced crashes) in 120 seconds\nservice: logd, total successful checkins in 120 seconds: 12\nDebugger message: panic\nMemory ID: 0x6\nOS release type: User\nOS version: 24B83\nKernel version: Darwin Kernel Version 24.1.0: Thu Oct 10 21:05:14 PDT 2024; root:xnu-11215.41.3~2\/RELEASE_ARM64_T6030\niBoot version: iBoot-11881.41.5\nsecure boot?: YES\nPanicked task 0xfffffe1b3d6c0678: 0 pages, 1 threads: pid 0: kernel_task\nPanicked thread: 0xfffffe1b3d6c0c78, backtrace: 0xfffffe8db3e17580, tid: 101\n"}
"""#

    static let kextPanic = #"""
{"bug_type":"210","timestamp":"2026-11-25 22:01:44.00 +0100","os_version":"macOS 15.1 (24B83)","incident_id":"CCCC"}
{"panicString":"panic(cpu 2 caller 0xfffffe0012345678): Kernel data abort. at pc 0xfffffe0011112230, lr 0xfffffe0011112100 (saved state: 0xfffffe8db3e17580)\n\t  x0:  0x0000000000000000 x1:  0xfffffe1b3d6c0678\nOS version: 24B83\nPanicked task 0xfffffe1b3d6c0678: 213 pages, 6 threads: pid 412: VendorDaemon\nPanicked thread: 0xfffffe1b3d6c0c78, backtrace: 0xfffffe8db3e17580, tid: 3311\n\t\t  lr: 0xfffffe0011112230  fp: 0xfffffe8db3e17600\n      Kernel Extensions in backtrace:\n         com.vendor.UsbSerialDriver(2.1.0)[0A1B2C3D-0000-1111-2222-333344445555]@0xfffffe0011110000->0xfffffe0011114fff\n            dependency: com.apple.iokit.IOUSBHostFamily(1.2)[11111111-2222-3333-4444-555555555555]@0xfffffe0010000000->0xfffffe0010100000\n         com.apple.driver.AppleUSBHostMergeProperties(1.2)[22222222-2222-3333-4444-555555555555]@0xfffffe0010200000->0xfffffe0010210000\n\nlast started kext at 1234567: com.vendor.UsbSerialDriver\t2.1.0 (addr 0xfffffe0011110000, size 20480)\n"}
"""#

    static let legacyPanic = """
Anonymous UUID:       12345678-ABCD-0000-1111-222233334444

Tue Mar  3 10:00:00 2020

*** Panic Report ***
panic(cpu 0 caller 0xffffff8012345678): "AppleNVMe Assert failed: ((sqid == 0) && (opcode == 0x6))"@/AppleNVMe.cpp:1234
Panicked task 0xffffff80aaaa: 1 threads: pid 1: launchd
Kernel version:
Darwin Kernel Version 19.3.0
"""

    static let appCrash = #"""
{"app_name":"Notes Pro","timestamp":"2026-12-03 21:43:22.00 +0100","app_version":"8.1","bundleID":"com.example.notespro","bug_type":"309","os_version":"macOS 27.2.1 (26B131)","incident_id":"D236"}
{"procName":"Notes Pro","procPath":"\/Applications\/Notes Pro.app\/Contents\/MacOS\/Notes Pro","exception":{"codes":"0x0000000000000000, 0x0000000000000000","type":"EXC_CRASH","signal":"SIGABRT"},"termination":{"namespace":"SIGNAL","indicator":"Abort trap: 6"},"faultingThread":1,"threads":[{"frames":[]},{"frames":[{"imageOffset":38480,"symbol":"__pthread_kill","imageIndex":1},{"imageOffset":2,"symbol":"abort","imageIndex":1},{"imageOffset":3,"symbol":"main","imageIndex":0}]}],"usedImages":[{"name":"Notes Pro","path":"\/Applications\/Notes Pro.app\/Contents\/MacOS\/Notes Pro"},{"name":"libsystem_kernel.dylib","path":"\/usr\/lib\/system\/libsystem_kernel.dylib"}]}
"""#

    static let diskWritesDiag = """
Date/Time:        2026-12-02 12:55:51.360 +0100
End time:         2026-12-03 12:27:05.344 +0100
OS Version:       macOS 27.2.1 (Build 26B131)
Command:          Slack
Identifier:       com.tinyspeck.slackmacgap
Event:            disk writes
Writes:           2147.51 MB of file backed memory dirtied over 84674 seconds
"""
}

final class CrashParsingTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testWatchdogPanic() throws {
        let info = try XCTUnwrap(PanicParser.parse(Fixtures.watchdogPanic))
        XCTAssertEqual(info.cpu, 4)
        XCTAssertTrue(info.reason.hasPrefix("userspace watchdog timeout: no successful checkins from WindowServer"))
        XCTAssertEqual(info.panickedTask, "kernel_task")
        XCTAssertEqual(info.panickedPID, 0)
        XCTAssertEqual(info.osVersion, "24B83")
        XCTAssertEqual(info.iBootVersion, "iBoot-11881.41.5")
        XCTAssertEqual(info.secureBoot, "YES")
        XCTAssertNotNil(info.date)
        XCTAssertEqual(PanicCauses.ruleID(info), "watchdog-graphics")
        XCTAssertEqual(PanicCauses.likelyCause(info).page, .systemInfo)
    }

    func testKextPanic() throws {
        let info = try XCTUnwrap(PanicParser.parse(Fixtures.kextPanic))
        XCTAssertEqual(info.panickedTask, "VendorDaemon")
        XCTAssertEqual(info.kextsInBacktrace.map(\.bundleID), ["com.vendor.UsbSerialDriver", "com.apple.driver.AppleUSBHostMergeProperties"])
        XCTAssertEqual(info.kextsInBacktrace.first?.version, "2.1.0")
        XCTAssertEqual(info.thirdPartyKexts.map(\.bundleID), ["com.vendor.UsbSerialDriver"])
        XCTAssertEqual(info.lastStartedKext, "com.vendor.UsbSerialDriver")
        let cause = PanicCauses.likelyCause(info)
        XCTAssertEqual(cause.id, "kext")
        XCTAssertEqual(cause.severity, .critical)
        XCTAssertTrue(cause.title.contains("com.vendor.UsbSerialDriver"))
        XCTAssertEqual(cause.advice.count, 3)
    }

    func testLegacyTextPanic() throws {
        let info = try XCTUnwrap(PanicParser.parse(Fixtures.legacyPanic))
        XCTAssertEqual(info.cpu, 0)
        XCTAssertEqual(info.panickedTask, "launchd")
        XCTAssertEqual(PanicCauses.ruleID(info), "storage")
        XCTAssertNil(PanicParser.parse("just some text without a panic"))
    }

    func testPanicCauseTable() {
        func rule(_ reason: String, extra: String = "") -> String {
            PanicCauses.ruleID(PanicParser.parseString("panic(cpu 1 caller 0xfffffe00): \(reason)\n\(extra)"))
        }
        XCTAssertEqual(rule("NMI requested by user"), "manual")
        XCTAssertEqual(rule("userspace watchdog timeout: no successful checkins from opendirectoryd"), "watchdog")
        XCTAssertEqual(rule("Sleep transition timed out after 180 seconds while calling power state change callbacks"), "sleep-wake")
        XCTAssertEqual(rule("AppleANS3NVMeController::taskTimeout: Timeout"), "storage")
        XCTAssertEqual(rule("SEP Panic: :sks /sks : 0x0001c7a4"), "sep")
        XCTAssertEqual(rule("DCP PANIC - AFK endpoint 1 timeout"), "graphics")
        XCTAssertEqual(rule("AppleT6000PMGR::thermal shutdown"), "hardware")
        XCTAssertEqual(rule("Unexpected SError"), "hardware")
        XCTAssertEqual(rule("AppleThunderboltNHI: port not responding"), "peripherals")
        XCTAssertEqual(rule("initproc exited -- exit reason namespace 2 subcode 0x4"), "system-files")
        XCTAssertEqual(rule("Kernel data abort. at pc 0xfffffe0011112230"), "memory")
        XCTAssertEqual(rule("something entirely new"), "unknown")
        for id in PanicCauses.ruleOrder {
            XCTAssertFalse(id.isEmpty)
        }
    }

    func testPanicPattern() throws {
        let k = try XCTUnwrap(PanicParser.parse(Fixtures.kextPanic))
        let w = try XCTUnwrap(PanicParser.parse(Fixtures.watchdogPanic))
        XCTAssertNil(PanicCauses.pattern([k]))
        XCTAssertEqual(PanicCauses.pattern([k, k, w]), .sameKext("com.vendor.UsbSerialDriver", 2, 3))
        XCTAssertEqual(PanicCauses.pattern([w, w]), .sameArea("watchdog-graphics", 2, 2))
        let u = PanicParser.parseString("panic(cpu 1 caller 0x1): new thing")
        XCTAssertEqual(PanicCauses.pattern([w, u]), .mixed(2))
    }

    func testAppCrashIPS() throws {
        let r = try XCTUnwrap(IPSParser.parse(Fixtures.appCrash))
        XCTAssertEqual(r.appName, "Notes Pro")
        XCTAssertEqual(r.bundleID, "com.example.notespro")
        XCTAssertEqual(r.bugType, "309")
        XCTAssertEqual(r.exceptionType, "EXC_CRASH")
        XCTAssertEqual(r.signal, "SIGABRT")
        XCTAssertEqual(r.terminationIndicator, "Abort trap: 6")
        XCTAssertEqual(r.faultingThread, 1)
        XCTAssertEqual(r.crashedFrames.first, "libsystem_kernel.dylib  __pthread_kill")
        XCTAssertEqual(r.thirdPartyImages, ["Notes Pro"])
        XCTAssertNil(r.panicString)
        XCTAssertNil(IPSParser.parse("not json\n{}"))
    }

    func testKindClassification() {
        XCTAssertEqual(IPSParser.kind(bugType: "", fileName: "Kernel-2026-01-01.panic"), .panic)
        XCTAssertEqual(IPSParser.kind(bugType: "210", fileName: "panic-full-2026-01-01-101010.0002.ips"), .panic)
        XCTAssertEqual(IPSParser.kind(bugType: "298", fileName: "JetsamEvent-2026-12-05-131957.ips"), .jetsam)
        XCTAssertEqual(IPSParser.kind(bugType: "309", fileName: "ExcUserFault_steam_osx-2026-12-05-191210.ips"), .fault)
        XCTAssertEqual(IPSParser.kind(bugType: "309", fileName: "1Password-2026-12-03-214322.ips"), .crash)
        XCTAssertEqual(IPSParser.kind(bugType: "", fileName: "Safari_2026-12-01-101010_host.hang"), .hang)
        XCTAssertEqual(IPSParser.kind(bugType: "", fileName: "Finder_2026-12-01-101010_host.spin"), .spin)
        XCTAssertEqual(IPSParser.kind(bugType: "", fileName: "Sleep Wake Failure-2026-12-01.ips"), .sleepWake)
        XCTAssertEqual(IPSParser.kind(bugType: "", fileName: "foo.txt"), .other)
    }

    func testHangFixtureAndDiag() {
        let url = URL(fileURLWithPath: "/tmp/Safari_2026-12-01-101010_host.hang")
        let h = ReportScanner.describe(name: url.lastPathComponent, url: url, head: "Date/Time: 2026-12-01 10:10:10.000 +0100\nCommand: Safari\nEvent: hang\n", fileDate: Date())
        XCTAssertEqual(h.kind, .hang)
        XCTAssertEqual(h.process, "Safari")
        let d = DiagParser.parse(Fixtures.diskWritesDiag)
        XCTAssertEqual(d.kind, .diskWrites)
        XCTAssertEqual(d.command, "Slack")
        XCTAssertNotNil(d.date)
        let crash = ReportScanner.describe(name: "Notes Pro-2026-12-03-214322.ips", url: url, head: Fixtures.appCrash, fileDate: Date.distantPast)
        XCTAssertEqual(crash.kind, .crash)
        XCTAssertEqual(crash.process, "Notes Pro")
        XCTAssertNotEqual(crash.date, Date.distantPast)
        XCTAssertEqual(ReportScanner.processFromFileName("Google Chrome_2026-12-02-092227_BLD-KX4C57QDN6.diag"), "Google Chrome")
        XCTAssertEqual(ReportScanner.processFromFileName("ExcUserFault_steam_osx-2026-12-05-191210.ips"), "steam_osx")
    }

    func testStabilityOverview() {
        let now = DateComponents(calendar: .current, year: 2026, month: 12, day: 6, hour: 12).date!
        func r(_ kind: ReportKind, _ daysAgo: Double, _ name: String = "App") -> DiagnosticReportFile {
            DiagnosticReportFile(id: UUID().uuidString, url: URL(fileURLWithPath: "/x"), kind: kind, date: now.addingTimeInterval(-daysAgo * 86400), process: name)
        }
        let ok = Stability.overview([r(.crash, 1), r(.cpuResource, 2)], days: 30, now: now)
        XCTAssertEqual(ok.days.count, 30)
        XCTAssertEqual(ok.verdict, .ok)
        XCTAssertEqual(ok.crashes, 1)
        XCTAssertEqual(ok.score, 98)
        XCTAssertEqual(ok.days.last?.counts.crashes, 0)
        XCTAssertEqual(ok.days[28].counts.crashes, 1)

        let many = Stability.overview((0..<6).map { r(.crash, Double($0), $0 < 4 ? "Alpha" : "Beta") }, days: 30, now: now)
        XCTAssertEqual(many.verdict, .warning)
        XCTAssertEqual(many.topApps.first?.name, "Alpha")
        XCTAssertEqual(many.topApps.first?.count, 4)

        let sd = Stability.overview([], days: 30, now: now, shutdowns: [now.addingTimeInterval(-3600)])
        XCTAssertEqual(sd.verdict, .warning)
        XCTAssertEqual(sd.shutdowns, 1)

        let bad = Stability.overview([r(.panic, 3), r(.panic, 40), r(.jetsam, 2), r(.hang, 1)], days: 30, now: now)
        XCTAssertEqual(bad.verdict, .critical)
        XCTAssertEqual(bad.panics, 1, "panic older than 30 days is outside the window")
        XCTAssertEqual(bad.systemEvents, 1)
        XCTAssertEqual(bad.score, 100 - 25 - 2 - 3)
        XCTAssertEqual(bad.otherProblems.count, 2)
        XCTAssertEqual(Stability.score(panics: 5, shutdowns: 0, crashesAndHangs: 0, systemEvents: 0), 0)
    }

    func testShutdownCause() {
        XCTAssertEqual(Stability.shutdownCause("Previous shutdown cause: -128"), -128)
        XCTAssertEqual(Stability.shutdownCause("Previous shutdown cause: 5"), 5)
        XCTAssertNil(Stability.shutdownCause("nothing"))
        XCTAssertFalse(Stability.isUnexpected(cause: 5))
        XCTAssertTrue(Stability.isUnexpected(cause: 3))
    }

    func testOtherVolumeVersion() {
        XCTAssertEqual(OtherVolume.version(fromPlist: ["ProductName": "macOS", "ProductVersion": "15.2", "ProductBuildVersion": "24C101"]), "macOS 15.2 (24C101)")
        XCTAssertNil(OtherVolume.version(fromPlist: [:]))
        let sd = AnalysisSource.sysdiagnose(URL(fileURLWithPath: "/tmp/sysdiagnose_x"))
        XCTAssertEqual(sd.reportFolders().first?.lastPathComponent, "crashes_and_spins")
    }

    func testRedaction() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertFalse(ReportScanner.redact("path \(home)/Library/x").contains(home))
    }
}
