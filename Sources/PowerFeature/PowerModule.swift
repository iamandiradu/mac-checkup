import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/power.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum PowerModule {
    public static let id = "power"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .power, group: .hardware, order: 2, symbol: "bolt.fill",
                           title: { L.s("core.page.power", "Power") }) { PowerPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "power-history", title: { L.s("power.window.power-history", "Power History") }) { value in PowerHistoryWindow(value: value) },
            WindowDescriptor(id: "power-check", title: { L.s("power.window.power-check", "Power check") }) { value in PowerCheckWindow(value: value) },
            WindowDescriptor(id: "battery-history", title: { L.s("power.window.battery-history", "Battery history") }) { value in BatteryHistoryWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "power" page.
public struct PowerPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.power", "Power"), schema: "docs/schemas/power.md")
    }
}

/// Auxiliary window "power-history".
public struct PowerHistoryWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("power.window.power-history", "Power History"), schema: "docs/schemas/power.md")
    }
}

/// Auxiliary window "power-check".
public struct PowerCheckWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("power.window.power-check", "Power check"), schema: "docs/schemas/power.md")
    }
}

/// Auxiliary window "battery-history".
public struct BatteryHistoryWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("power.window.battery-history", "Battery history"), schema: "docs/schemas/power.md")
    }
}
