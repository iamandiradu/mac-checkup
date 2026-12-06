import XCTest
import CheckupCore
@testable import PowerFeature

final class PowerModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = PowerModule.descriptor
        XCTAssertEqual(d.id, "power")
        XCTAssertEqual(d.pages.count, 1)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: PowerModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
