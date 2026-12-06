import XCTest
import CheckupCore
@testable import DashboardFeature

final class DashboardModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = DashboardModule.descriptor
        XCTAssertEqual(d.id, "dashboard-health")
        XCTAssertEqual(d.pages.count, 1)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: DashboardModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
