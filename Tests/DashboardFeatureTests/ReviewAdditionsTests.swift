import XCTest
import CheckupCore
@testable import DashboardFeature

/// NVMe wear in the health score, the runner's dispatch-based timeout, ping host routing and the DETAILS meters.
final class ReviewAdditionsTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private let gb: UInt64 = 1_073_741_824

    /// Captured-style 512-byte NVMe health log: critical warning, composite temperature (K), spare, threshold, used.
    private func log(critical: UInt8 = 0, spare: UInt8 = 100, threshold: UInt8 = 99, used: UInt8 = 2) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 512)
        b[0] = critical
        b[1] = 0x3F; b[2] = 0x01            // 319 K ≈ 46 °C
        b[3] = spare; b[4] = threshold; b[5] = used
        b[48] = 0x10                         // some data units written
        return b
    }

    func testNVMeLogParsing() throws {
        let h = try XCTUnwrap(NVMeHealth.parse(log(used: 7)))
        XCTAssertEqual(h.criticalWarning, 0)
        XCTAssertEqual(h.availableSparePercent, 100)
        XCTAssertEqual(h.spareThresholdPercent, 99)
        XCTAssertEqual(h.percentageUsed, 7)
        XCTAssertFalse(h.failing)
        XCTAssertEqual(h.scorePenalty, 0)
        XCTAssertNil(NVMeHealth.parse([UInt8](repeating: 0, count: 512)), "an unfilled buffer is not a reading")
        XCTAssertNil(NVMeHealth.parse([1, 2]))
    }

    func testNVMeWearAndSparePenalties() throws {
        XCTAssertEqual(try XCTUnwrap(NVMeHealth.parse(log(used: 75))).scorePenalty, 10)
        XCTAssertEqual(try XCTUnwrap(NVMeHealth.parse(log(used: 95))).scorePenalty, 25)
        let worn = try XCTUnwrap(NVMeHealth.parse(log(spare: 5, threshold: 10, used: 100)))
        XCTAssertTrue(worn.failing)
        XCTAssertEqual(worn.scorePenalty, 80)
        let warned = try XCTUnwrap(NVMeHealth.parse(log(critical: 0x04)))
        XCTAssertTrue(warned.failing)
        XCTAssertEqual(warned.scorePenalty, 60)
    }

    func testHealthScoreUsesNVMeWear() throws {
        var i = DashboardHealthScore.Inputs(cpuMaxTemp: 60, memoryBytes: 32 * gb, smartFailing: false, bootFreePercent: 50,
                                            hasBattery: false, batteryHealthPercent: nil, panics30d: 0, crashes30d: 0)
        i.nvme = NVMeHealth.parse(log(used: 92))
        let r = DashboardHealthScore.compute(i, limits: ThermalLimits.resolve(manual: nil))
        let disk = try XCTUnwrap(r.parts.first { $0.id == "disk" })
        XCTAssertEqual(disk.score, 75)
        XCTAssertTrue(disk.label.contains("92"), "wear is shown instead of free space: \(disk.label)")
        // SMART "Failing" from diskutil is not counted twice when the NVMe log already reports the failure.
        i.nvme = NVMeHealth.parse(log(critical: 1))
        i.smartFailing = true
        let failing = DashboardHealthScore.compute(i, limits: ThermalLimits.resolve(manual: nil))
        XCTAssertEqual(failing.parts.first { $0.id == "disk" }?.score, 40)
        XCTAssertEqual(failing.parts.first { $0.id == "disk" }?.label, "failing")
        // diskutil alone (no NVMe log) still counts.
        i.nvme = nil
        XCTAssertEqual(DashboardHealthScore.compute(i, limits: ThermalLimits.resolve(manual: nil)).parts.first { $0.id == "disk" }?.score, 40)
    }

    func testTimeoutFiresEvenWhenTheCheckBlocksItsThread() async {
        let start = Date()
        // A badly behaved check that blocks a pool thread instead of awaiting.
        let r: Int? = await HealthRunner.withTimeout(0.2) { usleep(1_500_000); return 1 }
        XCTAssertNil(r)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.2, "the deadline must not wait for the blocked thread")
        let fast: Int? = await HealthRunner.withTimeout(2) { 7 }
        XCTAssertEqual(fast, 7)
    }

    func testPingHostRouting() {
        XCTAssertTrue(PingProbe.isIPv6Literal("2001:4860:4860::8888"))
        XCTAssertFalse(PingProbe.isIPv6Literal("8.8.8.8"))
        XCTAssertFalse(PingProbe.isIPv6Literal("one.one.one.one"))
        XCTAssertTrue(PingProbe.isValidHost("2001:4860:4860::8888"))
        XCTAssertFalse(PingProbe.isValidHost("-c 100 8.8.8.8"))
        XCTAssertEqual(PingProbe.parseLatency("16 bytes from 2001:4860:4860::8888, icmp_seq=0 hlim=117 time=14.210 ms"), 14.21)
    }

    func testDetailsCarryUsageBarsAndSignalBars() {
        let vols = [VolumeUsage(name: "Macintosh HD", path: "/", totalBytes: 1000, availableBytes: 250, isInternal: true, isBoot: true)]
        let storage = RowModels.storage(SensorSnapshot(), volumes: vols)
        XCTAssertEqual(storage.details.first { $0.label == "Macintosh HD" }?.usage ?? -1, 0.75, accuracy: 0.0001)
        let link = LinkFacts(interface: "en0", kind: .wifi, displayName: "Wi-Fi", ipv4: "10.0.0.2", router: "10.0.0.1", dns: ["10.0.0.1"],
                             mac: nil, rssi: -60, ssid: nil, connected: true)
        let net = RowModels.network(SensorSnapshot(), link: link, peak: 0)
        XCTAssertEqual(net.details.first { $0.label == "Wi-Fi signal" }?.signalBars, 4)
        XCTAssertNil(net.details.first { $0.label == "IP address" }?.signalBars)
    }
}
