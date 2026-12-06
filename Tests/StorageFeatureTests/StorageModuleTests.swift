import XCTest
import CheckupCore
@testable import StorageFeature

final class StorageModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = StorageModule.descriptor
        XCTAssertEqual(d.id, "storage")
        XCTAssertEqual(d.pages.count, 1)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: StorageModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
