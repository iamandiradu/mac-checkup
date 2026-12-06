import SwiftUI
import AppKit
import CheckupCore

/// App icon for a bundle or executable path.
struct AppIcon: View {
    let path: String?
    var size: CGFloat = 18
    var body: some View {
        if let p = path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").frame(width: size, height: size).foregroundStyle(.secondary)
        }
    }
}

/// Name of the busiest remote: reverse-DNS name in brackets when known, else the address, plus the service.
enum RemoteLabel {
    static func text(_ c: AppConnection) -> String {
        let host = ReverseDNS.shared.cached(c.remoteHost).flatMap { $0 }.map { "[\($0)]" } ?? c.remoteHost
        let svc = PortServices.name(remotePort: c.remotePort, localPort: c.localPort, udp: c.isUDP)
        return svc.isEmpty ? host : "\(host) · \(svc)"
    }
}

struct TopAppsCard: View {
    @ObservedObject var store = AppUsageStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let groups = AppUsageStore.group(store.rows.filter { !$0.ended })
        let active = groups.filter { $0.connections > 0 }.sorted { $0.connections > $1.connections }
        let total = active.reduce(0) { $0 + $1.connections }
        SectionCard(L.s("net.top.title", "Active connections"),
                    subtitle: L.s("net.top.subtitle", "{0} apps · {1} connections", active.count, total),
                    accessory: { Button(L.s("net.top.all", "All apps →")) { NetworkStore.shared.open(.apps) }.buttonStyle(.accentLink) }) {
            if store.lastUpdate == nil {
                StateView(.loading(L.s("net.top.loading", "Reading connections…")))
            } else if active.isEmpty {
                StateView(.empty(L.s("net.top.empty", "No application is connected to the network right now.")))
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text(L.s("net.top.colApp", "Application · busiest destination"))
                        Spacer()
                        Text(L.s("net.top.colConns", "Connections"))
                    }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
                    ForEach(active.prefix(7)) { a in
                        Button { NetworkStore.shared.open(.apps) } label: {
                            HStack(spacing: 8) {
                                AppIcon(path: a.bundlePath ?? a.path)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(a.name).foregroundStyle(a.flagged ? Palette.current(scheme).warning : .primary)
                                        if a.flagged { StatusDot(.warning, size: 6).help(L.s("net.apps.riskTip", "Unsigned program or unusual location")) }
                                    }
                                    if let b = a.busiest { Text(RemoteLabel.text(b)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer()
                                Text("\(a.connections)").monospacedDigit()
                            }
                            .padding(.vertical, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .onAppear { store.acquire("topApps") }
        .onDisappear { store.release("topApps") }
    }
}
