# Implementation schema: thermal-stress

Target `ThermalFeature` (sources `Sources/ThermalFeature/`), tests `ThermalFeatureTests` (`Tests/ThermalFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Temp & Stress page: live temperatures, clock speeds, power, fans, all-sensors table, My charts, CPU/GPU/combined/full-system stress tests with integrity checks, thermal safety stop, throttling detection, Fan Control window, energy-mode (Low/High Power) toggle as the Turbo Boost analog, stress records and stress PDF report.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| TP-01 | Temp & Stress page layout: CPU card + GPU card with dial and three live charts | full |
| TP-02 | Live temperatures (CPU package, per-core, GPU, hot spot, VRM, chipset, NVMe, battery) | full |
| TP-03 | Live clock speeds (CPU frequency, per-core frequency bars, GPU clock) | full |
| TP-04 | Live power (CPU package, cores/uncore breakdown, GPU, system power, battery W) | full |
| TP-05 | Fan speeds card and fan rows in the sensor table | full |
| TP-06 | Fan Control window (presets, per-fan sliders, thermal safety) | partial |
| TP-07 | All sensors table (Now / Min / Max / Avg, collapsible groups, two-column layout) | full |
| TP-08 | 'My charts': click a sensor to chart it (4 slots) | full |
| TP-09 | Chart range, chart marks, Reset Min/Max | full |
| TP-10 | Stress test plan bar: what / intensity / stop after / Start | full |
| TP-11 | CPU stress test with integrity checks | full |
| TP-12 | GPU stress test with integrity checks and driver-reset detection | full |
| TP-13 | CPU + GPU combined test | full |
| TP-14 | Full-system ('System' / Max Load) stress: CPU + GPU + RAM + disk | full |
| TP-15 | Intensity: Standard vs Long/Endurance (80 %) | full |
| TP-16 | Automatic stop after chosen time, with result toast and progress on cards | full |
| TP-17 | Thermal safety stop during stress | full |
| TP-18 | Stop on sleep, keep-awake during tests | full |
| TP-19 | Stress banner, live stats and 'Top processes' card | full |
| TP-20 | Sensor logger (CSV) with auto-start during stress | full |
| TP-21 | Throttling detection with plain explanation | partial |
| TP-22 | Turbo Boost / processor boost mode toggle (temporary or permanent) | analog |
| TP-23 | Sensor driver onboarding (PawnIO) and safe sensor mode | analog |
| TP-24 | Temperature unit, thresholds and alerts used by this page | full |
| TP-25 | Stress test record for the Health check | full |
| TP-26 | Stress test PDF report | full |
| TP-37 | Motherboard voltages, VCore, BD PROCHOT and dGPU-specific rows | analog |

## Entry points (already scaffolded, keep the names)

- `ThermalModule.descriptor` (id `thermal-stress`), page `ThermalPage` (`PageID.thermal`), window `fan-control`.
- Localization key prefix: `thermal.`

## Files to create (inside `Sources/ThermalFeature/`)

| File | Content |
|---|---|
| `ThermalModule.swift` | Descriptor, health checks, report section, diagnostics, `onLaunch` (reverters, restore fans after crash), `onTerminate` (stop tests, restore fans and temporary energy mode). |
| `Page/ThermalPage.swift` | CPU card + GPU card (dial + three live charts each), fan card, plan bar, banner, sensor table, My charts. |
| `Page/SensorTable.swift`, `Page/SensorTableModel.swift` | All sensors Now/Min/Max/Avg, collapsible groups, two columns. |
| `Page/MyCharts.swift` | Up to 4 user-picked sensor charts (persisted in module settings). |
| `Page/FrequencyBars.swift` | Per-core frequency bars (E and P cores from `SensorSnapshot.cores`). |
| `Stress/StressController.swift` | `StressController.shared`: plan, state machine, timers, safety stop, sleep handling, result. |
| `Stress/CPUStressWorker.swift` | One worker thread per core; integer + floating point + hash workloads with known answers (integrity). |
| `Stress/GPUStressWorker.swift` | Metal compute workload with reference result per iteration (integrity), device-loss detection. |
| `Stress/MemoryLoadWorker.swift`, `Stress/DiskLoadWorker.swift` | Used by the full-system test (bounded allocation with pattern verify; temp-file write/read/verify in `AppPaths.cache`). |
| `Stress/Integrity.swift` | Pure reference computations and comparison. |
| `Stress/StressResult.swift`, `Stress/StressReport.swift` | Result model, `TestRecord` mapping, PDF report. |
| `Throttle/ThrottleDetector.swift` | Pure detector over snapshots + explanation. |
| `Fans/FanControlWindow.swift`, `Fans/FanController.swift` | Presets, per-fan sliders, safety; SMC writes through one admin helper call. |
| `Energy/EnergyMode.swift` | Low Power / Automatic / High Power read and set (`pmset`), journaled. |
| `Onboarding/SensorAccessCard.swift` | Sensor source status (IOReport / HID / SMC) and the "safe sensor mode" explanation. |

## Types and signatures

```swift
enum StressKind: String, Codable, CaseIterable { case cpu, gpu, cpuGpu, system }
enum StressIntensity: String, Codable { case standard, endurance }      // endurance = about 80 % duty
enum StressStop: Codable, Equatable { case manual, after(minutes: Int) }
struct StressPlan: Codable, Equatable { var kind: StressKind; var intensity: StressIntensity; var stop: StressStop }
enum StressEnd: String, Codable { case completed, stoppedByUser, thermalSafety, integrityError, sleep, deviceLost, error }

final class StressController: ObservableObject {
    static let shared: StressController
    @Published private(set) var running: StressPlan?
    @Published private(set) var elapsed: TimeInterval
    @Published private(set) var live: StressLiveStats          // max/avg temperature, errors, throttled %
    @Published private(set) var lastResult: StressResult?
    func start(_ plan: StressPlan)
    func stop(reason: StressEnd = .stoppedByUser)
}
enum Integrity {                                               // pure
    static func primeCount(upTo n: Int) -> Int
    static func matrixChecksum(size: Int, seed: UInt64) -> UInt64
    static func sha256Chain(rounds: Int, seed: UInt64) -> [UInt8]
    static func gpuReference(width: Int, height: Int, iteration: Int) -> UInt32
}
enum ThermalSafety {                                           // pure
    static func shouldStop(cpu: Double?, gpu: Double?, limits: ThermalLimits, pressure: ThermalPressure, secondsAbove: Double) -> Bool
}
struct ThrottleFinding: Equatable { var severity: Severity; var title: String; var explanation: String; var advice: String }
enum ThrottleDetector {                                        // pure
    static func evaluate(samples: [SensorSnapshot], underLoad: Bool) -> ThrottleFinding?
    static func throttledPercent(samples: [SensorSnapshot]) -> Double
}
enum EnergyModeValue: Int, Codable { case automatic = 0, lowPower = 1, highPower = 2 }
enum EnergyMode {
    static func parse(pmsetCustom: String) -> [String: EnergyModeValue]   // "AC Power"/"Battery Power" → mode (pure)
    static func current() async -> [String: EnergyModeValue]
    static func supportsHighPower() async -> Bool                          // `pmset -g cap` lists powermode / highpowermode
    static func set(_ mode: EnergyModeValue, source: String, temporary: Bool) async -> Bool
}
final class FanController: ObservableObject {
    static let shared: FanController
    @Published private(set) var fans: [FanReading]
    @Published private(set) var manual: Bool
    func apply(preset: FanPreset) async -> Bool                 // enum FanPreset { case automatic, quiet, balanced, maximum, custom([Int: Double]) }
    func restoreAutomatic() async -> Bool
    static func rpm(for fraction: Double, min: Double, max: Double) -> Double   // pure
}
```

## Data sources

- Temperatures, clusters, per-core frequency and residency, power (CPU via IOReport with SMC `PHPC` fallback,
  GPU, ANE, system `PSTR`), fans, thermal pressure: `SensorHub.shared`. Min/Max/Avg from the hub histories
  (`SeriesStats`) with a module-side "reset" timestamp. Raw SMC key dump for the sensor table's "other" group:
  `SensorHub.shared.smcDump()`.
- Thermal pressure notifications: `ProcessInfo.thermalStateDidChangeNotification`; CPU speed limit:
  `/usr/bin/pmset -g therm` (`CPU_Speed_Limit`, `CPU_Scheduler_Limit`, `CPU_Available_CPUs`).
- Throttling on Apple silicon (there is no PROCHOT flag): combine thermal pressure ≥ serious, `CPU_Speed_Limit`
  < 100, and P-cluster frequency dropping more than 15 % below its recent maximum while load stays ≥ 90 %.
- Energy mode: read `/usr/bin/pmset -g custom` (`lowpowermode`, `powermode`), capability `/usr/bin/pmset -g cap`;
  set with admin `pmset -a|-b|-c powermode N` (or `lowpowermode 0|1` where `powermode` is absent). Journal kind
  `thermal-stress.energy-mode`, key `thermal-stress.energy-mode.<ac|battery>`.
- Fan control: reading is unprivileged (core `SMC.shared.fans()`). Writing SMC keys (`F<n>Md` mode, `F<n>Tg`
  target, and `Ftst` on Apple silicon; value encodings follow the key's data type as read first, usually `flt `)
  needs root. Use the core helper mechanism: set `descriptor.helperMain` to a small function that accepts only
  `fan auto` and `fan set <index> <rpm>` (validate index against `#fans`, clamp rpm to the fan's min/max read
  from SMC), performs `SMC().write(...)`, prints `ok`/`failed`, and returns 0/1. The page calls
  `CommandRunner.runAdmin(script: PrivilegedHelper.command(module: ThermalModule.id, arguments: […]))` — one
  prompt per apply. If the write is rejected (newer firmware can refuse manual mode) the window stays read-only
  and says so. Automatic mode is always restored on: preset "Automatic", test end, app quit (one prompt, or a
  clear warning when the user cancels it), next launch after a crash (journal record `temporary: true`, kind
  `thermal-stress.fan`), and when any temperature reaches the critical limit. A manual target below the fan's
  minimum is impossible by construction.
