import Foundation
import AppKit
import Security
import Darwin
import CheckupCore

/// Code-signature risk flag for an executable (unsigned / ad-hoc from an unusual place). Cached per path.
enum AppRisk {
    private static var cache: [String: Bool] = [:]
    private static let lock = NSLock()

    /// Unusual places for a program to run from (Downloads, temporary folders, App Translocation). Pure.
    static func isUnusualLocation(_ path: String) -> Bool {
        let p = path.lowercased()
        return p.contains("/downloads/") || p.hasPrefix("/tmp/") || p.hasPrefix("/private/tmp/") || p.contains("/private/var/folders/")
            || p.contains("/apptranslocation/") || p.hasPrefix("/volumes/") && p.contains(".dmg")
    }

    /// True when the binary is unsigned, or ad-hoc signed and running from an unusual place. Never "malware detection".
    static func isFlagged(path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/System/"), !path.hasPrefix("/usr/"), !path.hasPrefix("/sbin/"), !path.hasPrefix("/bin/") else { return false }
        lock.lock(); if let c = cache[path] { lock.unlock(); return c }; lock.unlock()
        var flagged = false
        var code: SecStaticCode?
        if SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code {
            let valid = SecStaticCodeCheckValidityWithErrors(code, SecCSFlags(rawValue: 0), nil, nil) == errSecSuccess
            var info: CFDictionary?
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            let dict = info as? [String: Any] ?? [:]
            let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            let adhoc = flags & 0x0002 != 0   // kSecCodeSignatureAdhoc
            let hasIdentity = dict[kSecCodeInfoIdentifier as String] != nil
            if !valid || !hasIdentity { flagged = true }
            else if adhoc && isUnusualLocation(path) { flagged = true }
        } else {
            flagged = true
        }
        lock.lock(); cache[path] = flagged; lock.unlock()
        return flagged
    }
}

/// Process path helpers (libproc).
enum ProcInfo {
    static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }
}

/// Per-remote totals of one process (for the detail window).
struct RemoteStat: Identifiable, Equatable, Sendable {
    var host: String
    var port: Int?
    var proto: String
    var bytesIn: UInt64
    var bytesOut: UInt64
    var lastActivity: Date
    var id: String { "\(proto)|\(host)|\(port ?? 0)" }
}

/// One row of the Apps table (a process, or an app with its helpers when grouped).
struct AppNetRow: Identifiable, Equatable {
    var id: String                 // "pid:<n>" or "app:<bundle path or name>"
    var name: String
    var pids: [Int32]
    var path: String?
    var bundlePath: String?
    var downBps: Double
    var upBps: Double
    var totalIn: UInt64
    var totalOut: UInt64
    var connections: Int
    var listening: Int
    var remotes: [AppConnection]
    var ended: Bool
    var flagged: Bool
    var firstSeen: Date

    /// Busiest remote end (most bytes), if any.
    var busiest: AppConnection? { remotes.max { ($0.bytesIn + $0.bytesOut) < ($1.bytesIn + $1.bytesOut) } }
    var identity: String { bundlePath ?? path ?? name }
}

/// Live per-app network usage from nettop (the same NetworkStatistics source Activity Monitor uses), unprivileged.
/// Runs only while something needs it (Apps tab, top-apps card, detail window, alerts) and stops 3 minutes after the last user.
final class AppUsageStore: ObservableObject {
    static let shared = AppUsageStore()

    enum Source: Equatable { case nettop, netstatOnly, unavailable }

    @Published private(set) var rows: [AppNetRow] = []          // one per process
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var source: Source = .nettop
    @Published private(set) var running = false
    @Published private(set) var errorText: String?

    /// Per-pid history of (down, up) bytes/s, newest last, 5 minutes at the sampling rate.
    private(set) var history: [Int32: RingBuffer<(Double, Double)>] = [:]
    /// Per-pid remote totals and last activity.
    private(set) var remoteStats: [Int32: [String: RemoteStat]] = [:]
    /// Time each pid was first seen in this session.
    private(set) var firstSeen: [Int32: Date] = [:]

    private var users: Set<String> = []
    private var timer: DispatchSourceTimer?
    private var stopWork: DispatchWorkItem?
    private let queue = DispatchQueue(label: "MacCheckup.appusage", qos: .utility)
    /// Guards `history` and `remoteStats`, written on the sampler queue and read from the main thread.
    private let dataLock = NSLock()
    private var previous: [AppTraffic] = []
    private var previousTime: Date?
    private var ended: [Int32: (AppNetRow, Date)] = [:]
    private var bundleCache: [String: String?] = [:]
    private var lastRows: [AppNetRow] = []
    var interval: TimeInterval = 2
    /// Called on the sampler queue after every sample (alerts).
    var onSample: (([AppNetRow]) -> Void)?

