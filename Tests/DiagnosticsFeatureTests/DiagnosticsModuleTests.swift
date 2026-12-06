import XCTest
import CheckupCore
@testable import DiagnosticsFeature

final class DiagnosticsModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = DiagnosticsModule.descriptor
        XCTAssertEqual(d.id, "diagnostics-tools")
        XCTAssertEqual(d.pages.count, 4)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: DiagnosticsModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
