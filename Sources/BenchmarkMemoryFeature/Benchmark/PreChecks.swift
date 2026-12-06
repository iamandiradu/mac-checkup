import Foundation
import Combine
import IOKit.ps
import CheckupCore

/// Pre-check tiles: what can make the marks lower than the Mac really is. Pure evaluation + a live monitor.
enum PreChecks {
    /// Processor load at or above this (percent, minus the app's own use) lowers the marks.
    static let busyThreshold = 15.0

    static func evaluate(_ s: PreCheckState) -> [PreCheckTile] {
        var tiles: [PreCheckTile] = []
        if s.hasBattery {
            tiles.append(s.onBattery
                ? PreCheckTile(id: .power, ok: false, titleKey: "bench.pre.onBattery", hintKey: "bench.pre.onBattery.hint")
                : PreCheckTile(id: .power, ok: true, titleKey: "bench.pre.pluggedIn", hintKey: "bench.pre.pluggedIn.hint"))
        }
        tiles.append(s.lowPowerMode && !s.energyModeRaised
            ? PreCheckTile(id: .lowPower, ok: false, titleKey: "bench.pre.lowPower", hintKey: "bench.pre.lowPower.hint")
            : PreCheckTile(id: .lowPower, ok: true, titleKey: "bench.pre.fullPower", hintKey: "bench.pre.fullPower.hint"))
        tiles.append(s.thermalState >= 1
            ? PreCheckTile(id: .thermal, ok: false, titleKey: "bench.pre.warm", hintKey: "bench.pre.warm.hint")
            : PreCheckTile(id: .thermal, ok: true, titleKey: "bench.pre.cool", hintKey: "bench.pre.cool.hint"))
        if let free = s.freeSpaceBytes, let need = s.neededSpaceBytes {
            tiles.append(free < need
                ? PreCheckTile(id: .freeSpace, ok: false, titleKey: "bench.pre.space", hintKey: "bench.pre.space.hint", args: [Format.bytes(need)])
                : PreCheckTile(id: .freeSpace, ok: true, titleKey: "bench.pre.spaceOK", hintKey: "bench.pre.spaceOK.hint", args: [Format.bytes(free)]))
        }
        if let load = s.cpuLoadPercent {
            tiles.append(load >= busyThreshold
                ? PreCheckTile(id: .cpuLoad, ok: false, titleKey: "bench.pre.busy", hintKey: "bench.pre.busy.hint", args: [Format.number(load, decimals: 0)])
                : PreCheckTile(id: .cpuLoad, ok: true, titleKey: "bench.pre.calm", hintKey: "bench.pre.calm.hint"))
        }
        tiles.append(s.memoryPressure != .normal
            ? PreCheckTile(id: .memoryPressure, ok: false, titleKey: "bench.pre.pressure", hintKey: "bench.pre.pressure.hint")
            : PreCheckTile(id: .memoryPressure, ok: true, titleKey: "bench.pre.memOK", hintKey: "bench.pre.memOK.hint"))
        return tiles
    }

    /// Keys of the conditions that lower the marks (kept with the run as pills).
    static func conditions(_ s: PreCheckState) -> [String] {
        evaluate(s).filter { !$0.ok }.map(\.titleKey)
    }

    /// Lowest of the last readings minus the app's own share (SMD Win: lowest of the last 5).
    static func recentLoad(history: [Double?], ownPercent: Double) -> Double? {
        let vals = history.suffix(5).compactMap { $0 }
        guard let low = vals.min() else { return nil }
        return max(0, low - ownPercent)
    }

    static func title(_ t: PreCheckTile) -> String {
        switch t.titleKey {
        case "bench.pre.onBattery": return L.s("bench.pre.onBattery", "On battery")
        case "bench.pre.pluggedIn": return L.s("bench.pre.pluggedIn", "Plugged in")
        case "bench.pre.lowPower": return L.s("bench.pre.lowPower", "Low Power Mode is on")
        case "bench.pre.fullPower": return L.s("bench.pre.fullPower", "Full power")
        case "bench.pre.warm": return L.s("bench.pre.warm", "Already warm")
        case "bench.pre.cool": return L.s("bench.pre.cool", "Cool")
        case "bench.pre.space": return L.s("bench.pre.space", "Too little free space")
        case "bench.pre.spaceOK": return L.s("bench.pre.spaceOK", "Enough free space")
        case "bench.pre.busy": return L.s("bench.pre.busy", "Processor busy ({0} %)", t.args.first ?? "")
        case "bench.pre.calm": return L.s("bench.pre.calm", "Processor calm")
        case "bench.pre.pressure": return L.s("bench.pre.pressure", "Memory under pressure")
        case "bench.pre.memOK": return L.s("bench.pre.memOK", "Memory free")
        default: return t.titleKey
        }
    }

