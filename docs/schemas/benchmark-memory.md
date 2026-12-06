# Implementation schema: benchmark-memory

Target `BenchmarkMemoryFeature` (sources `Sources/BenchmarkMemoryFeature/`), tests `BenchmarkMemoryFeatureTests` (`Tests/BenchmarkMemoryFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Benchmark page (processor, memory, storage, graphics tests, 0-10 marks, pre-checks, run flow, results, last 10 runs) and RAM page (live usage, memory hardware/configuration view, top processes by memory, Basic/Advanced memory tests, Apple Diagnostics guidance).

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| TP-27 | Benchmark page: 0–10 marks, general mark, performance class | full |
| TP-28 | Benchmark tests: processor | full |
| TP-29 | Benchmark tests: memory | full |
| TP-30 | Benchmark tests: storage (with drive picker) | full |
| TP-31 | Benchmark tests: graphics (with adapter picker) | full |
| TP-32 | Benchmark pre-checks (tiles) and 'Turbo for the test' switch | full |
| TP-33 | Benchmark run flow: banner, steps, live values, Esc to stop, cooling pause | full |
| TP-34 | Benchmark results: final banner, advice, suspect values, Copy results, Run again | full |
| TP-35 | Raw benchmark values saved (last 10 runs) | full |
| TP-36 | Legacy quick CPU and GPU benchmark windows | not-applicable |
| SMP-19 | RAM page: usage card (live) | full |
| SMP-20 | RAM page: modules / slots view | analog |
| SMP-21 | RAM configuration card and checks | analog |
| SMP-22 | RAM page: top processes by memory | full |
| SMP-23 | Memory tests (Basic / Advanced sequence) | full |
| SMP-24 | Windows Memory Diagnostic button | analog |
| SMP-42 | Cross-cutting behaviour for this area (notifications, dashboard rows, reports, persistence, languages) (shared: implement the part that concerns this module's pages) | full |

## Entry points (already scaffolded, keep the names)

- `BenchmarkMemoryModule.descriptor` (id `benchmark-memory`), pages `BenchmarkPage` (`PageID.benchmark`) and
  `MemoryPage` (`PageID.memory`). No auxiliary windows.
- Localization key prefixes: `bench.` (Benchmark page) and `bench.mem.` (RAM page).

## Files to create (inside `Sources/BenchmarkMemoryFeature/`)

| File | Content |
|---|---|
| `BenchmarkMemoryModule.swift` | Descriptor, health checks, report sections, diagnostics, reverter for the temporary energy mode. |
| `Benchmark/BenchmarkPage.swift` | Pre-check tiles, test list, run banner/steps, results. |
| `Benchmark/BenchmarkRunner.swift` | `BenchmarkRunner.shared` state machine (steps, cooling pause, cancel). |
| `Benchmark/Tests/CPUBench.swift` | Single-thread and multi-thread: integer, floating point (Accelerate/vDSP), compression (`Compression`), hashing/AES (CryptoKit). |
| `Benchmark/Tests/MemoryBench.swift` | Copy/fill throughput (memcpy/memset on large buffers), latency (pointer chasing). |
| `Benchmark/Tests/StorageBench.swift` | Sequential and 4K random read/write on a chosen volume using a temp file with `F_NOCACHE`; own implementation (the Storage module has a separate, deeper disk benchmark). |
| `Benchmark/Tests/GraphicsBench.swift` | Metal compute + offscreen render workload; device picker (integrated GPU, eGPU not supported on Apple silicon → single entry). |
| `Benchmark/Scoring.swift` | Raw values → 0–10 marks, general mark, performance class, advice, suspect-value detection. |
| `Benchmark/PreChecks.swift` | Tiles: on battery, Low Power Mode, thermal state, background load, free space, free memory. |
| `Benchmark/BenchmarkHistory.swift` | Last 10 runs in `AppPaths.benchmark` (`benchmark-history.json`). |
| `Memory/MemoryPage.swift` | Usage card (live), hardware/configuration card, top processes, test card. |
| `Memory/MemoryFacts.swift` | Memory hardware facts (unified memory size, type, manufacturer when exposed, swap, compression, page size). |
| `Memory/MemoryChecks.swift` | Pure configuration checks (pressure, swap growth, memory vs workload). |
| `Memory/MemoryTestRunner.swift`, `Memory/MemoryPatterns.swift` | Basic / Advanced user-space test sequence. |

## Types and signatures

```swift
enum BenchTest: String, Codable, CaseIterable { case processor, memory, storage, graphics }
struct RawBenchValues: Codable, Equatable {          // every field optional; units in the name
    var cpuSingle: Double?; var cpuMulti: Double?; var memCopyGBps: Double?; var memLatencyNs: Double?
    var diskSeqReadMBps: Double?; var diskSeqWriteMBps: Double?; var disk4KReadIOPS: Double?; var disk4KWriteIOPS: Double?
    var gpuComputeScore: Double?; var gpuRenderFPS: Double?
}
struct BenchRun: Codable, Identifiable, Equatable { var id: UUID; var date: Date; var machine: String; var raw: RawBenchValues; var marks: [BenchTest: Double]; var general: Double; var notes: [String] }
enum Scoring {                                       // pure
    static func mark(_ test: BenchTest, raw: RawBenchValues) -> Double?        // 0...10, piecewise-log curve from reference table
    static func general(_ marks: [BenchTest: Double]) -> Double               // weighted; missing tests reweighted
    static func performanceClass(_ general: Double) -> PerformanceClass       // basic, everyday, capable, fast, workstation
    static func suspects(raw: RawBenchValues, context: PreCheckState) -> [SuspectValue]
    static func advice(marks: [BenchTest: Double], context: PreCheckState) -> [String]   // localization keys
}
final class BenchmarkRunner: ObservableObject {
    static let shared: BenchmarkRunner
    @Published private(set) var step: BenchStep?       // which test, phase, live value
    @Published private(set) var progress: Double
    @Published private(set) var lastRun: BenchRun?
    func run(tests: Set<BenchTest>, volume: URL?, highPowerForTest: Bool) async
    func cancel()
}
enum MemoryTestLevel: String, Codable { case basic, advanced }
struct MemoryTestResult: Codable, Equatable { var level: MemoryTestLevel; var testedBytes: UInt64; var passes: Int; var errors: [MemoryError]; var duration: Double; var stopped: Bool }
enum MemoryPatterns {                                // pure, operate on UnsafeMutableBufferPointer<UInt64>
    static func walkingOnes(_ b: UnsafeMutableBufferPointer<UInt64>) -> Int
    static func addressInAddress(_ b: UnsafeMutableBufferPointer<UInt64>) -> Int
    static func checkerboard(_ b: UnsafeMutableBufferPointer<UInt64>) -> Int
    static func randomFill(_ b: UnsafeMutableBufferPointer<UInt64>, seed: UInt64) -> Int
    static func movingInversions(_ b: UnsafeMutableBufferPointer<UInt64>, pattern: UInt64) -> Int   // each returns error count
}
final class MemoryTestRunner: ObservableObject {
    static let shared: MemoryTestRunner
    @Published private(set) var running: Bool
    @Published private(set) var progress: Double
    @Published private(set) var result: MemoryTestResult?
    func start(_ level: MemoryTestLevel)
    func stop()
    static func testableBytes(free: UInt64, total: UInt64, pressure: MemoryPressure) -> UInt64   // pure; leaves headroom, 0 under pressure
}
```

## Data sources

- Live memory: `SensorHub.shared.snapshot.memory` (`MemoryStats`: used, wired, compressed, cached, swap,
  pressure) and histories. Top processes: `ProcessSampler` (`group`, `top`).
- Memory hardware: `Sysctl` (`hw.memsize`, `hw.pagesize`, `vm.swapusage`), `system_profiler -json SPMemoryDataType`
  (type, manufacturer). Apple silicon has unified, soldered memory: the Windows "modules / slots" view becomes
  one "Unified memory" tile with an explanation; slot, speed, XMP and dual-channel checks are shown as
  "Not applicable on Apple silicon" in one sentence.
- Memory test: allocate with `mmap` (anonymous, private), touch and `mlock` when permitted (fall back without
  it), run the patterns on a background thread pool, stop immediately if memory pressure becomes critical.
  State clearly that a user-space test covers only free memory; for a full test point to Apple Diagnostics
  (shut down, hold the power button, Command-D) — this replaces the "Windows Memory Diagnostic" button.
- Benchmark energy mode ("High Power for the test"): only on Macs where `pmset -g cap` lists `powermode`/
  `highpowermode`; set with admin `pmset` once, journal kind `benchmark-memory.energy-mode`, `temporary: true`,
  restored at the end of the run, on cancel, on quit and at next launch after a crash. On other Macs the switch
  is replaced by a note; Low Power Mode being on is a pre-check warning with a link to Battery settings.
- Storage test file: `<volume>/.maccheckup-bench-<uuid>.tmp` (or `AppPaths.cache` for the boot volume), size
  bounded by free space, always deleted (also at next launch if left behind).

## UI screens and states

- Benchmark: idle (pre-check tiles, test selection, drive picker, Start), running (banner, step list, live
  values, Esc / Cmd-. to stop, cooling pause between tests when hot), finished (general mark, performance
  class, per-test marks with raw values, advice, suspect values, Copy results, Run again, history of last 10
  with comparison to the previous run), cancelled, error per test (other tests still reported).
- The legacy quick CPU/GPU benchmark windows are not carried over; the page covers them (documented, no UI).
- RAM page: usage card (dial, used/free/compressed/swap, pressure pill, history), configuration card with
  checks, top processes by memory (grouped by app, Quit action routed through a confirm), test card (Basic /
  Advanced, progress, result with plain verdict, Apple Diagnostics guidance).
- States: test not possible now (memory pressure, too little free memory) with explanation.

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Run benchmark / memory test | Note about closing apps; warn on battery | Cancel any time; temp files removed |
| High Power for the test | Admin prompt | Journal, temporary, restored automatically |
| Quit an app from the top-memory list | Yes (name, unsaved work warning) | Not revertible; uses `NSRunningApplication.terminate()`, never force by default |

## Module contributions

- Health checks: "Memory pressure now", "Swap use", "Last memory test" (`notTested` when none).
- `TestRecord` kinds written: `benchmark`, `memory-test`.
- Report sections: Memory (size, pressure, swap, last test), Benchmark (last run marks and raw values).
- Diagnostics: `benchmark-history.json`, `memory-test-last.json`.

## Unit tests

`Scoring` (monotonic marks, bounds 0…10, general mark reweighting, class boundaries, suspects, advice keys),
history trimming to 10 and comparison, pre-check evaluation, `MemoryPatterns` on small buffers (zero errors;
injected bit flip is found and located), `testableBytes`, `vm.swapusage` and `SPMemoryDataType` parsers,
configuration checks, storage bench size selection, tiny real runs of each CPU kernel (≤ 0.2 s) to prove
determinism of the checksums.

## Acceptance criteria

- A full benchmark finishes in a few minutes, survives navigation, can be stopped within a second and leaves
  no temp files and no changed energy mode behind.
- Marks are stable (repeat runs within about ±5 % on an idle Mac) and explained in plain language.
- The memory test never pushes the system into critical memory pressure and reports errors with the pattern
  and offset.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### TP-27 Benchmark page: 0–10 marks, general mark, performance class

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.BenchmarkPage.cs + Services/BenchmarkScore.cs: marks 1.0–10.0 per test on a log scale mark = 6 + log(value/reference)/log(step), component mark = mean of its tests, general mark = mean of components; six classes with what the PC suits (Insufficient, Entry level, Standard, Advanced, High performance, Workstation) on a continuous red-to-green bar with a pin; weakest component outlined; hero card with a line drawing of the computer (DeviceSketch: desktop, laptop, all-in-one, mini) with a callout per component, tested part in orange with live value, hover links drawing and cards; about 2.5 minutes; README states marks are first estimates.

**macOS mapping**

Same page and same formula, tiers and colours. Scales re-referenced for Apple Silicon (reference '6' can stay a mid desktop of that era so marks remain comparable in meaning; M-series will land high, so calibrate steps on M1/M2/M3/M4 runs and state that marks are estimates). Drawing variants: MacBook Air/Pro, iMac, Mac mini, Mac Studio, Mac Pro chosen from the model identifier. Callouts: Processor, Memory, Graphics, Storage.

**APIs and commands**

sysctl hw.model / IORegistry 'model' and system_profiler SPHardwareDataType for the model; SwiftUI Canvas for the sketch; pure Swift BenchmarkScore port with unit tests.

**Privileges**

none

**Notes**

Marks from Mac Checkup must not be presented as comparable with SMD Win marks unless the same reference workloads are verified to produce equal values.

### TP-28 Benchmark tests: processor

Feasibility: **full**

**SMD Win behaviour**

Mandelbrot (work counted in iterations, interleaved rows per thread) + FFT 4096 (with result tolerance check) as a geometric mean scaled so one i5-4570 core = 1.0 (shown as points), on one thread and on all threads; an everyday test: Deflate compression of 4 MB text-like data on all threads (MB/s); then 4 s of the all-cores test again to compute 'Under load it keeps N % of its speed'; calculation errors counted (Services/StressCpu.cs, BenchmarkPage.cs).

**macOS mapping**

Same three tests and the 'keeps N % of its speed' measure. Single-thread run pinned to a Performance core by QoS userInitiated; all-threads run uses every logical core; values reported for the whole chip and noted per core type in the raw record.

**APIs and commands**

Swift implementations of Mandelbrot and radix-2 FFT (not vDSP, to keep the workload identical across machines); Compression framework compression_encode_buffer(COMPRESSION_ZLIB) or compression_stream; Thread + QoS; mach_continuous_time.

**Privileges**

none

### TP-29 Benchmark tests: memory

Feasibility: **full**

**SMD Win behaviour**

Services/RamBandwidthService.cs: read speed GB/s (write measured and logged); Services/RamLatencyService.cs: random-access latency in ns by pointer chasing over a 64 MB Fisher-Yates permutation. Advice after the test: under 8 GB, one module (single channel) — add a second identical module, slow memory — check dual channel.

**macOS mapping**

Same two tests. Advice adapted to unified, non-upgradeable memory: no slot/dual-channel advice; instead 'Under 8 GB / 8 GB: macOS and the browser run short with many apps — memory on this Mac cannot be added, close apps or consider a model with more memory' and a note when memory pressure was high during the test.

**APIs and commands**

UnsafeMutablePointer buffers with memcpy / manual loops; sysctl hw.memsize; kern.memorystatus_vm_pressure_level.

**Privileges**

none

### TP-30 Benchmark tests: storage (with drive picker)

Feasibility: **full**

**SMD Win behaviour**

Quick disk benchmark of the chosen drive using a 256 MB temporary file deleted at the end: sequential read, sequential write, 4K random read (one request at a time), in MB/s. The storage card has a 'Drive to test' picker (fixed ready drives, system drive first); if the system partition lacks space, another partition of the same disk is used; if space is too short (file + 2 % reserve, min 1 GB) the test is skipped with the reason shown instead of '0 MB/s'. Advice: hard disk → SSD, slow SSD, writing slows down a lot (budget SSD).

**macOS mapping**

Same three measurements on the chosen volume (internal Data volume first, external volumes listed), temp file in a writable folder on that volume, deleted at the end, same free-space rule and skip message. Advice: internal SSD slow (possible when nearly full), external drive slow because of its connection (USB 2/USB 3 vs Thunderbolt), writing slows down after cache fills.

**APIs and commands**

open/pwrite/pread with fcntl(F_NOCACHE, 1) and F_FULLFSYNC/F_BARRIERFSYNC after writes; FileManager.mountedVolumeURLs + URLResourceKey (volumeIsInternalKey, volumeAvailableCapacityForImportantUsageKey, volumeIsReadOnlyKey); DiskArbitration (DADiskCopyDescription) for device/protocol names.

**Privileges**

none (volumes needing Files & Folders consent prompt once)

**Notes**

APFS volumes share one container, so 'another partition of the same disk' reduces to the same free space; the fallback rule is only relevant for external multi-partition disks.

### TP-31 Benchmark tests: graphics (with adapter picker)

Feasibility: **full**

**SMD Win behaviour**

Services/GpuSuiteBenchmark.cs: three tests of about 13 s on one D3D11 device — 3D render (1920x1080 off-screen, 16 layers of 48x48 quads, 24 lights per pixel → frames/s), compute (4 independent FP32 multiply-add chains → GFLOPS), memory (CopyResource of a 64 MB buffer → GB/s); timed with GPU timestamps in ~200 ms batches, result = median batch, batch statistics logged; nothing shown on screen. On laptops with two adapters the card lets the user choose (default: most dedicated memory). A 10 s 'Cooling down' pause precedes the graphics step because an integrated GPU shares the cooler and power limit with the CPU.

**macOS mapping**

Same three tests in Metal, off-screen, median of ~200 ms batches timed with GPU timestamps, batch statistics in the record. No adapter picker (Apple Silicon Macs have one GPU and do not support eGPUs); show the GPU name and core count instead. Keep the 10 s cooling pause — it applies fully because CPU and GPU share one chip.

**APIs and commands**

Metal render pipeline to an off-screen 1920x1080 MTLTexture, compute pipeline, MTLBlitCommandEncoder.copy(from:to:) for the memory test; MTLCommandBuffer.gpuStartTime/gpuEndTime; MTLDevice.name; GPU core count from IORegistry AGXAccelerator 'gpu-core-count'.

**Privileges**

none

### TP-32 Benchmark pre-checks (tiles) and 'Turbo for the test' switch

Feasibility: **full**

**SMD Win behaviour**

BenchPreChecks / tiles (BenchmarkPage.cs): On battery, Turbo off in the power plan, 'Power saver' plan, too little free space, processor already busy (>= 15 %, lowest of the last 5 readings minus the app's own use). Each tile is green when fine or amber with what to do; tiles update live while the page is open (charger plugged, CPU calming). The Turbo tile is a switch: 'Turn on Turbo for the test', and the setting is put back afterwards. After the run the conditions appear as soft pills and '⚠ Tested in conditions that lower the marks'.

**macOS mapping**

Tiles: Power (on battery), Low Power Mode (replaces Turbo off and Power saver), Thermal state (already warm — new, relevant on fanless Macs), Free space, Processor load, Memory pressure. Live updating. The Low Power Mode tile is the switch: 'Turn off Low Power Mode for the test (put back afterwards)', needing one admin prompt; if declined the test still runs and the result carries the warning pill.

**APIs and commands**

IOPSCopyPowerSourcesInfo / IOPSGetProvidingPowerSourceType + IOPSNotificationCreateRunLoopSource for live AC changes; ProcessInfo.isLowPowerModeEnabled + NSProcessInfoPowerStateDidChange; ProcessInfo.thermalState; host_processor_info for load minus own usage (proc_pid_rusage of self); volumeAvailableCapacityForImportantUsageKey; `pmset` via osascript admin for the temporary switch.

**Privileges**

none for checks; admin-once for the temporary Low Power Mode switch and its restore

### TP-33 Benchmark run flow: banner, steps, live values, Esc to stop, cooling pause

Feasibility: **full**

**SMD Win behaviour**

Before the run the banner says what is tested, shows warnings and Start; while running it shows the step and sub-step ('Latency (2 of 2)', '3D render (1 of 3)'), total progress and time left from expected seconds per component, the 4 steps, and live values updated every 250 ms (sensor values, highest temperatures, clock range); Esc stops a running test; order processor, memory, graphics, storage; 10 s cooling pause; sensor polling interval is raised while a benchmark or stress test runs.

**macOS mapping**

Same flow and order, Esc / Cmd-. to stop, cancellation leaves a 'Test stopped' banner and a record marked cancelled. Power assertion held during the run.

**APIs and commands**

Swift structured concurrency with Task cancellation; SwiftUI .keyboardShortcut(.cancelAction); TimelineView for the 250 ms live banner.

**Privileges**

none

### TP-34 Benchmark results: final banner, advice, suspect values, Copy results, Run again

Feasibility: **full**

**SMD Win behaviour**

After the run: '✓ Test finished in 1:40', chips for Processor max temp, Graphics max temp, 'The processor slowed down from heat' vs 'No thermal slowdown' (clock dropped below 80 % of its max with temp >= 85 C, or sustained speed < 85 % with temp >= 80 C), 'The processor stayed at X GHz of Y GHz — the processor mark is lower than it can be', calculation errors ('possible hardware instability'), 'Storage test skipped', 'the graphics test could not run'. One short advice line per component (BenchAdvice) only when useful. Values that cannot be right are marked '?' and excluded from the mark (BenchCheckSuspect: all cores slower than one core, RAM < 1.5 GB/s or latency > 400 ns, disk < 3 MB/s, GPU memory < 2 GB/s, compute far above what render allows). 'Copy results' puts a plain-text summary on the clipboard with a '✓ Copied' confirmation; 'Run again'. Each test has an info tooltip and its own mark; descriptions under the bars hide on small screens.

**macOS mapping**

Same banner, chips, per-component advice (Mac-specific wording: 'Measured in Low Power Mode — turn it off and run again', 'Measured on battery', 'It slows down under load: check that the vents are clear; on a fanless Mac this is expected in long tasks', storage and graphics advice as mapped above), same suspect-value rules with thresholds re-tuned for Apple Silicon, Copy results to the pasteboard, Run again.

**APIs and commands**

NSPasteboard.general; sensor timeline from SensorService; pure-Swift rule functions with unit tests.

**Privileges**

none

### TP-35 Raw benchmark values saved (last 10 runs)

Feasibility: **full**

**SMD Win behaviour**

Services/BenchmarkRecord.cs: every run writes Data\Benchmark\benchmark-yyyyMMdd-HHmmss.txt (and the app log) with PC description, general mark and class, duration, cancelled flag, calculation errors, notes (pre-check conditions), the scale formula, each test's raw value, unit, mark, reference and step, details (disk passes, GPU batch statistics, suspect values, cooling pause), step times, and a 1-second sensor timeline CSV (t_s, step, cpu_c, cpu_mhz, cpu_load, cpu_w, gpu_c, gpu_mhz, gpu_load, gpu_w). Keeps the newest 10 files. The page shows nothing from earlier runs; the diagnostic/self-test package includes the folder. Services/BenchmarkHistoryService.cs additionally offers a local percentile ('better than X % of runs', needs 5+ runs) and same-CPU history for consistency checks used by the older benchmark window.

**macOS mapping**

Same text record in ~/Library/Application Support/Mac Checkup/Benchmark (newest 10 kept), same columns with E/P cluster frequency and power added, included in the diagnostic package, with a 'Show in Finder' link on the results banner.

**APIs and commands**

FileManager, String(format:) with en_US_POSIX locale for invariant numbers.

**Privileges**

none

### TP-36 Legacy quick CPU and GPU benchmark windows

Feasibility: **not-applicable**

**SMD Win behaviour**

views/BenchmarkWindow.cs and MainWindow.Benchmarks.cs: older 'CPU Bench' (Mandelbrot/FFT/SHA composite 0–1000 normalised to an i5-8400 = 500, 'Benchmark CPU (5 rounds x 3s)') and 'GPU Bench' (D3D11 compute, 15 s, GFLOPS) windows with a CPU-load pre-check and an inline 'CPU + RAM + SSD Benchmark' card scored out of 100. Their buttons are hidden in TempStressPage.xaml (Visibility=Collapsed); the Benchmark page supersedes them.

**macOS mapping**

Do not port as separate windows; the Benchmark page covers them. Optionally expose single-test reruns from each component card ('Run this test again').

**APIs and commands**

n/a

**Privileges**

none

**Notes**

Listed for completeness so nothing user-visible is lost: the visible functionality is fully contained in the Benchmark page.

### SMP-19 RAM page: usage card (live)

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.RamPage.cs, RamLivePanel.cs: segmented 0–100 % gauge (accent <75 %, orange 75–90 %, red >90 %), Used / Free rows, Cached, memory frequency; two charts (RAM % history, and commit 'RAM + page file · peak N'), footer with committed, page file, hard faults per second (tooltip: a few are normal; hundreds for a long time mean RAM is too small); 1 s refresh with slow counters read in background. Page sized to fit the visible area.

**macOS mapping**

Usage card with macOS concepts: gauge of memory used (App Memory + Wired + Compressed) vs total, memory pressure state (normal / warning / critical) as the colour driver, rows for App memory, Wired, Compressed, Cached files, Free; charts for used % and for swap used; footer with swap used/total, compressor ratio, page-ins/swap-ins per second (analog of hard faults, same tooltip wording) and peak. No frequency row.

**APIs and commands**

host_statistics64(HOST_VM_INFO64) -> vm_statistics64 (active, inactive, wire, speculative, compressor_page_count, internal/external_page_count, purgeable, pageins, swapins, swapouts, decompressions); sysctl hw.memsize, hw.pagesize, vm.swapusage (xsw_usage), kern.memorystatus_vm_pressure_level, vm.compressor_* ; DispatchSource.makeMemoryPressureSource(eventMask: [.warning,.critical]).

**Privileges**

none

**Notes**

Match Activity Monitor's 'Memory Used' formula: (internal − purgeable) + wired + compressed.

### SMP-20 RAM page: modules / slots view

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.Ram.cs, RamPage.cs, RamSoldered.cs, DimmPicture.cs, Services/DimmLayout.cs, SmbiosReader.cs: slots drawn as real sockets (occupied with module seated and clips closed; empty with open clips and dotted outline, tooltip 'a memory module can be added here'), DIMM vs SO-DIMM proportions, DDR generation notch; slot title in board order with BIOS label and bank; real slot count from SMBIOS; hover for details (size, maker, part number, speed, voltage, serial). Header 'N of M slots populated'. Soldered LPDDR: no slots drawn, one block with the chips on the board (one per reported channel with size, max 8 per row), total and speed, plus a 'Memory is soldered — part of the motherboard and cannot be changed' block. Upgrade advice lines ('To add memory, replace a module with a bigger one').

**macOS mapping**

Use the soldered variant, adapted: a drawing of the Apple silicon package with the unified memory chips beside the SoC, total size, memory type (LPDDR4X/LPDDR5/LPDDR5X) and maker, and the block 'Memory is part of the Apple silicon chip (unified memory, shared with the GPU) and cannot be changed or upgraded'. No slot count, no free-slot advice. Mention the configured-at-purchase options only as static text.

**APIs and commands**

`system_profiler SPMemoryDataType -json` (SPMemoryDataType: dimm_type, dimm_manufacturer, SPMemoryDataType 'Memory: 16 GB'); sysctl hw.memsize; IORegistry IODeviceTree:/chosen 'dram-vendor', 'dram-type' / product 'dram-*' properties where present; machdep.cpu.brand_string for chip name.

**Privileges**

none

**Notes**

There are no DIMM slots on any Apple Silicon Mac (the 2023 Mac Pro included).

### SMP-21 RAM configuration card and checks

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.Ram.cs, Services/RamDiagnosticsService.cs, RamChecks.cs: channel mode (Single/Dual from firmware labels, Unknown gives no advice; suggestion to add a second module), configured vs rated speed, XMP/EXPO likely active / off (rated speed decoded from part numbers of many vendors), ECC yes/no, estimated timings CL-tRCD-tRP-tRAS (JEDEC estimate, flagged as estimate), voltage (typical value when not reported, flagged), mixed modules warning, last Windows Memory Diagnostic result from the System log, hardware-corrected memory errors (WHEA), Rowhammer exposure note ('Potentially vulnerable' / 'Low risk', informational, with 'vulnerable does not mean faulty'), and a 10 s 'is the RAM enough for what runs now?' measurement (hard faults + commit vs limit) that returns a warning only when needed ('Programs need more RAM than this PC has').

**macOS mapping**

Configuration card: total unified memory, type and maker, shared-with-GPU note, bandwidth class of the chip. Not applicable and explained in one line each: channels, XMP/EXPO, timings, voltage, mixed modules, ECC, Rowhammer row (shown as 'low risk: LPDDR5 with on-package memory' or omitted). Kept checks: 'is the memory enough now?' (10 s of swap-ins/page-ins + memory pressure level + swap growth -> warning 'Apps need more memory than this Mac has'), under-8 GB advice, and memory-related crash evidence: recent kernel panics/DiagnosticReports mentioning memory corruption, plus the last in-app memory test result.

**APIs and commands**

host_statistics64 deltas, kern.memorystatus_vm_pressure_level, vm.swapusage; FileManager scan of /Library/Logs/DiagnosticReports and ~/Library/Logs/DiagnosticReports (*.panic, *.ips) with string match; system_profiler SPMemoryDataType.

**Privileges**

none

**Notes**

macOS exposes no corrected-error (ECC/WHEA) counters on Apple Silicon.

### SMP-22 RAM page: top processes by memory

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Ram.cs/RamPage.cs + Services/ProcessMemoryInfo.cs: 'Top processes' card sorted by memory, refreshed every 5 s, grouped by executable (multiple instances -> one row), private working set like Task Manager, block bars, as many rows as fit; context menu and click open the Process Analyzer window for the PID.

**macOS mapping**

Same card: processes grouped by app (helpers folded into the parent app bundle), memory = physical footprint as in Activity Monitor, refreshed every 5 s; click opens the process detail window (owned by the processes area).

**APIs and commands**

proc_listallpids + proc_pid_rusage(RUSAGE_INFO_V4).ri_phys_footprint; proc_pidpath; NSRunningApplication / responsibility grouping (bundle path prefix) for app names and icons.

**Privileges**

none for the user's own processes; other users'/root processes return EPERM without root and are shown as 'system (not readable)' in aggregate

### SMP-23 Memory tests (Basic / Advanced sequence)

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.RamTests.cs, RamIntegrity.cs, Services/RamBandwidthService.cs, RamLatencyService.cs, RamTestService.cs, RamDiagnosticsService.cs (walking bit), RamFullScanService.cs, MemoryRelease.cs. One button runs a sequence; pressing it again stops. Basic: 1 Bandwidth (calibrated read/write GB/s, compared to the theoretical peak MT/s × 8 × channels; 'synthetic test' note), 2 Latency (pointer chasing over 64 MB, median of several passes, ns, typical ranges per DDR generation), 3 Integrity (6 classic patterns over 64/256/512 MB selectable up to 1 GB in 128 MB chunks, error flood limited), 4 Walking bit (per chunk). Advanced adds 5 Full memory scan of ~75 % of currently free RAM minus 1.5 GB reserve in sectors (all-0, all-1, checkerboard + complement; buffers kept referenced so different physical pages are tested; phase 2 on all threads at once: own-address, random data, moving inversions), with messages for not enough free RAM, OOM mid-scan (keeps verified sectors), per-sector OK/errors, PASSED 'N GB verified, 0 errors' / FAILED. Results as compact boxes per test with status dot and tooltip details, summary pill ('4/4 passed'), ✔/✘ overlay on the module drawings fading after 4 s, result stored for the Health window; memory handed back to the OS after tests without blocking the UI.

**macOS mapping**

Same five tests and UI. Bandwidth compared with the reference for the detected chip class (roughly 60–100 GB/s base, 200 Pro, 400 Max, 800 Ultra theoretical; single-thread memcpy measured lower) instead of MT/s × channels. Latency ranges for LPDDR4X/5/5X. Integrity, walking bit and full scan port directly using page-aligned allocations that are touched and optionally wired; the full scan sizes itself from free + inactive + purgeable memory and stops when memory pressure turns warning/critical. Result overlay on the unified-memory drawing; a failure advises Apple Diagnostics and service (no module to swap).

**APIs and commands**

mmap(MAP_ANON|MAP_PRIVATE) / vm_allocate + optional mlock, UnsafeMutableRawPointer loops with withUnsafe* and -Ounchecked hot loops (or small C target in the SwiftPM package for memcpy/NEON non-temporal patterns), DispatchQueue.concurrentPerform across performance cores (pthread QoS .userInitiated), mach_absolute_time, host_statistics64 for budget, DispatchSource.makeMemoryPressureSource for abort, munmap/madvise(MADV_FREE) to release.

**Privileges**

none

**Notes**

A user-space test cannot choose physical pages; compressed/swapped pages would falsify timing, so touch-and-verify within one pass and prefer mlock when the limit allows.

### SMP-24 Windows Memory Diagnostic button

Feasibility: **analog**

**SMD Win behaviour**

'Windows Memory Diagnostic' button on the RAM page (Ram.BtnMemDiag) schedules/opens mdsched to test on next restart; the result of the last run is read from the System log and shown ('ran on <date>, no errors found' / 'found errors') and fed into the Health check.

**macOS mapping**

'Apple Diagnostics' card: explains the built-in pre-boot hardware test and gives the exact Apple Silicon steps (shut down, press and hold the power button until startup options appear, then press Command-D), with a 'Shut down…' button behind a confirmation. Notes that results are shown only inside Apple Diagnostics (reference codes) and cannot be read back by the app; offers a field to note the reference code in the report.

**APIs and commands**

NSAppleScript / `osascript -e 'tell app "System Events" to shut down'` (after confirmation); static localized instructions; link to Apple support article opened with NSWorkspace.open.

**Privileges**

none (Automation consent for System Events on first use)

**Notes**

There is no way to schedule Apple Diagnostics from macOS or read its result log on Apple Silicon.

### SMP-42 Cross-cutting behaviour for this area (notifications, dashboard rows, reports, persistence, languages)

Feasibility: **full**

**SMD Win behaviour**

Storage/RAM/Power feed other screens: Dashboard rows (memory, storage, battery) with value, short history and status; Health check problems (failing drive, low space, RAM test errors, tests not run yet); SMART/health notification when any disk needs attention; storage/RAM/battery sections in PDF/HTML reports and the diagnostic package; test results stored (Services/TestResultStore.cs) and benchmark/SMART history in the portable Data folder; all texts in en/ro/de/fr (Languages/*.json sections Disk, Ram, Battery, Smart, Storage, Space, Power, PowerSleep, PowerSimple and PageText); light/dark colours for maps and dials; tooltips carry the long explanations; unreadable values are hidden rather than shown as dashes.

**macOS mapping**

Provide the same hooks: a StorageSummary / MemorySummary / PowerSummary model per service for the Dashboard and Health check, notification on drive degradation or low space, report sections (PDF via PDFKit/Core Graphics, HTML), JSON persistence under ~/Library/Application Support/Mac Checkup (smart-history, disk-benchmark-history, battery-history, test-results), and String Catalog entries for en/ro/de/fr covering every string above with Windows terms replaced (PC -> Mac, Recycle Bin -> Trash, Explorer -> Finder, drive letter -> volume).

**APIs and commands**

Swift Codable stores, UserNotifications, Localizable.xcstrings / per-language JSON bundled via SwiftPM resources (Bundle.module), SwiftUI @Environment(\.colorScheme) palettes, .help() tooltips.

**Privileges**

none

**Notes**

Source references for the whole area: views/MainWindow.Storage*.cs, Disk*.cs, Smart.cs, SurfaceScan.cs, SurfaceWatch.cs, SpaceView*.cs, DriveTestsWindow.cs, Ram*.cs, RamLivePanel.cs, DimmPicture.cs, Battery*.cs, Power*.cs, PowerHistoryWindow*.cs, AppDrain.cs; Services/ as cited per feature. All paths are under /Users/raduiamandi/Projects/smdwin.

