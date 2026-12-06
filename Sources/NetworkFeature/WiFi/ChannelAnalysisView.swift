import SwiftUI
import CheckupCore

/// Scans every 10 s only while the Channel analysis tab is visible (frequent scans disturb the link).
@MainActor
final class ChannelScanStore: ObservableObject {
    static let shared = ChannelScanStore()
    static let interval: TimeInterval = 10

    @Published private(set) var networks: [SeenNetwork] = []
    @Published private(set) var scannedAt: Date?
    @Published private(set) var scanning = false
    @Published private(set) var fromCache = false
    @Published private(set) var error: String?
    @Published var band: WiFiBand = .ghz24
    @Published var allBands = false
    private var firstSeen: [String: Date] = [:]
    private var bandChosen = false

    var connected: SeenNetwork? { networks.first { $0.connected } }

    func scan() {
        guard !scanning else { return }
        scanning = true
        Task.detached {
            let r = WiFiReader.scan()
            await MainActor.run { ChannelScanStore.shared.absorb(r) }
        }
    }

    private func absorb(_ r: (networks: [SeenNetwork], fromCache: Bool, error: String?)) {
        scanning = false
        let now = Date()
        var list = r.networks
        for i in list.indices {
            let k = list[i].id
            if firstSeen[k] == nil { firstSeen[k] = now }
            list[i].firstSeen = firstSeen[k] ?? now
            list[i].lastSeen = now
        }
        networks = list
        fromCache = r.fromCache
        error = r.error
        scannedAt = now
        if !bandChosen, let c = connected { band = c.band; bandChosen = true }
    }
}

/// Each access point as a hill over its channel block.
struct ChannelHillsChart: View {
    let networks: [SeenNetwork]
    let band: WiFiBand
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, size in
            let chans = ChannelAnalysis.channels(band)
            guard let first = chans.first, let last = chans.last else { return }
            let lo = Double(ChannelAnalysis.frequency(band: band, channel: first) - 20)
            let hi = Double(ChannelAnalysis.frequency(band: band, channel: last) + 20)
            let bottom = size.height - 16
            func x(_ mhz: Double) -> CGFloat { CGFloat((mhz - lo) / (hi - lo)) * size.width }
            func y(_ rssi: Int) -> CGFloat { bottom * CGFloat(1 - (Double(max(-95, min(-25, rssi))) + 95) / 70) }
            if band == .ghz5 {
                let a = x(Double(ChannelAnalysis.frequency(band: .ghz5, channel: 52) - 10))
                let b = x(Double(ChannelAnalysis.frequency(band: .ghz5, channel: 144) + 10))
                ctx.fill(Path(CGRect(x: a, y: 0, width: b - a, height: bottom)), with: .color(Palette.current(scheme).critical.opacity(0.06)))
                ctx.draw(Text("DFS").font(.caption2).foregroundColor(Palette.current(scheme).critical), at: CGPoint(x: (a + b) / 2, y: 8))
            }
            let step = band == .ghz24 ? 1 : band == .ghz5 ? 2 : 4
            for (i, c) in chans.enumerated() where i % step == 0 {
                let px = x(Double(ChannelAnalysis.frequency(band: band, channel: c)))
                ctx.draw(Text("\(c)").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: px, y: size.height - 6))
            }
            for db in [-50, -70, -90] {
                var g = Path(); g.move(to: CGPoint(x: 0, y: y(db))); g.addLine(to: CGPoint(x: size.width, y: y(db)))
                ctx.stroke(g, with: .color(.secondary.opacity(0.15)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                ctx.draw(Text("\(db)").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 2, y: y(db) - 2), anchor: .bottomLeading)
            }
            let sorted = networks.filter { $0.band == band }.sorted { $0.rssi < $1.rssi }
            for (i, n) in sorted.enumerated() {
                let a = x(Double(n.lowMHz)), b = x(Double(n.highMHz)), top = y(n.rssi)
                var p = Path()
                p.move(to: CGPoint(x: a, y: bottom))
                p.addCurve(to: CGPoint(x: (a + b) / 2, y: top), control1: CGPoint(x: a + (b - a) * 0.15, y: top), control2: CGPoint(x: a + (b - a) * 0.3, y: top))
                p.addCurve(to: CGPoint(x: b, y: bottom), control1: CGPoint(x: a + (b - a) * 0.7, y: top), control2: CGPoint(x: a + (b - a) * 0.85, y: top))
                let color = n.connected ? theme.chart : Color(hue: Double(i % 9) / 9, saturation: 0.45, brightness: 0.75)
                ctx.fill(p, with: .color(color.opacity(n.connected ? 0.28 : 0.10)))
                ctx.stroke(p, with: .color(color), lineWidth: n.connected ? 2.5 : 1)
                if n.rssi >= -85 || n.connected {
                    ctx.draw(Text(n.displayName).font(.caption2.weight(n.connected ? .bold : .regular)).foregroundColor(color),
                             at: CGPoint(x: (a + b) / 2, y: max(10, top - 7)))
                }
            }
        }
        .frame(height: 220)
    }
}

