import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/benchmark-memory.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum BenchmarkMemoryModule {
    public static let id = "benchmark-memory"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .benchmark, group: .overview, order: 3, symbol: "speedometer",
                           title: { L.s("core.page.benchmark", "Benchmark") }) { BenchmarkPage() },
            PageDescriptor(id: .memory, group: .hardware, order: 1, symbol: "memorychip",
                           title: { L.s("core.page.memory", "Memory") }) { MemoryPage() },
        ]
        return m
    }()
}

/// Entry view of the "benchmark" page.
public struct BenchmarkPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.benchmark", "Benchmark"), schema: "docs/schemas/benchmark-memory.md")
    }
}

/// Entry view of the "memory" page.
public struct MemoryPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.memory", "Memory"), schema: "docs/schemas/benchmark-memory.md")
    }
}
