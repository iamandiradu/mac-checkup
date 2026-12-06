import Foundation
import AppKit
@preconcurrency import CheckupCore

/// One process row with rates derived from consecutive samples.
struct ProcRow: Identifiable, Equatable, Sendable {
    var pid: Int32
    var ppid: Int32
    var uid: UInt32
    var name: String
    var path: String
    var cpu: Double?
    var footprint: UInt64?
    var diskReadBps: Double?
    var diskWriteBps: Double?
    var energyWatts: Double?
    var startTime: Date?
    /// CPU/memory came from the setuid `ps` fallback (no disk/energy detail).
    var limited = false
    var isNew = false
    var signature: SignatureKind?
    var id: Int32 { pid }

    var isOtherUser: Bool { uid != getuid() }
    var bundlePath: String? { ProcessSampler.appBundlePath(for: path) }
    /// macOS's own programs (shown as "system").
    var isSystem: Bool {
        path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/")
            || path.hasPrefix("/Library/Apple/") || pid <= 1
    }
    var isUnsignedFlag: Bool {
        guard let s = signature else { return false }
        return (s == .unsigned || s == .adHoc || s == .invalid) && path != Bundle.main.executablePath
    }
}

/// One row of the Apps tab: an app with its helper processes summed.
struct ProcGroupRow: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var bundlePath: String?
    var mainPID: Int32
    var pids: [Int32]
    var cpu: Double
    var footprint: UInt64
    var diskBps: Double
    var energyWatts: Double
}

enum ProcessTab: String, CaseIterable, Sendable {
    case apps, background, all
    var title: String {
        switch self {
        case .apps: return L.s("soft.proc.tab.apps", "Apps")
        case .background: return L.s("soft.proc.tab.bg", "Background")
        case .all: return L.s("soft.proc.tab.all", "All")
        }
    }
}

enum ProcessGrouping {
    /// Processes that never adopt other programs as helpers.
    static let neverAdopt: Set<String> = ["launchd", "loginwindow", "Finder", "Dock", "WindowServer", "kernel_task",
                                          "zsh", "bash", "sh", "fish", "login", "Terminal", "iTerm2", "sshd", "tmux", "screen"]

    /// Pure: owner app pid for every process. A process belongs to an app when its executable is inside that app's
    /// bundle, or (windowless) when its nearest ancestor that is an app owns it. Shells and system hosts never adopt.
    static func owners(rows: [ProcRow], appPIDs: [Int32: String]) -> [Int32: Int32] {
        var byPID: [Int32: ProcRow] = [:]
        for r in rows { byPID[r.pid] = r }
        var bundleOwner: [String: Int32] = [:]
        for (pid, _) in appPIDs { if let b = byPID[pid]?.bundlePath { bundleOwner[b] = bundleOwner[b].map { min($0, pid) } ?? pid } }
        var out: [Int32: Int32] = [:]
        for r in rows {
            if appPIDs[r.pid] != nil { out[r.pid] = r.pid; continue }
            if let b = r.bundlePath, let owner = bundleOwner[b] { out[r.pid] = owner; continue }
            // Walk up the parent chain (max 8 steps).
            var cur = r.ppid
            var steps = 0
            while cur > 1, steps < 8, let p = byPID[cur] {
                if neverAdopt.contains(p.name) { break }
                if appPIDs[cur] != nil { out[r.pid] = cur; break }
                cur = p.ppid
                steps += 1
            }
        }
        return out
    }

    /// Pure: Apps tab rows (app + helpers summed), sorted by CPU.
    static func appGroups(rows: [ProcRow], appPIDs: [Int32: String]) -> [ProcGroupRow] {
        let own = owners(rows: rows, appPIDs: appPIDs)
        var groups: [Int32: ProcGroupRow] = [:]
        var byPID: [Int32: ProcRow] = [:]
        for r in rows { byPID[r.pid] = r }
        for r in rows {
            guard let owner = own[r.pid], let name = appPIDs[owner] else { continue }
            var g = groups[owner] ?? ProcGroupRow(id: "app:\(owner)", name: name, bundlePath: byPID[owner]?.bundlePath, mainPID: owner,
                                                  pids: [], cpu: 0, footprint: 0, diskBps: 0, energyWatts: 0)
            g.pids.append(r.pid)
            g.cpu += r.cpu ?? 0
            g.footprint += r.footprint ?? 0
            g.diskBps += (r.diskReadBps ?? 0) + (r.diskWriteBps ?? 0)
            g.energyWatts += r.energyWatts ?? 0
            groups[owner] = g
        }
        return groups.values.sorted { $0.cpu > $1.cpu }
    }

