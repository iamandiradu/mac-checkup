import Foundation
import Combine
import AppKit
import IOKit.ps
import IOKit.pwr_mgt

/// Which sensor sources answered on this Mac (Settings > Advanced "Sensor access", Developer panel).
public struct SensorSources: Equatable, Sendable {
    public var ioReport = false
    public var hidTemperatureSensors = 0
    public var smc = false
    public var fans = 0
    public var battery = false
    /// True after a start that crashed inside private-API init: only public APIs are used.
    public var safeMode = false
}

/// Crash guard around the first use of private sensor APIs. A marker file is written before init and
/// removed after the first successful read; if it is still there at the next launch, sensors start in safe mode.
public enum SensorStartGuard {
    static var marker: URL { AppPaths.file("sensor-start.pending") }
    public static var previousStartCrashed: Bool { FileManager.default.fileExists(atPath: marker.path) }
    public static func begin() { FileManager.default.createFile(atPath: marker.path, contents: Data()) }
    public static func end() { try? FileManager.default.removeItem(at: marker) }
    /// "Try sensors again": clears the marker so the next start uses all sources.
    public static func reset() { end() }
}

/// The shared 1 Hz sensor bus. One instance samples every shared source on a utility queue, keeps
/// 60-minute histories and publishes the latest snapshot on the main thread. Feature modules READ
/// from it (`latest`, `history`, `subscribe`) and never sample these sources themselves.
public final class SensorHub: ObservableObject {
    public static let shared = SensorHub()
    public static let historyCapacity = 3600

    /// Latest snapshot (main thread). nil until the first read finishes.
    @Published public private(set) var latest: SensorSnapshot?
    /// Number of samples taken so far; views that only need "something changed" observe this.
    @Published public private(set) var sampleCount = 0
    @Published public private(set) var sources = SensorSources()

