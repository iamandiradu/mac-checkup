import SwiftUI
import CheckupCore

/// Latency chart with per-segment colours (0/30/60/150/250 ms bands), fixed 300 ms ceiling, red marks for lost packets.
struct LatencyChart: View {
    let samples: [PingSample]
    let window: TimeInterval
    @State private var hover: CGPoint?
    @Environment(\.colorScheme) private var scheme

    static let ceiling = 300.0

    static func bandColor(_ ms: Double, _ p: Palette) -> Color {
        switch PingMonitor.band(ms) {
        case 0: p.ok
        case 1: Color(hex: "#8BC34A")
        case 2: p.warning
        case 3: Color(hex: "#F07B3F")
        default: p.critical
        }
    }

    /// Buckets samples by time (at most one point per 2 px): (time, avg, max, lost count, sent).
    static func buckets(_ samples: [PingSample], end: Date, window: TimeInterval, width: CGFloat) -> [(t: Date, avg: Double?, max: Double?, lost: Int, n: Int)] {
        let count = max(1, Int(width / 2))
        let step = window / Double(count)
        let start = end.addingTimeInterval(-window)
        var acc = [(sum: Double, max: Double, ok: Int, lost: Int)](repeating: (0, 0, 0, 0), count: count)
        for s in samples where s.time >= start {
            // stable groups: index from absolute time so peaks do not "breathe" while sliding
            let idx = min(count - 1, max(0, Int(s.time.timeIntervalSince(start) / step)))
            if let ms = s.ms { acc[idx].sum += ms; acc[idx].ok += 1; acc[idx].max = Swift.max(acc[idx].max, ms) } else { acc[idx].lost += 1 }
        }
        return acc.enumerated().map { i, a in
            (start.addingTimeInterval(Double(i) * step), a.ok > 0 ? a.sum / Double(a.ok) : nil, a.ok > 0 ? a.max : nil, a.lost, a.ok + a.lost)
        }
    }

    var body: some View {
        let p = Palette.current(scheme)
        GeometryReader { geo in
            let end = samples.last?.time ?? Date()
            let b = Self.buckets(samples, end: end, window: window, width: geo.size.width)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    for ms in [30.0, 60, 150, 250] {
                        var g = Path(); let y = size.height * (1 - ms / Self.ceiling)
                        g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: size.width, y: y))
                        ctx.stroke(g, with: .color(.secondary.opacity(0.12)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    }
                    let stepX = size.width / CGFloat(max(1, b.count - 1))
                    var prev: CGPoint?
                    for (i, x) in b.enumerated() {
                        let px = CGFloat(i) * stepX
                        if x.lost > 0 {
                            let r = CGRect(x: px - 1, y: size.height - 8, width: 2.5, height: 8)
                            ctx.fill(Path(r), with: .color(p.critical))
                        }
                        guard let v = x.avg else { prev = nil; continue }
                        let pt = CGPoint(x: px, y: size.height * (1 - min(v, Self.ceiling) / Self.ceiling))
                        if let pr = prev {
                            var seg = Path(); seg.move(to: pr); seg.addLine(to: pt)
                            ctx.stroke(seg, with: .color(Self.bandColor(v, p)), lineWidth: 1.8)
                        }
                        prev = pt
                    }
                }
                Text("300 ms").font(.caption2).foregroundStyle(.secondary).padding(2)
                if let h = hover, !b.isEmpty {
                    let i = min(b.count - 1, max(0, Int((h.x / geo.size.width) * CGFloat(b.count - 1) + 0.5)))
                    let x = b[i]
                    VStack(alignment: .leading, spacing: 1) {
                        Text(NetUtil.time(x.t)).font(.caption2)
                        if let a = x.avg, let m = x.max {
                            Text(x.n > 1 ? L.s("net.ping.avgMax", "avg {0} · max {1}", NetUtil.ms(a), NetUtil.ms(m)) : NetUtil.ms(a)).font(.caption.weight(.semibold))
                        }
                        if x.lost > 0 { Text(x.n == 1 ? L.s("net.ping.noReply", "No reply") : L.s("net.ping.nLost", "{0} lost", x.lost)).font(.caption2).foregroundStyle(p.critical) }
                    }
                    .padding(5).background(RoundedRectangle(cornerRadius: 5).fill(.regularMaterial))
                    .offset(x: min(h.x + 8, geo.size.width - 120), y: 8)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase { case .active(let pt): hover = pt; case .ended: hover = nil }
            }
        }
    }
}

struct PingTool: View {
    @ObservedObject var monitor = PingMonitor.shared
    @ObservedObject var settings = SettingsStore.shared
    @ObservedObject var router = AppRouter.shared
    @ObservedObject var net = NetworkStore.shared
    @State private var host = SettingsStore.shared.settings.pingHost
    @State private var window: TimeInterval = SettingsStore.shared.value("network.pingWindow", default: 300.0)
    @State private var now = Date()

    private let windows: [(TimeInterval, String)] = [(60, "1m"), (300, "5m"), (600, "10m"), (3600, "1h"), (10800, "3h")]

