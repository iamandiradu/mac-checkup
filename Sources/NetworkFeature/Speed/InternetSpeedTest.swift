import SwiftUI
import CheckupCore

/// Counts bytes received/sent by all tasks of one URLSession.
final class ByteCounter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var received: Int64 = 0
    private var sentPerTask: [Int: Int64] = [:]
    private var sentDone: Int64 = 0
    var onComplete: (@Sendable (URLSessionTask) -> Void)?

    var total: Int64 { lock.lock(); defer { lock.unlock() }; return received + sentDone + sentPerTask.values.reduce(0, +) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); received += Int64(data.count); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); sentPerTask[task.taskIdentifier] = totalBytesSent; lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if let s = sentPerTask.removeValue(forKey: task.taskIdentifier) { sentDone += s }
        lock.unlock()
        onComplete?(task)
    }
}

struct SpeedPoint: Equatable { var t: Double; var mbps: Double }

@MainActor
final class InternetSpeedStore: ObservableObject {
    static let shared = InternetSpeedStore()

    enum Phase: Equatable { case idle, ping, download, upload, done, failed(String), cancelled }

    static let downloadURLs = ["https://speed.cloudflare.com/__down?bytes=100000000", "https://link.testfile.org/150MB", "https://proof.ovh.net/files/10Mb.dat"]
    static let uploadURLs = ["https://speed.cloudflare.com/__up", "https://httpbin.org/post"]
    static let phaseSeconds = 20.0

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var ping: Double?
    @Published private(set) var jitter: Double?
    @Published private(set) var current: Double = 0
    @Published private(set) var downPoints: [SpeedPoint] = []
    @Published private(set) var upPoints: [SpeedPoint] = []
    @Published private(set) var bytesUsed: Int64 = 0
    @Published private(set) var server: String?
    @Published private(set) var history: [SpeedRecord] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var rpm: Int?
    @Published private(set) var rpmRunning = false
    private var task: Task<Void, Never>?
    private var session: URLSession?

    var running: Bool { [.ping, .download, .upload].contains(phase) }
    var downAvg: Double? { let v = downPoints.map(\.mbps); return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
    var upAvg: Double? { let v = upPoints.map(\.mbps); return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
    var downPeak: Double { SpeedMath.sustainedPeak(downPoints.map(\.mbps)) }
    var upPeak: Double { SpeedMath.sustainedPeak(upPoints.map(\.mbps)) }

    func start() {
        guard !running else { return }
        downPoints = []; upPoints = []; ping = nil; jitter = nil; current = 0; bytesUsed = 0; progress = 0; server = nil
        task = Task { await self.runAll() }
    }

    func stop() {
        task?.cancel(); session?.invalidateAndCancel(); session = nil
        phase = .cancelled; current = 0
    }

    private func runAll() async {
        phase = .ping
        guard let base = await pickServer() else { phase = .failed(L.s("net.speed.noServer", "Could not reach any test server.")); return }
        server = base.host
        var pings: [Double] = []
        for _ in 0..<10 {
            if Task.isCancelled { return }
            if let ms = await ICMPPinger.pingAsync(base.host ?? "", timeout: 1).ms { pings.append(ms) }
            else if let ms = await httpPing(base) { pings.append(ms) }
        }
        if !pings.isEmpty { ping = pings.sorted()[pings.count / 2]; jitter = SpeedMath.jitter(pings) }
        if Task.isCancelled { return }

        phase = .download
        await measure(streams: 4, upload: false, url: base)
        if Task.isCancelled { return }
        phase = .upload
        let up = await pickUpload()
        if let up { await measure(streams: 3, upload: true, url: up) }
        if Task.isCancelled { return }
        current = 0
        phase = downPoints.isEmpty ? .failed(L.s("net.speed.failed", "Test failed — check the connection.")) : .done
        if phase == .done {
            let rec = SpeedRecord(date: Date(), kind: "internet", downMbps: downAvg, upMbps: upAvg, pingMs: ping, jitterMs: jitter, server: server, bytesUsed: bytesUsed)
            rec.save()
            history.insert(rec, at: 0)
            ActivityLog.shared.add(tool: L.s("net.tab.speed", "Speed test"),
                            note: L.s("net.speed.logNote", "Down {0} · Up {1} · Ping {2}", NetUtil.mbps(downAvg ?? 0), NetUtil.mbps(upAvg ?? 0), NetUtil.ms(ping)), kind: .info)
        }
    }

    private func pickServer() async -> URL? {
        for s in Self.downloadURLs {
            guard let u = URL(string: s) else { continue }
            var r = URLRequest(url: u, timeoutInterval: 5); r.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            if let (_, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) { return u }
        }
        return nil
    }

    private func pickUpload() async -> URL? {
        for s in Self.uploadURLs {
            guard let u = URL(string: s) else { continue }
            var r = URLRequest(url: u, timeoutInterval: 5); r.httpMethod = "POST"
            if let (_, resp) = try? await URLSession.shared.upload(for: r, from: Data(count: 1024)), let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) { return u }
        }
        return nil
    }

    private func httpPing(_ u: URL) async -> Double? {
        var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
        if u.host == "speed.cloudflare.com" { c?.queryItems = [URLQueryItem(name: "bytes", value: "0")] }
        guard let url = c?.url else { return nil }
        let t0 = Date()
        var r = URLRequest(url: url, timeoutInterval: 3); r.httpMethod = "HEAD"
        guard (try? await URLSession.shared.data(for: r)) != nil else { return nil }
        return Date().timeIntervalSince(t0) * 1000
    }

    private func measure(streams: Int, upload: Bool, url: URL) async {
        let counter = ByteCounter()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpMaximumConnectionsPerHost = streams
        let s = URLSession(configuration: cfg, delegate: counter, delegateQueue: nil)
        session = s
        let body = upload ? Data((0..<(4 << 20)).map { _ in UInt8.random(in: 0...255) }) : Data()
        let stopFlag = CancelFlag()
        @Sendable func launch() {
            guard !stopFlag.value else { return }
            var r = URLRequest(url: url, timeoutInterval: 30)
            if upload {
                r.httpMethod = "POST"; r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                s.uploadTask(with: r, from: body).resume()
            } else { s.dataTask(with: r).resume() }
        }
        counter.onComplete = { _ in launch() }
        for _ in 0..<streams { launch() }
        let start = Date()
        var lastBytes: Int64 = 0
        var raw: [Double] = []
        let base = bytesUsed
        while Date().timeIntervalSince(start) < Self.phaseSeconds, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let b = counter.total
            raw.append(Double(b - lastBytes) * 8 / 0.25 / 1_000_000)
            lastBytes = b
            let v = SpeedMath.smooth(raw, window: 8).last ?? 0
            let p = SpeedPoint(t: Date().timeIntervalSince(start), mbps: v)
            if upload { upPoints.append(p) } else { downPoints.append(p) }
            current = v
            bytesUsed = base + b
            progress = ((upload ? 1 : 0) + min(1, p.t / Self.phaseSeconds)) / 2
        }
        stopFlag.set()
        s.invalidateAndCancel()
        if session === s { session = nil }
    }