/// Crowding bars per channel.
struct CrowdingBars: View {
    let values: [Int: Double]
    let band: WiFiBand
    let current: Int?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let chans = ChannelAnalysis.channels(band).filter { band != .ghz6 || ChannelAnalysis.psc6.contains($0) }
        let maxV = max(1, values.values.max() ?? 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(chans, id: \.self) { c in
                let v = values[c] ?? 0
                let f = v / maxV
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Palette.current(scheme).color(for: f > 0.66 ? .critical : f > 0.33 ? .warning : .ok).opacity(c == current ? 1 : 0.6))
                        .frame(height: max(2, CGFloat(f) * 60))
                    Text("\(c)").font(.system(size: 8)).foregroundStyle(c == current ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 80)
    }
}

struct ChannelAnalysisView: View {
    @ObservedObject private var store = ChannelScanStore.shared
    @State private var sortOrder = [KeyPathComparator(\SeenNetwork.rssi, order: .reverse)]

    private var bandText: String {
        switch store.band {
        case .ghz24: L.s("net.wifi.band24", "2.4 GHz: long range, few channels. Only 1, 6 and 11 do not overlap each other.")
        case .ghz5: L.s("net.wifi.band5", "5 GHz: faster, shorter range. The red area is DFS: the router must give way to radar and may pause for up to a minute.")
        case .ghz6: L.s("net.wifi.band6", "6 GHz (Wi-Fi 6E / 7): very fast, short range, little interference. Preferred scanning channels (PSC) are 5, 21, 37…")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("", selection: $store.band) {
                    ForEach(WiFiBand.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).frame(width: 240)
                Spacer()
                if let t = store.scannedAt {
                    Text(L.s("net.wifi.scanStatus", "{0} access points · scanned at {1} · every 10 s", store.networks.count, NetUtil.time(t)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(store.scanning ? L.s("net.wifi.scanning", "Scanning…") : L.s("net.wifi.scanNow", "Scan now")) { store.scan() }
                    .disabled(store.scanning)
            }
            Text(bandText).font(.caption).foregroundStyle(.secondary)
            if store.networks.isEmpty {
                if store.scannedAt == nil {
                    StateView(.loading(L.s("net.wifi.scanning", "Scanning…"))).frame(minHeight: 160)
                } else if let e = store.error {
                    StateView(.failed(L.s("net.wifi.scanFailed", "The Wi-Fi scan did not return any access point.") + " " + e)).frame(minHeight: 160)
                } else {
                    StateView(.empty(L.s("net.wifi.noAPs", "No access points heard."))).frame(minHeight: 160)
                }
            } else {
                content
            }
            Text(L.s("net.wifi.disclaimer", "Values are what this Mac's Wi-Fi hears from where it stands now; move and scan again to compare."))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .whileVisible(every: ChannelScanStore.interval) { store.scan() }
    }

    @ViewBuilder private var content: some View {
        let me = store.connected
        let onBand = store.networks.filter { $0.band == store.band }
        SectionCard(L.s("net.wifi.chartTitle", "Channels and signal"), subtitle: L.s("net.wifi.chartSub", "Each hill is one access point over the channels it uses")) {
            if onBand.isEmpty {
                Text(L.s("net.wifi.noneOnBand", "No access point on this band.")).foregroundStyle(.secondary)
            } else {
                ChannelHillsChart(networks: store.networks, band: store.band)
            }
        }
        HStack(alignment: .top, spacing: 12) {
            if let me { yourConnection(me) }
            interference(me)
        }
        recommendations(me)
        apTable
    }

    private func yourConnection(_ me: SeenNetwork) -> some View {
        let siblings = store.networks.filter { $0.id != me.id && ChannelAnalysis.isOwn($0, me) }
        return SectionCard(L.s("net.wifi.yourConnection", "Your connection")) {
            VStack(alignment: .leading, spacing: 4) {
                FactRow(L.s("net.wifi.ap", "Access point"), [me.bssid, me.vendor].filter { !$0.isEmpty }.joined(separator: " · "))
                FactRow(L.s("net.wifi.bandChannel", "Band · channel · width"),
                        "\(me.band.title) · \(me.channel) · \(me.widthMHz) MHz" + (me.isDFS ? " · DFS" : ""))
                FactRow(L.s("net.wifi.frequency", "Frequency"), "\(me.frequencyMHz) MHz (\(me.lowMHz)–\(me.highMHz))")
                FactRow(L.s("net.wifi.standard", "Standard"), me.standard.isEmpty ? nil : "\(me.standard) · \(me.streams)×\(me.streams) MIMO")
                FactRow(L.s("net.wifi.maxSpeed", "Max announced speed"), me.maxRateMbps > 0 ? "\(me.maxRateMbps) Mbps" : nil)
                FactRow(L.s("net.wifi.security", "Security"), me.security.isEmpty ? nil : me.security + (me.pmf.isEmpty ? "" : " · PMF " + me.pmf),
                        severity: me.weakSecurity ? .critical : nil)
                    .help(L.s("net.wifi.pmfHelp", "PMF (802.11w) protects the control messages between the router and your Mac, so nobody can kick you off the network."))
                FactRow(L.s("net.wifi.load", "Load"), loadText(me))
                FactRow(L.s("net.wifi.snr", "Noise / SNR"), me.noise.map { "\($0) dBm · \(me.rssi - $0) dB" })
                FactRow(L.s("net.wifi.country", "Country"), me.country.isEmpty ? nil : me.country)
                FactRow(L.s("net.wifi.siblings", "Other radios of your router"),
                        siblings.isEmpty ? nil : siblings.map { "\($0.band.title) ch \($0.channel) (\($0.rssi) dBm)" }.joined(separator: ", "))
            }
        }
    }

    private func loadText(_ n: SeenNetwork) -> String? {
        var parts: [String] = []
        if let c = n.clients { parts.append(L.s("net.wifi.clients", "{0} clients", c)) }
        if let u = n.utilizationPct { parts.append(L.s("net.wifi.busyPct", "channel busy {0}%", u)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func interference(_ me: SeenNetwork?) -> some View {
        let congestion = ChannelAnalysis.congestion(store.networks, band: store.band, connected: me)
        let intf = me.map { ChannelAnalysis.interference(store.networks, me: $0) }
        return SectionCard(L.s("net.wifi.interference", "Interference"), subtitle: L.s("net.wifi.interferenceSub", "How loud the other networks are on each channel")) {
            VStack(alignment: .leading, spacing: 6) {
                CrowdingBars(values: congestion, band: store.band, current: me?.band == store.band ? me?.channel : nil)
                if let intf, me?.band == store.band {
                    if intf.co.isEmpty && intf.adjacent.isEmpty {
                        Text(L.s("net.wifi.noInterference", "No other network overlaps your channel.")).font(.callout)
                    }
                    ForEach(intf.co.prefix(5)) { a in
                        Text("\(a.displayName) · \(a.rssi) dBm · " + L.s("net.wifi.sameChannel", "same channel")).font(.caption)
                    }
                    ForEach(intf.adjacent.prefix(5)) { a in
                        Text("\(a.displayName) · \(a.rssi) dBm · " + L.s("net.wifi.partial", "partial overlap · {0} MHz", ChannelAnalysis.overlapMHz(a, me!))).font(.caption)
                    }
                }
            }
        }
    }

    private func recommendations(_ me: SeenNetwork?) -> some View {
        let advice = ChannelAnalysis.recommend(store.networks, current: me).filter { $0.band == store.band }
        let findings = ChannelAnalysis.findings(store.networks, band: store.band, me: me?.band == store.band ? me : nil)
        return SectionCard(L.s("net.wifi.recommendations", "Recommendations")) {
            VStack(alignment: .leading, spacing: 6) {
                if let me, me.band == store.band {
                    if ChannelAnalysis.isOnGoodChannel(store.networks, current: me) {
                        VerdictLine(severity: .ok, text: L.s("net.wifi.goodChannel", "Your network is already on a good channel."))
                    } else if let top = advice.first {
                        VerdictLine(severity: .warning, text: L.s("net.wifi.changeChannel", "Channel {0} at {1} MHz would be quieter — change it in the router's Wi-Fi settings.", top.channel, top.widthMHz))
                    }
                }
                if !advice.isEmpty {
                    Text(L.s("net.wifi.ranked", "Best channels on this band, quietest first:")).font(.callout)
                    ForEach(advice) { a in
                        HStack {
                            Text("\(a.channel)").monospacedDigit().frame(width: 36, alignment: .trailing)
                            Text("\(a.widthMHz) MHz").foregroundStyle(.secondary)
                            if a.isCurrent { Chip(text: L.s("net.wifi.current", "current"), severity: .info) }
                        }.font(.callout)
                    }
                }
                ForEach(findings) { f in
                    HStack(alignment: .top, spacing: 6) {
                        StatusDot(f.severity).padding(.top, 5)
                        Text(f.text).font(.callout)
                    }
                }
            }
        }
    }

    private var apTable: some View {
        let list = store.networks.filter { store.allBands || $0.band == store.band }.sorted(using: sortOrder)
        return SectionCard(L.s("net.wifi.apTable", "Access points in range"), accessory: {
            Toggle(L.s("net.wifi.allBands", "All bands"), isOn: $store.allBands).toggleStyle(.checkbox)
        }) {
            Table(list, sortOrder: $sortOrder) {
                Group {
                TableColumn(L.s("net.wifi.network", "Network"), value: \SeenNetwork.ssid) { n in
                    Text(n.displayName).fontWeight(n.connected ? .bold : .regular)
                }
                TableColumn("BSSID", value: \SeenNetwork.bssid) { n in Text(n.bssid).font(.caption.monospaced()) }
                TableColumn(L.s("net.wifi.vendor", "Manufacturer"), value: \SeenNetwork.vendor) { n in Text(n.vendor) }
                TableColumn(L.s("net.wifi.band", "Band"), value: \SeenNetwork.band.rawValue) { n in Text(n.band.rawValue) }.width(50)
                TableColumn(L.s("net.wifi.channel", "Channel"), value: \SeenNetwork.channel) { n in Text("\(n.channel)" + (n.isDFS ? " DFS" : "")) }.width(60)
                TableColumn(L.s("net.wifi.width", "Width"), value: \SeenNetwork.widthMHz) { n in Text("\(n.widthMHz)") }.width(50)
                TableColumn(L.s("net.wifi.signal", "Signal"), value: \SeenNetwork.rssi) { n in Text("\(n.rssi) dBm").monospacedDigit() }.width(70)
                }
                Group {
                TableColumn(L.s("net.wifi.standard", "Standard"), value: \SeenNetwork.standard) { n in Text(n.standard) }.width(70)
                TableColumn(L.s("net.wifi.streams", "Streams"), value: \SeenNetwork.streams) { n in Text("\(n.streams)") }.width(50)
                TableColumn(L.s("net.wifi.maxSpeed", "Max announced speed"), value: \SeenNetwork.maxRateMbps) { n in Text(n.maxRateMbps > 0 ? "\(n.maxRateMbps)" : "") }.width(70)
                TableColumn(L.s("net.wifi.security", "Security"), value: \SeenNetwork.security) { n in
                    Text(n.security).foregroundStyle(n.weakSecurity ? Color.red : Color.primary)
                }
                TableColumn(L.s("net.wifi.seenFor", "Seen for"), value: \SeenNetwork.firstSeen) { n in
                    Text(Format.duration(n.lastSeen.timeIntervalSince(n.firstSeen)))
                }.width(70)
                }
            }
            .frame(minHeight: 240)
        }
    }
}
