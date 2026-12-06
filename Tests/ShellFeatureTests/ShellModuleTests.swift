import XCTest
import CheckupCore
@testable import ShellFeature

final class ShellModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = ShellModule.descriptor
        XCTAssertEqual(d.id, "shell-settings")
        XCTAssertEqual(d.pages.count, 1)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: ShellModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
