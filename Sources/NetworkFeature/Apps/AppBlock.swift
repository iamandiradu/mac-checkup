import SwiftUI
import CheckupCore

/// Per-app Block / Allow (analog of SMD Win's outbound block): the macOS Application Firewall filters INCOMING
/// connections only, so the button says so and explains what blocking outgoing traffic would need.
final class AppBlockStore: ObservableObject {
    static let shared = AppBlockStore()
    @Published private(set) var rules: [FirewallAppRule] = []
    @Published private(set) var firewallOn: Bool?
    @Published private(set) var busy = false
    private var loadedAt: Date?

    @MainActor func refreshIfStale() {
        if let l = loadedAt, Date().timeIntervalSince(l) < 30 { return }
        refresh()
    }

    @MainActor func refresh() {
        loadedAt = Date()
        Task { @MainActor in
            async let r = SocketFilter.readApps()
            async let s = SocketFilter.readStatus()
            rules = await r ?? []
            firewallOn = await s.enabled
        }
    }

    /// Rule path for an app row: the .app bundle when there is one (the firewall accepts bundles), else the executable.
    static func rulePath(_ row: AppNetRow) -> String? { row.bundlePath ?? row.path }

    func isBlocked(_ row: AppNetRow) -> Bool {
        guard let p = Self.rulePath(row) else { return false }
        return SocketFilter.ruleState(p, in: rules) == "block" || (row.path.map { SocketFilter.ruleState($0, in: rules) == "block" } ?? false)
    }

    @MainActor func toggle(_ row: AppNetRow) {
        guard let path = Self.rulePath(row) else { return }
        if firewallOn == false {
            Confirm.inform(title: L.s("net.block.fwOffTitle", "The firewall is off"),
                           message: L.s("net.block.fwOff", "The rule is saved, but it only takes effect when the firewall is on (System Settings > Network > Firewall)."))
        }
        let block = !isBlocked(row)
        busy = true
        Task { @MainActor in
            _ = await SocketFilter.setApp(path: path, block: block)
            busy = false
            refresh()
        }
    }
}

struct AppBlockButton: View {
    let row: AppNetRow
    @ObservedObject var store = AppBlockStore.shared
    var body: some View {
        let blocked = store.isBlocked(row)
        Button(blocked ? L.s("net.block.allow", "Allow incoming") : L.s("net.block.block", "Block incoming")) { store.toggle(row) }
            .controlSize(.small)
            .disabled(store.busy || AppBlockStore.rulePath(row) == nil || row.path?.hasPrefix("/System/") == true || row.path?.hasPrefix("/usr/") == true)
            .help(L.s("net.block.help", "macOS cannot block an app's outgoing connections without a network-filter extension; this button blocks incoming connections through the Application Firewall."))
    }
}