    static let historyCapacity = 150   // 5 min at 2 s

    func acquire(_ user: String) {
        DispatchQueue.main.async {
            self.users.insert(user)
            self.stopWork?.cancel(); self.stopWork = nil
            self.startTimer()
        }
    }

    func release(_ user: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.users.remove(user)
            guard self.users.isEmpty else { return }
            let w = DispatchWorkItem { [weak self] in self?.stopTimer() }
            self.stopWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: w)
        }
    }

    func refreshNow() { queue.async { self.sample() } }

    private func startTimer() {
        guard timer == nil else { return }
        running = true
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.sample() }
        timer = t
        t.resume()
    }

    private func stopTimer() {
        timer?.cancel(); timer = nil
        running = false
        queue.async { self.previous = []; self.previousTime = nil }
    }

    private func bundle(for path: String?) -> String? {
        guard let path else { return nil }
        if let c = bundleCache[path] { return c }
        let b = ProcessSampler.appBundlePath(for: path)
        bundleCache[path] = b
        return b
    }

    /// One sample (sampler queue).
    private func sample() {
        let now = Date()
        let r = CommandRunner.runSync("/usr/bin/nettop", ["-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out,state"], timeout: 8)
        var procs: [AppTraffic] = []
        var conns: [AppConnection] = []
        var src: Source = .nettop
        if r.ok && !r.stdout.isEmpty {
            procs = NettopParser.parseProcesses(r.stdout)
            conns = NettopParser.parseConnections(r.stdout)
        } else {
            // fallback: TCP connections with byte counters from netstat (UDP not counted)
            let ns = CommandRunner.runSync("/usr/sbin/netstat", ["-anv", "-p", "tcp"], timeout: 8)
            let entries = ConnectionsParser.netstat(ns.stdout)
            if entries.isEmpty { src = .unavailable } else { src = .netstatOnly }
            var byPid: [Int32: AppTraffic] = [:]
            for e in entries {
                guard let pid = e.pid else { continue }
                var t = byPid[pid] ?? AppTraffic(pid: pid, name: e.processName ?? "PID \(pid)", bytesIn: 0, bytesOut: 0)
                t.bytesIn += e.rxBytes ?? 0; t.bytesOut += e.txBytes ?? 0
                byPid[pid] = t
                conns.append(AppConnection(pid: pid, processName: t.name, proto: e.proto, localHost: e.localHost, localPort: e.localPort,
                                           remoteHost: e.remoteHost, remotePort: e.remotePort, state: e.state.capitalized,
                                           bytesIn: e.rxBytes ?? 0, bytesOut: e.txBytes ?? 0))
            }
            procs = Array(byPid.values)
        }
        let dt = previousTime.map { now.timeIntervalSince($0) } ?? 0
        let rates = NettopParser.rates(previous: previous, current: procs, dt: dt)
        var rateByPid: [Int32: AppRate] = [:]
        for x in rates { rateByPid[x.pid] = x }
        previous = procs; previousTime = now

        var connsByPid: [Int32: [AppConnection]] = [:]
        for c in conns where !c.isLoopbackOnly { connsByPid[c.pid, default: []].append(c) }

        var out: [AppNetRow] = []
        var alive = Set<Int32>()
        for p in procs {
            let pc = connsByPid[p.pid] ?? []
            // skip processes that only ever talked to themselves (loopback) and have no traffic
            if pc.isEmpty && p.bytesIn == 0 && p.bytesOut == 0 { continue }
            alive.insert(p.pid)
            let path = ProcInfo.path(p.pid)
            if firstSeen[p.pid] == nil { firstSeen[p.pid] = now }
            let rate = rateByPid[p.pid]
            let remotes = pc.filter(\.hasRemote)
            var row = AppNetRow(id: "pid:\(p.pid)", name: path.map { ($0 as NSString).lastPathComponent } ?? p.name, pids: [p.pid], path: path,
                                bundlePath: bundle(for: path), downBps: rate?.downBps ?? 0, upBps: rate?.upBps ?? 0,
                                totalIn: p.bytesIn, totalOut: p.bytesOut,
                                connections: pc.filter { $0.state.lowercased() == "established" || ($0.isUDP && $0.hasRemote) }.count,
                                listening: pc.filter(\.isListening).count, remotes: remotes, ended: false,
                                flagged: path.map(AppRisk.isFlagged(path:)) ?? false, firstSeen: firstSeen[p.pid] ?? now)
            if let b = row.bundlePath { row.name = FileManager.default.displayName(atPath: b).replacingOccurrences(of: ".app", with: "") }
            if row.name.isEmpty { row.name = p.name }
            out.append(row)

            var h = history[p.pid] ?? RingBuffer(capacity: Self.historyCapacity)
            h.append((row.downBps, row.upBps))
            dataLock.withLock { history[p.pid] = h }
            var rs = remoteStats[p.pid] ?? [:]
            for c in remotes {
                let key = "\(c.proto)|\(c.remoteHost)|\(c.remotePort ?? 0)"
                let prev = rs[key]
                let changed = prev == nil || prev!.bytesIn != c.bytesIn || prev!.bytesOut != c.bytesOut
                rs[key] = RemoteStat(host: c.remoteHost, port: c.remotePort, proto: c.proto, bytesIn: max(c.bytesIn, prev?.bytesIn ?? 0),
                                     bytesOut: max(c.bytesOut, prev?.bytesOut ?? 0), lastActivity: changed ? now : (prev?.lastActivity ?? now))
            }
            if rs.count > 400 { rs = Dictionary(uniqueKeysWithValues: rs.sorted { $0.value.lastActivity > $1.value.lastActivity }.prefix(400).map { ($0.key, $0.value) }) }
            dataLock.withLock { remoteStats[p.pid] = rs }
        }
        // short-lived processes stay as "ended" for a minute
        for row in lastRows where !row.ended {
            if let pid = row.pids.first, !alive.contains(pid) { ended[pid] = (row, now) }
        }
        for (pid, entry) in ended {
            if now.timeIntervalSince(entry.1) > 60 || alive.contains(pid) { ended[pid] = nil; continue }
            var e = entry.0; e.ended = true; e.downBps = 0; e.upBps = 0; e.connections = 0
            out.append(e)
        }
        dataLock.withLock {
            for pid in history.keys where !alive.contains(pid) && ended[pid] == nil { history[pid] = nil; remoteStats[pid] = nil }
        }

        lastRows = out
        ReverseDNS.shared.prefetch(out.compactMap { $0.busiest?.remoteHost })
        onSample?(out)
        let final = out
        DispatchQueue.main.async {
            self.rows = final
            self.lastUpdate = now
            self.source = src
            self.errorText = src == .unavailable ? (r.stderr.isEmpty ? nil : r.stderr) : nil
        }
    }

    /// Groups processes by app bundle (helpers folded into their parent .app). Pure.
    static func group(_ rows: [AppNetRow]) -> [AppNetRow] {
        var groups: [String: AppNetRow] = [:]
        var order: [String] = []
        for r in rows {
            let key = r.bundlePath ?? r.path ?? r.name
            if var g = groups[key] {
                g.pids += r.pids
                g.downBps += r.downBps; g.upBps += r.upBps
                g.totalIn += r.totalIn; g.totalOut += r.totalOut
                g.connections += r.connections; g.listening += r.listening
                g.remotes += r.remotes
                g.ended = g.ended && r.ended
                g.flagged = g.flagged || r.flagged
                g.firstSeen = min(g.firstSeen, r.firstSeen)
                groups[key] = g
            } else {
                var g = r
                g.id = "app:\(key)"
                groups[key] = g
                order.append(key)
            }
        }
        return order.compactMap { groups[$0] }
    }

    /// Combined history of several pids (detail window).
    func combinedHistory(pids: [Int32]) -> [(Double, Double)] {
        // a lock, not queue.sync: the sampler queue can be inside a nettop call for several seconds
        let series = dataLock.withLock { pids.compactMap { history[$0]?.elements } }
        guard let longest = series.map(\.count).max(), longest > 0 else { return [] }
        return (0..<longest).map { i in
            var d = 0.0, u = 0.0
            for s in series { let off = longest - s.count; if i >= off { d += s[i - off].0; u += s[i - off].1 } }
            return (d, u)
        }
    }

    func remotes(pids: [Int32]) -> [RemoteStat] {
        dataLock.withLock { pids.flatMap { remoteStats[$0].map { Array($0.values) } ?? [] } }.sorted { $0.lastActivity > $1.lastActivity }
    }
}
