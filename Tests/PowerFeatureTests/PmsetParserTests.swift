import XCTest
import CheckupCore
@testable import PowerFeature

final class PmsetParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    // MARK: pmset -g custom

    static let laptopCustom = """
    Battery Power:
     Sleep On Power Button 1
     powermode            0
     standby              1
     hibernatemode        3
     powernap             1
     hibernatefile        /var/vm/sleepimage
     displaysleep         2
     womp                 0
     sleep                1
     lessbright           1
     tcpkeepalive         1
    AC Power:
     Sleep On Power Button 1
     powermode            2
     standby              1
     hibernatemode        3
     powernap             1
     displaysleep         10
     womp                 1
     sleep                0 (sleep prevented by powerd, coreaudiod)
     tcpkeepalive         1
    """

    func testParseCustomLaptopWithPowerMode() {
        let s = Pmset.parseCustom(Self.laptopCustom)
        XCTAssertEqual(Set(s.keys), [.battery, .ac])
        XCTAssertEqual(s[.battery]?["powermode"], "0")
        XCTAssertEqual(s[.battery]?["displaysleep"], "2")
        XCTAssertEqual(s[.battery]?["hibernatefile"], "/var/vm/sleepimage")
        XCTAssertEqual(s[.battery]?["Sleep On Power Button"], "1")
        XCTAssertEqual(s[.ac]?["powermode"], "2")
        XCTAssertEqual(s[.ac]?["sleep"], "0", "parenthesised note is dropped")
        XCTAssertEqual(EnergyMode.read(s[.battery]), .automatic)
        XCTAssertEqual(EnergyMode.read(s[.ac]), .high)
    }

    func testParseCustomDesktopACOnly() {
        let text = """
        AC Power:
         Sleep On Power Button 1
         autorestart          0
         powernap             1
         disksleep            10
         sleep                1
         displaysleep         10
         womp                 1
        """
        let s = Pmset.parseCustom(text)
        XCTAssertEqual(Array(s.keys), [.ac])
        XCTAssertEqual(s[.ac]?["autorestart"], "0")
        XCTAssertNil(EnergyMode.read(s[.ac]), "no mode key on this desktop")
    }

    func testParseCustomOlderLowPowerModeFormat() {
        let text = """
        Battery Power:
         lowpowermode         1
         sleep                1
        AC Power:
         lowpowermode         0
         highpowermode        1
         sleep                10
        UPS Power:
         haltlevel            20
        """
        let s = Pmset.parseCustom(text)
        XCTAssertEqual(EnergyMode.read(s[.battery]), .low)
        XCTAssertEqual(EnergyMode.read(s[.ac]), .high)
        XCTAssertEqual(s[.ups]?["haltlevel"], "20")
        // Older keys are written as lowpowermode / highpowermode, not powermode.
        let ch = EnergyMode.changes(to: .automatic, source: .ac, values: s[.ac])
        XCTAssertEqual(ch, [PmsetChange(source: .ac, key: "lowpowermode", value: "0"), PmsetChange(source: .ac, key: "highpowermode", value: "0")])
        let modern = EnergyMode.changes(to: .low, source: .battery, values: ["powermode": "0"])
        XCTAssertEqual(modern, [PmsetChange(source: .battery, key: "powermode", value: "1")])
    }

    func testParseCurrentAndSplit() {
        let text = """
        System-wide power settings:
        Currently in use:
         standby              1
         sleep                0 (sleep prevented by powerd)
         Sleep On Power Button 1
        """
        let c = Pmset.parseCurrent(text)
        XCTAssertEqual(c["sleep"], "0")
        XCTAssertEqual(c["Sleep On Power Button"], "1")
        XCTAssertNil(Pmset.splitKeyValue("lonely"))
    }

    func testParseCapabilities() {
        let text = """
        Capabilities for Battery Power:
         displaysleep
         lowpowermode
         highpowermode
        Capabilities for AC Power:
         womp
        """
        let caps = Pmset.parseCapabilities(text)
        XCTAssertEqual(caps, ["displaysleep", "lowpowermode", "highpowermode", "womp"])
        XCTAssertTrue(EnergyMode.highSupported(capabilities: caps))
        XCTAssertFalse(EnergyMode.highSupported(capabilities: ["lowpowermode"]))
    }

    // MARK: assertions

    func testParseAssertionReport() {
        let text = """
        Assertion status system-wide:
           BackgroundTask                 0
           PreventUserIdleDisplaySleep    1
           PreventUserIdleSystemSleep     1
        Listed by owning process:
           pid 1266(Google Chrome): [0x001124e700019c42] 01:12:05 NoIdleSleepAssertion named: "Playing audio"
           pid 412(coreaudiod): [0x0000a8b30001a1f0] 00:05:00 PreventUserIdleSystemSleep named: "com.apple.audio.context.preventuseridlesleep"
            Created for PID: 1266.
            Resources: audio-out
           pid 155(powerd): [0x00000001000002c4] 07:41:27 PreventUserIdleDisplaySleep named: "Powerd - Prevent sleep while display is on"
            Timeout will fire in 3600 secs Action=TimeoutActionRelease
        Kernel Assertions: 0x4=USB
           id=500  level=255 0x4=USB mod=01/01/1970, 01:00 description=com.apple.usb.externaldevice.01100000 owner=AppleUSB20XHCIPort
           id=570  level=255 0x100=MAGICWAKE creat=19/11/2026, 08:40 description=en0 owner=IOSkywalkNetworkBSDClient
        Idle sleep preventers: IODisplayWrangler
        """
        let r = Pmset.parseAssertionReport(text)
        XCTAssertEqual(r.systemWide["PreventUserIdleSystemSleep"], 1)
        XCTAssertEqual(r.processes.count, 3)
        let chrome = r.processes[0]
        XCTAssertEqual(chrome.pid, 1266)
        XCTAssertEqual(chrome.process, "Google Chrome")
        XCTAssertEqual(chrome.type, "NoIdleSleepAssertion")
        XCTAssertEqual(chrome.name, "Playing audio")
        XCTAssertEqual(chrome.ageSeconds, 4325)
        XCTAssertEqual(chrome.category, .sleep)
        XCTAssertFalse(chrome.preventsDisplaySleep)
        XCTAssertEqual(r.processes[1].createdForPID, 1266)
        XCTAssertEqual(r.processes[1].resources, "audio-out")
        let powerd = r.processes[2]
        XCTAssertEqual(powerd.timeoutSeconds, 3600)
        XCTAssertTrue(powerd.preventsDisplaySleep)
        XCTAssertTrue(powerd.isRoutineSystem)
        XCTAssertEqual(r.kernel.count, 2)
        XCTAssertEqual(r.kernel[1].type, "MAGICWAKE")
        XCTAssertEqual(r.kernel[1].description, "en0")
        XCTAssertEqual(r.kernel[1].owner, "IOSkywalkNetworkBSDClient")
        XCTAssertEqual(Pmset.parseAssertions(text).count, 3)
        XCTAssertEqual(Pmset.parseHMS("26:00:01"), 93601)
        XCTAssertNil(Pmset.parseHMS("bad"))
    }

    // MARK: pmset -g log

    static let log = """
    2026-11-30 22:20:45 +0100 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active Using Batt (Charge:100%) 901 secs
    2026-11-30 22:35:46 +0100 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to NUB.SPMI0Sw3IRQ nub-spmi0.0x02 rtc/SleepService Using BATT (Charge:100%) 2 secs
    2026-12-02 07:58:58 +0100 Wake                \tDarkWake to FullWake from Deep Idle [CDNVAP] : due to Notification Using AC (Charge:94%)
    2026-12-02 14:02:31 +0100 Wake                \tWake from Deep Idle [CDNVA] : due to smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty Using BATT (Charge:99%) 709 secs
    2026-12-03 09:00:00 +0100 Shutdown Cause      \tShutdown Cause: -128
    2026-12-03 09:01:00 +0100 Shutdown Cause      \tShutdown Cause: 5
    2026-12-03 09:02:00 +0100 Start               \tStart from cold boot
    2026-12-03 09:03:00 +0100 Assertions          \tSummary- [System: PrevIdle DeclUser kDisp] Using AC(Charge: 96)
    garbage line without a date
    """

    func testParseLog() {
        let ev = Pmset.parseLog(Self.log)
        XCTAssertEqual(ev.map(\.kind), [.sleep, .darkWake, .wake, .wake, .unexpectedShutdown, .shutdown, .start])
        XCTAssertEqual(ev[0].detail, "Clamshell Sleep")
        XCTAssertEqual(ev[0].charge, 100)
        XCTAssertEqual(ev[0].onBattery, true)
        XCTAssertEqual(WakeCause.classify(ev[1].detail), .scheduled)
        XCTAssertEqual(WakeCause.classify(ev[2].detail), .notification)
        XCTAssertEqual(ev[2].onBattery, false)
        XCTAssertEqual(ev[2].charge, 94)
        XCTAssertEqual(WakeCause.classify(ev[3].detail), .lid)
        XCTAssertTrue(ev[4].unexpected)
        XCTAssertEqual(ev[4].detail, "cause:-128")
        XCTAssertFalse(ev[5].unexpected)
        XCTAssertEqual(ev[0].date, Date(timeIntervalSince1970: 1_796_073_645))
        // Ids are stable across runs (no seeded hashValue).
        XCTAssertEqual(Pmset.parseLog(Self.log).map(\.id), ev.map(\.id))
        XCTAssertTrue(Pmset.isEventLine(Self.log.components(separatedBy: "\n")[0]))
        XCTAssertFalse(Pmset.isEventLine(Self.log.components(separatedBy: "\n")[7]))
    }

    func testChargeSamplesAndInfo() {
        let samples = Pmset.parseChargeSamples(Self.log)
        XCTAssertEqual(samples.map(\.percent), [100, 100, 94, 99, 96])
        XCTAssertEqual(samples.map(\.onAC), [false, false, true, false, true])
        let (c, b) = Pmset.chargeInfo("Using AC(Charge: 96)")
        XCTAssertEqual(c, 96); XCTAssertEqual(b, false)
        let (c2, b2) = Pmset.chargeInfo("no charge here")
        XCTAssertNil(c2); XCTAssertNil(b2)
    }

    // MARK: batt / ps / sched / stats / nvram

    func testParseBatteryLines() {
        let batt = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=36175971)\t87%; charging; 1:05 remaining present: true
        """
        let b = Pmset.parseBattery(batt)
        XCTAssertEqual(b?.drawingFrom, "AC Power")
        XCTAssertEqual(b?.name, "InternalBattery-0")
        XCTAssertEqual(b?.percent, 87)
        XCTAssertEqual(b?.state, "charging")
        XCTAssertEqual(b?.minutesRemaining, 65)
        XCTAssertEqual(b?.isInternal, true)

        let ups = """
        Now drawing from 'UPS Power'
         -Back-UPS ES 700 (id=1234)\t64%; discharging; 0:21 remaining present: true
        """
        let lines = Pmset.parseBatteryLines(ups)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].name, "Back-UPS ES 700")
        XCTAssertEqual(lines[0].drawingFrom, "UPS Power")
        XCTAssertFalse(lines[0].isInternal)
        XCTAssertEqual(lines[0].minutesRemaining, 21)
    }

    func testParseSchedule() {
        let text = """
        Repeating power events:
          wakepoweron at 8:00AM weekdays only
        Scheduled power events:
         [0]  wake at 12/06/2026 03:27:14 by 'com.apple.alarm.user-invisible-com.apple.acmd.alarm'
         [1]  wake at 12/06/2026 04:48:29 by 'com.example.backup'
        """
        let s = Pmset.parseSchedule(text)
        XCTAssertEqual(s.count, 3)
        XCTAssertTrue(s[0].repeating)
        XCTAssertEqual(s[0].type, "wakepoweron")
        XCTAssertEqual(s[1].index, 0)
        XCTAssertEqual(s[1].type, "wake")
        XCTAssertTrue(s[1].isSystem)
        XCTAssertEqual(s[2].owner, "com.example.backup")
        XCTAssertFalse(s[2].isSystem)
        XCTAssertNotNil(s[2].date)
        let args = PowerJournal.cancelArguments(s[2])
        XCTAssertEqual(args?.prefix(3), ["schedule", "cancel", "wake"])
        XCTAssertEqual(args?.last, "com.example.backup")
        XCTAssertNil(PowerJournal.cancelArguments(s[0]), "repeating events have no date and owner")
    }

    func testParseStatsAndNVRAM() {
        let stats = Pmset.parseStats("Sleep Count:497\nDark Wake Count:2210\nUser Wake Count:180\nnoise")
        XCTAssertEqual(stats["Sleep Count"], 497)
        XCTAssertEqual(stats["Dark Wake Count"], 2210)
        XCTAssertEqual(stats.count, 3)
        let nv = Pmset.parseNVRAM("AutoBoot\t%03\nboot-args\t\n")
        XCTAssertEqual(nv["AutoBoot"], "%03")
    }

    func testPmsetChangeJournalKeyRoundTrip() {
        let c = PmsetChange(source: .battery, key: "powermode", value: "1")
        XCTAssertEqual(c.journalKey, "power.pmset.battery.powermode")
        XCTAssertEqual(c.arguments, ["-b", "powermode", "1"])
        let parsed = PmsetChange.parse(journalKey: c.journalKey)
        XCTAssertEqual(parsed?.source, .battery)
        XCTAssertEqual(parsed?.key, "powermode")
        XCTAssertNil(PmsetChange.parse(journalKey: "power.schedule.wake.1.x"))
        // Keys with spaces survive the round trip.
        XCTAssertEqual(PmsetChange.parse(journalKey: "power.pmset.ac.Sleep On Power Button")?.key, "Sleep On Power Button")
    }

    // MARK: shutdown causes, log show, last

    func testShutdownCause() {
        XCTAssertFalse(ShutdownCause(code: 5).unexpected)
        XCTAssertFalse(ShutdownCause(code: 7).unexpected)
        XCTAssertEqual(ShutdownCause(code: 3).group, .forced)
        XCTAssertEqual(ShutdownCause(code: 0).group, .powerLoss)
        XCTAssertEqual(ShutdownCause(code: -86).group, .thermal)
        XCTAssertEqual(ShutdownCause(code: -60).group, .battery)
        XCTAssertEqual(ShutdownCause(code: -128).group, .hardware)
        XCTAssertTrue(ShutdownCause(code: -128).unexpected)
        XCTAssertTrue(ShutdownCause(code: -86).explanation.contains("-86"))
        XCTAssertEqual(Pmset.shutdownCode(in: "Shutdown Cause: -128"), -128)
        XCTAssertEqual(Pmset.shutdownCode(in: "cause:5"), 5)
        XCTAssertNil(Pmset.shutdownCode(in: "nothing"))
    }

    func testParseShutdownCausesFromLogShow() {
        let text = """
        Timestamp               Ty Process[PID:TID]
        2026-11-19 08:28:52.123 Df kernel[0:0] Previous shutdown cause: 5
        2026-11-20 10:00:01.000 Df kernel[0:0] Previous shutdown cause: -128
        """
        let c = PowerLogParsing.parseShutdownCauses(text)
        XCTAssertEqual(c.map(\.code), [5, -128])
    }

    func testParseLastInfersYear() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 12))!
        let text = """
        radu      console                   Thu Dec 31 08:29 - 10:12  (01:43)
        reboot time                                Thu Dec 31 08:28
        shutdown time                              Wed Dec 30 23:00
        radu      ttys000                   Thu Dec 31 09:00   still logged in

        wtmp begins Mon Nov  2 10:00
        """
        let ev = PowerLogParsing.parseLast(text, now: now, calendar: cal)
        XCTAssertEqual(ev.map(\.kind), [.login, .logout, .start, .shutdown])
        XCTAssertEqual(ev[0].detail, "radu")
        let year = Calendar.current.component(.year, from: ev[2].date)
        XCTAssertEqual(year, 2026, "December entries seen in January belong to the previous year")
        XCTAssertEqual(ev[1].date.timeIntervalSince(ev[0].date), 103 * 60)
    }
}
