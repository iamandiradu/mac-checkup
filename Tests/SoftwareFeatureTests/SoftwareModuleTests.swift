import XCTest
import CheckupCore
@testable import SoftwareFeature

final class SoftwareModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = SoftwareModule.descriptor
        XCTAssertEqual(d.id, "software")
        XCTAssertEqual(d.pages.count, 4)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: SoftwareModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
