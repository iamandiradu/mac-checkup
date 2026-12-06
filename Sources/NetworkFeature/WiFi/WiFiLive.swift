import SwiftUI
import CheckupCore

struct SignalSample: Equatable { var time: Date; var rssi: Int }

/// 2 s live monitor (only while the Live tab is visible), 10-minute history, nearby networks re-read every ≥ 6 s.
@MainActor
final class WiFiLiveStore: ObservableObject {
    static let shared = WiFiLiveStore()
    nonisolated static let historySeconds: TimeInterval = 600

    @Published private(set) var link: WiFiLink?
    @Published private(set) var latency: Double?
    @Published private(set) var monitoring = false
    @Published private(set) var history: [SignalSample] = []
    @Published private(set) var nearby: [String: [SignalSample]] = [:]     // bssid/id -> samples
    @Published private(set) var nearbyNames: [String: String] = [:]
    @Published private(set) var best: SignalSample?
    @Published private(set) var router: RouterIdentity.Info?
    @Published private(set) var routerSearched = false
    private var timer: Timer?
    private var lastNearby = Date.distantPast
    private var busy = false

    func refreshOnce() {
        link = WiFiReader.quickLink()
        Task { latency = await ICMPPinger.medianAsync("8.8.8.8", timeout: 1.5) }
        if !routerSearched { routerSearched = true; loadRouter() }
    }

    func loadRouter() {
        guard let gw = SystemNetwork.globalIPv4().router else { return }
        Task {
            let arp = await CommandRunner.run("/usr/sbin/arp", ["-n", gw], timeout: 5)
            let mac = ARPParser.parse(arp.stdout).first?.mac
            router = await RouterIdentity.read(gateway: gw, mac: mac)
        }
    }

    func start() {
        guard !monitoring else { return }
        monitoring = true
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in Task { @MainActor in WiFiLiveStore.shared.tick() } }
    }

    func stop() { timer?.invalidate(); timer = nil; monitoring = false }

    private func tick() {
        let now = Date()
        link = WiFiReader.quickLink()
        if let l = link, l.associated {
            let s = SignalSample(time: now, rssi: l.rssi)
            history.append(s)
            if best == nil || l.rssi > best!.rssi { best = s }
        }
        history.removeAll { now.timeIntervalSince($0.time) > Self.historySeconds }
        if now.timeIntervalSince(lastNearby) >= 6, !busy {
            lastNearby = now; busy = true
            Task.detached {
                let r = WiFiReader.scan()
                await MainActor.run { WiFiLiveStore.shared.absorb(r.networks, at: now) }
            }
        }
        if Int(now.timeIntervalSince1970) % 10 < 2 { Task { latency = await ICMPPinger.medianAsync("8.8.8.8", timeout: 1.5) } }
    }

    private func absorb(_ nets: [SeenNetwork], at now: Date) {
        busy = false
        let seen = Set(nets.map(\.id))
        for n in nets where !n.connected {
            nearby[n.id, default: []].append(SignalSample(time: now, rssi: n.rssi))
            nearbyNames[n.id] = n.displayName
        }
        for k in nearby.keys where !seen.contains(k) { nearby[k] = nil; nearbyNames[k] = nil }   // vanished
        for k in nearby.keys { nearby[k]?.removeAll { now.timeIntervalSince($0.time) > Self.historySeconds } }
    }

    /// Strongest 7 other networks by their latest signal.
    var topNearby: [NearbySeries] {
        var list: [NearbySeries] = []
        for (k, v) in nearby where !v.isEmpty {
            list.append(NearbySeries(id: k, name: nearbyNames[k] ?? k, samples: v))
        }
        list.sort { ($0.samples.last?.rssi ?? -100) > ($1.samples.last?.rssi ?? -100) }
        return Array(list.prefix(7))
    }
}

struct NearbySeries: Identifiable {
    var id: String
    var name: String
    var samples: [SignalSample]
}

struct SignalBars: View {
    let bars: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1).fill(i < bars ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 5, height: CGFloat(5 + i * 4))
            }
        }
    }
}

