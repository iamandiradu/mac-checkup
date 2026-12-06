import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/system-info.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum SystemInfoModule {
    public static let id = "system-info"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .systemInfo, group: .overview, order: 1, symbol: "desktopcomputer",
                           title: { L.s("core.page.system-info", "SystemInfo") }) { SystemInfoPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "diagnostic-package", title: { L.s("sysinfo.window.diagnostic-package", "Generate Diagnostic Package") }) { value in DiagnosticPackageWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "system-info" page.
public struct SystemInfoPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.system-info", "SystemInfo"), schema: "docs/schemas/system-info.md")
    }
}

/// Auxiliary window "diagnostic-package".
public struct DiagnosticPackageWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("sysinfo.window.diagnostic-package", "Generate Diagnostic Package"), schema: "docs/schemas/system-info.md")
    }
}
