import XCTest
import CheckupCore
@testable import BenchmarkMemoryFeature

final class MemoryPatternTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func withBuffer(_ words: Int = 4096, _ body: (UnsafeMutableBufferPointer<UInt64>) -> Void) {
        let b = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words)
        defer { b.deallocate() }
        b.initialize(repeating: 0)
        body(b)
    }

    func testPatternsFindNoErrorsOnGoodMemory() {
        withBuffer { b in
            XCTAssertEqual(MemoryPatterns.walkingOnes(b), 0)
            XCTAssertEqual(MemoryPatterns.addressInAddress(b), 0)
            XCTAssertEqual(MemoryPatterns.checkerboard(b), 0)
            XCTAssertEqual(MemoryPatterns.randomFill(b, seed: 7), 0)
            XCTAssertEqual(MemoryPatterns.movingInversions(b, pattern: 0x5555_5555_5555_5555), 0)
            for k in MemoryPatterns.Kind.allCases { XCTAssertEqual(k.run(b, seed: 3), 0, k.rawValue) }
        }
    }

    func testInjectedBitFlipIsFoundAndLocated() {
        for kind in MemoryPatterns.Kind.allCases {
            withBuffer { b in
                var injected = false
                var found: [(Int, UInt64, UInt64)] = []
                let n = kind.run(b, seed: 11, between: { buf in
                    if !injected { buf[1234] ^= 1 << 17; injected = true }
                }, report: { i, e, a in found.append((i, e, a)) })
                XCTAssertGreaterThanOrEqual(n, 1, kind.rawValue)
                XCTAssertEqual(found.first?.0, 1234, kind.rawValue)
                if let f = found.first { XCTAssertEqual(f.1 ^ f.2, 1 << 17, kind.rawValue) }
            }
        }
    }

    func testMemoryErrorFlippedBits() {
        let e = MemoryError(pattern: "zeros", offset: 8, expected: 0, actual: 0b1001)
        XCTAssertEqual(e.flippedBits, [0, 3])
    }

    func testErrorLogFloodLimit() {
        let log = MemoryErrorLog(limit: 3)
        for i in 0..<10 { log.add(MemoryError(pattern: "x", offset: UInt64(i), expected: 0, actual: 1)) }
        XCTAssertEqual(log.count, 10); XCTAssertEqual(log.errors.count, 3)
    }

    func testTestableBytes() {
        let gb: UInt64 = 1 << 30
        XCTAssertEqual(MemoryTestRunner.testableBytes(free: 8 * gb, total: 16 * gb, pressure: .warning), 0)
        XCTAssertEqual(MemoryTestRunner.testableBytes(free: 1 * gb, total: 16 * gb, pressure: .normal), 0)
        let t = MemoryTestRunner.testableBytes(free: 8 * gb, total: 16 * gb, pressure: .normal)
        XCTAssertEqual(t, 6 * gb - MemoryTestRunner.reserve)                  // 75 % of 8 GB minus 1.5 GB
        XCTAssertEqual(t % (16 * 1024 * 1024), 0)
        XCTAssertLessThanOrEqual(MemoryTestRunner.testableBytes(free: 64 * gb, total: 16 * gb, pressure: .normal), 8 * gb)
        XCTAssertEqual(MemoryTestRunner.integrityBytes(testable: 10 * gb), 256 * 1024 * 1024)
    }

    func testPatternRunOnMappedBlocks() async {
        let log = MemoryErrorLog()
        let r = await MemoryTestRunner.runPatterns(totalBytes: 4 * 1024 * 1024, chunks: 2, kinds: [.zeros, .address], threads: 2,
                                                   stop: StopFlag(), log: log) { _, _ in }
        XCTAssertEqual(r.bytes, 4 * 1024 * 1024)
        XCTAssertEqual(r.errors, 0)
    }
}