struct SignalHistoryChart: View {
    let own: [SignalSample]
    let others: [NearbySeries]
    @Environment(\.theme) private var theme
    var body: some View {
        Canvas { ctx, size in
            let end = Date(), lo = -95.0, hi = -30.0
            func pt(_ s: SignalSample) -> CGPoint {
                CGPoint(x: size.width * CGFloat(1 - end.timeIntervalSince(s.time) / WiFiLiveStore.historySeconds),
                        y: size.height * CGFloat(1 - (Double(s.rssi) - lo) / (hi - lo)))
            }
            for db in [-50.0, -70.0] {
                let y = size.height * CGFloat(1 - (db - lo) / (hi - lo))
                var g = Path(); g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(g, with: .color(.secondary.opacity(0.15)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                ctx.draw(Text("\(Int(db)) dBm").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 2, y: y - 2), anchor: .bottomLeading)
            }
            for (i, o) in others.enumerated() where o.samples.count > 1 {
                var p = Path(); p.move(to: pt(o.samples[0])); o.samples.dropFirst().forEach { p.addLine(to: pt($0)) }
                ctx.stroke(p, with: .color(Color(hue: Double(i) / 7, saturation: 0.5, brightness: 0.8).opacity(0.7)), lineWidth: 1)
            }
            if own.count > 1 {
                var p = Path(); p.move(to: pt(own[0])); own.dropFirst().forEach { p.addLine(to: pt($0)) }
                ctx.stroke(p, with: .color(theme.chart), lineWidth: 2.5)
            }
        }
        .frame(height: 160)
    }
}

struct WiFiLiveView: View {
    @ObservedObject private var store = WiFiLiveStore.shared
    @ObservedObject private var gate = LocationGate.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let l = store.link, l.associated {
                let q = ChannelAnalysis.quality(rssi: l.rssi, noise: l.noise)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    StatTile(label: L.s("net.wifi.network", "Network"), value: l.ssid ?? L.s("net.wifi.hidden", "(name hidden)"))
                    StatTile(label: L.s("net.wifi.signal", "Signal"), value: "\(ChannelAnalysis.qualityPercent(rssi: l.rssi))% · \(l.rssi) dBm", severity: q)
                    StatTile(label: L.s("net.wifi.snr", "Noise / SNR"), value: l.noise.map { "\($0) dBm · \(l.rssi - $0) dB" } ?? "—")
                    StatTile(label: L.s("net.wifi.band", "Band"), value: [l.band?.title, l.channel.map { L.s("net.wifi.ch", "ch {0}", $0) }, l.widthMHz.map { "\($0) MHz" }].compactMap { $0 }.joined(separator: " · "))
                    StatTile(label: L.s("net.wifi.linkSpeed", "Link speed"), value: l.txRate.map { NetUtil.mbps($0) } ?? "—")
                    StatTile(label: L.s("net.wifi.standard", "Standard"), value: l.phy ?? "—")
                    StatTile(label: L.s("net.wifi.latency", "Latency (8.8.8.8)"), value: NetUtil.ms(store.latency))
                    StatTile(label: L.s("net.wifi.security", "Security"), value: l.security ?? "—")
                }
                HStack(spacing: 12) {
                    Image(systemName: "wifi.router").font(.largeTitle)
                    SignalBars(bars: ChannelAnalysis.signalBars(rssi: l.rssi))
                    VStack(alignment: .leading) {
                        if let r = store.router {
                            Text(r.vendor ?? L.s("net.wifi.routerUnknown", "Router unknown")).fontWeight(.semibold)
                            Text(r.model.map { L.s("net.wifi.model", "Model: {0}", $0) } ?? L.s("net.wifi.noModel", "Model: the router does not announce it")).font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text(SystemNetwork.globalIPv4().router == nil ? L.s("net.wifi.noRouter", "No router found") : L.s("net.lan.checking", "Checking…")).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(store.monitoring ? L.s("net.wifi.stopLive", "Stop live monitoring") : L.s("net.wifi.startLive", "Start live monitoring")) {
                        store.monitoring ? store.stop() : store.start()
                    }
                }
                if let b = store.best {
                    Text(L.s("net.wifi.best", "Best signal seen this session: {0} dBm at {1} — you were closest to the router around then.", b.rssi, NetUtil.time(b.time)))
                        .font(.callout)
                }
                SectionCard(store.monitoring ? L.s("net.wifi.nearbyChart", "Wi-Fi networks nearby — signal over the last 10 minutes")
                                             : L.s("net.wifi.nearbyPaused", "Wi-Fi networks nearby — paused (start live monitoring)")) {
                    VStack(alignment: .leading, spacing: 4) {
                        SignalHistoryChart(own: store.history, others: store.topNearby)
                        Text(store.topNearby.map(\.name).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } else if store.link?.powerOn == false {
                StateView(.empty(L.s("net.wifi.off", "Wi-Fi is turned off.")))
            } else {
                StateView(.empty(L.s("net.wifi.notConnected", "Not connected to a Wi-Fi network.")))
            }
        }
        .onAppear { store.refreshOnce() }
        .onDisappear { store.stop() }
    }
}

/// Note when Location Services blocks network names.
struct LocationNote: View {
    @ObservedObject private var gate = LocationGate.shared
    var body: some View {
        if !gate.allowed {
            HStack {
                Label(L.s("net.wifi.locationNote", "Network names are hidden until Location access is allowed (macOS rule for Wi-Fi names). Signal, channel and speed still work."), systemImage: "location.slash")
                Spacer()
                Button(L.s("net.wifi.openLocation", "Open Location Services settings")) { SettingsPane.open(SettingsPane.locationServices) }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct WiFiTool: View {
    enum Tab: String, CaseIterable { case saved, live, channels }
    @State private var tab: Tab = .live
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.tab.wifi", "Wi-Fi"), text: L.s("net.wifi.intro", "Your Wi-Fi connection, saved networks and the channels around you.")) {
                Picker("", selection: $tab) {
                    Text(L.s("net.wifi.tabSaved", "Saved networks")).tag(Tab.saved)
                    Text(L.s("net.wifi.tabLive", "Live")).tag(Tab.live)
                    Text(L.s("net.wifi.tabChannels", "Channel analysis")).tag(Tab.channels)
                }.pickerStyle(.segmented).frame(width: 380)
            }
            if !WiFiReader.hasHardware {
                StateView(.empty(L.s("net.wifi.noHardware", "This Mac has no Wi-Fi hardware.")))
            } else {
                LocationNote()
                switch tab {
                case .saved: WiFiSavedView()
                case .live: WiFiLiveView()
                case .channels: ChannelAnalysisView()
                }
            }
        }
        .onAppear {
            LocationGate.shared.requestIfNeeded()
            if let a = NetworkStore.shared.takeArgument(.wifi), let t = Tab(rawValue: a) { tab = t }
        }
    }
}
