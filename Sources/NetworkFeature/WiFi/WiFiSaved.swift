import SwiftUI
import CheckupCore

struct SavedNetwork: Identifiable, Equatable {
    var ssid: String
    var security: String
    var order: Int
    var password: String?        // only after an explicit click; never stored
    var unavailable = false
    var id: String { ssid }
}

/// `networksetup -listpreferredwirelessnetworks en0` (unit-tested). Pure.
enum PreferredNetworksParser {
    static func parse(_ text: String) -> [String] {
        text.split(separator: "\n").dropFirst().compactMap { l in
            let s = l.trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
    }
}

@MainActor
final class WiFiSavedStore: ObservableObject {
    static let shared = WiFiSavedStore()
    @Published private(set) var networks: [SavedNetwork] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published var copiedNote: String?

    func load() {
        loading = true
        Task {
            var list = WiFiReader.savedProfiles().enumerated().map { SavedNetwork(ssid: $1.ssid, security: $1.security, order: $0 + 1) }
            if list.isEmpty, let iface = WiFiReader.quickLink()?.interface {
                let r = await CommandRunner.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", iface], timeout: 10)
                list = PreferredNetworksParser.parse(r.stdout).enumerated().map { SavedNetwork(ssid: $1, security: "—", order: $0 + 1) }
            }
            networks = list; loading = false; loaded = true
        }
    }

    /// Reads one password from the System keychain; macOS shows its own authorization dialog.
    func reveal(_ ssid: String) {
        Task {
            let r = await CommandRunner.run("/usr/bin/security", ["find-generic-password", "-D", "AirPort network password", "-a", ssid, "-w",
                                                                  "/Library/Keychains/System.keychain"], timeout: 120)
            guard let i = networks.firstIndex(where: { $0.ssid == ssid }) else { return }
            let pw = r.stdout.trimmingCharacters(in: .newlines)
            if r.ok, !pw.isEmpty { networks[i].password = pw } else { networks[i].unavailable = true }
        }
    }

    func hide(_ ssid: String) { if let i = networks.firstIndex(where: { $0.ssid == ssid }) { networks[i].password = nil } }

    var anyRevealed: Bool { networks.contains { $0.password != nil } }
}

struct WiFiSavedView: View {
    @ObservedObject private var store = WiFiSavedStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L.s("net.wifi.savedTitle", "Saved Wi-Fi networks on this Mac")).font(.headline)
                Spacer()
                Button(store.loading ? L.s("net.wifi.reading", "Reading…") : L.s("net.refresh", "Refresh")) { store.load() }.disabled(store.loading)
                Button(L.s("net.exportCSV", "Export CSV…")) { export() }.disabled(store.networks.isEmpty)
            }
            Text(L.s("net.wifi.savedNote", "Passwords are read one at a time, only when you click Show; macOS asks for your permission. Nothing is stored."))
                .font(.caption).foregroundStyle(.secondary)
            if store.networks.isEmpty && store.loaded {
                StateView(.empty(L.s("net.wifi.noSaved", "No saved Wi-Fi networks found."))).frame(minHeight: 120)
            } else {
                Table(store.networks) {
                    TableColumn("#") { n in Text("\(n.order)").monospacedDigit() }.width(30)
                    TableColumn(L.s("net.wifi.network", "Network")) { n in Text(n.ssid) }
                    TableColumn(L.s("net.wifi.password", "Password")) { n in
                        HStack {
                            if let p = n.password {
                                Text(p).font(.body.monospaced()).textSelection(.enabled)
                                Button(L.s("net.copy", "Copy")) { NetUtil.copy(p); store.copiedNote = L.s("net.wifi.copied", "Password copied!") }.controlSize(.small)
                                Button(L.s("net.hide", "Hide")) { store.hide(n.ssid) }.controlSize(.small)
                            } else if n.unavailable {
                                Button(L.s("net.wifi.openPasswords", "Open Passwords › Wi-Fi")) { openPasswords() }.controlSize(.small)
                            } else {
                                Text("••••••••").foregroundStyle(.secondary)
                                Button(L.s("net.wifi.show", "Show password")) { store.reveal(n.ssid) }.controlSize(.small)
                            }
                        }
                    }
                    TableColumn(L.s("net.wifi.security", "Security")) { n in Text(n.security) }.width(min: 100, ideal: 140)
                }
                .frame(minHeight: 260)
            }
            if let c = store.copiedNote { Text(c).font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { if !store.loaded { store.load() } }
    }

    private func openPasswords() {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
            NSWorkspace.shared.openApplication(at: u, configuration: .init())
        } else { SettingsPane.open("x-apple.systempreferences:com.apple.Passwords-Settings.extension") }
    }

    private func export() {
        var include = false
        if store.anyRevealed {
            include = Confirm.ask(title: L.s("net.wifi.exportTitle", "Include revealed passwords?"),
                                  message: L.s("net.wifi.exportMsg", "The CSV file will contain the passwords you revealed, in plain text. Anyone who gets the file can join those networks."),
                                  confirmTitle: L.s("net.wifi.includePw", "Include passwords"))
        }
        let header = [L.s("net.wifi.network", "Network"), L.s("net.wifi.security", "Security")] + (include ? [L.s("net.wifi.password", "Password")] : [])
        let rows = store.networks.map { [$0.ssid, $0.security] + (include ? [$0.password ?? ""] : []) }
        NetUtil.saveCSV(name: NetUtil.fileName("Network-WiFi"), header: header, rows: rows)
    }
}