    private let queue = DispatchQueue(label: "maccheckup.sensors", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let host = HostStats()
    private var ioReport: IOReportSampler?
    private var smc: SMC?
    private var privateSourcesReady = false
    private var safeMode = false
    private let lock = NSLock()
    private var histories: [MetricKey: RingBuffer<Double?>] = [:]
    private var namedHistories: [String: RingBuffer<Double?>] = [:]
    private var subscribers: [UUID: AsyncStream<SensorSnapshot>.Continuation] = [:]
    private var windowVisible = true
    private var boost = 0
    private var observers: [NSObjectProtocol] = []
    public private(set) var isRunning = false

    private init() {
        for k in MetricKey.allCases { histories[k] = RingBuffer(capacity: SensorHub.historyCapacity) }
    }

    // MARK: Lifecycle

    /// Starts sampling. Safe to call more than once.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        safeMode = SensorStartGuard.previousStartCrashed
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.host.resetBaselines() }
        })
        reschedule()
    }

    public func stop() {
        timer?.cancel(); timer = nil; isRunning = false
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    /// The app shell reports window visibility so background monitoring (Full / Reduced / Off) can apply.
    public func setWindowVisible(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        reschedule()
    }

    /// While a stress test or benchmark runs, modules ask for a steady 1 s rate regardless of settings.
    /// Balanced calls: beginBoost() / endBoost().
    public func beginBoost() { boost += 1; reschedule() }
    public func endBoost() { boost = max(0, boost - 1); reschedule() }

    /// Re-reads settings and applies the effective interval. Call after changing update speed.
    public func reschedule() {
        guard isRunning else { return }
        let s = SettingsStore.shared.settings
        let interval = SensorHub.effectiveInterval(speed: s.updateSpeed, reduceOnBattery: s.reduceOnBattery,
                                                   onBattery: SensorHub.isOnBattery() || ProcessInfo.processInfo.isLowPowerModeEnabled,
                                                   windowVisible: windowVisible, background: s.backgroundMonitoring,
                                                   boosted: boost > 0)
        timer?.cancel(); timer = nil
        guard let interval else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.sampleOnQueue() }
        t.resume()
        timer = t
    }

    /// Pure rule for the sampling interval; nil = paused.
    public static func effectiveInterval(speed: UpdateSpeed, reduceOnBattery: Bool, onBattery: Bool, windowVisible: Bool,
                                         background: BackgroundMonitoring, boosted: Bool) -> TimeInterval? {
        if boosted { return 1 }
        var interval = (reduceOnBattery && onBattery) ? UpdateSpeed.saver.sensorInterval : speed.sensorInterval
        if !windowVisible {
            switch background {
            case .full: break
            case .reduced: interval = max(interval, 5)
            case .off: return nil
            }
        }
        return interval
    }

    public static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }

    // MARK: Reading

    private func sampleOnQueue() {
        var s = SensorSnapshot()
        let cores = host.cpuLoadPerCore()
        s.perCoreLoad = cores
        if !cores.isEmpty { s.cpuLoad = cores.reduce(0, +) / Double(cores.count) }
        let split = HostStats.clusterLoads(perCore: cores, efficiencyCores: MachineInfo.current.efficiencyCores)
        s.eClusterLoad = MachineInfo.current.efficiencyCores > 0 ? split.e : nil
        s.pClusterLoad = split.p
        s.memory = host.memory()
        let net = host.networkRates(); s.netDownBps = net.down; s.netUpBps = net.up
        let disk = host.diskRates(); s.diskReadBps = disk.read; s.diskWriteBps = disk.write
        let gpu = host.gpuStats(); s.gpuLoad = gpu.utilization; s.gpuMemoryBytes = gpu.memoryBytes
        s.battery = BatteryReader.read()
        s.batteryTemp = s.battery?.temperatureCelsius
        s.thermalPressure = ThermalPressure(rawValue: ProcessInfo.processInfo.thermalState.rawValue) ?? .nominal
        s.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.onBattery = s.battery.map { !$0.externalConnected } ?? false

        if !safeMode {
            if !privateSourcesReady {
                SensorStartGuard.begin()
                ioReport = IOReportSampler()
                smc = SMC.shared.isAvailable ? SMC.shared : nil
            }
            readPrivateSources(into: &s)
            if !privateSourcesReady {
                privateSourcesReady = true
                SensorStartGuard.end()
            }
        }

        var src = SensorSources()
        src.ioReport = ioReport != nil
        src.hidTemperatureSensors = s.temperatures.count
        src.smc = smc != nil
        src.fans = s.fans.count
        src.battery = s.battery != nil
        src.safeMode = safeMode

        lock.lock()
        for k in MetricKey.allCases { histories[k]?.append(k.value(in: s)) }
        for t in s.temperatures {
            var buf = namedHistories["temp:" + t.name] ?? RingBuffer(capacity: SensorHub.historyCapacity)
            buf.append(t.celsius)
            namedHistories["temp:" + t.name] = buf
        }
        let subs = Array(subscribers.values)
        lock.unlock()
        subs.forEach { $0.yield(s) }
        DispatchQueue.main.async {
            self.latest = s
            self.sampleCount += 1
            if self.sources != src { self.sources = src }
        }
    }

    private func readPrivateSources(into s: inout SensorSnapshot) {
        s.temperatures = HIDTemperature.read()
        func hottest(_ groups: Set<TemperatureGroup>) -> Double? {
            s.temperatures.filter { groups.contains($0.group) }.map(\.celsius).max()
        }
        s.cpuTemp = hottest([.cpu, .cpuPerformance, .cpuEfficiency])
        s.gpuTemp = hottest([.gpu])
        s.ssdTemp = hottest([.storage])
        if s.batteryTemp == nil { s.batteryTemp = hottest([.battery]) }
        if let r = ioReport?.read() {
            s.cpuPower = r.cpuPower; s.gpuPower = r.gpuPower; s.anePower = r.anePower; s.dramPower = r.dramPower
            s.clusters = r.clusters; s.cores = r.cores; s.gpuMHz = r.gpuMHz
            if s.gpuLoad == nil, let ratio = r.gpuActiveRatio { s.gpuLoad = ratio * 100 }
        }
        if let smc {
            s.fans = smc.fans()
            s.systemPower = smc.systemPower()
            if s.cpuPower == nil { s.cpuPower = smc.cpuPower() }
            s.adapterPower = smc.adapterPower()
            // On chips without GPU HID sensors, fall back to SMC Tg** keys; same for CPU with Tp**/Te**.
            if s.gpuTemp == nil { s.gpuTemp = smcMax(prefix: "Tg") }
            if s.cpuTemp == nil { s.cpuTemp = smcMax(prefix: "Tp") ?? smcMax(prefix: "Te") }
        }
    }

    private var smcKeyCache: [String]?
    private func smcMax(prefix: String) -> Double? {
        guard let smc else { return nil }
        if smcKeyCache == nil { smcKeyCache = smc.allKeys() }
        let values = (smcKeyCache ?? []).filter { $0.hasPrefix(prefix) }.compactMap { smc.double($0) }.filter(SensorNaming.isPlausible)
        return values.max()
    }

    // MARK: Consumers

    /// History of a standard metric, oldest → newest, nil = no reading at that tick. `last` limits the count.
    public func history(_ key: MetricKey, last: Int = SensorHub.historyCapacity) -> [Double?] {
        lock.lock(); defer { lock.unlock() }
        return histories[key]?.suffix(last) ?? []
    }

    /// History of one temperature sensor by its name ("PMU tdie3").
    public func temperatureHistory(sensor name: String, last: Int = SensorHub.historyCapacity) -> [Double?] {
        lock.lock(); defer { lock.unlock() }
        return namedHistories["temp:" + name]?.suffix(last) ?? []
    }

    /// Clears min/max/charts (Temp & Stress "Reset Min/Max").
    public func resetHistories() {
        lock.lock()
        for k in MetricKey.allCases { histories[k]?.removeAll() }
        namedHistories.removeAll()
        lock.unlock()
    }

    /// Every new snapshot, delivered off the main thread (benchmarks, loggers, stress safety checks).
    public func subscribe() -> AsyncStream<SensorSnapshot> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock(); subscribers[id] = continuation; lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.lock.lock(); self?.subscribers.removeValue(forKey: id); self?.lock.unlock()
            }
        }
    }

    /// Developer panel: every SMC key with decoded value where the type is known.
    public func smcDump() -> [(key: String, type: String, value: Double?)] {
        guard !safeMode else { return [] }
        return SMC.shared.allKeys().compactMap { k in SMC.shared.read(k).map { (k, $0.type, $0.double) } }
    }
}

/// Min / max / average over a history window, ignoring gaps. Pure.
public struct SeriesStats: Equatable, Sendable {
    public var min: Double, max: Double, average: Double, last: Double
    public init?(_ values: [Double?]) {
        let v = values.compactMap { $0 }
        guard let lo = v.min(), let hi = v.max(), let l = v.last else { return nil }
        min = lo; max = hi; average = v.reduce(0, +) / Double(v.count); last = l
    }
}

/// Holds a power assertion so the Mac does not idle-sleep during a test, benchmark or "Keep awake".
public final class KeepAwake {
    private var assertionID: UInt32 = 0
    private let reason: String
    public private(set) var isActive = false
    public init(reason: String) { self.reason = reason }
    deinit { end() }

    /// - Parameter display: also keep the display on.
    public func begin(display: Bool = false) {
        guard !isActive else { return }
        let type = (display ? "PreventUserIdleDisplaySleep" : "PreventUserIdleSystemSleep") as CFString
        var id: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id) == kIOReturnSuccess {
            assertionID = id; isActive = true
        }
    }

    public func end() {
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        isActive = false
    }
}