final class MemoryParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testSwapUsageParser() {
        let s = MemoryFacts.parseSwapUsage("total = 4096.00M  used = 2641.44M  free = 1454.56M  (encrypted)")
        XCTAssertEqual(s?.totalBytes, 4096 * 1024 * 1024)
        XCTAssertEqual(Double(s!.usedBytes), 2641.44 * 1024 * 1024, accuracy: 1)
        XCTAssertTrue(s!.encrypted)
        XCTAssertEqual(MemoryFacts.parseSwapUsage("total = 0.00M  used = 0.00M  free = 0.00M")?.usedBytes, 0)
        XCTAssertNil(MemoryFacts.parseSwapUsage("garbage"))
    }

    func testSPMemoryParser() {
        let json = #"{"SPMemoryDataType":[{"dimm_manufacturer":"Micron","dimm_type":"LPDDR5","SPMemoryDataType":"24 GB"}]}"#
        let sp = MemoryFacts.parseSPMemory(Data(json.utf8))
        XCTAssertEqual(sp, MemoryFacts.SPMemory(type: "LPDDR5", manufacturer: "Micron", size: "24 GB"))
        let empty = #"{"SPMemoryDataType":[{"dimm_type":"Unknown","SPMemoryDataType":"8 GB"}]}"#
        XCTAssertNil(MemoryFacts.parseSPMemory(Data(empty.utf8))?.type)
        XCTAssertNil(MemoryFacts.parseSPMemory(Data("{}".utf8)))
    }

    func testBandwidthClass() {
        XCTAssertEqual(MemoryFacts.bandwidthClass(chip: "Apple M1"), 68)
        XCTAssertEqual(MemoryFacts.bandwidthClass(chip: "Apple M4 Pro"), 273)
        XCTAssertEqual(MemoryFacts.bandwidthClass(chip: "Apple M2 Ultra"), 800)
        XCTAssertEqual(MemoryFacts.bandwidthClass(chip: "Apple M3 Max"), 400)
        XCTAssertNil(MemoryFacts.bandwidthClass(chip: "Intel Core i7"))
    }

    func testConfigurationChecks() {
        XCTAssertEqual(MemoryChecks.pressure(.critical).severity, .critical)
        let gb: UInt64 = 1 << 30
        XCTAssertEqual(MemoryChecks.swap(usedBytes: 0, totalMemory: 16 * gb).severity, .ok)
        XCTAssertEqual(MemoryChecks.swap(usedBytes: 4 * gb, totalMemory: 16 * gb).severity, .info)
        XCTAssertEqual(MemoryChecks.swap(usedBytes: 9 * gb, totalMemory: 16 * gb).severity, .warning)
        XCTAssertEqual(MemoryChecks.swap(usedBytes: 0, totalMemory: 16 * gb, growthBytesPerMinute: 1e9).key, "bench.mem.check.swap.growing")
        XCTAssertTrue(MemoryChecks.smallMemory(8 * gb))
        XCTAssertFalse(MemoryChecks.smallMemory(16 * gb))
        let calm = (0..<10).map { _ in MemoryChecks.EnoughSample(swapInsPerSecond: 0, pageInsPerSecond: 20, pressure: .normal, swapUsedBytes: gb) }
        XCTAssertEqual(MemoryChecks.enough(calm)?.severity, .ok)
        var growing = calm; growing[9].swapUsedBytes = gb + 200 * 1024 * 1024
        XCTAssertEqual(MemoryChecks.enough(growing)?.key, "bench.mem.enough.short")
        var crit = calm; crit[4].pressure = .critical
        XCTAssertEqual(MemoryChecks.enough(crit)?.severity, .critical)
        XCTAssertNil(MemoryChecks.enough([]))
        XCTAssertEqual(MemoryChecks.gaugeSeverity(usedPercent: 95, pressure: .normal), .info)
        XCTAssertEqual(MemoryChecks.gaugeSeverity(usedPercent: 50, pressure: .warning), .warning)
    }

    func testCrashEvidenceScan() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "panic(cpu 0 caller 0x1): zone_require failed: address not in zone".write(to: dir.appendingPathComponent("panic-full-2026-12-01.panic"), atomically: true, encoding: .utf8)
        try "panic(cpu 2 caller 0x2): watchdog timeout".write(to: dir.appendingPathComponent("panic-full-2026-12-02.panic"), atomically: true, encoding: .utf8)
        try "Memory corruption".write(to: dir.appendingPathComponent("Safari-2026.ips"), atomically: true, encoding: .utf8)
        let found = MemoryChecks.scanCrashEvidence(days: 30, folders: [dir])
        XCTAssertEqual(found.map(\.file), ["panic-full-2026-12-01.panic"])
    }
}

