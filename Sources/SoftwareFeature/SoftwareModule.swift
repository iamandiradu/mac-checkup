import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/software.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum SoftwareModule {
    public static let id = "software"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .applications, group: .system, order: 0, symbol: "square.grid.2x2",
                           title: { L.s("core.page.applications", "Applications") }) { ApplicationsPage() },
            PageDescriptor(id: .backgroundItems, group: .system, order: 1, symbol: "gearshape.2",
                           title: { L.s("core.page.background-items", "BackgroundItems") }) { BackgroundItemsPage() },
            PageDescriptor(id: .processes, group: .system, order: 2, symbol: "list.bullet.rectangle",
                           title: { L.s("core.page.processes", "Processes") }) { ProcessesPage() },
            PageDescriptor(id: .loginItems, group: .system, order: 3, symbol: "power",
                           title: { L.s("core.page.login-items", "LoginItems") }) { LoginItemsPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "process-analyzer", title: { L.s("soft.window.process-analyzer", "Process Analyzer") }) { value in ProcessAnalyzerWindow(value: value) },
            WindowDescriptor(id: "pinned-process", title: { L.s("soft.window.pinned-process", "Pinned process") }) { value in PinnedProcessWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "applications" page.
public struct ApplicationsPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.applications", "Applications"), schema: "docs/schemas/software.md")
    }
}

/// Entry view of the "background-items" page.
public struct BackgroundItemsPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.background-items", "BackgroundItems"), schema: "docs/schemas/software.md")
    }
}

/// Entry view of the "processes" page.
public struct ProcessesPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.processes", "Processes"), schema: "docs/schemas/software.md")
    }
}

/// Entry view of the "login-items" page.
public struct LoginItemsPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.login-items", "LoginItems"), schema: "docs/schemas/software.md")
    }
}

/// Auxiliary window "process-analyzer".
public struct ProcessAnalyzerWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("soft.window.process-analyzer", "Process Analyzer"), schema: "docs/schemas/software.md")
    }
}

/// Auxiliary window "pinned-process".
public struct PinnedProcessWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("soft.window.pinned-process", "Pinned process"), schema: "docs/schemas/software.md")
    }
}