    /// Pure: parent → children map for the tree view.
    static func tree(_ rows: [ProcRow]) -> [Int32: [Int32]] {
        let pids = Set(rows.map(\.pid))
        var out: [Int32: [Int32]] = [:]
        for r in rows where pids.contains(r.ppid) && r.ppid != r.pid { out[r.ppid, default: []].append(r.pid) }
        for k in out.keys { out[k]?.sort() }
        return out
    }

    /// Pure: depth-first order with depth, starting at roots (processes whose parent is not in the list or is launchd).
    static func flattenTree(_ rows: [ProcRow]) -> [(row: ProcRow, depth: Int)] {
        let children = tree(rows)
        var byPID: [Int32: ProcRow] = [:]
        for r in rows { byPID[r.pid] = r }
        let roots = rows.filter { byPID[$0.ppid] == nil || $0.ppid == $0.pid }.map(\.pid).sorted()
        var out: [(ProcRow, Int)] = []
        var visited = Set<Int32>()
        func visit(_ pid: Int32, _ depth: Int) {
            guard visited.insert(pid).inserted, let r = byPID[pid] else { return }
            out.append((r, depth))
            for c in children[pid] ?? [] { visit(c, depth + 1) }
        }
        roots.forEach { visit($0, 0) }
        for r in rows where !visited.contains(r.pid) { visit(r.pid, 0) }
        return out
    }
}

/// Executables seen on this Mac before (known-processes.json). Seeded silently on the first run.
final class KnownProcesses {
    private var known: Set<String>
    private let url: URL
    private var dirty = false
    let seeded: Bool

    init(url: URL = SoftFiles.knownProcesses) {
        self.url = url
        if let list = AppPaths.readJSON([String].self, from: url) { known = Set(list); seeded = true }
        else { known = []; seeded = false }
    }

    /// Returns true when the path was not known (and remembers it). During seeding nothing is reported new.
    func observe(_ path: String, seeding: Bool) -> Bool {
        guard !path.isEmpty, !known.contains(path) else { return false }
        known.insert(path)
        dirty = true
        return !seeding
    }

    func save() {
        guard dirty else { return }
        dirty = false
        try? AppPaths.writeJSON(Array(known).sorted(), to: url)
    }
}

/// Live process list shared by the Processes page. Samples on a utility queue at the chosen rate.
@MainActor
final class ProcessStore: ObservableObject {
    static let shared = ProcessStore()

    @Published private(set) var processes: [ProcRow] = []
    @Published private(set) var groups: [ProcGroupRow] = []
    @Published private(set) var suspended: Set<Int32> = []
    @Published private(set) var newPaths: Set<String> = []
    @Published private(set) var tick = 0
    @Published var interval: Double = 2 { didSet { if isRunning { restartTimer() } } }

    private(set) var isRunning = false
    private var timer: Timer?
    private let queue = DispatchQueue(label: "maccheckup.software.processes", qos: .utility)
    private let sampler = ProcessSampler()
    private var previous: [Int32: (read: UInt64, write: UInt64, energy: UInt64?, time: TimeInterval, start: Date?)] = [:]
    private var history: [Int32: RingBuffer<Double>] = [:]
    private var memHistory: [Int32: RingBuffer<Double>] = [:]
    private let known = KnownProcesses()
    private var seedingKnown = false
    private var users = 0

    init() {
        interval = SettingsStore.shared.value("software.proc.interval", default: max(1, SettingsStore.shared.settings.updateSpeed.sensorInterval * 2))
        seedingKnown = !known.seeded
        suspended = Set(PausedProcesses.shared.entries.map(\.pid))
    }

    /// Balanced: each visible consumer calls start/stop.
    func start() {
        users += 1
        guard !isRunning else { return }
        isRunning = true
        sampleNow()
        restartTimer()
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        isRunning = false
        timer?.invalidate(); timer = nil
        known.save()
    }

    func setInterval(_ v: Double) {
        interval = v
        SettingsStore.shared.setValue("software.proc.interval", v)
    }

