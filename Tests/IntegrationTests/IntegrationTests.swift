import XCTest
import CheckupCore
import DashboardFeature
import SystemInfoFeature
import ThermalFeature
import BenchmarkMemoryFeature
import StorageFeature
import PowerFeature
import NetworkFeature
import SoftwareFeature
import DiagnosticsFeature
import ShellFeature

/// Cross-module checks: the same descriptor list the app registers (Sources/MacCheckup/AllModules.swift).
final class IntegrationTests: XCTestCase {
    private let modules: [ModuleDescriptor] = [
        DashboardModule.descriptor, SystemInfoModule.descriptor, ThermalModule.descriptor,
        BenchmarkMemoryModule.descriptor, StorageModule.descriptor, PowerModule.descriptor,
        NetworkModule.descriptor, SoftwareModule.descriptor, DiagnosticsModule.descriptor, ShellModule.descriptor,
    ]

    func testEverySidebarPageIsProvidedExactlyOnce() {
        let ids = modules.flatMap(\.pages).map(\.id)
        for page in PageID.allCases {
            XCTAssertEqual(ids.filter { $0 == page }.count, 1, "page \(page.rawValue)")
        }
        XCTAssertEqual(ids.count, PageID.allCases.count)
    }

    func testIdsAreUnique() {
        let moduleIDs = modules.map(\.id)
        XCTAssertEqual(Set(moduleIDs).count, moduleIDs.count)
        let windows = modules.flatMap(\.windows).map(\.id)
        XCTAssertEqual(Set(windows).count, windows.count, "duplicate window ids: \(windows)")
        let checks = modules.flatMap(\.healthChecks).map(\.id)
        XCTAssertEqual(Set(checks).count, checks.count, "duplicate health check ids")
        let diag = modules.flatMap(\.diagnostics).map(\.id)
        XCTAssertEqual(Set(diag).count, diag.count, "duplicate diagnostic contribution ids")
        let toolbar = modules.flatMap(\.toolbar).map(\.id)
        XCTAssertEqual(Set(toolbar).count, toolbar.count)
    }

    func testFeatureModulesFeedHealthCheckReportAndPackage() {
        for m in modules where m.id != ShellModule.descriptor.id {
            XCTAssertFalse(m.healthChecks.isEmpty, "\(m.id) has no health checks")
            XCTAssertNotNil(m.reportSections, "\(m.id) has no report sections")
            XCTAssertFalse(m.diagnostics.isEmpty, "\(m.id) adds nothing to the diagnostic package")
        }
    }

    func testHelperDispatchRejectsUnknownModule() {
        XCTAssertEqual(PrivilegedHelper.dispatch(("no-such-module", []), modules: modules), 64)
    }

    func testAllFourLanguagesHaveEveryEnglishKey() {
        _ = modules // descriptors register their language bundles
        let store = LanguageStore.shared
        let en = store.keys(for: "en").filter { !$0.hasPrefix("_") }
        XCTAssertGreaterThan(en.count, 1000)
        for code in ["ro", "de", "fr"] {
            let missing = en.subtracting(store.keys(for: code))
            XCTAssertTrue(missing.isEmpty, "\(code) misses \(missing.count) keys, e.g. \(missing.sorted().prefix(10))")
        }
    }

    @MainActor
    func testLanguageSwitchChangesPageTitles() {
        let pages = modules.flatMap(\.pages)
        let store = LanguageStore.shared
        let before = store.current
        defer { store.setLanguage(before) }
        store.setLanguage("en")
        let english = pages.map { $0.title() }
        for code in ["ro", "de", "fr"] {
            store.setLanguage(code)
            let titles = pages.map { $0.title() }
            let changed = zip(english, titles).filter { $0 != $1 }.count
            XCTAssertGreaterThan(changed, pages.count / 2, "\(code): only \(changed) of \(pages.count) page titles translated")
        }
    }
}
