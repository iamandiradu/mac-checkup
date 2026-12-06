import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/shell-settings.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum ShellModule {
    public static let id = "shell-settings"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .settings, group: .pinned, order: 0, symbol: "gearshape",
                           title: { L.s("core.page.settings", "Settings") }) { SettingsPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "about", title: { L.s("shell.window.about", "About Mac Checkup") }) { value in AboutWindow(value: value) },
            WindowDescriptor(id: "features", title: { L.s("shell.window.features", "What Mac Checkup can do") }) { value in FeaturesWindow(value: value) },
            WindowDescriptor(id: "licenses", title: { L.s("shell.window.licenses", "Licenses") }) { value in LicensesWindow(value: value) },
            WindowDescriptor(id: "developer", title: { L.s("shell.window.developer", "Developer panel") }) { value in DeveloperPanelWindow(value: value) },
        ]
        m.toolbar = [
            ToolbarEntry(id: "screenshot", order: 20) { ScreenshotToolbarButton() },
            ToolbarEntry(id: "notifications", order: 30) { NotificationsToolbarButton() },
        ]
        return m
    }()
}

/// Entry view of the "settings" page.
public struct SettingsPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.settings", "Settings"), schema: "docs/schemas/shell-settings.md")
    }
}

/// Auxiliary window "about".
public struct AboutWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("shell.window.about", "About Mac Checkup"), schema: "docs/schemas/shell-settings.md")
    }
}

/// Auxiliary window "features".
public struct FeaturesWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("shell.window.features", "What Mac Checkup can do"), schema: "docs/schemas/shell-settings.md")
    }
}

/// Auxiliary window "licenses".
public struct LicensesWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("shell.window.licenses", "Licenses"), schema: "docs/schemas/shell-settings.md")
    }
}

/// Auxiliary window "developer".
public struct DeveloperPanelWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("shell.window.developer", "Developer panel"), schema: "docs/schemas/shell-settings.md")
    }
}

/// Toolbar item "screenshot".
public struct ScreenshotToolbarButton: View {
    public init() {}
    public var body: some View {
        Button { } label: { Image(systemName: "camera") }
            .help(L.s("shell.toolbar.screenshot", "Screenshot"))
    }
}

/// Toolbar item "notifications".
public struct NotificationsToolbarButton: View {
    public init() {}
    public var body: some View {
        Button { } label: { Image(systemName: "bell") }
            .help(L.s("shell.toolbar.notifications", "Notifications"))
    }
}