    private func restartTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleNow() }
        }
    }

    func cpuHistory(_ pid: Int32) -> [Double?] { history[pid]?.elements.map { Optional($0) } ?? [] }
    func memoryHistory(_ pid: Int32) -> [Double?] { memHistory[pid]?.elements.map { Optional($0) } ?? [] }
    func row(_ pid: Int32) -> ProcRow? { processes.first { $0.pid == pid } }

    private var sampling = false

    func sampleNow() {
        guard !sampling else { return }
        sampling = true
        let sampler = self.sampler
        queue.async { [weak self] in
            let samples = sampler.sample()
            let missing = samples.contains { $0.cpuPercent == nil && $0.footprintBytes == nil }
            let ps = missing ? PsParser.pcpuRss(CommandRunner.runSync("/bin/ps", ["-axo", "pid=,pcpu=,rss="], timeout: 5).stdout) : [:]
            // Signatures are read here, off the main thread, with a per-tick budget; CodeSigning caches them.
            var budget = 25
            var signatures: [String: SignatureKind] = [:]
            for s in samples where !s.path.isEmpty && signatures[s.path] == nil {
                if let k = CodeSigning.cachedKind(path: s.path) { signatures[s.path] = k; continue }
                guard budget > 0 else { continue }
                budget -= 1
                signatures[s.path] = CodeSigning.info(path: s.path).kind
            }
            DispatchQueue.main.async { self?.apply(samples, ps: ps, signatures: signatures) }
        }
    }

    private func apply(_ samples: [ProcessSample], ps: [Int32: (pcpu: Double, rss: UInt64)], signatures: [String: SignatureKind]) {
        sampling = false
        let now = ProcessInfo.processInfo.systemUptime
        var rows: [ProcRow] = []
        rows.reserveCapacity(samples.count)
        var next = previous
        next.removeAll(keepingCapacity: true)
        var newOnes = newPaths
        for s in samples {
            var r = ProcRow(pid: s.pid, ppid: s.parentPID, uid: s.uid, name: s.name, path: s.path,
                            cpu: s.cpuPercent, footprint: s.footprintBytes, startTime: s.startTime)
            if s.footprintBytes == nil, let p = ps[s.pid] { r.cpu = p.pcpu; r.footprint = p.rss; r.limited = true }
            if let rd = s.diskReadBytes, let wr = s.diskWriteBytes {
                if let prev = previous[s.pid], prev.start == s.startTime, now > prev.time {
                    let dt = now - prev.time
                    r.diskReadBps = Double(rd &- prev.read) / dt
                    r.diskWriteBps = Double(wr &- prev.write) / dt
                    if let e = s.energyNJ, let pe = prev.energy, e >= pe { r.energyWatts = Double(e - pe) / 1e9 / dt }
                    if rd < prev.read { r.diskReadBps = nil }
                    if wr < prev.write { r.diskWriteBps = nil }
                }
                next[s.pid] = (rd, wr, s.energyNJ, now, s.startTime)
            }
            r.signature = signatures[s.path]
            if known.observe(s.path, seeding: seedingKnown) { newOnes.insert(s.path) }
            r.isNew = newOnes.contains(s.path)
            rows.append(r)
            var h = history[s.pid] ?? RingBuffer<Double>(capacity: 60)
            h.append(r.cpu ?? 0)
            history[s.pid] = h
            var m = memHistory[s.pid] ?? RingBuffer<Double>(capacity: 60)
            m.append(Double(r.footprint ?? 0))
            memHistory[s.pid] = m
        }
        seedingKnown = false
        previous = next
        let alive = Set(rows.map(\.pid))
        history = history.filter { alive.contains($0.key) }
        memHistory = memHistory.filter { alive.contains($0.key) }
        var appPIDs: [Int32: String] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            appPIDs[a.processIdentifier] = a.localizedName ?? a.bundleURL?.deletingPathExtension().lastPathComponent ?? "?"
        }
        processes = rows
        groups = ProcessGrouping.appGroups(rows: rows, appPIDs: appPIDs)
        newPaths = newOnes
        suspended = Set(PausedProcesses.shared.entries.map(\.pid)).intersection(alive)
        tick += 1
        if tick % 30 == 0 { known.save() }
    }

    /// Display name of this app while a stress test runs elsewhere in the app.
    func displayName(_ r: ProcRow) -> String {
        if r.pid == getpid(), !AppRouter.shared.runningTests.isEmpty {
            return L.s("soft.proc.selfStress", "{0} (stress test)", r.name)
        }
        return r.name
    }

    var appPIDSet: Set<Int32> { Set(groups.flatMap(\.pids)) }
}
