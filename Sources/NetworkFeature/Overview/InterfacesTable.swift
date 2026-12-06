import SwiftUI
import CheckupCore

/// Interfaces with live per-interface rates (counters diffed between refreshes).
final class InterfacesStore: ObservableObject {
    static let shared = InterfacesStore()
    @Published private(set) var state: LoadState<[InterfaceInfo]> = .loading
    @Published private(set) var rates: [String: (down: Double, up: Double)] = [:]
    @Published private(set) var wifi: WiFiLink?
    private var prev: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var prevTime: Date?
    private var busy = false

    var list: [InterfaceInfo] { state.value ?? [] }

    @MainActor func refresh() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            let list = await Task.detached { InterfaceCollector.collect() }.value
            let w = await Task.detached { WiFiReader.quickLink() }.value
            let now = Date()
            if let pt = prevTime {
                let dt = now.timeIntervalSince(pt)
                var r: [String: (Double, Double)] = [:]
                for i in list {
                    guard let rx = i.bytesIn, let tx = i.bytesOut, let p = prev[i.id], dt > 0 else { continue }
                    r[i.id] = (rx >= p.rx ? Double(rx - p.rx) / dt : 0, tx >= p.tx ? Double(tx - p.tx) / dt : 0)
                }
                rates = r
            }
            prev = Dictionary(uniqueKeysWithValues: list.compactMap { i in i.bytesIn.map { (i.id, ($0, i.bytesOut ?? 0)) } })
            prevTime = now
            wifi = w
            state = list.isEmpty ? .empty(L.s("net.if.none", "No network interfaces found.")) : .loaded(list)
            busy = false
        }
    }
}

struct InterfacesCard: View {
    @ObservedObject var store = InterfacesStore.shared
    @ObservedObject var settings = SettingsStore.shared
    @State private var detail: InterfaceInfo?

    var body: some View {
        let list = store.list
        SectionCard(L.s("net.if.title", "Interfaces"),
                    subtitle: list.isEmpty ? nil : L.s("net.if.subtitle", "{0} found · {1} in use", list.count, list.filter { $0.state == .inUse }.count)) {
            store.state.view(loadingText: L.s("net.if.loading", "Reading network interfaces…")) { items in
                VStack(spacing: 0) {
                    HStack {
                        Text(L.s("net.if.colInterface", "Interface")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(L.s("net.if.colState", "State")).frame(width: 110, alignment: .leading)
                        Text(L.s("net.if.colIP", "IP")).frame(width: 130, alignment: .leading)
                        Text(L.s("net.if.colSpeed", "Speed")).frame(width: 90, alignment: .trailing)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
                    ForEach(items) { i in
                        Button { detail = i } label: { row(i) }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
        .whileVisible(every: max(2, settings.settings.updateSpeed.networkInterval * 2)) { store.refresh() }
        .popover(item: $detail) { i in InterfaceDetail(info: i, rate: store.rates[i.id], wifi: i.kind == .wifi ? store.wifi : nil) }
    }

    private func row(_ i: InterfaceInfo) -> some View {
        let sev: Severity = i.state == .inUse ? .ok : i.state == .up ? .info : .notTested
        var subParts = [i.kind.title]
        if let m = i.mac { subParts.append(m) }
        if i.kind == .wifi, let w = store.wifi, w.interface == i.id {
            if let s = w.ssid { subParts.append(s) }
            if let b = w.band { subParts.append(b.title) }
            if w.rssi != 0 { subParts.append("\(w.rssi) dBm") }
        }
        return HStack {
            Image(systemName: i.kind.symbol).frame(width: 18).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(i.displayName).fontWeight(i.isPrimary ? .semibold : .regular)
                    Text(i.id).font(.caption).foregroundStyle(.secondary)
                }
                Text(subParts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) { StatusDot(sev); Text(i.stateText) }.frame(width: 110, alignment: .leading)
            Text(i.ipv4.first ?? "").font(.callout.monospacedDigit()).frame(width: 130, alignment: .leading)
            Text(i.linkSpeedMbps.map { NetUtil.mbps($0) } ?? "").font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

struct InterfaceDetail: View {
    let info: InterfaceInfo
    let rate: (down: Double, up: Double)?
    let wifi: WiFiLink?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(info.displayName) (\(info.id))").font(.headline)
            FactRow(L.s("net.if.colState", "State"), info.stateText)
            FactRow("IPv4", info.ipv4.isEmpty ? nil : info.ipv4.joined(separator: ", "))
            FactRow(L.s("net.if.mask", "Subnet mask"), info.mask)
            FactRow("IPv6", info.ipv6.isEmpty ? nil : info.ipv6.joined(separator: "\n"))
            FactRow(L.s("net.path.router", "Router"), info.router)
            FactRow("DNS", info.dns.isEmpty ? nil : info.dns.joined(separator: ", "))
            FactRow(L.s("net.if.config", "Configuration"), info.configMethod.map { $0 == "DHCP" ? "DHCP" : $0 == "Manual" ? L.s("net.if.manual", "Manual") : $0 })
            FactRow("MAC", info.mac)
            FactRow("MTU", info.mtu.map(String.init))
            FactRow(L.s("net.if.received", "Received since start-up"), info.bytesIn.map { Format.bytes($0) })
            FactRow(L.s("net.if.sent", "Sent since start-up"), info.bytesOut.map { Format.bytes($0) })
            FactRow(L.s("net.if.live", "Now"), rate.map { "↓ \(Format.rate($0.down))  ↑ \(Format.rate($0.up))" })
            if let w = wifi {
                FactRow(L.s("net.wifi.rate", "Link rate"), w.txRate.map { NetUtil.mbps($0) })
                FactRow(L.s("net.wifi.channel", "Channel"), w.channel.map { "\($0) · \(w.band?.title ?? "") · \(w.widthMHz.map { "\($0) MHz" } ?? "")" })
                FactRow("PHY", w.phy)
            }
            if info.kind == .vpn {
                Text(L.s("net.if.vpnNote", "A virtual interface created by a VPN app; it is not counted in the traffic total.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}
