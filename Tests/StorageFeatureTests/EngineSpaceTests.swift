import XCTest
import CoreGraphics
import CheckupCore
@testable import StorageFeature

final class ScanEngineTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testBlockClassification() {
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 0), .fast)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 9.99), .fast)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 10), .ok)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 29.9), .ok)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 30), .moderate)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 120), .slow)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 499), .slow)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: 500), .verySlow)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: .nan), .failed)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: -1), .failed)
        XCTAssertEqual(SurfaceScan.classify(blockMillis: .infinity), .failed)
    }

    func testDownsampleKeepsWorst() {
        let c: [BlockSpeed] = [.fast, .fast, .fast, .fast, .failed, .fast, .fast, .ok, .fast, .fast]
        XCTAssertEqual(SurfaceScan.downsample(c, cells: 2), [.failed, .ok])
        XCTAssertEqual(SurfaceScan.downsample(c, cells: 20), c, "no upsampling")
    }

    func testZonesMergeNeighbours() {
        let z = SurfaceScan.zones([(1, .slow), (2, .fast), (3, .failed), (10, .verySlow), (11, .moderate)])
        XCTAssertEqual(z.count, 2)
        XCTAssertEqual(z[0].start, 1); XCTAssertEqual(z[0].end, 3); XCTAssertEqual(z[0].worst, .failed)
        XCTAssertEqual(z[1].start, 10); XCTAssertEqual(z[1].end, 10); XCTAssertEqual(z[1].worst, .verySlow)
        XCTAssertTrue(SurfaceScan.zones([(0, .fast), (1, .moderate)]).isEmpty)
    }

    func testCurveAverages() {
        XCTAssertEqual(SurfaceScan.curve([1, 3, 5, 7], points: 2), [2, 6])
        XCTAssertEqual(SurfaceScan.curve([1, 2], points: 5), [1, 2])
    }

    func testWatchdogPausesWhenHotAndResumesAfterCooling() {
        var w = ScanWatchdog(baseline: nil, isRotational: false)
        XCTAssertEqual(w.hotLimit, 70)
        XCTAssertEqual(w.evaluate(smart: nil, temperature: 60), .proceed)
        XCTAssertEqual(w.evaluate(smart: nil, temperature: 71), .pause(temperature: 71))
        XCTAssertTrue(w.paused)
        XCTAssertEqual(w.evaluate(smart: nil, temperature: 68), .proceed, "still paused until cooled by 5 °C")
        XCTAssertEqual(w.evaluate(smart: nil, temperature: 65), .resume)
        XCTAssertFalse(w.paused)
        XCTAssertEqual(ScanWatchdog(baseline: nil, isRotational: true).hotLimit, 55)
        XCTAssertEqual(w.evaluate(smart: nil, temperature: nil), .proceed, "disks without temperature are scanned as before")
    }

    func testWatchdogStopsOnDegradation() {
        var base = SmartData(source: .nvmeInterface)
        base.mediaErrors = 1; base.availableSparePercent = 100; base.criticalWarning = 0
        var w = ScanWatchdog(baseline: base, isRotational: false)
        var now = base
        now.mediaErrors = 8
        XCTAssertEqual(w.evaluate(smart: now, temperature: 40), .proceed, "7 new errors: keep going")
        now.mediaErrors = 9
        XCTAssertEqual(w.evaluate(smart: now, temperature: 40), .stop(.mediaErrorsGrew(8)))
        now = base; now.availableSparePercent = 99
        XCTAssertEqual(w.evaluate(smart: now, temperature: 40), .stop(.spareDropped))
        now = base; now.criticalWarning = 0x02
        XCTAssertEqual(w.evaluate(smart: now, temperature: 40), .proceed, "heat bit alone does not stop the scan")
        now.criticalWarning = 0x04
        XCTAssertEqual(w.evaluate(smart: now, temperature: 40), .stop(.criticalWarning))

        var hdd = SmartData(source: .smartctl, attributes: [SmartAttribute(id: 5, name: "Reallocated_Sector_Ct", value: 200, threshold: 140, raw: 2)])
        var wh = ScanWatchdog(baseline: hdd, isRotational: true)
        hdd.attributes = [SmartAttribute(id: 5, name: "Reallocated_Sector_Ct", value: 199, threshold: 140, raw: 10)]
        XCTAssertEqual(wh.evaluate(smart: hdd, temperature: 40), .stop(.reallocatedGrew(8)))
    }

    func testStallDetection() {
        let t = Date()
        XCTAssertFalse(ScanWatchdog.isStalled(lastProgress: t.addingTimeInterval(-60), now: t, paused: false))
        XCTAssertTrue(ScanWatchdog.isStalled(lastProgress: t.addingTimeInterval(-121), now: t, paused: false))
        XCTAssertFalse(ScanWatchdog.isStalled(lastProgress: t.addingTimeInterval(-600), now: t, paused: true), "a hot pause is not a stall")
    }
}