- Keep awake during tests: core `KeepAwake`. Sleep detection: `NSWorkspace.willSleepNotification` → stop with
  `.sleep`.
- Sensor logging button: flips `SettingsStore.shared.settings.sensorLogging` (shell-settings owns the logger and
  also auto-starts it while a test is marked running).

## UI screens and states

- Page: CPU card and GPU card (dial, temperature / clock / power charts), fans card (hidden on fanless Macs
  with one line "This Mac has no fan"), plan bar (What / Intensity / Stop after / Start), running banner with
  live stats and progress, Top processes card, all-sensors table, My charts, chart range and Reset Min/Max,
  throttling finding card, energy-mode control (with "only for this test" option), sensor access card.
- States: no sensor source (explain, still allow stress with load only), a sensor that disappears (row hidden),
  test running (plan bar locked, Stop button, Cmd-. stops), finished (result toast + result card with verdict,
  max/avg temperatures, errors, throttled %, "Save PDF"), stopped for safety (red result with the reason).
- Voltage rails, VCore, BD PROCHOT and discrete-GPU rows do not exist on Apple silicon: one collapsed
  "Not on this Mac" note in the sensor table explains it.

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Start stress test | Short note for laptops on battery and for endurance runs | Stop any time; safety stop automatic |
| Change energy mode | Yes (admin prompt) | Journal; temporary variant restored at test end / quit |
| Fan preset / manual speed | Yes, with warning about minimum speeds | Automatic restored as listed above |
| Reset Min/Max, pick My charts | No | n/a |

## Module contributions

- Health checks: "Temperatures now" (against limits), "Last stress test" (from `TestResultStore`, `notTested`
  when none or older than 90 days), "Fans" (a fan reporting 0 RPM while hot).
- `TestRecord` kinds written: `cpu-stress`, `gpu-stress`, `system-stress` (combined test records both cpu and gpu).
- Report section: current temperatures/fans, last stress result. Diagnostics: `sensors.json` (snapshot + SMC dump),
  `stress-last.json`.

## Unit tests

`Integrity` reference values (fixed vectors), corrupted-result detection, `ThermalSafety.shouldStop`,
`ThrottleDetector` with synthetic snapshot series, `EnergyMode.parse` with `pmset -g custom` fixtures (laptop
and desktop), `pmset -g therm` parser, sensor table grouping/sorting and Min/Max/Avg after reset,
`FanController.rpm`, plan timing (endurance duty cycle, auto-stop), `StressResult` → `TestRecord`, report
document content. The CPU worker gets one short real run (≤ 0.3 s, 1 thread) to prove it produces zero errors.