    static func hint(_ t: PreCheckTile) -> String {
        switch t.hintKey {
        case "bench.pre.onBattery.hint": return L.s("bench.pre.onBattery.hint", "Plug in the charger. On battery macOS may hold the chip back and the marks come out lower.")
        case "bench.pre.pluggedIn.hint": return L.s("bench.pre.pluggedIn.hint", "Charger connected")
        case "bench.pre.lowPower.hint": return L.s("bench.pre.lowPower.hint", "Low Power Mode slows the processor and graphics down; the marks come out much lower.")
        case "bench.pre.fullPower.hint": return L.s("bench.pre.fullPower.hint", "Low Power Mode is off")
        case "bench.pre.warm.hint": return L.s("bench.pre.warm.hint", "macOS reports the Mac is already warm. Let it cool down for a few minutes, or the marks may come out lower.")
        case "bench.pre.cool.hint": return L.s("bench.pre.cool.hint", "No thermal pressure")
        case "bench.pre.space.hint": return L.s("bench.pre.space.hint", "The storage test needs {0} free on the chosen volume; it will be skipped.", t.args.first ?? "")
        case "bench.pre.spaceOK.hint": return L.s("bench.pre.spaceOK.hint", "{0} free on the chosen volume", t.args.first ?? "")
        case "bench.pre.busy.hint": return L.s("bench.pre.busy.hint", "Programs running in the background lower the marks. Close what you do not need, or wait until the processor calms down.")
        case "bench.pre.calm.hint": return L.s("bench.pre.calm.hint", "Nothing else is using the processor")
        case "bench.pre.pressure.hint": return L.s("bench.pre.pressure.hint", "Memory is short, so macOS compresses and swaps. Close some apps before the test.")
        case "bench.pre.memOK.hint": return L.s("bench.pre.memOK.hint", "Memory pressure is normal")
        default: return t.hintKey
        }
    }
}

/// Live pre-check state while the Benchmark page is open (charger plugged, processor calming…).
@MainActor
final class PreCheckMonitor: ObservableObject {
    static let shared = PreCheckMonitor()

    @Published private(set) var state = PreCheckState()
    private var cancellables: Set<AnyCancellable> = []
    private var ownCPU = OwnCPUUsage()
    var volumeURL: URL? {
        didSet { guard volumeURL != oldValue else { return }; space = nil; spaceReadAt = nil; refresh() }
    }
    /// Free / needed bytes of the chosen volume. `volumeAvailableCapacityForImportantUsage` can take a noticeable
    /// time (macOS computes purgeable space), so it is read off the main thread and at most every 30 s.
    private var space: (free: UInt64, needed: UInt64)?
    private var spaceReadAt: Date?
    private var spaceReading = false
    static let spaceInterval: TimeInterval = 30

    private init() {
        SensorHub.shared.$sampleCount
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    func refresh(energyModeRaised: Bool? = nil) {
        var s = state
        s.hasBattery = MachineInfo.current.hasBattery
        s.onBattery = PowerSource.onBattery()
        s.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.thermalState = ProcessInfo.processInfo.thermalState.rawValue
        s.logicalCores = MachineInfo.current.logicalCores
        s.memoryBytes = MachineInfo.current.physicalMemoryBytes
        if let snap = SensorHub.shared.latest { s.memoryPressure = snap.memory.pressure }
        let own = ownCPU.percentOfMachine()
        s.cpuLoadPercent = PreChecks.recentLoad(history: SensorHub.shared.history(.cpuLoad, last: 5), ownPercent: own)
        if let energyModeRaised { s.energyModeRaised = energyModeRaised }
        if volumeURL != nil {
            s.freeSpaceBytes = space?.free
            s.neededSpaceBytes = space?.needed
            readSpaceIfDue()
        } else {
            s.freeSpaceBytes = nil
            s.neededSpaceBytes = nil
        }
        if s != state { state = s }
    }

    /// Forces a new free-space reading (after a run or Cmd-R).
    func refreshSpace() {
        spaceReadAt = nil
        refresh()
    }

    private func readSpaceIfDue() {
        guard let url = volumeURL, !spaceReading else { return }
        if let at = spaceReadAt, Date().timeIntervalSince(at) < Self.spaceInterval { return }
        spaceReading = true
        Task.detached(priority: .utility) {
            let free = VolumeInfo.freeBytes(url)
            let total = VolumeInfo.totalBytes(url) ?? 0
            let needed = free.map { StorageBench.plan(free: $0, total: total).neededBytes }
            await MainActor.run {
                let m = PreCheckMonitor.shared
                m.spaceReading = false
                guard m.volumeURL == url else { m.readSpaceIfDue(); return }
                m.spaceReadAt = Date()
                if let free, let needed { m.space = (free, needed) } else { m.space = nil }
                var s = m.state
                s.freeSpaceBytes = m.space?.free
                s.neededSpaceBytes = m.space?.needed
                if s != m.state { m.state = s }
            }
        }
    }
}

/// CPU time used by this process since the previous call, as percent of the whole machine.
struct OwnCPUUsage {
    private var last: (cpu: Double, wall: Double)?

    mutating func percentOfMachine() -> Double {
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6 + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
        let wall = ProcessInfo.processInfo.systemUptime
        defer { last = (cpu, wall) }
        guard let l = last, wall > l.wall else { return 0 }
        let cores = Double(max(1, MachineInfo.current.logicalCores))
        return max(0, (cpu - l.cpu) / (wall - l.wall) / cores * 100)
    }
}

enum PowerSource {
    /// True when running on battery (IOPSGetProvidingPowerSourceType).
    static func onBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }
}
