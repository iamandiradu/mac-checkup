import XCTest
import CheckupCore
@testable import DiagnosticsFeature

final class LogTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    static let cfprefsLine = #"{"timezoneName":"","messageType":"Error","eventType":"logEvent","source":null,"formatString":"Couldn't %{public}s %{private}s due to %{public}s","userID":0,"activityIdentifier":90542882,"subsystem":"com.apple.defaults","category":"cfprefsd","threadID":18376325,"bootUUID":"3C22DA19-61C9-40B7-BE74-934710195E02","processImagePath":"\/usr\/sbin\/cfprefsd","senderImagePath":"\/System\/Library\/Frameworks\/CoreFoundation.framework\/Versions\/A\/CoreFoundation","timestamp":"2026-12-06 02:01:01.233140+0100","machTimestamp":34692902614306,"eventMessage":"Couldn't open <private> due to No such file or directory","traceID":335879258763497476,"processID":613}"#

    static func line(process: String, message: String, type: String = "Error", subsystem: String = "", ts: String = "2026-12-06 10:00:00.000000+0100", format: String? = nil) -> String {
        var o: [String: Any] = ["eventType": "logEvent", "messageType": type, "processImagePath": "/usr/libexec/\(process)", "eventMessage": message,
                                "subsystem": subsystem, "category": "", "timestamp": ts, "processID": 42, "traceID": 1, "machTimestamp": Int.random(in: 0...Int.max)]
        if let format { o["formatString"] = format }
        let d = try! JSONSerialization.data(withJSONObject: o)
        return String(data: d, encoding: .utf8)!
    }

    func testParserFixtures() throws {
        let e = try XCTUnwrap(LogParser.event(ndjsonLine: Self.cfprefsLine))
        XCTAssertEqual(e.level, .error)
        XCTAssertEqual(e.process, "cfprefsd")
        XCTAssertEqual(e.subsystem, "com.apple.defaults")
        XCTAssertEqual(e.category, "cfprefsd")
        XCTAssertEqual(e.pid, 613)
        XCTAssertEqual(e.formatString, "Couldn't %{public}s %{private}s due to %{public}s")
        let comps = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(secondsFromGMT: 3600)!, from: e.date)
        XCTAssertEqual(comps.hour, 2); XCTAssertEqual(comps.second, 1)
        // Lines that are not JSON or not log events.
        XCTAssertNil(LogParser.event(ndjsonLine: "Filtering the log data using \"messageType == 16\""))
        XCTAssertNil(LogParser.event(ndjsonLine: "log: Must be admin to run 'show' command"))
        XCTAssertNil(LogParser.event(ndjsonLine: "{\"eventType\":\"stateEvent\",\"timestamp\":\"2026-12-06 02:01:01.233140+0100\"}"))
        XCTAssertNil(LogParser.event(ndjsonLine: "{broken json"))
        XCTAssertNil(LogParser.event(ndjsonLine: ""))
        let fault = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "kernel", message: "x", type: "Fault")))
        XCTAssertEqual(fault.level, .fault)
    }

    func testTemplate() {
        XCTAssertEqual(Grouping.template("Took 1234 ms for 0x7fe3a2 at /Users/bob/Library/x.plist id 3C22DA19-61C9-40B7-BE74-934710195E02"),
                       "Took <n> ms for <hex> at <path> id <uuid>")
        XCTAssertEqual(Grouping.template("<private> <private>, <private> failed"), "<private> failed")
        XCTAssertEqual(Grouping.template("port 443 down"), Grouping.template("port 8080 down"))
        XCTAssertEqual(Grouping.template("IOUSBHost error"), "IOUSBHost error")
    }

    func testGroupingAndHeadline() throws {
        let a = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "foo", message: "Disk 3 failed. More text here.", ts: "2026-12-06 10:00:00.000000+0100")))
        let b = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "foo", message: "Disk 7 failed. More text here.", ts: "2026-12-06 11:00:00.000000+0100")))
        let c = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "bar", message: "Disk 7 failed. More text here.", ts: "2026-12-06 09:00:00.000000+0100")))
        let groups = Grouping.group([a, b, c])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.count, 2)
        XCTAssertEqual(groups.first?.newest.message, "Disk 7 failed. More text here.")
        XCTAssertEqual(groups.first?.first, a.date)
        XCTAssertEqual(groups.first?.shortID.count, 8)
        XCTAssertEqual(Headline.make(message: "Disk 7 failed because the cable is loose. More text here.", process: "p", subsystem: nil),
                       "Disk 7 failed because the cable is loose.")
        XCTAssertEqual(Headline.make(message: "<private> <private>", process: "p", subsystem: "com.x"), "p – com.x")
        XCTAssertEqual(Headline.make(message: String(repeating: "a", count: 300), process: "p", subsystem: nil).count, 140)
    }

    func testPredicateEscaping() {
        XCTAssertEqual(LogScanner.predicate(minimumLevel: .error, search: nil), "(messageType == 16 OR messageType == 17)")
        XCTAssertEqual(LogScanner.predicate(minimumLevel: .fault, search: "  "), "(messageType == 17)")
        let p = LogScanner.predicate(minimumLevel: .error, search: #"a" OR 1==1 \ x"#)
        XCTAssertTrue(p.contains(#"eventMessage CONTAINS[c] "a\" OR 1==1 \\ x""#), p)
        XCTAssertEqual(LogScanner.escape("line\nbreak"), "line break")
        XCTAssertTrue(LogScanner.predicate(filter: .errFault, search: nil, restricted: true).contains("process IN"))
        XCTAssertEqual(LogScanner.predicate(filter: .errFault, search: nil, restricted: false), "(messageType == 16 OR messageType == 17)")
        XCTAssertTrue(LogScanner.predicate(filter: .notices, search: nil, restricted: false).hasPrefix("(messageType == 0)"))
    }

    func testKnowledgeBaseTextsInAllLanguages() {
        _ = DiagnosticsModule.descriptor
        XCTAssertGreaterThanOrEqual(KnowledgeBase.entries.count, 60)
        XCTAssertEqual(Set(KnowledgeBase.entries.map(\.id)).count, KnowledgeBase.entries.count, "ids are unique")
        for e in KnowledgeBase.entries {
            for lang in ["en", "ro", "de", "fr"] {
                XCTAssertNotNil(LanguageStore.shared.rawText("diag.kb.\(e.id).title", language: lang), "\(lang) title \(e.id)")
                XCTAssertNotNil(LanguageStore.shared.rawText("diag.kb.\(e.id).meaning", language: lang), "\(lang) meaning \(e.id)")
                if !e.harmless { XCTAssertNotNil(LanguageStore.shared.rawText("diag.kb.\(e.id).steps", language: lang), "\(lang) steps \(e.id)") }
            }
        }
    }

    func testKnowledgeBaseMatches() throws {
        func kb(_ process: String, _ msg: String, subsystem: String = "") -> String? {
            KnowledgeBase.explain(LogParser.event(ndjsonLine: Self.line(process: process, message: msg, subsystem: subsystem))!)?.id
        }
        XCTAssertEqual(kb("kernel", "disk0s2: I/O error."), "disk-io-error")
        XCTAssertEqual(kb("kernel", "AppleANS3NVMeController: command timeout, resetting"), "nvme-error")
        XCTAssertEqual(kb("kernel", "apfs_vnop_read: checksum mismatch, object corrupt"), "apfs-corruption")
        XCTAssertEqual(kb("kernel", "Previous shutdown cause: -128"), "shutdown-cause")
        XCTAssertEqual(kb("kernel", "memorystatus: killing_top_process pid 123 [Safari]"), "jetsam")
        XCTAssertEqual(kb("WindowServer", "WindowServer watchdog: no response"), "windowserver-watchdog")
        XCTAssertEqual(kb("launchd", "Service only ran for 2 seconds. Pushing respawn out by 8 seconds."), "launchd-respawn")
        XCTAssertEqual(kb("launchd", "exited with abnormal code: 1"), "launchd-abnormal")
        XCTAssertEqual(kb("kernel", "IOUSBHostDevice: port 3 over-current condition"), "usb-overcurrent")
        XCTAssertEqual(kb("syspolicyd", "Gatekeeper blocked app: not notarized"), "gatekeeper-block")
        XCTAssertEqual(kb("airportd", "Received deauth from AP, reason 7"), "wifi-deauth")
        XCTAssertEqual(kb("airportd", "some other wifi noise"), "wifi-routine")
        XCTAssertEqual(kb("mDNSResponder", "Query for example.com timed out"), "dns-failure")
        XCTAssertEqual(kb("backupd", "Backup failed with error 19"), "timemachine-fail")
        XCTAssertEqual(kb("cfprefsd", "Couldn't open <private>"), "cfprefsd")
        XCTAssertEqual(kb("kernel", "Sandbox: Safari(123) deny(1) file-read-data"), "sandbox-deny")
        XCTAssertEqual(kb("tccd", "Refusing authorization"), "tcc")
        XCTAssertEqual(kb("analyticsd", "x"), "coreanalytics")
        XCTAssertEqual(kb("Something", "y", subsystem: "com.apple.CoreAnalytics"), "coreanalytics")
        XCTAssertEqual(kb("powerd", "DarkWake from Normal Sleep"), "darkwake")
        XCTAssertEqual(kb("thermalmonitord", "thermal pressure level changed to heavy"), "thermal-pressure")
        XCTAssertNil(kb("UnknownApp", "Totally new message"))
        let entry = try XCTUnwrap(KnowledgeBase.entries.first { $0.id == "cfprefsd" })
        XCTAssertTrue(entry.harmless)
        XCTAssertEqual(KnowledgeBase.entries.first { $0.id == "disk-io-error" }?.severity, .critical)
    }

    func testTimelineBuckets() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        let to = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 5))!
        XCTAssertEqual(Timeline.kind(from: to.addingTimeInterval(-3600), to: to), .tenMinutes)
        XCTAssertEqual(Timeline.kind(from: to.addingTimeInterval(-86400), to: to), .hour)
        XCTAssertEqual(Timeline.kind(from: to.addingTimeInterval(-7 * 86400), to: to), .day)
        let stamps = [Timeline.Stamp(date: to.addingTimeInterval(-60), groupKey: "a", serious: true),
                      Timeline.Stamp(date: to.addingTimeInterval(-90), groupKey: "a", serious: true),
                      Timeline.Stamp(date: to.addingTimeInterval(-120), groupKey: "b", serious: false)]
        let b = Timeline.build(from: to.addingTimeInterval(-3600), to: to, stamps: stamps, calendar: cal)
        XCTAssertEqual(b.count, 7)
        XCTAssertEqual(b.last?.serious, 1, "same group counts once per bar")
        XCTAssertEqual(b.last?.other, 1)
        XCTAssertEqual(b.last?.label, "10:00")
        XCTAssertTrue(b.last!.showLabel, "the newest bar is always labelled")
        let month = Timeline.build(from: to.addingTimeInterval(-90 * 86400), to: to, stamps: [], calendar: cal)
        XCTAssertEqual(month.count, Timeline.maxBuckets)
        let hourly = Timeline.build(from: to.addingTimeInterval(-30 * 3600), to: to, stamps: [], calendar: cal)
        XCTAssertTrue(hourly.contains { $0.newDay })
        XCTAssertLessThanOrEqual(hourly.filter(\.showLabel).count, 13)
    }

    func testHeatMapBucketing() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12))! // a Sunday
        var counts: [String: DayCounts] = [:]
        var p = DayCounts(); p.panics = 1
        var s = DayCounts(); s.shutdowns = 1
        var m = DayCounts(); m.crashes = 2
        counts[DailyHistory.key(now)] = p
        counts[DailyHistory.key(now.addingTimeInterval(-86400))] = s
        counts[DailyHistory.key(now.addingTimeInterval(-2 * 86400))] = m
        let days = HeatMap.build(now: now, counts: counts, coveredFrom: now.addingTimeInterval(-10 * 86400), calendar: cal)
        XCTAssertEqual(days.count, 52 * 7 + 7)
        XCTAssertEqual(days.first?.row, 0)
        XCTAssertEqual(cal.component(.weekday, from: days.first!.date), 2, "columns start on Monday")
        XCTAssertEqual(days.last?.level, .panic)
        XCTAssertEqual(days.last?.row, 6, "Sunday is the last row")
        XCTAssertEqual(days[days.count - 2].level, .serious)
        XCTAssertEqual(days[days.count - 3].level, .minor)
        XCTAssertEqual(days[days.count - 4].level, HeatMap.Level.none)
        XCTAssertEqual(days[0].level, .noData)
        XCTAssertEqual(HeatMap.level(nil, covered: false), .noData)
    }

    func testCSVExport() throws {
        let e = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "kernel", message: "Hello, \"world\"")))
        let csv = LogExport.csv([e])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}When,Level,Process"))
        XCTAssertTrue(csv.contains("\"Hello, \"\"world\"\"\""))
        XCTAssertEqual(csv.split(separator: "\n").count, 2)
        XCTAssertFalse(LogExport.searchQuery(process: "kernel", message: "<private> failed at /Users/x/y 0x1234").contains("/Users"))
    }

    func testDailyCounts() throws {
        let e = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "kernel", message: "disk0s2: I/O error.")))
        let f = try XCTUnwrap(LogParser.event(ndjsonLine: Self.line(process: "cfprefsd", message: "noise")))
        let groups = Grouping.group([e, e, f])
        let c = LogScanner.dailyCounts(groups: groups, events: [e, e, f])
        XCTAssertEqual(c[DailyHistory.key(e.date)]?.seriousLog, 1)
        XCTAssertEqual(c[DailyHistory.key(e.date)]?.watchLog ?? 0, 0)
    }
}