final class BenchmarkTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testStatistics() {
        let v = (1...100).map(Double.init)
        XCTAssertEqual(BenchStats.percentile(v, 50), 50)
        XCTAssertEqual(BenchStats.percentile(v, 95), 95)
        XCTAssertEqual(BenchStats.percentile(v, 99), 99)
        XCTAssertEqual(BenchStats.percentile(v, 100), 100)
        XCTAssertEqual(BenchStats.percentile([7], 99), 7)
        XCTAssertNil(BenchStats.percentile([], 50))
        XCTAssertEqual(BenchStats.iops(ops: 2000, seconds: 0.5), 4000)
        XCTAssertEqual(BenchStats.iops(ops: 10, seconds: 0), 0)
        XCTAssertEqual(BenchStats.mbps(bytes: 512 * 1_048_576, seconds: 0.25), 2048)
        XCTAssertEqual(BenchStats.passAverage([900, 2000, 2200]), 2100, "the first pass (SLC warm-up) is skipped")
        XCTAssertEqual(BenchStats.passAverage([1500]), 1500)
        XCTAssertNil(BenchStats.passAverage([]))
        let access = [Double](repeating: 10, count: 98) + [900, 1000]
        XCTAssertEqual(BenchStats.trimmedMean(access), 10, "worst 2 % left out")
    }

    func testLatencyStats() {
        let l = LatencyStats.from(micros: (1...1000).map(Double.init))!
        XCTAssertEqual(l.p50, 500); XCTAssertEqual(l.p95, 950); XCTAssertEqual(l.p99, 990)
        XCTAssertEqual(l.min, 1); XCTAssertEqual(l.max, 1000); XCTAssertEqual(l.avg, 500.5)
        XCTAssertNil(LatencyStats.from(micros: []))
    }

    func testReferenceRanges() {
        let r = BenchReference.range(kind: .appleInternal).read
        XCTAssertEqual(BenchReference.percentile(r.lowerBound, in: r), 0)
        XCTAssertEqual(BenchReference.percentile(r.upperBound + 1000, in: r), 100)
        XCTAssertEqual(BenchReference.percentile((r.lowerBound + r.upperBound) / 2, in: r), 50)
        for k in [DiskKind.appleInternal, .internalSSD, .externalNVMe, .externalSSD, .hdd, .sdCard, .usbStick, .unknown] {
            let rr = BenchReference.range(kind: k)
            XCTAssertLessThan(rr.read.lowerBound, rr.read.upperBound)
        }
    }

    func testPreCheckNeverOnNearlyFullVolumes() {
        let tb: UInt64 = 1_000_000_000_000
        XCTAssertFalse(DiskBenchmark.preCheck(freeBytes: 50_000_000_000, totalBytes: tb, fileBytes: 512 << 20), "under 10 % free")
        XCTAssertTrue(DiskBenchmark.preCheck(freeBytes: 200_000_000_000, totalBytes: tb, fileBytes: 512 << 20))
        XCTAssertFalse(DiskBenchmark.preCheck(freeBytes: 4_000_000_000, totalBytes: 16_000_000_000, fileBytes: 128 << 20), "under 5 GB free")
        XCTAssertTrue(DiskBenchmark.preCheck(freeBytes: 6_000_000_000, totalBytes: 20_000_000_000, fileBytes: 512 << 20))
        XCTAssertFalse(DiskBenchmark.preCheck(freeBytes: 6_000_000_000, totalBytes: 20_000_000_000, fileBytes: 5_500_000_000), "file + reserve must fit")
        XCTAssertFalse(DiskBenchmark.preCheck(freeBytes: 1, totalBytes: 0, fileBytes: 1))
    }

    func testHistoryComparesSameModeOnly() {
        func run(_ mode: BenchResult.Mode, _ minutes: Double, _ read: Double) -> BenchResult {
            var r = BenchResult(diskKey: "k", diskTitle: "t", kind: "appleInternal", mode: mode)
            r.date = Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60)
            r.seqReadMBps = read
            return r
        }
        let full1 = run(.full, 0, 3000), quick = run(.quick, 10, 2000), full2 = run(.full, 20, 3300)
        var list: [BenchResult] = []
        for r in [full1, quick, full2] { list = BenchmarkHistory.inserting(r, into: list) }
        XCTAssertEqual(BenchmarkHistory.previous(of: full2, in: list)?.id, full1.id)
        XCTAssertNil(BenchmarkHistory.previous(of: quick, in: list))
        XCTAssertEqual(BenchmarkHistory.change(3300, 3000)!, 10, accuracy: 0.0001)
        XCTAssertNil(BenchmarkHistory.change(3300, 0))
        XCTAssertNil(BenchmarkHistory.change(nil, 3000))
        for i in 0..<30 { list = BenchmarkHistory.inserting(run(.full, Double(100 + i), 3000), into: list) }
        XCTAssertEqual(list.count, BenchmarkHistory.perDisk, "last 20 runs per disk")
    }

    func testFakeCapacityDetectionOnSimulatedStick() {
        let seed: UInt64 = 0xC0FFEE
        let total = 16 << 20, real = 10 << 20, chunk = 1 << 20
        // A genuine device returns what was written.
        let genuine = CapacityCheck.verifiedBytes(total: total, chunk: chunk, seed: seed) { off, n in
            (0..<(n / 8)).map { SplitMix64.word(position: UInt64((off / 8) + $0), seed: seed) }
        }
        XCTAssertEqual(genuine, total)
        // A fake stick wraps around after its real size: writes beyond it overwrite the start.
        let fake = CapacityCheck.verifiedBytes(total: total, chunk: chunk, seed: seed) { off, n in
            (0..<(n / 8)).map { i -> UInt64 in
                let pos = off / 8 + i
                // Addresses beyond the real size alias the low addresses, which were overwritten by the later (high) data.
                let aliased = pos * 8 >= real ? pos - real / 8 : pos
                return SplitMix64.word(position: UInt64(aliased), seed: seed)
            }
        }
        XCTAssertEqual(fake, real, "data stops being correct exactly at the real capacity")
        // A short read is treated as wrong data.
        XCTAssertEqual(CapacityCheck.verifiedBytes(total: total, chunk: chunk, seed: seed) { _, _ in [] }, 0)
    }

    func testSplitMixDeterministic() {
        XCTAssertEqual(SplitMix64.word(position: 5, seed: 1), SplitMix64.word(position: 5, seed: 1))
        XCTAssertNotEqual(SplitMix64.word(position: 5, seed: 1), SplitMix64.word(position: 6, seed: 1))
        XCTAssertNotEqual(SplitMix64.word(position: 5, seed: 1), SplitMix64.word(position: 5, seed: 2))
        var buf = [UInt64](repeating: 0, count: 64)
        buf.withUnsafeMutableBufferPointer { SplitMix64.fill($0.baseAddress!, count: 64, start: 100, seed: 9) }
        XCTAssertNil(buf.withUnsafeBufferPointer { SplitMix64.firstMismatch($0.baseAddress!, count: 64, start: 100, seed: 9) })
        buf[17] ^= 1
        XCTAssertEqual(buf.withUnsafeBufferPointer { SplitMix64.firstMismatch($0.baseAddress!, count: 64, start: 100, seed: 9) }, 17)
    }

    func testSustainedWriteCacheDetection() {
        var s: [SustainedWrite.Sample] = []
        var bytes = 0.0
        for i in 0..<30 {
            let mbps: Double = i < 12 ? 1500 : 300
            bytes += mbps * 1_048_576
            s.append(.init(bytes: bytes, mbps: mbps))
        }
        let r = SustainedWrite.detectCache(s)
        XCTAssertEqual(r.earlyMBps, 1500)
        XCTAssertEqual(r.afterMBps, 300)
        XCTAssertEqual(r.cacheBytes, s[12].bytes)
        let steady = SustainedWrite.detectCache((0..<20).map { .init(bytes: Double($0), mbps: 500) })
        XCTAssertNil(steady.cacheBytes)
        XCTAssertEqual(steady.afterMBps, 500)
        XCTAssertNil(SustainedWrite.detectCache([.init(bytes: 1, mbps: 1)]).earlyMBps, "too few samples")
    }
}

