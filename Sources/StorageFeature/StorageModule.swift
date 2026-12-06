import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/storage.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum StorageModule {
    public static let id = "storage"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .storage, group: .hardware, order: 0, symbol: "internaldrive",
                           title: { L.s("core.page.storage", "Storage") }) { StoragePage() },
        ]
        m.windows = [
            WindowDescriptor(id: "drive-tests", title: { L.s("storage.window.drive-tests", "More drive tests") }) { value in DriveTestsWindow(value: value) },
        ]
        return m
    }()
}

/// Entry view of the "storage" page.
public struct StoragePage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.storage", "Storage"), schema: "docs/schemas/storage.md")
    }
}

/// Auxiliary window "drive-tests".
public struct DriveTestsWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("storage.window.drive-tests", "More drive tests"), schema: "docs/schemas/storage.md")
    }
}