## Acceptance criteria

- CPU test loads all cores to about 100 % (80 % duty for endurance), GPU test loads the GPU, both report zero
  integrity errors on a healthy Mac and stop within one second of Stop.
- Safety stop triggers at the critical limit or critical thermal pressure and is explained in the result.
- Throttling is detected and explained in plain language while it happens.
- Leaving the page does not stop a running test; quitting the app does, and restores fans and temporary modes.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### TP-01 Temp & Stress page layout: CPU card + GPU card with dial and three live charts

Feasibility: **full**

**SMD Win behaviour**

Page 'Temp & Stress' (views/Pages/TempStressPage.xaml, views/MainWindow.StressCards.cs). Two cards, Processor and Graphics: a temperature dial, three charts (temperature, load, clock/frequency), min/max arrows under the dial, and a footer with 4 facts (CPU: Hottest core, Power, Throttling, VCore; GPU: Hot spot, Memory clock, VRAM used, power). Frequency is charted on purpose so throttling is visible (load stays high, clock drops). History is 1 point/second, 60 minutes, recorded on every sensor read whatever page is shown, drawn only while the page is visible. Page fills window height (min 640), sensor table scrolls inside its card; toolbar collapses to icons under 1300 px.

**macOS mapping**

Same page 'Temperatures & Stress'. CPU card: dial = hottest CPU die sensor, charts = temperature / load / P-cluster frequency (with E-cluster as a second line). Footer facts: Hottest core sensor, CPU power (W), Throttling state, and 'Thermal pressure' in place of VCore (no VCore on Apple Silicon). GPU card: GPU die temperature, GPU utilisation, GPU frequency; footer: GPU power (W), unified memory in use by GPU, thermal pressure. 60-minute ring buffer at 1 Hz kept in an actor independent of the visible view; SwiftUI Charts or Canvas for drawing.

**APIs and commands**

IOHIDEventSystemClient (temps), IOReport 'CPU Stats'/'GPU Stats'/'Energy Model' (frequency residency, power), host_processor_info(PROCESSOR_CPU_LOAD_INFO) for load, IORegistry IOAccelerator/AGXAccelerator 'PerformanceStatistics' ('Device Utilization %', 'In use system memory') for GPU load/memory, Swift Charts / Canvas.

**Privileges**

none

**Notes**

VCore and 'GPU memory clock' do not exist on Apple Silicon; replace rather than show empty rows.

### TP-02 Live temperatures (CPU package, per-core, GPU, hot spot, VRM, chipset, NVMe, battery)

Feasibility: **full**

**SMD Win behaviour**

