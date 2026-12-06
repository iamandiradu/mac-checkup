import Foundation
import AppKit
import CheckupCore

/// Disks, selection and SMART histories shared by every tab (survives navigation).
@MainActor
public final class StorageStore: ObservableObject {
    public static let shared = StorageStore()

    @Published public private(set) var disks: LoadState<[PhysicalDisk]> = .loading
    /// Shared drive picker selection (whole-disk BSD name).
    @Published public var selectedDiskID: String?
    @Published public private(set) var histories: [String: [SmartSample]] = [:]
    @Published public private(set) var lastLoaded: Date?
    @Published public private(set) var isLoading = false
    /// Extra-check inputs per disk id.
    @Published public private(set) var extraInputs: [String: ExtraChecks.Input] = [:]
    @Published public private(set) var logState: LoadState<[String: Int]>?
    @Published public private(set) var localSnapshots = 0
    /// Selected Storage tab (kept across navigation).
    @Published public var tab: StorageTab = .overview

    /// While a scan or benchmark runs the disk list is not refreshed so the selection cannot jump.
    public var isFrozen: Bool { SurfaceScan.shared.isRunning || DiskBenchmark.shared.isRunning || MoreTests.shared.isRunning }

    private var observers: [NSObjectProtocol] = []
    private var pendingReload = false

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.reload() }
            })
        }
    }

    public var loadedDisks: [PhysicalDisk] { disks.value ?? [] }
    public var selectedDisk: PhysicalDisk? {
        loadedDisks.first { $0.id == selectedDiskID } ?? loadedDisks.first
    }
    public func disk(_ id: String) -> PhysicalDisk? { loadedDisks.first { $0.id == id } }

    /// Reloads disks (skipped while a scan runs; done after it finishes).
    public func reload() async {
        if isFrozen { pendingReload = true; return }
        if isLoading { return }
        isLoading = true
        if disks.value == nil { disks = .loading }
        let result = await Task.detached(priority: .userInitiated) { DiskCollector.collect() }.value
        isLoading = false
        switch result {
        case .success(let list):
            if list.isEmpty {
                disks = .empty(L.s("storage.empty", "No disks found."))
            } else {
                disks = .loaded(list)
                if selectedDiskID == nil || !list.contains(where: { $0.id == selectedDiskID }) { selectedDiskID = list.first?.id }
                loadHistories(list)
            }
            lastLoaded = Date()
        case .failure(let e):
            if case .diskutil(let msg) = e {
                disks = .failed(L.s("storage.error.diskutil", "The disk list could not be read.") + (msg.isEmpty ? "" : "\n" + msg))
            }
        }
        Task { await refreshExtraInputs() }
    }

    /// Called by engines when they finish.
    public func unfreeze() {
        if pendingReload && !isFrozen { pendingReload = false; Task { await reload() } }
    }

    func loadHistories(_ list: [PhysicalDisk]) {
        var h: [String: [SmartSample]] = [:]
        for d in list where d.smart?.hasDetail == true {
            h[d.historyKey] = SmartHistory.load(from: SmartHistory.url(forKey: d.historyKey))
        }
        histories = h
    }

    public func history(for disk: PhysicalDisk) -> [SmartSample] { histories[disk.historyKey] ?? [] }

    /// Saves a SMART sample per disk (hourly cap inside SmartHistory) and refreshes the in-memory history.
    public func sampleHistory() {
        for d in loadedDisks {
            guard let s = d.smart, s.hasDetail else { continue }
            let url = SmartHistory.url(forKey: d.historyKey)
            SmartHistory.append(SmartSample(smart: s), to: url)
            histories[d.historyKey] = SmartHistory.load(from: url)
        }
    }

    /// Stores a surface-scan result in the disk's SMART history.
    public func recordScan(diskID: String, badBlocks: Int) {
        guard let d = disk(diskID) else { return }
        var sample = d.smart.map { SmartSample(smart: $0) } ?? SmartSample()
        sample.surfaceScanBadBlocks = badBlocks
        let url = SmartHistory.url(forKey: d.historyKey)
        SmartHistory.append(sample, to: url)
        histories[d.historyKey] = SmartHistory.load(from: url)
    }

    public func verdict(for disk: PhysicalDisk) -> DriveVerdictResult {
        DriveVerdict.evaluate(disk: disk, history: history(for: disk), freeFraction: Self.mainVolume(of: disk)?.freeFraction)
    }

    public func extraProblems(for disk: PhysicalDisk) -> [Problem] {
        var input = extraInputs[disk.id] ?? ExtraChecks.Input()
        if disk.isBootDisk { input.localSnapshots = localSnapshots }
        input.logErrors = logState?.value.map { $0[disk.id] ?? 0 }
        return ExtraChecks.evaluate(disk: disk, input: input)
    }

    /// The volume whose free space matters for a disk: the Data volume on the boot disk, else the largest mounted one.
    public nonisolated static func mainVolume(of disk: PhysicalDisk) -> VolumeInfo? {
        let mounted = disk.volumes.filter { $0.mountPoint != nil && $0.isUserFacing }
        if let data = mounted.first(where: { $0.roles.contains("Data") || $0.mountPoint == "/System/Volumes/Data" }) { return data }
        if let root = mounted.first(where: { $0.mountPoint == "/" }) { return root }
        return mounted.max { $0.sizeBytes < $1.sizeBytes }
    }

    func refreshExtraInputs() async {
        let counters = await Task.detached(priority: .utility) { DiskCollector.counters() }.value
        let snaps = await ExtraChecks.readSnapshotCount()
        let busy = await ExtraChecks.spotlightBusy()
        var m: [String: ExtraChecks.Input] = [:]
        for d in loadedDisks {
            var i = ExtraChecks.Input()
            i.counters = counters[d.id]
            i.spotlightBusy = busy && d.isBootDisk
            m[d.id] = i
        }
        localSnapshots = snaps
        extraInputs = m
    }

    /// Reads the unified log for disk errors (slow, on request, cached 60 s).
    private var logReadAt: Date?

    public func readLog() async {
        if case .loading = logState { return }
        // `log show` over 7 days is slow: a result younger than 60 s is reused (as SMD Win does).
        if case .loaded = logState, let t = logReadAt, Date().timeIntervalSince(t) < 60 { return }
        logState = .loading
        defer { logReadAt = Date() }
        if let r = await ExtraChecks.readLogErrors() {
            logState = .loaded(r)
        } else {
            logState = CommandRunner.isAdminUser
                ? .failed(L.s("storage.log.failed", "The system log could not be read."))
                : .noPermission(hint: L.s("storage.log.admin", "Reading the system log needs an administrator account."), action: nil)
        }
    }
}

public enum StorageTab: String, CaseIterable, Identifiable {
    case overview, smart, tests, benchmark, space
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return L.s("storage.tab.overview", "Overview")
        case .smart: return L.s("storage.tab.smart", "Health (SMART)")
        case .tests: return L.s("storage.tab.tests", "Surface scan")
        case .benchmark: return L.s("storage.tab.benchmark", "Benchmark")
        case .space: return L.s("storage.tab.space", "Space usage")
        }
    }
}
