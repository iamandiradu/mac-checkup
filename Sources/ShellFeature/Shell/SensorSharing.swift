import Foundation
import Combine
import CheckupCore

/// Analog of SMD Win's "make readings available to other programs" (registry values): the latest readings
/// are written as JSON to `<data>/sensors-live.json` (atomic replace) every 5 seconds while enabled, so tools
/// such as SwiftBar, xbar, Übersicht or shell scripts can read them. Local file only, no network listener.
final class SensorSharing {
    static let shared = SensorSharing()
    static let interval: TimeInterval = 5
    static var fileURL: URL { AppPaths.file("sensors-live.json") }
    /// Posted (distributed, no payload) after each write so readers can avoid polling.
    static let changeNotification = "com.maccheckup.sensors-live.updated"

    struct Payload: Codable, Equatable {
        var app = "Mac Checkup"
        var version: String
        var time: Date
        var cpuLoadPercent: Double
        var cpuTempC: Double?
        var gpuTempC: Double?
        var ssdTempC: Double?
        var gpuLoadPercent: Double?
        var cpuPowerW: Double?
        var gpuPowerW: Double?
        var systemPowerW: Double?
        var memoryUsedPercent: Double?
        var swapUsedBytes: UInt64
        var netDownBytesPerSec: Double
        var netUpBytesPerSec: Double
        var diskReadBytesPerSec: Double
        var diskWriteBytesPerSec: Double
        var batteryPercent: Double?
        var batteryWatts: Double?
        var fansRPM: [Double]
        var thermalPressure: String
    }

    private var timer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private let queue = DispatchQueue(label: "maccheckup.shell.sensorsharing")

    var isRunning: Bool { timer != nil }

    func observe() {
        guard cancellables.isEmpty else { return }
        SettingsStore.shared.$settings.map(\.sensorSharing).removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in if on { self?.start() } else { self?.stop() } }
            .store(in: &cancellables)
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: SensorSharing.interval, repeats: true) { [weak self] _ in self?.writeNow() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        writeNow()
        AppLog.info("sensor sharing on: \(SensorSharing.fileURL.path)")
    }

    func stop() {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        // Readers must not keep using stale values.
        try? FileManager.default.removeItem(at: SensorSharing.fileURL)
        AppLog.info("sensor sharing off")
    }

    private func writeNow() {
        guard let s = SensorHub.shared.latest else { return }
        let payload = SensorSharing.payload(from: s)
        queue.async {
            do {
                try AppPaths.writeJSON(payload, to: SensorSharing.fileURL)
                DistributedNotificationCenter.default().postNotificationName(.init(SensorSharing.changeNotification), object: nil, userInfo: nil, deliverImmediately: false)
            } catch { AppLog.swallowed(error) }
        }
    }

    /// Pure conversion (unit-tested).
    static func payload(from s: SensorSnapshot) -> Payload {
        Payload(version: AppVersion.version, time: s.time, cpuLoadPercent: s.cpuLoad,
                cpuTempC: s.cpuTemp, gpuTempC: s.gpuTemp, ssdTempC: s.ssdTemp, gpuLoadPercent: s.gpuLoad,
                cpuPowerW: s.cpuPower, gpuPowerW: s.gpuPower, systemPowerW: s.systemPower,
                memoryUsedPercent: s.memory.totalBytes > 0 ? s.memory.usedPercent : nil,
                swapUsedBytes: s.memory.swapUsedBytes,
                netDownBytesPerSec: s.netDownBps, netUpBytesPerSec: s.netUpBps,
                diskReadBytesPerSec: s.diskReadBps, diskWriteBytesPerSec: s.diskWriteBps,
                batteryPercent: s.battery?.percent, batteryWatts: s.battery?.watts,
                fansRPM: s.fans.map(\.rpm), thermalPressure: SensorLogger.pressureName(s.thermalPressure))
    }
}
