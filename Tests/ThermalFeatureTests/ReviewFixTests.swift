import XCTest
import CheckupCore
@testable import ThermalFeature

/// Tests for the review fixes: chart tint mask, fan apply fallback script, safety prompt cooldown.
final class ReviewFixTests: XCTestCase {
    func testChartMaskKeepsOnlyTestSegment() {
        let now = Date(timeIntervalSince1970: 1_000)
        let values: [Double?] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]   // index 9 = now, index 0 = now - 9 s
        let period = DateInterval(start: now.addingTimeInterval(-3), end: now.addingTimeInterval(-1))
        let m = ChartMask.mask(values, periods: [period], now: now)
        XCTAssertEqual(m, [nil, nil, nil, nil, nil, nil, 7, 8, 9, nil])
    }

    func testChartMaskOpenPeriodRunsUntilNow() {
        let now = Date(timeIntervalSince1970: 1_000)
        let values: [Double?] = [1, nil, 3, 4]
        let open = DateInterval(start: now.addingTimeInterval(-2), duration: 0)
        XCTAssertEqual(ChartMask.mask(values, periods: [open], now: now), [nil, nil, 3, 4])
        XCTAssertEqual(ChartMask.mask(values, periods: [], now: now), [nil, nil, nil, nil])
    }

    func testApplyScriptFallsBackToAutomatic() {
        let calls = [["fan", "set", "0", "3000"], ["fan", "set", "1", "3000"]]
        let s = FanController.applyScript(for: calls)
        let auto = PrivilegedHelper.command(module: ThermalModule.id, arguments: ["fan", "auto"])
        XCTAssertTrue(s.hasPrefix("{ " + FanController.script(for: calls) + " ; } || { "))
        XCTAssertTrue(s.hasSuffix(auto + " ; exit 1 ; }"))
    }

    func testApplyScriptRunsInShell() throws {
        // Same shape with harmless commands: a failing write must run the fallback and exit non-zero.
        func run(_ script: String) -> (Int32, String) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", script]
            let pipe = Pipe(); p.standardOutput = pipe
            try? p.run(); p.waitUntilExit()
            return (p.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let failing = run("{ echo ok && false ; } || { echo auto ; exit 1 ; }")
        XCTAssertEqual(failing.0, 1); XCTAssertTrue(failing.1.contains("auto"))
        let passing = run("{ echo ok && echo ok ; } || { echo auto ; exit 1 ; }")
        XCTAssertEqual(passing.0, 0); XCTAssertFalse(passing.1.contains("auto"))
    }

    func testSafetyPromptCooldownAfterCancel() {
        let now = Date()
        XCTAssertTrue(FanController.safetyMayPrompt(declinedAt: nil, now: now))
        XCTAssertFalse(FanController.safetyMayPrompt(declinedAt: now.addingTimeInterval(-5), now: now))
        XCTAssertTrue(FanController.safetyMayPrompt(declinedAt: now.addingTimeInterval(-FanController.safetyRetryInterval), now: now))
    }
}
