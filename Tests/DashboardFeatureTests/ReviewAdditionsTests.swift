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

    // MARK: Fallback checks (panics, crashes, extensions)

    func testKmutilParsing() {
        let out = """
        No variant specified, falling back to release
        Index Refs Address            Size       Wired      Name (Version) UUID <Linked Against>
            1  163 0                  0          0          com.apple.kpi.bsd (24.2.0) 8F9F5D9E-0000-0000-0000-000000000000 <>
          213    0 0xfffffe0007d6c000 0x8000     0x8000     com.example.driver.Foo (1.2.3) 11111111-2222-3333-4444-555555555555 <8 7 6 5 3 1>
          214    0 0xfffffe0007d74000 0x4000     0x4000     com.example.driver.Foo (1.2.3) 11111111-2222-3333-4444-555555555555 <8 7>
        """
        XCTAssertEqual(OwnChecks.parseThirdPartyKexts(out), ["com.example.driver.Foo"])
        XCTAssertEqual(OwnChecks.parseThirdPartyKexts(""), [])
    }

    func testSystemExtensionsParsing() {
        let out = "2 extension(s)\n"
            + "--- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))\n"
            + "enabled\tactive\tteamID\tbundleID (version)\tname\t[state]\n"
            + "*\t*\t4AYE5J54KN\tcom.vendor.network-monitoring (26.2.2/9016)\tcom.vendor.network-monitoring\t[activated enabled]\n"
            + "\t\tABCDE12345\tcom.vendor.filter (1.0/1)\tFilter\t[activated waiting for user]\n"
        let list = OwnChecks.parseSystemExtensions(out)
        XCTAssertEqual(list.map(\.bundleID), ["com.vendor.network-monitoring", "com.vendor.filter"])
        XCTAssertEqual(list.map(\.waitingForUser), [false, true])
    }

    func testExtensionsVerdict() {
        XCTAssertEqual(OwnChecks.extensionsResult(kexts: nil, systemExtensions: nil).severity, .notTested)
        XCTAssertEqual(OwnChecks.extensionsResult(kexts: [], systemExtensions: []).severity, .ok)
        XCTAssertEqual(OwnChecks.extensionsResult(kexts: ["com.example.k"], systemExtensions: []).severity, .info)
        let waiting = OwnChecks.extensionsResult(kexts: [], systemExtensions: [.init(bundleID: "com.vendor.filter", state: "activated waiting for user")])
        XCTAssertEqual(waiting.severity, .warning)
        XCTAssertNotNil(waiting.action)
    }

    func testPanicAndCrashVerdicts() {
        XCTAssertEqual(OwnChecks.panicsResult(panics: nil).severity, .notTested)
        XCTAssertEqual(OwnChecks.panicsResult(panics: 0).severity, .ok)
        XCTAssertEqual(OwnChecks.panicsResult(panics: 1).severity, .warning)
        XCTAssertEqual(OwnChecks.panicsResult(panics: 3).severity, .critical)
        XCTAssertEqual(OwnChecks.crashesResult(crashes: 0).severity, .ok)
        XCTAssertEqual(OwnChecks.crashesResult(crashes: 4).severity, .info)
        XCTAssertEqual(OwnChecks.crashesResult(crashes: 11).severity, .warning)
    }

    func testFallbackTokenAlternatives() {
        func def(_ id: String) -> HealthCheckDefinition {
            HealthCheckDefinition(id: id, group: .system, order: 0, title: { id }) { HealthCheckResult(id: id, group: .system, title: id, severity: .ok, summary: "") }
        }
        let fallbacks = OwnChecks.fallbackDefinitions
        let ids = Set(fallbacks.map(\.definition.id))
        XCTAssertTrue(ids.isSuperset(of: [OwnChecks.prefix + "panics", OwnChecks.prefix + "crashes", OwnChecks.prefix + "extensions"]))
        // The Benchmark & Memory module's "lastTest" check owns the memory test; Diagnostics checks own panics/extensions.
        let registered = [def("benchmark-memory.lastTest"), def("diagnostics.kernel-panics"), def("diagnostics.extensions")]
        let collected = Set(HealthRunner.collectDefinitions(registered: registered, fallbacks: fallbacks).map(\.id))
        XCTAssertFalse(collected.contains(OwnChecks.prefix + "memory-test"))
        XCTAssertFalse(collected.contains(OwnChecks.prefix + "panics"))
        XCTAssertFalse(collected.contains(OwnChecks.prefix + "extensions"))
        XCTAssertTrue(collected.contains(OwnChecks.prefix + "crashes"))
    }
}
