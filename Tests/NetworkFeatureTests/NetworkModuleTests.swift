import XCTest
import CheckupCore
@testable import NetworkFeature

final class NetworkModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = NetworkModule.descriptor
        XCTAssertEqual(d.id, "network")
        XCTAssertEqual(d.pages.count, 1)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: NetworkModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