    /// Apple's own measurement (networkQuality); user-started, uses data too.
    func runRPM() {
        rpmRunning = true
        Task {
            let r = await CommandRunner.run("/usr/bin/networkQuality", ["-c"], timeout: 90)
            rpm = SpeedMath.parseNetworkQuality(r.stdout)?.rpm
            rpmRunning = false
        }
    }

    var phaseText: String {
        switch phase {
        case .idle: L.s("net.speed.idle", "Press Start to measure.")
        case .ping: L.s("net.speed.ping", "Measuring latency (ping)…")
        case .download: L.s("net.speed.download", "Measuring download…")
        case .upload: L.s("net.speed.upload", "Measuring upload…")
        case .done: L.s("net.speed.complete", "Complete")
        case .failed(let s): s
        case .cancelled: L.s("net.speed.cancelled", "Cancelled.")
        }
    }
}

/// Segmented pseudo-log gauge (0-50-100-300-500-750-1000 Mbps).
struct SpeedGauge: View {
    let title: String
    let value: Double
    let active: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let ticks = SpeedMath.ticks(for: value)
        let frac = SpeedMath.gaugeFraction(value, ticks: ticks)
        VStack(spacing: 4) {
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height * 0.9)
                let r = min(size.width / 2, size.height * 0.9) - 8
                let segs = 30
                for i in 0..<segs {
                    let a0 = Double.pi + Double(i) / Double(segs) * Double.pi
                    let a1 = a0 + Double.pi / Double(segs) * 0.8
                    var p = Path(); p.addArc(center: c, radius: r, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                    let on = Double(i) / Double(segs) < frac
                    ctx.stroke(p, with: .color(on ? theme.chart : .secondary.opacity(0.2)), style: StrokeStyle(lineWidth: 10, lineCap: .butt))
                }
                for (i, t) in ticks.enumerated() {
                    let a = Double.pi + Double(i) / Double(ticks.count - 1) * Double.pi
                    let pt = CGPoint(x: c.x + CGFloat(cos(a)) * (r - 20), y: c.y + CGFloat(sin(a)) * (r - 20))
                    ctx.draw(Text(t >= 1000 ? "\(Int(t / 1000))G" : "\(Int(t))").font(.system(size: 9)).foregroundColor(.secondary), at: pt)
                }
            }
            .frame(height: 130)
            Text(value > 0 ? NetUtil.mbps(value) : "—").font(.title2.weight(.semibold).monospacedDigit()).opacity(active || value > 0 ? 1 : 0.5)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct SpeedLiveChart: View {
    let down: [SpeedPoint]
    let up: [SpeedPoint]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Palette.current(scheme)
        Canvas { ctx, size in
            let top = ChartScale.niceMax(max(100, (down + up).map(\.mbps).max() ?? 0))
            for (pts, color) in [(down, p.ok), (up, Color.purple)] where pts.count > 1 {
                var path = Path()
                for (i, pt) in pts.enumerated() {
                    let x = size.width * CGFloat(pt.t / InternetSpeedStore.phaseSeconds)
                    let y = size.height * (1 - CGFloat(pt.mbps / top))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(path, with: .color(color), lineWidth: 1.8)
            }
            ctx.draw(Text(NetUtil.mbps(top)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 2, y: 2), anchor: .topLeading)
            ctx.draw(Text("20 s").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: size.width - 2, y: size.height - 2), anchor: .bottomTrailing)
        }
        .frame(height: 140)
    }
}

