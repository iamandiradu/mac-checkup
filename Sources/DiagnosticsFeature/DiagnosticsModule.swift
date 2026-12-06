import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/diagnostics-tools.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum DiagnosticsModule {
    public static let id = "diagnostics-tools"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .tools, group: .system, order: 4, symbol: "wrench.and.screwdriver",
                           title: { L.s("core.page.tools", "Tools") }) { ToolsPage() },
            PageDescriptor(id: .log, group: .diagnostics, order: 0, symbol: "doc.text.magnifyingglass",
                           title: { L.s("core.page.log", "Log") }) { LogPage() },
            PageDescriptor(id: .crashes, group: .diagnostics, order: 1, symbol: "exclamationmark.triangle",
                           title: { L.s("core.page.crashes", "Crashes") }) { CrashesPage() },
            PageDescriptor(id: .extensions, group: .diagnostics, order: 2, symbol: "puzzlepiece.extension",
                           title: { L.s("core.page.extensions", "Extensions") }) { ExtensionsPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "crash-detail", title: { L.s("diag.window.crash-detail", "Crash details") }) { value in CrashDetailWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "tools" page.
public struct ToolsPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.tools", "Tools"), schema: "docs/schemas/diagnostics-tools.md")
    }
}

/// Entry view of the "log" page.
public struct LogPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.log", "Log"), schema: "docs/schemas/diagnostics-tools.md")
    }
}

/// Entry view of the "crashes" page.
public struct CrashesPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.crashes", "Crashes"), schema: "docs/schemas/diagnostics-tools.md")
    }
}

/// Entry view of the "extensions" page.
public struct ExtensionsPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.extensions", "Extensions"), schema: "docs/schemas/diagnostics-tools.md")
    }
}

/// Auxiliary window "crash-detail".
public struct CrashDetailWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("diag.window.crash-detail", "Crash details"), schema: "docs/schemas/diagnostics-tools.md")
    }
}