Services/TempReader*.cs (LibreHardwareMonitor + PawnIO driver, WMI/D3DKMT fallbacks) produce a TempSnapshot (Services/TempSnapshot.cs): CpuTemp, per-core temps with P/E labels (CoreTempsDetailed), GpuTemp, GpuHotSpot, GpuVramTemp, VrmTemp, ChipsetTemp, NvmeTemp, integrated GPU temp, per-GPU nodes (a sleeping dGPU shows '--', never another card's data). Snapshot has CapturedUtc/IsFresh: stale data is shown as '—' and flagged, a hung read times out after 10 s and the reader is re-initialised in the background (MainWindow.TempTick.cs). Sleeping disks keep last known value.

**macOS mapping**

A SensorService actor producing an equivalent snapshot: CPU die sensors grouped into Performance and Efficiency cores, GPU die sensors, SSD (NAND) temperature, battery temperature, plus enclosure/ambient sensors where present. Headline CPU temperature = max of CPU die sensors; GPU = max of GPU die sensors. Keep the freshness rule (timestamp per snapshot, show '—' when older than 2 reads) and a read timeout. Rows that do not exist on a model are hidden, not shown as zero.

**APIs and commands**

Primary: IOHIDEventSystemClientCreate + IOHIDEventSystemClientSetMatching(['PrimaryUsagePage': 0xff00, 'PrimaryUsage': 5]) + IOHIDServiceClientCopyEvent(service, kIOHIDEventTypeTemperature=15, 0, 0) + IOHIDEventGetFloatValue(event, 15<<16); names via IOHIDServiceClientCopyProperty('Product') e.g. 'PMU tdie1..N', 'PMU tdev*', 'PMU tcal', 'gas gauge battery', 'NAND CH0 temp'. Secondary: AppleSMC user client (IOServiceOpen on 'AppleSMC', IOConnectCallStructMethod selector 2, read key info cmd 9 / read bytes cmd 5) for keys Tp**/Te** (CPU P/E cores, names differ per chip generation M1/M2/M3/M4), Tg** (GPU), TB*T (battery), Ts**/Ta** (skin/ambient), type 'flt ' little-endian. Enumerate keys with '#KEY' and index reads instead of hard-coding one generation.

**Privileges**

none (private symbols in IOKit.framework, fine outside the App Store)

**Notes**

Declare the private IOHID functions through a small C shim target in the Swift package. Sensor naming differs by SoC; ship a per-generation name table with a generic fallback ('Sensor tdie3').

### TP-03 Live clock speeds (CPU frequency, per-core frequency bars, GPU clock)

Feasibility: **full**

**SMD Win behaviour**

CpuFreqMHz and CoreFreqs from LHM; Windows counters ('Processor Frequency' x '% Processor Performance') as fallback (Services/ThrottleDetector.cs). Tooltip distinguishes 'Windows counter: X GHz' from 'Sensors: core average X GHz, fastest core Y GHz'. A counter stuck at a fixed value is detected and shown as '—' instead of a misleading number. Per-core frequency bars in the sensor table (MainWindow.TempTick.cs). GPU core clock and memory clock rows.

**macOS mapping**

Show effective frequency per cluster (Efficiency, Performance, and Super/Performance tiers on newer chips) and per core, computed from DVFS state residency. GPU frequency the same way. Tooltip: 'average of active time' and 'fastest core'. Idle cores are shown as idle, not as 0 GHz.

**APIs and commands**

IOReport (libIOReport.dylib): IOReportCopyChannelsInGroup('CPU Stats', nil,...) channels 'ECPU0..', 'PCPU0..' (subgroup 'CPU Core Performance States') and cluster channels (subgroup 'CPU Complex Performance States'); IOReportCreateSubscription, IOReportCreateSamples, IOReportCreateSamplesDelta, IOReportStateGetCount/IOReportStateGetNameForIndex/IOReportStateGetResidency. Frequency table per state from IORegistry node 'pmgr' (IODeviceTree:/arm-io/pmgr) properties 'voltage-states1-sram' (E), 'voltage-states5-sram' (P), 'voltage-states9' (GPU); 'GPU Stats' group, subgroup 'GPU Performance States', channel 'GPUPH'. Core counts from sysctl hw.perflevel0.logicalcpu / hw.perflevel1.logicalcpu / hw.nperflevels.

**Privileges**

none

**Notes**

Frequency units in pmgr tables changed between generations (Hz vs kHz on M4); normalise by magnitude. No 'memory clock' for GPU.

### TP-04 Live power (CPU package, cores/uncore breakdown, GPU, system power, battery W)

Feasibility: **full**

**SMD Win behaviour**

CpuPowerW with RAPL sub-domains 'Cores' and 'Uncore / DRAM' rows with explanatory tooltips, GpuPowerW (row only when the card reports it), BatteryLiveW/Voltage, and a 'System Power — CPU + GPU + base (est.)' tile (TempStressPage.xaml, TempSnapshot.cs).

**macOS mapping**

Rows: CPU power (split E-cluster / P-cluster), GPU power, Neural Engine power, DRAM power where the channel exists, and a measured (not estimated) 'System power' on machines that expose it; battery charge/discharge watts on laptops; adapter input power.

**APIs and commands**

IOReport group 'Energy Model' (channels 'CPU Energy', 'GPU Energy', 'ANE', 'DRAM', per-cluster 'ECPU'/'PCPU', units from IOReportChannelGetUnitLabel: mJ/uJ/nJ; watts = delta energy / delta time). System total: SMC key 'PSTR' (system power), 'PDTR' (DC-in), 'PPBR' (battery rate); IORegistry AppleSmartBattery 'PowerTelemetryData' (SystemPowerIn, SystemLoad, BatteryPower), 'Amperage' x 'Voltage', 'AdapterDetails' (Watts).

**Privileges**

none

**Notes**

powermetrics would need root; IOReport gives the same numbers unprivileged.

### TP-05 Fan speeds card and fan rows in the sensor table

Feasibility: **full**

**SMD Win behaviour**

FanSpeeds list (name, RPM) from LHM; 'Fan Speeds' card hidden when no fans are reported, label 'via <backend>', vendor chip prefix stripped from names (views/MainWindow.Fans.cs). Each fan gets a row with Now/Min/Max/Avg and can be charted; rows are rebuilt only when the fan set changes (MainWindow.TempTick.cs). README notes fans are missing on some models.

**macOS mapping**

Fan card listing each fan with current RPM, minimum, maximum and a bar positioned between min and max; Now/Min/Max/Avg rows. On fanless Macs (MacBook Air) show a plain sentence: 'This Mac has no fan; it cools passively and slows down when hot' instead of hiding silently.

**APIs and commands**

AppleSMC user client keys: 'FNum' (fan count, ui8), 'F0Ac' (actual RPM), 'F0Mn' (min), 'F0Mx' (max), 'F0Tg' (target), 'F0Md' (mode); type 'flt ' on Apple Silicon. Read via IOConnectCallStructMethod(conn, 2, SMCKeyData...).

**Privileges**

none for reading

**Notes**

Mac Studio / Mac Pro have 2+ fans; iterate FNum.

### TP-06 Fan Control window (presets, per-fan sliders, thermal safety)

Feasibility: **partial**

**SMD Win behaviour**

views/FanControlWindow.xaml(.cs): presets Auto / Silent / Medium / Turbo applied to all fans, a slider per controllable fan, 'Read-only — this fan can't be controlled by software' for others, an explanation when no controllable fan exists, 'Thermal safety' checkbox with a limit (default 85 C) that forces 100% while exceeded then returns to the chosen preset, footer note that manual control lasts only while the app runs; closing the window returns fans to automatic and logs it. The entry button is currently hidden in the XAML (Visibility=Collapsed) but the window is implemented.

**macOS mapping**

Optional 'Fan control' sheet: Automatic / Quiet (min) / Medium / Maximum presets and per-fan target slider between F0Mn and F0Mx, thermal safety override (force max above a limit), always restore automatic mode on window close, app quit, sleep, and at next launch if a crash left manual mode. Disabled with explanation on fanless Macs and when the helper is not installed. Every change confirmed and logged in the activity log.

**APIs and commands**

SMC writes: 'F0Md' = 1 (manual) / 0 (auto), 'F0Tg' = target RPM (flt); on M1+ firmware an unlock via 'Ftst' = 1 may be needed before F0Md is accepted, and newer chips name the mode key 'F0md'. SMC write selector is kSMCWriteKey (cmd 6) through IOConnectCallStructMethod.

**Privileges**

helper — SMC writes need root; use a documented SMAppService.daemon privileged helper (XPC), or hide the feature when not installed

**Notes**

Behaviour varies by model/macOS version; treat as best-effort and verify the write took effect by reading F0Md/F0Tg back. Since SMD Win itself hides the button, ship behind an 'advanced' entry.

### TP-07 All sensors table (Now / Min / Max / Avg, collapsible groups, two-column layout)

Feasibility: **full**

**SMD Win behaviour**

'All sensors' card: columns Sensor, Now, Min, Max, Avg; groups (CPU package, frequency, power, per-core temperatures expandable, VRM/Motherboard, Chipset/PCH, GPU incl. VRAM used, memory clock, hot spot, VRAM temp, NVMe/SSD, iGPU, RAM used, system power, fans, GPU encode/decode utilisation, processes/threads/handles). Click on a group title collapses/expands; two columns (CPU | GPU + system) when wide; bottom fade gradient only while rows are hidden below; badges THROTTLE, STRESS (ENDURANCE in long mode), BD PROCHOT next to the CPU (TempStressPage.xaml, MainWindow.StressCards.cs, MainWindow.TempTick.cs).

**macOS mapping**

Same table with groups: Performance cores, Efficiency cores, CPU power, CPU frequency, GPU (temp, load, frequency, power, memory in use), Neural Engine power, Memory (used, pressure), Storage (SSD temperature), Battery (temperature, watts, voltage), Enclosure/ambient sensors, Fans, System power, Processes/threads count. Session Min/Max/Avg per row; collapsible groups persisted; badges THROTTLE (thermal pressure above nominal or detected slowdown), STRESS / ENDURANCE, LOW POWER (replaces BD PROCHOT badge).

**APIs and commands**

Aggregates the sensor sources above; memory via host_statistics64(HOST_VM_INFO64) and sysctl kern.memorystatus_vm_pressure_level; process/thread counts via proc_listallpids + proc_pidinfo(PROC_PIDTASKINFO).

**Privileges**

none

**Notes**

No encode/decode engine utilisation counters are exposed publicly on Apple Silicon; omit that row.

### TP-08 'My charts': click a sensor to chart it (4 slots)

Feasibility: **full**

**SMD Win behaviour**

Clicking a sensor row switches the left side from the CPU/GPU cards to four custom charts ('My charts — click a sensor in the table to add or remove it'); first click from the cards view only shows the charts and adds the sensor; with all 4 slots used the oldest leaves; removing shifts the rest up; 'Back to cards' button; double-click guarded; checkboxes in the table reflect what is charted (views/MainWindow.SensorCharts.cs).

**macOS mapping**

Identical interaction in SwiftUI: tap a sensor row to pin it into one of 4 chart slots, FIFO replacement, 'Back to cards'. Selection persisted in settings.

**APIs and commands**

SwiftUI + Swift Charts; ring buffers per sensor id.

**Privileges**

none

### TP-09 Chart range, chart marks, Reset Min/Max

Feasibility: **full**

**SMD Win behaviour**

Range button with menu 1 min / 5 min / 15 min / 1 h (also via right-click on the CPU/GPU cards); the card states the window next to the maximum ('max 55 C - 1 min'). Right-click options: line under the chart for 'stress test running' and for 'throttling', stress marking mode (red curve while test runs / line under chart / not marked), vertical gridlines, chart colour (accent, light blue, colorful, gray). '...' menu: Reset Min/Max (clears min/max and restarts charts) and Export PDF report. 30 fps smooth scroll, paused when minimised (MainWindow.StressToolbarMenus.cs, StressCards.cs, Sensors.cs; Languages Stress.Chart*).

**macOS mapping**

Same: range picker (1 min / 5 min / 15 min / 1 h) in the toolbar and in the cards' context menu; marks under the charts for test periods (red) and throttling periods (orange), with the same three marking modes; Reset Min/Max; chart colour options. Animation paused when the window is occluded or minimised.

**APIs and commands**

SwiftUI contextMenu, Swift Charts RuleMark/RectangleMark for periods, NSWindow.occlusionState / scenePhase to pause.

**Privileges**

none

### TP-10 Stress test plan bar: what / intensity / stop after / Start

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.StressPlan.cs: segmented choices Test: CPU, GPU, CPU + GPU, System; Intensity: Endurance (80 %) or Standard; Stop after: 3m / 10m / 30m / 60m / infinity; blue 'Start test' becomes red 'Stop - 04:12 / 10:00'. Choices are locked (dimmed, tooltip) while a test runs, but the stop time can still be changed. A sentence under the bar says exactly what the test does ('All processor cores under full load, one core stays free so Windows keeps responding. Stops automatically after 10 min.'). If a test was started elsewhere (self-test) the bar syncs to what really runs. Labels hide on narrow windows.

**macOS mapping**

Same bar and same sentence builder, with Mac wording ('Graphics under full load (Metal)', 'one core stays free so macOS keeps responding'). Same locking rule and live Stop label with elapsed/total.

**APIs and commands**

SwiftUI segmented Pickers bound to an observable StressPlan model; a StressCoordinator actor owns the running engines.

**Privileges**

none

### TP-11 CPU stress test with integrity checks

Feasibility: **full**

**SMD Win behaviour**

Services/StressCpu.cs: one thread per logical core minus reserved (1 for CPU test, 2 for System) at minimum priority; UI thread priority raised while running (StressPriorityCoordinator.cs). Kernel: 12 independent FMA/AVX2 multiply-add chains (SHA fallback without FMA), with an integer LCG kernel 2 s of every 30 s; lockstep check (two copies of the computation compared; mismatch = IntegrityErrorCount++, resync, continue). Duty cycle per 100 ms slice (100 % or 80 %). The button flips to Stop before the load starts; errors never crash the app.

**macOS mapping**

CPU stress engine: one worker thread per logical core minus 1 (2 for System), each running NEON FMA chains over independent accumulators plus a periodic integer kernel, with the same duplicate-and-compare integrity check and error counter. Loads both Performance and Efficiency cores; the card shows P and E cluster load separately. Same 100 ms duty-cycle scheme.

**APIs and commands**

Foundation Thread / pthread with pthread_set_qos_class_self_np(QOS_CLASS_UTILITY or USER_INITIATED) — NOT QOS_CLASS_BACKGROUND, which macOS confines to Efficiency cores on Apple Silicon; simd / NEON intrinsics (vfmaq_f64) in a small C target or Swift SIMD8<Double> with addingProduct; core counts from sysctl hw.perflevelN.logicalcpu; mach_absolute_time for slice timing.

**Privileges**

none

**Notes**

Keep the main thread at userInteractive so the UI and sensor reads stay responsive; verify P-cores reach max frequency state via IOReport during development.

### TP-12 GPU stress test with integrity checks and driver-reset detection

Feasibility: **full**

**SMD Win behaviour**

Services/GpuStressService.cs: Direct3D 11 compute shader (16 M threads per dispatch, 8 independent 4-wide multiply-add chains, reads/writes across a large buffer sized 1/4 of VRAM 64–512 MB, 64 MB on integrated) plus a draw pass (full-screen triangle sampling a texture 8 times). Work per frame doubles until a frame takes 25–50 ms (stays far from the 2 s TDR limit); two frames kept queued. Periodic readback verification with a new seed; technical failures are logged, not counted as corruption. Hardware init timeout 3 s with WARP fallback. Detects driver reset (TDR/device removed) and shows 'GPU test stopped: the graphics driver reset during the test'; the UI notices a thread that stopped by itself and restores the button. Each Start gets a new run-state object so an old stopping thread cannot affect the new run. Live card shows dispatches/s and a small chart.

**macOS mapping**

Metal stress engine: a compute pipeline with the same multiply-add chains reading/writing a large MTLBuffer (sized from recommendedMaxWorkingSetSize, e.g. 1/8 of it, capped 512 MB) plus an off-screen render pass sampling a texture; adaptive work per command buffer targeting 25–50 ms GPU time; two command buffers in flight; periodic deterministic verification by reading the shared-storage buffer on the CPU. Any command buffer error stops the test with a plain message ('the graphics test stopped: the GPU reported an error / was restarted'). Live counter: passes per second.

**APIs and commands**

Metal: MTLCreateSystemDefaultDevice, MTLComputePipelineState, MTLRenderPipelineState with off-screen MTLTexture, MTLBuffer(.storageModeShared), MTLCommandBuffer.addCompletedHandler, .status == .error with MTLCommandBufferError (.timeout, .deviceRemoved, .internal, .outOfMemory), GPUStartTime/GPUEndTime for timing; MTLDevice.recommendedMaxWorkingSetSize, hasUnifiedMemory. Shaders compiled at runtime from source with device.makeLibrary(source:options:) because SwiftPM without Xcode does not build .metal files.

**Privileges**

none

**Notes**

No software-rasteriser fallback needed (every Apple Silicon Mac has Metal). Unified memory: the GPU buffer competes with app memory, so check free memory before allocating.

### TP-13 CPU + GPU combined test

Feasibility: **full**

**SMD Win behaviour**

'CPU + GPU' starts the GPU test first, then the CPU test (GPU thread must start before the CPU load; a queued start was once starved and silently dropped — MainWindow.Stress.cs StartGpuStress comment). Shared auto-stop deadline.

**macOS mapping**

Same ordering (start Metal engine, wait for first completed command buffer, then start CPU workers). Note in the explanation that on Apple Silicon CPU and GPU share one chip, cooler and power budget, so the combined test is the realistic worst case.

**APIs and commands**

StressCoordinator actor sequencing the two engines.

**Privileges**

none

### TP-14 Full-system ('System' / Max Load) stress: CPU + GPU + RAM + disk

Feasibility: **full**

**SMD Win behaviour**

StartMaxLoad (MainWindow.Stress.cs) runs CpuStressor with 2 cores reserved, GpuStressService and Services/PsuStressService.cs: RAM write+read loop over a buffer of at most 512 MB and never above 25 % of available RAM, with integrity counting; disk load designed for power not wear: one 256 MB file written once, uncached random 1 MB reads (NO_BUFFERING), rare 4 MB writes capped per session, free space checked first, any worker fault surfaced once per session (DiskFault), leftover work files from a crashed session deleted at next start. Described as 'the highest power draw'.

**macOS mapping**

Same four loads. RAM worker sized min(512 MB, 25 % of free+inactive memory) and skipped with a note when memory pressure is not normal. Disk worker: one 256 MB file in the app's caches folder written once, uncached random reads, session write cap, free-space check, cleanup of leftovers at launch. The plan sentence states it is the highest power draw and, on laptops, recommends being on the charger.

**APIs and commands**

mmap/UnsafeMutableRawPointer for RAM; open + fcntl(fd, F_NOCACHE, 1) and pread with page-aligned buffers for uncached disk reads; fcntl(F_FULLFSYNC) not needed; URLResourceKey.volumeAvailableCapacityKey for free space; DispatchSource.makeMemoryPressureSource to back off; FileManager cachesDirectory.

**Privileges**

none

### TP-15 Intensity: Standard vs Long/Endurance (80 %)

Feasibility: **full**

**SMD Win behaviour**

Standard = 100 % on test threads; Endurance = 80 ms work / 20 ms sleep per slice and GPU EnduranceMode, 'held at 80 % so the temperature settles — for tests of 30 minutes or more'; STRESS badge becomes ENDURANCE; toast on toggle (MainWindow.Stress.cs ToggleEnduranceMode_Click, StressPlan.cs ApplyStressIntensity).

**macOS mapping**

Same two intensities with the same duty cycle for CPU and a frame-pacing sleep for the Metal engine; badge text switches to ENDURANCE.

**APIs and commands**

Duty cycle inside worker loops; Thread.sleep / mach_wait_until.

**Privileges**

none

### TP-16 Automatic stop after chosen time, with result toast and progress on cards

Feasibility: **full**

**SMD Win behaviour**

Durations 3/10/30/60 min or infinity (MainWindow.Settings.cs CheckStressAutoStop): one shared deadline for all running tests, changeable while running (if already exceeded it stops immediately). On stop: toast 'finished after N min, no errors' or 'N errors' summing CPU+GPU+RAM integrity errors, plus a completion effect. While running, a thin progress line under the dial of the tested component and '7:42 left', or only the running time for infinity (MainWindow.StressFx.cs).

**macOS mapping**

Same: shared deadline, editable during the run, completion banner with total integrity errors, optional user notification if the app is in the background, progress line and time left on the tested cards.

**APIs and commands**

Swift concurrency Task with clock deadline; UNUserNotificationCenter for the background notification (permission asked on first use).

**Privileges**

none

### TP-17 Thermal safety stop during stress

Feasibility: **full**

**SMD Win behaviour**

MainWindow.TestRecords.cs: if CPU or GPU stays more than 10 C above its limit from Settings for 3 consecutive reads, all tests stop with 'Stress test stopped: the {component} reached {temp}, more than 10 degrees above its limit ({limit}). Check the cooling before testing again.' The self-test does not count a safety stop as a failure.

**macOS mapping**

Same rule against the configured CPU/GPU limits, plus a second trigger: macOS thermal state reaching 'critical' stops the test immediately with a plain explanation. A safety stop is recorded as 'stopped for safety', not as a failed test.

**APIs and commands**

Sensor snapshot values; ProcessInfo.processInfo.thermalState and ProcessInfo.thermalStateDidChangeNotification; notify_register_dispatch('com.apple.system.thermalpressurelevel').

**Privileges**

none

**Notes**

Default 'Auto' CPU limit on Apple Silicon: there is no published TjMax; use a conservative default (about 100 C alert, chips self-limit around 105–110 C) and let Settings override, as SMD Win does with its TjMax heuristic and 90 C default.

### TP-18 Stop on sleep, keep-awake during tests

Feasibility: **full**

**SMD Win behaviour**

While a stress test runs the app holds SetThreadExecutionState(ES_SYSTEM_REQUIRED) so the PC does not idle-sleep (SyncSensorLoggerWithStress). On Suspend or Resume all tests stop and the deadline is cleared; after wake a warning toast: 'Stress test stopped: the PC went to sleep or hibernated. Start it again if you want to continue.' (MainWindow.Settings.cs StopStressAfterPowerEvent).

**macOS mapping**

Hold a power assertion while any test or benchmark runs; stop all tests on sleep (including lid close) and show the same message after wake.

**APIs and commands**

IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep, ...) / IOPMAssertionRelease, or ProcessInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated]); NSWorkspace.shared.notificationCenter willSleepNotification / didWakeNotification.

