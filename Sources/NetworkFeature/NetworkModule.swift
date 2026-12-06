import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/network.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum NetworkModule {
    public static let id = "network"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .network, group: .hardware, order: 3, symbol: "network",
                           title: { L.s("core.page.network", "Network") }) { NetworkPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "network-app-detail", title: { L.s("net.window.network-app-detail", "App network detail") }) { value in NetworkAppDetailWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "network" page.
public struct NetworkPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.network", "Network"), schema: "docs/schemas/network.md")
    }
}

/// Auxiliary window "network-app-detail".
public struct NetworkAppDetailWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("net.window.network-app-detail", "App network detail"), schema: "docs/schemas/network.md")
    }
}
