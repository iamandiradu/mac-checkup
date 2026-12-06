import XCTest
import CheckupCore
@testable import DashboardFeature

final class RowModelsTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private let auto = ThermalLimits.resolve(manual: nil)

    private func battery(percent: Double, charging: Bool, external: Bool, health: Double? = 90, minutes: Int? = 200) -> BatteryState {
        var p: [String: Any] = ["CurrentCapacity": percent, "MaxCapacity": 100, "IsCharging": charging, "ExternalConnected": external,
                                "FullyCharged": false, "CycleCount": 120, "DesignCycleCount9C": 1000]
        if let health { p["AppleRawMaxCapacity"] = health * 50; p["DesignCapacity"] = 5000 }
        if let minutes { p["TimeRemaining"] = minutes }
        return BatteryReader.parse(p)!
    }

    // MARK: CPU / GPU thresholds

    func testCPUStatusFollowsAppleSiliconLimits() {
        var s = SensorSnapshot()
        s.cpuLoad = 50
        s.cpuTemp = 80
        XCTAssertEqual(RowModels.cpu(s, limits: auto, topProcess: nil).status.severity, .ok, "80 °C is normal on Apple silicon")
        s.cpuTemp = 96
        XCTAssertEqual(RowModels.cpu(s, limits: auto, topProcess: nil).status.severity, .warning)
        s.cpuTemp = 105
        let hot = RowModels.cpu(s, limits: auto, topProcess: "Xcode")
        XCTAssertEqual(hot.status.severity, .critical)
        XCTAssertEqual(hot.alertSeverity, .critical)
        XCTAssertTrue(hot.details.contains { $0.value == "Xcode" })
    }

    func testManualLimitGivesWarnTenBelow() {
        var s = SensorSnapshot()
        s.cpuTemp = 76
        let limits = ThermalLimits.resolve(manual: 85)
        XCTAssertEqual(RowModels.cpu(s, limits: limits, topProcess: nil).status.severity, .warning)
    }

    func testThermalPressureDrivesStatusAndBadge() {
        var s = SensorSnapshot()
        s.cpuTemp = 70
        s.thermalPressure = .serious
        let m = RowModels.cpu(s, limits: auto, topProcess: nil)
        XCTAssertEqual(m.status.severity, .warning)
        XCTAssertNotNil(m.badge)
        s.thermalPressure = .critical
        XCTAssertEqual(RowModels.cpu(s, limits: auto, topProcess: nil).status.severity, .critical)
        s.thermalPressure = .nominal
        XCTAssertNil(RowModels.cpu(s, limits: auto, topProcess: nil).badge)
    }

    func testLoadWordsWhenCool() {
        XCTAssertEqual(RowModels.computeStatus(load: 3, severity: .ok, throttled: false).text, "Idle")
        XCTAssertEqual(RowModels.computeStatus(load: 40, severity: .ok, throttled: false).text, "Normal")
        XCTAssertEqual(RowModels.computeStatus(load: 95, severity: .ok, throttled: false).text, "Busy")
    }

    func testUnreadableValuesHideDetailRowsButFooterKeepsFourCells() {
        let s = SensorSnapshot()   // no temperature, power or clusters
        let m = RowModels.cpu(s, limits: auto, topProcess: nil)
        XCTAssertEqual(m.footer.count, 4)
        XCTAssertEqual(m.footer.filter { $0.value == nil }.count, 4)
        XCTAssertEqual(m.footer[0].display, "—")
        XCTAssertFalse(m.details.contains { $0.label == "Power" })
        XCTAssertFalse(m.details.contains { $0.label == "Hottest sensor" })

        let g = RowModels.gpu(s, limits: auto, facts: nil)
        XCTAssertEqual(g.footer.count, 4)
        XCTAssertEqual(g.status.severity, .notTested, "no GPU data at all = No sensor data")
    }

    func testGPUFooterShowsPowerWhenClockMissing() {
        var s = SensorSnapshot()
        s.gpuLoad = 20; s.gpuPower = 3.5
        let g = RowModels.gpu(s, limits: auto, facts: nil)
        XCTAssertEqual(g.footer[0].label, "Power")
        s.gpuMHz = 1200
        XCTAssertEqual(RowModels.gpu(s, limits: auto, facts: nil).footer[0].label, "Clock")
    }

    // MARK: Memory / storage

    func testMemoryStatusUsesPressureNotPercent() {
        var s = SensorSnapshot()
        s.memory.totalBytes = 16 << 30
        s.memory.usedBytes = 15 << 30       // 94 % used, but pressure normal: macOS uses RAM aggressively
        s.memory.pressure = .normal
        XCTAssertEqual(RowModels.memory(s, apps: []).status.severity, .ok)
        s.memory.pressure = .warning
        XCTAssertEqual(RowModels.memory(s, apps: []).status.severity, .warning)
        s.memory.pressure = .critical
        XCTAssertEqual(RowModels.memory(s, apps: []).status.severity, .critical)
    }

    func testMemoryTopThreeApps() {
        var s = SensorSnapshot()
        s.memory.totalBytes = 8 << 30; s.memory.usedBytes = 4 << 30
        let apps = [AppUsage(name: "A", cpuPercent: 0, footprintBytes: 1 << 20), AppUsage(name: "B", cpuPercent: 0, footprintBytes: 3 << 30),
                    AppUsage(name: "C", cpuPercent: 0, footprintBytes: 2 << 30), AppUsage(name: "D", cpuPercent: 0, footprintBytes: 1 << 30)]
        let m = RowModels.memory(s, apps: apps)
        XCTAssertEqual(m.footer.last?.value, "B")
        let top = m.details.first { $0.label == "Top apps" }?.value ?? ""
        XCTAssertTrue(top.hasPrefix("B "))
        XCTAssertFalse(top.contains("A "))
    }

    func testDiskThresholds() {
        XCTAssertEqual(RowModels.diskSeverity(usedPercent: 84.9, known: true), .ok)
        XCTAssertEqual(RowModels.diskSeverity(usedPercent: 85, known: true), .warning)
        XCTAssertEqual(RowModels.diskSeverity(usedPercent: 95, known: true), .critical)
        XCTAssertEqual(RowModels.diskSeverity(usedPercent: 99, known: false), .notTested)
        let vols = [VolumeUsage(name: "Macintosh HD", path: "/", totalBytes: 1000, availableBytes: 40, isInternal: true, isBoot: true)]
        let m = RowModels.storage(SensorSnapshot(), volumes: vols)
        XCTAssertEqual(m.status.severity, .critical)
        XCTAssertEqual(m.alertSeverity, .critical)
    }

    // MARK: Network

    func testGatewayDNSCollapsedWhenIdentical() {
        XCTAssertEqual(RowModels.gatewayDNSLine(gateway: "192.168.1.1", dns: ["192.168.1.1"]), "192.168.1.1")
        XCTAssertEqual(RowModels.gatewayDNSLabel(gateway: "192.168.1.1", dns: ["192.168.1.1"]), "Router and DNS")
        XCTAssertEqual(RowModels.gatewayDNSLine(gateway: "192.168.1.1", dns: ["1.1.1.1", "8.8.8.8"]), "192.168.1.1 · 1.1.1.1, 8.8.8.8")
        XCTAssertEqual(RowModels.gatewayDNSLine(gateway: nil, dns: ["1.1.1.1"]), "1.1.1.1")
        XCTAssertEqual(RowModels.gatewayDNSLine(gateway: "10.0.0.1", dns: []), "10.0.0.1")
        XCTAssertNil(RowModels.gatewayDNSLine(gateway: nil, dns: []))
        XCTAssertNil(RowModels.gatewayDNSLine(gateway: "", dns: [""]))
    }

    func testNetworkPeakHasOneMegabyteFloor() {
        XCTAssertEqual(RowModels.networkPeak([[1000, nil, 2000]]), ChartScale.niceMax(0, floor: 1_048_576))
        XCTAssertGreaterThanOrEqual(RowModels.networkPeak([[1000]]), 1_048_576)
        let big = RowModels.networkPeak([[3_000_000], [nil, 500]])
        XCTAssertGreaterThanOrEqual(big, 3_000_000)
        XCTAssertEqual(big, ChartScale.niceMax(3_000_000, floor: 1_048_576))
    }

    func testNotConnectedNetwork() {
        let link = LinkFacts(interface: "—", kind: .other, displayName: nil, ipv4: nil, router: nil, dns: [], mac: nil, rssi: nil, ssid: nil, connected: false)
        let m = RowModels.network(SensorSnapshot(), link: link, peak: 0)
        XCTAssertEqual(m.status.text, "Not connected")
        XCTAssertEqual(m.footer.count, 4)
    }

    func testWiFiSignal() {
        XCTAssertEqual(RowModels.signalQuality(rssi: -50), 100)
        XCTAssertEqual(RowModels.signalQuality(rssi: -100), 0)
        XCTAssertEqual(RowModels.signalQuality(rssi: -90), 20)
        XCTAssertNil(RowModels.signalQuality(rssi: nil))
        XCTAssertNil(RowModels.signalQuality(rssi: 0))
        XCTAssertEqual(RowModels.signalBars(quality: 80), 4)
        XCTAssertEqual(RowModels.signalBars(quality: 20), 1)
        let link = LinkFacts(interface: "en0", kind: .wifi, displayName: "Wi-Fi", ipv4: "10.0.0.2", router: "10.0.0.1", dns: ["10.0.0.1"],
                             mac: "aa:bb", rssi: -88, ssid: nil, connected: true)
        let m = RowModels.network(SensorSnapshot(), link: link, peak: 0)
        XCTAssertEqual(m.details.first { $0.label == "Wi-Fi signal" }?.severity, .warning, "weak signal (<30 %) is yellow")
    }

    // MARK: Battery

    func testBatteryColours() {
        XCTAssertEqual(RowModels.batterySeverity(percent: 5, charging: true), .ok)
        XCTAssertEqual(RowModels.batterySeverity(percent: 50, charging: false), .ok)
        XCTAssertEqual(RowModels.batterySeverity(percent: 19, charging: false), .warning)
        XCTAssertEqual(RowModels.batterySeverity(percent: 9, charging: false), .critical)
    }

    func testBatteryRowHiddenOnDesktop() {
        XCTAssertNil(RowModels.battery(nil))
    }

    func testBatteryTimeLeftOnlyOnBattery() {
        let onAC = RowModels.battery(battery(percent: 60, charging: true, external: true))!
        XCTAssertNil(onAC.footer[1].value)
        XCTAssertFalse(onAC.details.contains { $0.label == "Time left" })
        let onBattery = RowModels.battery(battery(percent: 60, charging: false, external: false))!
        XCTAssertNotNil(onBattery.footer[1].value)
        XCTAssertEqual(onBattery.footer[0].value, "On battery")
        // The state is shown once in the details (not repeated as a second line).
        XCTAssertEqual(onBattery.details.filter { $0.value == "On battery" }.count, 1)
    }

    // MARK: Outline and gaps

    func testAlertOutlineAppearsOnlyAfterDelay() {
        var t = AlertOutlineTracker(delay: 5)
        let t0 = Date()
        XCTAssertNil(t.update(.critical, now: t0))
        XCTAssertNil(t.update(.critical, now: t0.addingTimeInterval(3)))
        XCTAssertEqual(t.update(.critical, now: t0.addingTimeInterval(5)), .critical)
        XCTAssertEqual(t.update(.warning, now: t0.addingTimeInterval(6)), .warning)
        XCTAssertNil(t.update(.ok, now: t0.addingTimeInterval(7)), "clears when fine again")
        XCTAssertNil(t.update(.critical, now: t0.addingTimeInterval(8)), "delay starts over")
    }

    func testGapInterpolation() {
        let v: [Double?] = [1, nil, nil, 4, nil, 10, nil]
        let out = ChartGaps.interpolate(v, maxGap: 2)
        XCTAssertEqual(out[1]!, 2, accuracy: 0.0001)
        XCTAssertEqual(out[2]!, 3, accuracy: 0.0001)
        XCTAssertEqual(out[4]!, 7, accuracy: 0.0001)
        XCTAssertNil(out[6], "a trailing gap is left empty")
        let long: [Double?] = [1, nil, nil, nil, 5]
        XCTAssertNil(ChartGaps.interpolate(long, maxGap: 2)[2], "gaps longer than the maximum stay empty")
        XCTAssertEqual(ChartGaps.minMax([nil, 3, 1, nil, 7])?.max, 7)
        XCTAssertNil(ChartGaps.minMax([nil, nil]))
    }

    func testRowNavigationTargets() {
        XCTAssertEqual(RowKind.cpu.page, .thermal)
        XCTAssertEqual(RowKind.gpu.page, .thermal)
        XCTAssertEqual(RowKind.memory.page, .memory)
        XCTAssertEqual(RowKind.storage.page, .storage)
        XCTAssertEqual(RowKind.network.page, .network)
        XCTAssertEqual(RowKind.battery.page, .power)
    }
}