final class BenchKernelTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testMandelbrotRowDeterministic() {
        XCTAssertEqual(CPUBench.mandelbrotRow(512), CPUBench.mandelbrotRow(512))
        XCTAssertEqual(CPUBench.mandelbrotRow(0), 1024 * 2 + 1)   // top row: every pixel escapes after 1 iteration, except c = -2i (2)
        XCTAssertGreaterThan(CPUBench.mandelbrotRow(512), CPUBench.mandelbrotRow(0))
    }

    func testFFTDeterministicAndEnergyCheck() {
        XCTAssertEqual(CPUBench.fftChecksum(seed: 5), CPUBench.fftChecksum(seed: 5))
        XCTAssertNotEqual(CPUBench.fftChecksum(seed: 5), CPUBench.fftChecksum(seed: 6))
        var re = [Double](repeating: 0, count: 8), im = [Double](repeating: 0, count: 8)
        re[0] = 1   // impulse → flat spectrum
        let ok = re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in CPUBench.fft(r, i) } }
        XCTAssertTrue(ok)
        XCTAssertEqual(re, [Double](repeating: 1, count: 8))
    }

    func testCompressionDeterministic() {
        let sample = CPUBench.compressionSample(size: 256 * 1024)
        XCTAssertEqual(sample, CPUBench.compressionSample(size: 256 * 1024))
        let dst = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 300 * 1024)
        defer { dst.deallocate() }
        let a = sample.withUnsafeBufferPointer { CPUBench.compress($0, into: dst) }
        let b = sample.withUnsafeBufferPointer { CPUBench.compress($0, into: dst) }
        XCTAssertEqual(a, b)
        XCTAssertGreaterThan(a, 0)
        XCTAssertLessThan(Double(a) / Double(sample.count), 0.6)   // text-like data compresses well
    }

    func testTinyRealRuns() async {
        let stop = StopFlag()
        let mb = await CPUBench.mandelbrotWork(duration: 0.1, threads: 2, stop: stop)
        XCTAssertGreaterThan(mb, 0)
        let fft = await CPUBench.fftRate(duration: 0.1, threads: 1, stop: stop)
        XCTAssertGreaterThan(fft.perSecond, 0); XCTAssertEqual(fft.mismatches, 0)
        let c = await CPUBench.compressionRate(duration: 0.1, threads: 1, stop: stop, sample: CPUBench.compressionSample(size: 512 * 1024))
        XCTAssertGreaterThan(c, 0)
        XCTAssertGreaterThan(CPUBench.points(mandelbrotWork: CPUBench.mandelbrotNorm, fftPerSecond: CPUBench.fftNorm), 0.99)
        XCTAssertEqual(CPUBench.sustainedRatio(early: 100, late: 80), 0.8)
        XCTAssertNil(CPUBench.sustainedRatio(early: 0, late: 80))
    }

    func testStopFlagEndsRunQuickly() async {
        let stop = StopFlag(); stop.set()
        let start = Date()
        _ = await CPUBench.mandelbrotWork(duration: 10, threads: 2, stop: stop)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testMemoryChainAndBandwidthSmall() async {
        let chain = MemoryBench.makeChain(count: 1000, seed: 1)
        XCTAssertTrue(MemoryBench.isSingleCycle(chain))
        XCTAssertEqual(MemoryBench.makeChain(count: 1000, seed: 1), chain)
        let bw = await MemoryBench.bandwidth(bytes: 8 * 1024 * 1024, threads: 2, secondsPerTest: 0.05, stop: StopFlag())
        XCTAssertNotNil(bw); XCTAssertGreaterThan(bw!.readGBps, 0)
        let lat = await MemoryBench.latency(bytes: 1024 * 1024, passes: 2, stepsPerPass: 10_000, stop: StopFlag())
        XCTAssertNotNil(lat)
        XCTAssertEqual(MemoryBench.median([3, 1, 2]), 2)
        XCTAssertEqual(MemoryBench.bufferBytes(physicalMemory: 8 << 30), 256 * 1024 * 1024)
        XCTAssertEqual(MemoryBench.bufferBytes(physicalMemory: 512 << 20), 64 * 1024 * 1024)
    }

    func testStoragePlan() {
        let gb: UInt64 = 1 << 30
        let big = StorageBench.plan(free: 200 * gb, total: 500 * gb)
        XCTAssertEqual(big.fileBytes, StorageBench.largeFile); XCTAssertTrue(big.fits)
        XCTAssertEqual(big.neededBytes, StorageBench.largeFile + 10 * gb)   // 2 % of 500 GB
        let small = StorageBench.plan(free: 2 * gb, total: 100 * gb)
        XCTAssertEqual(small.fileBytes, StorageBench.smallFile)
        XCTAssertEqual(small.neededBytes, StorageBench.smallFile + 2 * gb)  // 2 % of 100 GB = 2 GB > 1 GB minimum
        XCTAssertFalse(small.fits)
        let tiny = StorageBench.plan(free: 1300 * 1024 * 1024, total: 32 * gb)
        XCTAssertEqual(tiny.neededBytes, StorageBench.smallFile + gb)       // 1 GB minimum reserve
        XCTAssertTrue(tiny.fits)
        XCTAssertEqual(StorageBench.holdRatio([1, 1, 1, 2]), 0.5)
        XCTAssertNil(StorageBench.holdRatio([1]))
        XCTAssertTrue(StorageBench.isOwnTempName(".maccheckup-bench-ABC.tmp"))
        XCTAssertFalse(StorageBench.isOwnTempName("Documents"))
        let a = BenchVolume(url: URL(fileURLWithPath: "/Volumes/B"), name: "B", isInternal: false, isBoot: false, freeBytes: 0, totalBytes: 1)
        let b = BenchVolume(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", isInternal: true, isBoot: true, freeBytes: 0, totalBytes: 1)
        let c = BenchVolume(url: URL(fileURLWithPath: "/Volumes/A"), name: "A", isInternal: true, isBoot: false, freeBytes: 0, totalBytes: 1)
        XCTAssertEqual(VolumeInfo.sortVolumes([a, c, b]).map(\.name), ["Macintosh HD", "A", "B"])
    }

    func testStorageBenchTinyRunLeavesNoFile() async throws {
        // Uses the app cache folder (temporary test data folder) as the "boot volume" target.
        let root = URL(fileURLWithPath: "/")
        guard let free = VolumeInfo.freeBytes(root), free > 20 * (1 << 30) else { throw XCTSkip("not enough free space") }
        let vol = BenchVolume(url: root, name: "test", isInternal: true, isBoot: true, freeBytes: free, totalBytes: VolumeInfo.totalBytes(root) ?? 0)
        let stop = StopFlag(); stop.set()   // stop at once: proves the file is removed even when stopped
        let r = await StorageBench.run(volume: vol, stop: stop) { _, _, _ in }
        XCTAssertEqual(try? r.get(), nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: AppPaths.cache.path).filter(StorageBench.isOwnTempName)
        XCTAssertTrue(left.isEmpty)
    }

    func testGraphicsHelpers() {
        XCTAssertEqual(GraphicsBench.calibrate(units: 2, seconds: 0.01), 40)
        XCTAssertEqual(GraphicsBench.calibrate(units: 2, seconds: 10), 1)
        XCTAssertEqual(GraphicsBench.stats([3, 1, 2, .nan, 0]), GraphicsBench.BatchStats(median: 2, min: 1, max: 3, batches: 3))
        XCTAssertNil(GraphicsBench.stats([]))
    }

    func testMetalShadersCompile() throws {
        guard let d = MTLCreateSystemDefaultDeviceIfAvailable() else { throw XCTSkip("no Metal device") }
        XCTAssertNoThrow(try d.makeLibrary(source: GraphicsBench.shaderSource, options: nil))
    }
}

import Metal
private func MTLCreateSystemDefaultDeviceIfAvailable() -> MTLDevice? { MTLCreateSystemDefaultDevice() }

final class EnergyModeTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    static let cap = """
    Capabilities for AC Power:
     displaysleep
     disksleep
     sleep
     lowpowermode
     highpowermode
    """
    static let custom = """
    Battery Power:
     lidwake              1
     powermode            0
    AC Power:
     lidwake              1
     powermode            2
    """

    func testParsers() {
        XCTAssertTrue(EnergyMode.parseCapabilities(Self.cap).isSuperset(of: ["highpowermode", "lowpowermode", "sleep"]))
        let c = EnergyMode.parseCustom(Self.custom)
        XCTAssertEqual(c["-b"]?["powermode"], "0")
        XCTAssertEqual(c["-c"]?["powermode"], "2")
    }

    func testPlanHighPower() {
        let p = EnergyMode.plan(capabilities: EnergyMode.parseCapabilities(Self.cap), custom: EnergyMode.parseCustom(Self.custom), lowPowerOn: false)
        XCTAssertEqual(p?.target, 2); XCTAssertEqual(p?.original, ["-b": 0, "-c": 2]); XCTAssertTrue(p!.highPower)
        XCTAssertEqual(EnergyMode.applyScript(p!), "'/usr/bin/pmset' '-a' 'powermode' '2'")
        XCTAssertEqual(EnergyMode.revertScript(key: "powermode", original: p!.original),
                       "'/usr/bin/pmset' '-b' 'powermode' '0' && '/usr/bin/pmset' '-c' 'powermode' '2'")
        // already at High Power everywhere: nothing to raise
        let allHigh = EnergyMode.parseCustom("AC Power:\n powermode            2\n")
        XCTAssertNil(EnergyMode.plan(capabilities: ["highpowermode"], custom: allHigh, lowPowerOn: false))
    }

    func testPlanLowPowerOnly() {
        let custom = EnergyMode.parseCustom("Battery Power:\n lowpowermode         1\nAC Power:\n lowpowermode         0\n")
        let p = EnergyMode.plan(capabilities: ["lowpowermode"], custom: custom, lowPowerOn: true)
        XCTAssertEqual(p?.key, "lowpowermode"); XCTAssertEqual(p?.target, 0); XCTAssertFalse(p!.highPower)
        let off = EnergyMode.parseCustom("AC Power:\n lowpowermode         0\n")
        XCTAssertNil(EnergyMode.plan(capabilities: ["lowpowermode"], custom: off, lowPowerOn: false))
    }

    func testOriginalFromRecord() {
        let rec = ChangeRecord(key: EnergyMode.journalKey, module: "benchmark-memory", kind: EnergyMode.kind, title: "t",
                               original: .object(["key": .string("powermode"), "values": .object(["-c": .number(1), "-b": .number(0), "x; rm": .number(3)])]),
                               applied: .number(2), temporary: true)
        let o = EnergyMode.original(from: rec)
        XCTAssertEqual(o?.key, "powermode"); XCTAssertEqual(o?.values, ["-c": 1, "-b": 0])
        let bad = ChangeRecord(key: "k", module: "m", kind: "k", title: "t", original: .object(["key": .string("sleep; reboot")]), applied: .null)
        XCTAssertNil(EnergyMode.original(from: bad))
    }
}