final class SpaceTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testTreemapAreasProportionalAndInside() {
        let items: [(id: String, weight: Double)] = [("a", 6), ("b", 6), ("c", 4), ("d", 3), ("e", 2), ("f", 2), ("g", 1), ("zero", 0), ("neg", -3)]
        let rect = CGRect(x: 10, y: 20, width: 600, height: 400)
        let out = Treemap.layout(items, in: rect)
        XCTAssertEqual(Set(out.map(\.id)), ["a", "b", "c", "d", "e", "f", "g"], "zero and negative weights are dropped")
        let total = 24.0
        var sum = 0.0
        for (id, r) in out {
            let w = items.first { $0.id == id }!.weight
            let area = Double(r.width * r.height)
            sum += area
            XCTAssertEqual(area, w / total * 240_000, accuracy: 240_000 * 0.005, id)
            XCTAssertGreaterThanOrEqual(r.minX, rect.minX - 0.01, id)
            XCTAssertGreaterThanOrEqual(r.minY, rect.minY - 0.01, id)
            XCTAssertLessThanOrEqual(r.maxX, rect.maxX + 0.01, id)
            XCTAssertLessThanOrEqual(r.maxY, rect.maxY + 0.01, id)
        }
        XCTAssertEqual(sum, 240_000, accuracy: 1)
        // No two rectangles overlap.
        for i in out.indices { for j in out.indices where j > i {
            let inter = out[i].rect.intersection(out[j].rect)
            XCTAssertTrue(inter.isNull || inter.width * inter.height < 0.5, "\(out[i].id) overlaps \(out[j].id)")
        } }
        XCTAssertTrue(Treemap.layout(items, in: .zero).isEmpty)
        XCTAssertTrue(Treemap.layout([], in: rect).isEmpty)
        XCTAssertEqual(Treemap.layout([("only", 5)], in: rect).first?.rect, rect)
    }

    func testCleanerAllowList() throws {
        let fm = FileManager.default
        let home = TestSupport.temporaryFile("home")
        let outside = TestSupport.temporaryFile("outside")
        defer { try? fm.removeItem(at: home); try? fm.removeItem(at: outside) }
        let caches = home.appendingPathComponent("Library/Caches")
        try fm.createDirectory(at: caches.appendingPathComponent("com.example.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: caches.appendingPathComponent("escape"), withDestinationURL: outside)

        XCTAssertTrue(Cleaner.isSafeToDelete(caches.appendingPathComponent("com.example.app/cache.db"), home: home))
        XCTAssertTrue(Cleaner.isSafeToDelete(home.appendingPathComponent("Downloads/installer.dmg"), home: home))
        XCTAssertTrue(Cleaner.isSafeToDelete(home.appendingPathComponent(".Trash/old.txt"), home: home))
        // Roots themselves, the home folder and ~/Library are refused.
        XCTAssertFalse(Cleaner.isSafeToDelete(caches, home: home))
        XCTAssertFalse(Cleaner.isSafeToDelete(home.appendingPathComponent("Downloads"), home: home))
        XCTAssertFalse(Cleaner.isSafeToDelete(home, home: home))
        XCTAssertFalse(Cleaner.isSafeToDelete(home.appendingPathComponent("Library"), home: home))
        // Outside the allow-list.
        XCTAssertFalse(Cleaner.isSafeToDelete(home.appendingPathComponent("Documents/thesis.pages"), home: home))
        XCTAssertFalse(Cleaner.isSafeToDelete(URL(fileURLWithPath: "/etc/hosts"), home: home))
        XCTAssertFalse(Cleaner.isSafeToDelete(URL(fileURLWithPath: "/System/Library/Caches/x"), home: home))
        XCTAssertFalse(Cleaner.isSafeToDelete(caches.appendingPathComponent("../../Documents/thesis.pages"), home: home))
        // A link inside an allowed folder cannot redirect a delete outside it.
        XCTAssertFalse(Cleaner.isSafeToDelete(caches.appendingPathComponent("escape/precious.txt"), home: home))
        // A look-alike folder name is not the allowed root.
        XCTAssertFalse(Cleaner.isSafeToDelete(home.appendingPathComponent("Library/CachesOld/x"), home: home))
    }

    func testCleanerSkipsUnsafeItemsAndOnlyOldFiles() async throws {
        let fm = FileManager.default
        let dir = TestSupport.temporaryFile("old")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent("old.log"), fresh = dir.appendingPathComponent("new.log")
        try Data(count: 10).write(to: old); try Data(count: 10).write(to: fresh)
        let past = Date().addingTimeInterval(-30 * 86400)
        try fm.setAttributes([.modificationDate: past, .creationDate: past], ofItemAtPath: old.path)
        let scan = Cleaner.oldFiles(in: dir, olderThan: Cleaner.minAge)
        XCTAssertEqual(scan.files.map(\.lastPathComponent), ["old.log"])

        // clean() refuses everything outside the allow-list (here: a temp folder that is not under the home folder's roots).
        let item = CleanItem(id: "x", title: "x", explanation: "", paths: [old], bytes: 10, risk: .ok, toTrash: false)
        let r = await Cleaner.clean([item])
        XCTAssertEqual(r.removed, 0)
        XCTAssertGreaterThanOrEqual(r.skipped, 1)
        XCTAssertTrue(fm.fileExists(atPath: old.path), "nothing outside the allow-list is ever deleted")
    }

    func testRecommendationRules() {
        let items = [
            CleanItem(id: "caches", title: "", explanation: "", paths: [], bytes: 3_000, risk: .ok, toTrash: false),
            CleanItem(id: "quicklook", title: "", explanation: "", paths: [], bytes: 0, risk: .ok, toTrash: false),
            CleanItem(id: "logs", title: "", explanation: "", paths: [], bytes: 0, risk: .ok, toTrash: false),
            CleanItem(id: "installers", title: "", explanation: "", paths: [], bytes: 9_000, risk: .info, toTrash: true),
            CleanItem(id: "olddl", title: "", explanation: "", paths: [], bytes: 5_000, risk: .warning, toTrash: true),
        ]
        let g = Recommendations.groups(items)
        XCTAssertEqual(g.safe.first?.id, "caches")
        XCTAssertEqual(g.checkFirst.map(\.id), ["installers", "olddl"])
        XCTAssertEqual(Recommendations.defaultSelection(items), ["caches", "quicklook"], "'Check first' is unticked by default; empty items too")
        let t = Recommendations.totals(items)
        XCTAssertEqual(t.safe, 3_000)
        XCTAssertEqual(t.checkFirst, 14_000)
        XCTAssertTrue(items.filter { !$0.safe }.allSatisfy(\.toTrash), "user files go to the Trash")
    }

    func testLowSpaceThresholds() {
        XCTAssertEqual(Recommendations.spaceSeverity(freeFraction: 0.04), .critical)
        XCTAssertEqual(Recommendations.spaceSeverity(freeFraction: 0.05), .warning)
        XCTAssertEqual(Recommendations.spaceSeverity(freeFraction: 0.099), .warning)
        XCTAssertEqual(Recommendations.spaceSeverity(freeFraction: 0.10), .ok)
        XCTAssertEqual(Recommendations.spaceSeverity(freeFraction: 0.6), .ok)
    }

    func testProtectedFolders() {
        let home = URL(fileURLWithPath: "/Users/tester")
        for p in ["/", "/System", "/System/Library/CoreServices", "/Library", "/Applications", "/Users", "/Users/tester",
                  "/Users/tester/Library", "/usr/bin"] {
            XCTAssertTrue(LargestFiles.isProtected(URL(fileURLWithPath: p), home: home), p)
        }
        for p in ["/Users/tester/Movies/holiday.mov", "/Applications/Foo.app", "/usr/local/bin/tool", "/System/Volumes/Data/Users/tester/x"] {
            XCTAssertFalse(LargestFiles.isProtected(URL(fileURLWithPath: p), home: home), p)
        }
        XCTAssertTrue(LargestFiles.isProgram(URL(fileURLWithPath: "/Applications/Foo.app")))
        XCTAssertFalse(LargestFiles.isProgram(URL(fileURLWithPath: "/Users/tester/Movies/a.mov")))
    }

    func testCategories() {
        let h = "/Users/tester"
        XCTAssertEqual(SpaceCategory.of(path: h + "/Library/Caches/com.x/y", home: h), .safeToRemove)
        XCTAssertEqual(SpaceCategory.of(path: h + "/Downloads/Installer.dmg", home: h), .diskImages)
        XCTAssertEqual(SpaceCategory.of(path: h + "/Downloads/notes.txt", home: h), .downloads)
        XCTAssertEqual(SpaceCategory.of(path: h + "/Documents/backup.zip", home: h), .archives)
        XCTAssertEqual(SpaceCategory.of(path: h + "/code/web/node_modules/react/index.js", home: h), .developer)
        XCTAssertEqual(SpaceCategory.of(path: h + "/Library/Developer/CoreSimulator/Devices", home: h), .developer)
        XCTAssertEqual(SpaceCategory.of(path: h + "/Pictures/Photos Library.photoslibrary", home: h), .documents)
        XCTAssertEqual(SpaceCategory.of(path: "/Applications/Pages.app", home: h), .apps)
        XCTAssertEqual(SpaceCategory.of(path: "/System/Library/Frameworks", home: h), .macOS)
        XCTAssertEqual(SpaceCategory.of(path: h + "/Library/Application Support/Steam/steamapps", home: h), .games)
        XCTAssertEqual(SpaceCategory.of(path: h + "/random.bin", home: h), .other)
    }

    func testLargestFilesFiltersAndAges() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let files = [
            LargeFile(url: URL(fileURLWithPath: "/a.mov"), size: 5_000, modified: now, category: .documents),
            LargeFile(url: URL(fileURLWithPath: "/b.dmg"), size: 9_000, modified: now.addingTimeInterval(-400 * 86400), category: .diskImages),
            LargeFile(url: URL(fileURLWithPath: "/c.zip"), size: 1_000, modified: now, category: .archives),
        ]
        XCTAssertEqual(LargestFiles.apply(.all, to: files, now: now).map(\.url.lastPathComponent), ["b.dmg", "a.mov", "c.zip"])
        XCTAssertEqual(LargestFiles.apply(.media, to: files, now: now).map(\.url.lastPathComponent), ["a.mov"])
        XCTAssertEqual(LargestFiles.apply(.images, to: files, now: now).map(\.url.lastPathComponent), ["b.dmg"])
        XCTAssertEqual(LargestFiles.apply(.archives, to: files, now: now).map(\.url.lastPathComponent), ["c.zip"])
        XCTAssertEqual(LargestFiles.apply(.old, to: files, now: now).map(\.url.lastPathComponent), ["b.dmg"])
        XCTAssertEqual(LargestFiles.apply(.all, to: files, now: now, limit: 1).count, 1)
        XCTAssertNil(LargestFiles.age(nil, now: now))
        XCTAssertNotNil(LargestFiles.age(now.addingTimeInterval(-3 * 86400), now: now))
        XCTAssertNotEqual(LargestFiles.age(now, now: now), LargestFiles.age(now.addingTimeInterval(-86400 * 1.5), now: now))
    }

    func testVolumeHelpers() {
        var v = VolumeInfo(id: "disk3s5", name: "Data", mountPoint: "/System/Volumes/Data", fileSystem: "APFS", sizeBytes: 1000)
        v.freeBytes = 100
        v.importantFreeBytes = 250
        XCTAssertEqual(v.purgeableBytes, 150, "purgeable = important-use free − plain free")
        XCTAssertEqual(v.freeFraction, 0.1)
        v.importantFreeBytes = 50
        XCTAssertNil(v.purgeableBytes)
    }
}
