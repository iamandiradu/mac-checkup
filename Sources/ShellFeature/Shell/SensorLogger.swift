import Foundation
import Combine
import CheckupCore

/// Daily CSV sensor log (Logs/sensors-YYYY-MM-DD.csv). One row per SensorHub snapshot, whatever page is
/// shown and also while the window is hidden. Runs when Settings > Sensors "Sensor logging" is on, or while a
/// test runs and "Log during tests" is on. Files older than 30 days are removed.
final class SensorLogger {
    static let shared = SensorLogger()
    static let retentionDays = 30

    private let queue = DispatchQueue(label: "maccheckup.shell.sensorlogger")
    private var task: Task<Void, Never>?
    private var handle: FileHandle?
    private var openDay: String?
    private var lock = NSLock()
    private var running = false
    /// Temperature unit for the CSV, refreshed on the main thread whenever settings change.
    private var unit: TemperatureUnit = .celsius
    private var cancellables: Set<AnyCancellable> = []

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Called from onLaunch: follows the settings switch and running tests.
    func observe() {
        guard cancellables.isEmpty else { return }
        SettingsStore.shared.$settings.map(\.sensorLogging).removeDuplicates()
            .combineLatest(AppRouter.shared.$runningTests.map { !$0.isEmpty }.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.reevaluate() }
            .store(in: &cancellables)
    }

    /// Starts or stops according to the current settings and running tests.
    func reevaluate() {
        lock.lock(); unit = SettingsStore.shared.settings.temperatureUnit; lock.unlock()
        let want = SensorLogger.shouldRun(settingOn: SettingsStore.shared.settings.sensorLogging,
                                          testsRunning: !AppRouter.shared.runningTests.isEmpty,
                                          autoDuringTests: ShellPrefs.logDuringTests.value)
        if want { start() } else { stop() }
    }

    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        queue.async { SensorLogger.removeOldFiles(in: AppPaths.logs, now: Date()) }
        AppLog.info("sensor logging started (\(AppPaths.logs.path))")
        let stream = SensorHub.shared.subscribe()
        task = Task.detached(priority: .utility) { [weak self] in
            for await snapshot in stream {
                if Task.isCancelled { break }
                self?.append(snapshot)
            }
        }
    }

    func stop() {
        lock.lock()
        guard running else { lock.unlock(); return }
        running = false
        lock.unlock()
        task?.cancel(); task = nil
        // Rows already queued see `running == false` and are dropped, so the file stays closed.
        queue.sync {
            try? handle?.synchronize()
            try? handle?.close()
            handle = nil; openDay = nil
        }
        AppLog.info("sensor logging stopped")
    }

    /// Flushes pending rows (quit).
    func flush() { queue.sync { try? handle?.synchronize() } }

    private func append(_ s: SensorSnapshot) {
        lock.lock(); let unit = self.unit; lock.unlock()
        queue.async { [self] in
            guard isRunning else { return }
            let day = SensorLogger.dayStamp(s.time)
            if day != openDay || handle == nil {
                try? handle?.close()
                let url = SensorLogger.fileURL(for: s.time)
                let fm = FileManager.default
                let isNew = !fm.fileExists(atPath: url.path) || ((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) == 0
                if isNew { fm.createFile(atPath: url.path, contents: nil) }
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
                openDay = day
                if isNew { write(ReportExporter.csvLine(SensorLogger.header(for: s, unit: unit))) }
                SensorLogger.removeOldFiles(in: AppPaths.logs, now: s.time)
            }
            write(ReportExporter.csvLine(SensorLogger.row(for: s, unit: unit)))
        }
    }

    private func write(_ line: String) {
        guard let handle, let data = (line + "\n").data(using: .utf8) else { return }
        do { try handle.write(contentsOf: data) } catch { AppLog.swallowed(error) }
    }

    // MARK: Pure helpers (unit-tested)

    static func shouldRun(settingOn: Bool, testsRunning: Bool, autoDuringTests: Bool) -> Bool {
        settingOn || (testsRunning && autoDuringTests)
    }

    // Formatters are created once (rows are written every second); used only from the logger queue and tests.
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    nonisolated(unsafe) private static let timeFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func dayStamp(_ date: Date) -> String { dayFormatter.string(from: date) }

    static func fileURL(for date: Date) -> URL {
        AppPaths.logs.appendingPathComponent("sensors-\(dayStamp(date)).csv")
    }

    static func header(for snapshot: SensorSnapshot, unit: TemperatureUnit = .celsius) -> [String] {
        let t = unit == .celsius ? "°C" : "°F"
        var h = ["Time", "CPU load %", "E-cluster load %", "P-cluster load %",
                 "CPU temp \(t)", "GPU temp \(t)", "SSD temp \(t)",
                 "E-cluster MHz", "P-cluster MHz", "GPU MHz",
                 "CPU W", "GPU W", "System W",
                 "Memory used %", "Swap used MB",
                 "Disk read MB/s", "Disk write MB/s", "Net down KB/s", "Net up KB/s",
                 "Battery %", "Battery W"]
        for i in snapshot.fans.indices { h.append("Fan \(i + 1) RPM") }
        h.append("Thermal pressure")
        return h
    }

    static func row(for s: SensorSnapshot, unit: TemperatureUnit) -> [String] {
        func n(_ v: Double?, _ d: Int = 1) -> String {
            guard let v, v.isFinite else { return "" }
            return String(format: "%.\(d)f", locale: posix, v)
        }
        func temp(_ c: Double?) -> String {
            guard let c else { return "" }
            return n(unit == .celsius ? c : c * 9 / 5 + 32)
        }
        var r = [timeFormatter.string(from: s.time), n(s.cpuLoad), n(s.eClusterLoad), n(s.pClusterLoad),
                 temp(s.cpuTemp), temp(s.gpuTemp), temp(s.ssdTemp),
                 n(s.cluster(.efficiency)?.mhz, 0), n(s.cluster(.performance)?.mhz, 0), n(s.gpuMHz, 0),
                 n(s.cpuPower, 2), n(s.gpuPower, 2), n(s.systemPower, 2),
                 s.memory.totalBytes > 0 ? n(s.memory.usedPercent) : "", n(Double(s.memory.swapUsedBytes) / 1_048_576, 0),
                 n(s.diskReadBps / 1_048_576, 2), n(s.diskWriteBps / 1_048_576, 2),
                 n(s.netDownBps / 1024, 1), n(s.netUpBps / 1024, 1),
                 n(s.battery?.percent, 0), n(s.battery?.watts, 2)]
        for f in s.fans { r.append(n(f.rpm, 0)) }
        r.append(pressureName(s.thermalPressure))
        return r
    }

    static func pressureName(_ p: ThermalPressure) -> String {
        switch p { case .nominal: "nominal"; case .fair: "fair"; case .serious: "serious"; case .critical: "critical" }
    }

    /// Files named sensors-YYYY-MM-DD.csv older than the retention period. Pure on names.
    static func expiredFiles(_ names: [String], now: Date, days: Int = retentionDays) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now)) ?? now
        return names.filter { name in
            guard name.hasPrefix("sensors-"), name.hasSuffix(".csv") else { return false }
            let stamp = String(name.dropFirst("sensors-".count).dropLast(".csv".count))
            guard let d = f.date(from: stamp) else { return false }
            return d < cutoff
        }
    }

    static func removeOldFiles(in folder: URL, now: Date) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in expiredFiles(names, now: now) {
            do { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) } catch { AppLog.swallowed(error) }
        }
    }
}