**Privileges**

none

### TP-19 Stress banner, live stats and 'Top processes' card

Feasibility: **full**

**SMD Win behaviour**

Active-test banner with per-type stats, warnings such as 'Max Load active — CPU + GPU at 100%. Monitor temperatures!' (Languages Stress.*). 'Top processes' card always visible: 8 processes by CPU with block bars, grouped by executable; while a stress test runs, the app's own row says the load is the stress test so a 77 % 'SMDWin' does not look like a problem (MainWindow.StressProcesses.cs, StressCards.cs).

**macOS mapping**

Same banner and a 'Top processes' card: 8 apps by CPU, helpers grouped under their app, Mac Checkup's own row labelled 'stress test running' during tests.

**APIs and commands**

proc_listallpids + proc_pid_rusage(RUSAGE_INFO_V4) deltas for same-user processes; fallback `/bin/ps -Aceo pid,pcpu,comm` for processes of other users/root (rusage is denied without root); NSRunningApplication for app names/icons and grouping by bundle.

**Privileges**

none (other users' processes via ps only)

### TP-20 Sensor logger (CSV) with auto-start during stress

Feasibility: **full**

**SMD Win behaviour**

Toggle in Settings (TglSensorLogger) writes sensor readings to a log file whose path is shown, with 'open folder'; it auto-starts when a stress test begins and auto-stops when it ends if it was not already on (MainWindow.Stress.cs SyncSensorLoggerWithStress, DashboardLive.cs).

**macOS mapping**

Same toggle and auto-start/stop; CSV per session in ~/Library/Application Support/Mac Checkup/Logs with a 'Show in Finder' button.

**APIs and commands**

FileHandle append; NSWorkspace.shared.activateFileViewerSelecting.

**Privileges**

none

### TP-21 Throttling detection with plain explanation

Feasibility: **partial**

**SMD Win behaviour**

Services/ThrottleDetector.cs classifies each read: Thermal (hot AND clock below 90 % of observed max at TjMax-3, below 85 % from TjMax-10, always at TjMax), Thermal near TJ, Power Limit PL1/PL2 (only under real load >= 55 %, timed, 'normal under sustained workload'), Fixed frequency (turbo locked), Battery Saver / Battery limited, BD PROCHOT (severe <15 % pattern), Unknown, and 'Turbo off' as information not throttling. Uses the observed max under load as reference, prefers sensor clock over stuck Windows counters, gives no frequency verdict when the frequency cannot be read. UI: Throttling fact on the CPU card, THROTTLE badge and LED, 'Temperature limit' / 'Power limit' chips with tooltips ('The processor slowed from X to Y GHz because it reached Z. Cleaning the cooler or replacing the thermal paste can help.'), orange line under charts, one notification per episode, percentage of throttled samples and main reason saved per stress run.

**macOS mapping**

ThrottleDetector for Apple Silicon with these verdicts: (1) Thermal — macOS thermal pressure above nominal, or P-cluster effective frequency under sustained load (>= 55 % for N seconds) below 85–90 % of the highest frequency seen under load while die temperature is high; (2) Low Power Mode — performance intentionally reduced; (3) On battery / energy mode — lower power mode active on battery; (4) Power limit (normal) — frequency settles below the single-core peak when all cores are busy, explained as expected behaviour; (5) Fanless design — MacBook Air under long load, explained as normal; (6) Unknown. Same UI: fact on the card, THROTTLE badge, orange period line, one notification per episode, tooltips in plain language ('The processor slowed from 4.0 to 3.2 GHz because the chip reached 103 C. A blocked vent or dust in the fan can cause this.'). BD PROCHOT has no equivalent.

**APIs and commands**

ProcessInfo.thermalState; notify_register_check('com.apple.system.thermalpressurelevel') + notify_get_state (levels nominal/moderate/heavy/trapping/sleeping); IOReport 'CPU Stats' residency for effective P-cluster frequency; `pmset -g therm` (CPU_Scheduler_Limit / CPU_Available_CPUs / CPU_Speed_Limit when present) as an extra signal; ProcessInfo.isLowPowerModeEnabled + NSProcessInfoPowerStateDidChange; IOPSGetProvidingPowerSourceType for AC/battery; `pmset -g` 'powermode'/'lowpowermode'.

**Privileges**

none

**Notes**

Apple Silicon does not expose PL1/PL2 or a per-reason throttle register; reasons are inferred. Keep the classifier pure (Evaluate function) and unit-tested as SMD Win does.

### TP-22 Turbo Boost / processor boost mode toggle (temporary or permanent)

Feasibility: **analog**

**SMD Win behaviour**

Services/TurboBoost.cs + TurboRestore.cs + MainWindow.Stress.cs ToggleTurbo_Click: 'Turbo: ON/OFF' button (also processor boost mode and min/max processor state on the Power page). Turning off = max processor state 99 % / boost mode Disabled via powercfg; turning on restores the exact previous values. A dialog asks 'Only while open' or 'Permanent'; temporary changes save the original AC/DC values to a file once, are restored on close and, after a crash, at next start; a permanent change clears the saved copy; returning to the original values clears it too. State is re-read from Windows, tags 'until close' / 'permanent', every change written to the tool activity log; admin error shown if it fails. ThrottleDetector reports BoostDisabled as info.

**macOS mapping**

'Energy mode' control replacing Turbo: Automatic / Low Power / High Power (High Power only on Macs that support it: 14/16-inch MacBook Pro with Max chips, M4 Pro/Max laptops, Mac mini M4 Pro, Mac Studio where offered), set separately for battery and power adapter. Same 'Only while open' vs 'Permanent' question, same saved-originals file with restore on quit and on next launch after a crash, same activity-log entries. A short explanation states that Apple Silicon has no user-switchable Turbo Boost: the chip manages its own speed, and Low Power Mode is the closest way to make it run cooler and quieter. If the user declines the admin prompt, the control stays read-only with a button to open System Settings > Battery (or Energy).

**APIs and commands**

Read: `pmset -g custom` (keys 'lowpowermode', 'powermode' per 'Battery Power'/'AC Power'), ProcessInfo.isLowPowerModeEnabled; capability: `pmset -g cap` listing 'powermode'/'highpowermode'. Write: `pmset -b powermode 1` / `pmset -c powermode 2` / `pmset -a lowpowermode 0|1` via NSAppleScript 'do shell script ... with administrator privileges' (or the SMAppService helper). Deep link: x-apple.systempreferences:com.apple.Battery-Settings.extension.

**Privileges**

admin-once per change (pmset writes need root); helper optional to avoid repeated prompts, especially for restore-on-quit

**Notes**

Restore-on-quit needs root again: queue the restore through the helper if installed, otherwise prompt on quit and keep the saved-originals file so the next launch offers to restore. Never leave a temporary change unrecorded.

### TP-23 Sensor driver onboarding (PawnIO) and safe sensor mode

Feasibility: **analog**

**SMD Win behaviour**

views/SensorSetupWindow.xaml.cs and Languages PawnIo/SensorSetup: first-run offer to install the PawnIO kernel driver (signature verified, UAC), statuses (active / not installed / installed but sensors not answering), 'Sensors unavailable — click to retry' banner, fallback to limited sources. MainWindow.SensorSafeNotice.cs: after a start that crashed during sensor init, sensors start disabled with an explanation and an option to try again.

**macOS mapping**

No driver is needed on macOS, so the install flow is dropped; keep (a) a sensor status line in Settings ('Sensors: active — N temperature sensors, N fans'), (b) the 'sensors unavailable — retry' banner if IOHID/SMC/IOReport access fails, and (c) the safe-start guard: a marker file written before sensor init and cleared after, so a crash in private-API code leads to a safe start with sensors off and a 'try again' choice. Optional onboarding card only for the privileged helper (fan control, energy mode).

**APIs and commands**

Marker file in Application Support; SMAppService.daemon(plistName:).register() for the optional helper with its status property.

**Privileges**

none (helper install asks once)

### TP-24 Temperature unit, thresholds and alerts used by this page

Feasibility: **full**

**SMD Win behaviour**

Services/TempUnit.cs: display in C or F (data stays in C). Settings 'Temperature Thresholds' with Auto CPU threshold computed from TjMax minus margin (90 C if unknown) or manual 'Alert above N'; Temp levels Normal / High / Critical; notifications 'CPU Temperature Alert' / 'GPU Temperature Alert'; title bar shows a warning with CPU temperature; card 'Alert threshold' fact; session min/max.

**macOS mapping**

Same: C/F switch, Auto or manual CPU and GPU limits, Normal/High/Critical colouring, notifications once per episode, window title/menu bar extra warning. Auto limit uses the Apple Silicon default described above.

**APIs and commands**

UserDefaults/JSON settings; UNUserNotificationCenter; Measurement<UnitTemperature> for formatting.

**Privileges**

none

**Notes**

Owned jointly with the Settings area; listed here because the stress safety stop and throttle logic depend on these limits.

### TP-25 Stress test record for the Health check

Feasibility: **full**

**SMD Win behaviour**

MainWindow.TestRecords.cs + Services/TestResultStore.cs: for each CPU/GPU run of at least 20 s, saves when, duration, max and average temperature, percentage of throttled samples and most frequent reason (CPU), integrity errors, tied to a machine id so another PC's results are not shown; test-results.json. The Health window reads it instead of re-running tests.

**macOS mapping**

Same store (test-results.json in Application Support) keyed by hardware UUID; Health check reads the last CPU/GPU/System result.

**APIs and commands**

Codable JSON; machine id from IORegistry IOPlatformExpertDevice 'IOPlatformUUID' (hashed).

**Privileges**

none

### TP-26 Stress test PDF report

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.StressPdf.cs via '...' > Export PDF report: light header, verdict at the top, four key figures, processor and graphics sections, then temperature and load charts over the whole session (history sampled every 5 s, capped at 24 h) with test periods coloured; no dark backgrounds, no program version; button disabled while exporting.

**macOS mapping**

Same report as PDF (and HTML for consistency with the app's reports): verdict, four figures (duration, max CPU temp, max GPU temp, integrity errors/throttling), per-component section, full-session charts with test periods shaded.

**APIs and commands**

Core Graphics PDF context (CGContext(consumer:mediaBox:)) or SwiftUI ImageRenderer rendering views into a PDF page; NSSavePanel; Core Text for text.

**Privileges**

none

### TP-37 Motherboard voltages, VCore, BD PROCHOT and dGPU-specific rows

Feasibility: **analog**

**SMD Win behaviour**

TempSnapshot exposes CpuVCoreV, 12 V / 5 V / 3.3 V rails (shown only if plausible), CMOS battery voltage, VRM and chipset temperatures, GPU hot spot, VRAM temperature, GPU memory clock, integrated vs discrete GPU nodes; ThrottleDetector has a BD PROCHOT verdict with a ThrottleStop hint.

**macOS mapping**

Not present on Apple Silicon. Replace with what exists: DC-in voltage/current and adapter wattage, battery voltage, and any SMC voltage/current/power keys found by enumeration (shown under an 'Electrical' group only when they decode to plausible values). No BD PROCHOT, no VRAM temperature, no memory clock, one GPU only. The page should omit these rows rather than show '—'.

**APIs and commands**

AppleSMC key enumeration ('#KEY' count + read-by-index cmd 8), keys of the V*** / I*** / P*** families (e.g. 'VD0R', 'ID0R', 'PDTR', 'PSTR'); AppleSmartBattery 'Voltage', 'AdapterDetails'.

**Privileges**

none

