import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/thermal-stress.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum ThermalModule {
    public static let id = "thermal-stress"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .thermal, group: .overview, order: 2, symbol: "thermometer.medium",
                           title: { L.s("core.page.thermal", "Thermal") }) { ThermalPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "fan-control", title: { L.s("thermal.window.fan-control", "Fan Control") }) { value in FanControlWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "thermal" page.
public struct ThermalPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.thermal", "Thermal"), schema: "docs/schemas/thermal-stress.md")
    }
}

/// Auxiliary window "fan-control".
public struct FanControlWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("thermal.window.fan-control", "Fan Control"), schema: "docs/schemas/thermal-stress.md")
    }
}
