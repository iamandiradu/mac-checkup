import XCTest
import AppKit
import CheckupCore
@testable import SoftwareFeature

/// The login-item scripts once wrapped an already-quoted string in a second pair of quotes
/// (`delete login item ""Steam""`), which osascript rejects with error -2740.
final class AppleScriptSourceTests: XCTestCase {
    func testDeleteScriptQuotesNameOnce() {
        XCTAssertEqual(LoginItemActions.deleteScript(name: "Steam"),
                       "tell application \"System Events\" to delete login item \"Steam\"")
    }

    func testAddScriptQuotesPathOnce() {
        XCTAssertEqual(LoginItemActions.addScript(path: "/Applications/Steam.app", hidden: true),
                       "tell application \"System Events\" to make login item at end with properties {path:\"/Applications/Steam.app\", hidden:true}")
    }

    /// Compiles (does not run) the scripts, including names with quotes and backslashes.
    func testScriptsCompile() {
        let names = ["Steam", "Say \"Hi\"", "Back\\slash", "Ünïcödé app"]
        for n in names {
            for source in [LoginItemActions.deleteScript(name: n),
                           LoginItemActions.addScript(path: "/Applications/\(n).app", hidden: false)] {
                var err: NSDictionary?
                let ok = NSAppleScript(source: source)?.compileAndReturnError(&err) ?? false
                XCTAssertTrue(ok, "Does not compile: \(source) – \(String(describing: err))")
            }
        }
    }
}