    var body: some View {
        let all = monitor.samples.elements
        let visible = all.filter { $0.time >= Date().addingTimeInterval(-window) }
        let st = PingMonitor.stats(visible, sustainedOnly: monitor.sustainedOnly)
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.ping.title", "Ping monitor"), text: L.s("net.ping.subtitle", "Real-time latency chart with packet loss tracking")) {
                TextField("8.8.8.8", text: $host).textFieldStyle(.roundedBorder).frame(width: 180)
                    .help(L.s("net.ping.hostTip", "Any address or name. Your router's address checks the home network only."))
                    .onSubmit { monitor.start(host: host) }
                Button { host = "8.8.8.8" } label: { Image(systemName: "arrow.uturn.backward") }.help(L.s("net.ping.default", "Back to the default (8.8.8.8)"))
                if monitor.running {
                    if host != monitor.host { Button(L.s("net.start", "Start")) { monitor.start(host: host) } }
                    Button(L.s("core.stop", "Stop")) { monitor.stop() }
                } else {
                    Button(L.s("net.start", "Start")) { monitor.start(host: host) }.buttonStyle(.borderedProminent)
                }
            }
            HStack(spacing: 6) {
                ForEach(windows, id: \.0) { w in
                    Button(w.1) { window = w.0; SettingsStore.shared.setValue("network.pingWindow", w.0) }
                        .buttonStyle(.bordered).tint(window == w.0 ? .accentColor : nil)
                        .controlSize(.small)
                }
                Spacer()
                Toggle(L.s("net.ping.background", "Track in background (even when this window is closed)"), isOn: Binding(
                    get: { settings.settings.pingBackgroundTracking },
                    set: { v in settings.update { $0.pingBackgroundTracking = v }; if v && !monitor.running { monitor.start(host: host) } }))
                Toggle(L.s("net.ping.sustained", "Uptime counts only sustained outages (3+ lost in a row)"), isOn: $monitor.sustainedOnly)
            }
            .toggleStyle(.checkbox).font(.caption)
            if all.isEmpty && !monitor.running {
                SectionCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L.s("net.ping.introTitle", "Watch your connection over time")).font(.headline)
                        Text(L.s("net.ping.intro", "Sends one small ping per second and runs until you stop it. It uses almost no data. Outages are logged with an automatic diagnosis."))
                            .foregroundStyle(.secondary)
                        Button(L.s("net.start", "Start")) { monitor.start(host: host) }.buttonStyle(.borderedProminent)
                    }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 8) {
                    StatTile(label: L.s("net.ping.ping", "Ping"), value: NetUtil.ms(st.last).isEmpty ? "—" : NetUtil.ms(st.last), severity: st.last.map(PingMonitor.severity(ms:)) ?? (st.sent > 0 ? .critical : nil))
                    StatTile(label: L.s("net.ping.avg", "Avg"), value: NetUtil.ms(st.avg))
                    StatTile(label: L.s("net.ping.min", "Min"), value: NetUtil.ms(st.min))
                    StatTile(label: L.s("net.ping.max", "Max"), value: NetUtil.ms(st.max))
                    StatTile(label: L.s("net.ping.jitter", "Jitter"), value: NetUtil.ms(st.jitter))
                    StatTile(label: L.s("net.ping.loss", "Loss"), value: Format.percent(st.lossPercent, decimals: 1), severity: st.lossPercent == 0 ? .ok : st.lossPercent < 2 ? .warning : .critical)
                    StatTile(label: L.s("net.ping.uptime", "Uptime"), value: Format.percent(st.uptimePercent, decimals: 1), severity: PingMonitor.severity(uptime: st.uptimePercent))
                }
                SectionCard(L.s("net.ping.chart", "Latency"), subtitle: L.s("net.ping.chartSub", "Round-trip time of every ping to {0}", monitor.host)) {
                    LatencyChart(samples: visible, window: window).frame(height: 190)
                }
                SectionCard(L.s("net.ping.episodes", "Timeouts")) {
                    let isolated = st.lost - monitor.outages.reduce(0) { $0 + $1.lost }
                    if monitor.outages.isEmpty {
                        Text(isolated > 0 ? L.s("net.ping.isolated", "{0} isolated lost packets, no outage (an outage is 3 or more lost in a row).", isolated)
                                          : L.s("net.ping.noTimeouts", "No timeouts recorded this session.")).foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(monitor.outages.prefix(20)) { o in
                                HStack(alignment: .top) {
                                    StatusDot(o.inProgress ? .critical : .warning)
                                    Text("\(NetUtil.time(o.start)) – \(o.end.map(NetUtil.time) ?? L.s("net.ping.now", "now"))").monospacedDigit()
                                    Text(Format.duration(o.duration)).foregroundStyle(.secondary)
                                    Text(L.s("net.ping.nLost", "{0} lost", o.lost)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(o.diagnosis ?? (o.inProgress ? L.s("net.ping.diagnosing", "Diagnosing…") : "")).font(.callout)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            if let t = net.takeArgument(.ping) { host = t; monitor.start(host: t) }
            else if monitor.running { host = monitor.host }
        }
        .onChange(of: net.pendingArgument[.ping]) { v in if let v, let t = net.takeArgument(.ping) { _ = v; host = t; monitor.start(host: t) } }
        .onChange(of: router.cancelToken) { _ in if !settings.settings.pingBackgroundTracking { monitor.stop() } }
    }
}
