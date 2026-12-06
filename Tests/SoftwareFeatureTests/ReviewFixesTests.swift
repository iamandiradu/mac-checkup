import XCTest
import CheckupCore
@testable import SoftwareFeature

/// Fixes from the module review: backup name collisions, XPC noise in recent problems, boot merge tolerance,
/// read-back after quick switches.
final class ReviewFixesTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testSystemLeftoverBackupNamesNeverCollide() {
        let paths = ["/Library/LaunchAgents/com.v.app.plist", "/Library/LaunchDaemons/com.v.app.plist",
                     "/Library/Application Support/com.v.app"]
        let names = paths.enumerated().map { Uninstaller.backupName(for: $0.element, index: $0.offset) }
        XCTAssertEqual(Set(names).count, paths.count)
        XCTAssertEqual(names[1], "1-LaunchDaemons-com.v.app.plist")
        XCTAssertEqual(names[2], "2-Application_Support-com.v.app")
        let script = Uninstaller.adminScript(system: paths, backup: "/b", receipts: [])
        XCTAssertTrue(script.contains("'/b/0-LaunchAgents-com.v.app.plist'"))
        XCTAssertTrue(script.contains("'/b/1-LaunchDaemons-com.v.app.plist'"))
        XCTAssertTrue(script.contains("'-n'"), "mv never overwrites inside the backup")
    }

    func testPerProcessXPCExitsAreNotIncidents() {
        // Captured on macOS 27.2 (`log show --style ndjson`, trimmed to the fields the parser reads).
        let nd = """
        {"subsystem":"pid/77344/com.apple.WebKit.GPU.72BF200B-3876-438B-92AA-278C01DEB503 [77346]","timestamp":"2026-12-06 02:54:11.468370+0100","eventMessage":"exited due to exit(1), ran for 16087ms"}
        {"subsystem":"system/com.apple.taskgated-helper [84312]","timestamp":"2026-12-06 02:54:11.468370+0100","eventMessage":"exited due to exit(0), ran for 13598ms"}
        {"subsystem":"gui/502/com.vendor.agent [900]","timestamp":"2026-12-06 03:00:00.000000+0100","eventMessage":"exited due to exit(78), ran for 12ms"}
        {"subsystem":"gui/502/com.apple.x [901]","timestamp":"2026-12-06 03:00:01.000000+0100","eventMessage":"exited due to SIGKILL | sent by mds[123], ran for 40ms"}
        """
        let r = ServiceIncidents.parse(nd)
        XCTAssertEqual(r.map(\.label), ["com.vendor.agent"])
        XCTAssertEqual(r.first?.kind, .crashed)
    }

    func testBootMergeToleratesClockDifference() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let log = BootRecord(bootTime: t, loginWindowSeconds: 30, source: "log")
        let measured = BootRecord(bootTime: t.addingTimeInterval(4.6), desktopSeconds: 8, loginItems: 3, source: "measured")
        let merged = BootHistory.merge([log], [measured])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].source, "measured")
        XCTAssertEqual(merged[0].total, 38)
        // Re-merging the same log record does not duplicate it.
        XCTAssertEqual(BootHistory.merge(merged, [log]).count, 1)
        // Boots ten minutes apart stay separate.
        let other = BootRecord(bootTime: t.addingTimeInterval(600), loginWindowSeconds: 20, source: "log")
        XCTAssertEqual(BootHistory.merge(merged, [other]).count, 2)
    }
}

/// Runner whose read-back commands report a fixed output.
final class ReadBackRunner: SoftCommandRunning, @unchecked Sendable {
    var output: String
    init(output: String) { self.output = output }
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult { CommandResult(stdout: output) }
    func runAdmin(script: String, prompt: String?) async -> CommandResult { CommandResult() }
}

@MainActor
final class QuickSwitchReadBackTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func journal() -> ChangeJournal { ChangeJournal(url: TestSupport.temporaryFile("journal-\(UUID().uuidString).json")) }

    func testSpotlightFailsWhenStateDidNotChange() async {
        let j = journal()
        let r = await SpotlightSwitch.set(false, current: true, runner: ReadBackRunner(output: "/:\n\tIndexing enabled.\n"), journal: j)
        if case .failed = r {} else { XCTFail("expected failure, got \(r)") }
        XCTAssertNil(j.record(forKey: SpotlightSwitch.journalKey), "nothing changed, so nothing to undo")
    }

    func testSpotlightSucceedsWhenReadBackMatches() async {
        let j = journal()
        let r = await SpotlightSwitch.set(false, current: true, runner: ReadBackRunner(output: "/:\n\tIndexing disabled.\n"), journal: j)
        XCTAssertEqual(r, .done)
        XCTAssertEqual(j.record(forKey: SpotlightSwitch.journalKey)?.original["on"]?.boolValue, true)
    }

    func testUpdatesOffFailsWhenCheckingStaysOn() async {
        let j = journal()
        var s = UpdateSettingsState()
        s.scheduleOn = true
        let r = await UpdateControl.turnOff(current: s, includeSecurity: false,
                                            runner: ReadBackRunner(output: "Automatic checking for updates is turned on"), journal: j)
        if case .failed = r {} else { XCTFail("expected failure, got \(r)") }
        XCTAssertNotNil(j.record(forKey: UpdateControl.journalKey), "the script ran, so the saved originals stay for Undo")
    }
}
