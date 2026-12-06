import Foundation
import Combine
import CheckupCore

/// Keeps the inventory across page visits. Fast facts appear at once; the slow `system_profiler` types are
/// merged as they finish. The last complete inventory is cached (keyed by OS build) so the next start shows
/// every card immediately while fresh data is read in the background.
public final class InventoryStore: ObservableObject {
    public static let shared = InventoryStore()

    @Published public private(set) var state: LoadState<HardwareInventory> = .loading
    /// True while system_profiler types are still running.
    @Published public private(set) var readingSlow = false
    /// Serial numbers are masked on screen until the user reveals them.
    @Published public var revealSerials = false

    private var lastLoad: Date?
    private var loadTask: Task<Void, Never>?
    private let cacheURL: URL

    public init(cacheURL: URL? = nil) {
        self.cacheURL = cacheURL ?? AppPaths.cache.appendingPathComponent("system-info-inventory.json")
    }

    public var inventory: HardwareInventory? { state.value }

    /// Reads the inventory. Without `force` a load younger than one minute is reused (like SMD Win's reopen rule).
    @MainActor
    public func load(force: Bool = false) async {
        if !force, let last = lastLoad, Date().timeIntervalSince(last) < 60, state.value != nil { return }
        if !force, let running = loadTask { await running.value; return }
        loadTask?.cancel()
        let task = Task.detached(priority: .userInitiated) { await self.run() }
        loadTask = task
        await task.value
        // A newer forced load may have replaced this task meanwhile; keep its reference.
        if loadTask == task { loadTask = nil }
    }

    /// Re-runs one slow data type (Retry on a card that timed out).
    @MainActor
    public func retry(_ type: String) async {
        await MainActor.run { self.mutate { $0.slow[type] = .pending }; self.readingSlow = true }
        let (data, status) = await InventoryCollector.profile(type)
        await MainActor.run {
            self.mutate { inv in
                if let data { InventoryCollector.apply(type, json: data, to: &inv) }
                inv.slow[type] = status
            }
            self.readingSlow = (self.state.value?.slow.values.contains(.pending) ?? false)
            self.saveCache()
        }
    }

    /// Returns a complete inventory for reports (waits for the slow types when needed).
    @MainActor
    public func inventoryForReport() async -> HardwareInventory {
        if let inv = state.value, !inv.slow.values.contains(.pending), lastLoad != nil { return inv }
        await load()
        return state.value ?? HardwareInventory()
    }

    private func run() async {
        let cached = readCache()
        var fast = await InventoryCollector.fast()
        if let cached {
            // Show the cached slow facts at once; fresh fast facts win.
            fast = Self.overlay(fast: fast, cached: cached)
        }
        let initial = fast
        // A forced refresh cancels this run: a superseded run must not overwrite the newer state.
        if Task.isCancelled { return }
        await MainActor.run {
            self.state = .loaded(initial)
            self.readingSlow = true
        }
        await InventoryCollector.slow { type, data, status in
            if Task.isCancelled { return }
            await MainActor.run {
                self.mutate { inv in
                    if let data { InventoryCollector.apply(type, json: data, to: &inv) }
                    inv.slow[type] = status
                }
            }
        }
        if Task.isCancelled { return }
        await MainActor.run {
            self.mutate { $0.collected = Date() }
            self.readingSlow = false
            self.lastLoad = Date()
            self.saveCache()
        }
    }

    /// Pure: cached slow sections under fresh fast facts (cache only when the OS build matches).
    static func overlay(fast: HardwareInventory, cached: HardwareInventory) -> HardwareInventory {
        guard cached.osBuild == fast.osBuild else { return fast }
        var inv = cached
        inv.machine.serial = fast.machine.serial ?? cached.machine.serial
        inv.machine.computerName = fast.machine.computerName
        inv.machine.localHostName = fast.machine.localHostName ?? cached.machine.localHostName
        inv.chip = fast.chip.merged(with: cached.chip)
        inv.memory.totalBytes = fast.memory.totalBytes
        inv.network = fast.network.isEmpty ? cached.network : InventoryCollector.mergeInterfaces(fast: fast.network, services: cached.network)
        inv.wifi = fast.wifi ?? cached.wifi
        inv.battery = fast.battery.map { b in var b = b; b.condition = cached.battery?.condition; b.serial = cached.battery?.serial; return b } ?? cached.battery
        inv.power = fast.power
        inv.os.lastUpdate = fast.os.lastUpdate
        inv.os.lastUpdateName = fast.os.lastUpdateName
        inv.os.bootTime = fast.os.bootTime
        inv.protection.sip = fast.protection.sip
        inv.protection.fileVault = fast.protection.fileVault
        inv.protection.firewall = fast.protection.firewall
        inv.protection.gatekeeper = fast.protection.gatekeeper
        inv.slow = fast.slow
        return inv
    }

    @MainActor
    private func mutate(_ change: (inout HardwareInventory) -> Void) {
        guard var inv = state.value else { return }
        change(&inv)
        state = .loaded(inv)
    }

    private func readCache() -> HardwareInventory? { AppPaths.readJSON(HardwareInventory.self, from: cacheURL) }

    @MainActor
    private func saveCache() {
        guard let inv = state.value else { return }
        do { try AppPaths.writeJSON(inv, to: cacheURL) } catch { AppLog.swallowed(error) }
    }

    /// Masked serial for screen display ("KX4C••••••").
    public static func mask(_ serial: String) -> String {
        guard serial.count > 4 else { return String(repeating: "•", count: serial.count) }
        return String(serial.prefix(4)) + String(repeating: "•", count: max(4, serial.count - 4))
    }
}

extension ChipInfo {
    func merged(with other: ChipInfo) -> ChipInfo {
        var c = self
        c.gpuCores = c.gpuCores ?? other.gpuCores
        c.totalCores = c.totalCores ?? other.totalCores
        return c
    }
}