struct SpeedTool: View {
    @ObservedObject private var store = InternetSpeedStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.speed.title", "Internet Speed Test"), text: L.s("net.speed.intro", "Download · Upload · Ping · Jitter")) {
                if store.running { Button(L.s("net.stop", "Stop")) { store.stop() } }
                else { Button(L.s("net.speed.start", "Start")) { store.start() }.keyboardShortcut(.defaultAction) }
            }
            if store.phase == .idle {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.s("net.speed.card1", "Measures download and upload speed, ping and jitter against a nearby server. Takes about 1 minute."))
                    Text(L.s("net.speed.card2", "Data use grows with the speed (about 300 MB at 100 Mbps)."))
                    EndpointNote(text: L.s("net.speed.endpoints", "Servers: speed.cloudflare.com, link.testfile.org, proof.ovh.net (download); speed.cloudflare.com, httpbin.org (upload)."))
                }.font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                SpeedGauge(title: L.s("net.speed.down", "Download"), value: store.phase == .download ? store.current : (store.downAvg ?? 0), active: store.phase == .download)
                SpeedGauge(title: L.s("net.speed.up", "Upload"), value: store.phase == .upload ? store.current : (store.upAvg ?? 0), active: store.phase == .upload)
            }
            HStack(spacing: 10) {
                StatTile(label: L.s("net.speed.pingLabel", "Ping"), value: NetUtil.ms(store.ping))
                StatTile(label: L.s("net.speed.jitter", "Jitter"), value: NetUtil.ms(store.jitter))
                StatTile(label: L.s("net.speed.dataUsed", "Data used"), value: Format.bytes(Double(store.bytesUsed)))
                StatTile(label: L.s("net.speed.server", "Server"), value: store.server ?? "—")
            }
            HStack {
                if store.running { ProgressView(value: store.progress).frame(width: 160) }
                Text(store.phaseText).foregroundStyle(.secondary)
            }
            SectionCard(L.s("net.speed.chart", "Speed over time — live while the test runs")) {
                VStack(alignment: .leading, spacing: 6) {
                    SpeedLiveChart(down: store.downPoints, up: store.upPoints)
                    HStack(spacing: 16) {
                        Text(L.s("net.speed.downFig", "Down: peak {0} · average {1}", NetUtil.mbps(store.downPeak), NetUtil.mbps(store.downAvg ?? 0)))
                        Text(L.s("net.speed.upFig", "Up: peak {0} · average {1}", NetUtil.mbps(store.upPeak), NetUtil.mbps(store.upAvg ?? 0)))
                    }.font(.callout).monospacedDigit()
                }
            }
            HStack {
                Button(store.rpmRunning ? L.s("net.speed.rpmRunning", "Measuring responsiveness…") : L.s("net.speed.rpm", "Apple responsiveness (RPM)")) { store.runRPM() }
                    .disabled(store.rpmRunning || store.running)
                if let r = store.rpm { Text(L.s("net.speed.rpmValue", "{0} RPM — Apple's networkQuality measurement (higher is better)", r)).font(.callout) }
            }
            if !store.history.isEmpty {
                SectionCard(L.s("net.speed.history", "Earlier tests — this session")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.history, id: \.date) { h in
                            Text("\(NetUtil.time(h.date))  ↓ \(NetUtil.mbps(h.downMbps ?? 0))  ↑ \(NetUtil.mbps(h.upMbps ?? 0))  \(NetUtil.ms(h.pingMs))").font(.callout.monospaced())
                        }
                    }
                }
            }
        }
        .onAppear { if NetworkStore.shared.takeArgument(.speed) == "start" { store.start() } }
    }
}
