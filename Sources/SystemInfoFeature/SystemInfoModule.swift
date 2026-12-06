import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/system-info.md
public enum SystemInfoModule {
    public static let id = "system-info"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .systemInfo, group: .overview, order: 1, symbol: "desktopcomputer",
                           title: { L.s("core.page.system-info", "System Information") },
                           keywords: { [L.s("sysinfo.kw.hardware", "hardware"), L.s("sysinfo.kw.serial", "serial number"), L.s("sysinfo.kw.specs", "specifications"),
                                        L.s("sysinfo.kw.report", "report"), "PDF", "HTML", "ZIP", L.s("sysinfo.diagPackage", "Diagnostic package")] }) { SystemInfoPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "diagnostic-package", title: { L.s("sysinfo.window.diagnostic-package", "Generate Diagnostic Package") },
                             defaultSize: CGSize(width: 620, height: 640)) { value in DiagnosticPackageWindow(value: value) },
        ]
        m.reportSections = { ReportSections.hardware(await InventoryStore.shared.inventoryForReport()) }
        m.diagnostics = SystemInfoDiagnostics.all
        m.healthChecks = [macOSSupportCheck]
        m.onLaunch = {
            // Warm the inventory in the background so the page and reports are instant later.
            Task.detached(priority: .utility) { await InventoryStore.shared.load() }
        }
        return m
    }()

    /// "macOS version supported" (informational; bundled table, no network).
    static let macOSSupportCheck = HealthCheckDefinition(id: "system-info.macos-supported", group: .system, order: 10,
                                                         title: { L.s("sysinfo.health.title", "macOS version supported") }, timeout: 5) {
        macOSSupportResult(version: Sysctl.string("kern.osproductversion"))
    }

    /// Pure: health-check result for a macOS version string.
    static func macOSSupportResult(version: String?) -> HealthCheckResult {
        let title = L.s("sysinfo.health.title", "macOS version supported")
        let id = "system-info.macos-supported"
        guard let v = version, let major = Int(v.split(separator: ".").first ?? "") else {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .notTested,
                                     summary: L.s("sysinfo.health.unknown", "The macOS version could not be read."))
        }
        switch MacOSSupport.status(major: major) {
        case .current:
            return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                     summary: L.s("sysinfo.health.current", "macOS {0} is the current version.", v))
        case .newer:
            return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                     summary: L.s("sysinfo.health.newer", "macOS {0} is newer than this version of Mac Checkup knows; it is supported.", v))
        case .supported:
            return HealthCheckResult(id: id, group: .system, title: title, severity: .info,
                                     summary: L.s("sysinfo.health.supported", "macOS {0} still receives security updates, but a newer version exists.", v),
                                     advice: L.s("sysinfo.health.supportedAdvice", "Upgrading keeps you on the version that gets every fix first."),
                                     actionTitle: L.s("sysinfo.attn.softwareUpdate", "Software Update"), action: .url(SettingsPane.softwareUpdate))
        case .unsupported:
            return HealthCheckResult(id: id, group: .system, title: title, severity: .warning,
                                     summary: L.s("sysinfo.health.unsupported", "macOS {0} no longer receives security updates.", v),
                                     advice: L.s("sysinfo.os.unsupported", "This macOS version no longer receives security updates. Upgrade macOS, or if this Mac cannot run a newer version, plan a replacement."),
                                     actionTitle: L.s("sysinfo.attn.softwareUpdate", "Software Update"), action: .url(SettingsPane.softwareUpdate))
        }
    }
}
