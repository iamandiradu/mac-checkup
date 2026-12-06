import XCTest
import CheckupCore
@testable import BenchmarkMemoryFeature

final class BenchmarkMemoryModuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testDescriptorIsWired() {
        let d = BenchmarkMemoryModule.descriptor
        XCTAssertEqual(d.id, "benchmark-memory")
        XCTAssertEqual(d.pages.count, 2)
    }

    /// Every English key must exist in ro/de/fr with the same placeholders.
    func testLanguageAudit() {
        let issues = LanguageAudit.audit(bundle: BenchmarkMemoryModule.resourceBundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
    }
}
