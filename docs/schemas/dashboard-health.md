# Implementation schema: dashboard-health

Target `DashboardFeature` (sources `Sources/DashboardFeature/`), tests `DashboardFeatureTests` (`Tests/DashboardFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Dashboard (live row per component, charts, status pills, System card, ping tile, activity, health score, JSON export), System Health Check window that runs every module's health checks problems-first, background health state with sidebar/toolbar badges and notifications.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| OV-01 | Dashboard: one live row per component (CPU, GPU, RAM, Storage, Network, Battery) | full |
| OV-02 | Dashboard charts: time window, hover, gridlines, stable scales, background recording | full |
| OV-03 | Dashboard status pills, alert outline and background tint | full |
| OV-04 | Dashboard System card (OS / machine facts) and Hardware row | full |
| OV-05 | Dashboard extras: ping tile, activity (top processes), health card/score, JSON export | full |
| OV-06 | System Health Check window (problems-first verdict) | partial |
| OV-07 | Background health state: sidebar/title-bar badges and notification of problems | full |

## Entry points (already scaffolded, keep the names)

- `DashboardModule.descriptor` (id `dashboard-health`), page `DashboardPage` (`PageID.dashboard`), window
  `health-check` (`HealthCheckWindow`), toolbar entry `health` (`HealthToolbarButton`, order 10).
- Localization key prefix: `dash.` (page) and `dash.health.` (health check).

## Files to create (inside `Sources/DashboardFeature/`)

| File | Content |
|---|---|
| `DashboardModule.swift` | Descriptor: page, window, toolbar entry, own health checks, report section, `onLaunch` (starts `HealthMonitor`). |
| `Dashboard/DashboardPage.swift` | Layout: component rows, System card, extras row; responsive rules. |
| `Dashboard/ComponentRow.swift` | Generic row: dial + big value + history chart + DETAILS column + status pill + alert outline. |
| `Dashboard/RowModels.swift` | Pure functions that turn a `SensorSnapshot` (+ settings) into row view models: `CPURowModel`, `GPURowModel`, `MemoryRowModel`, `StorageRowModel`, `NetworkRowModel`, `BatteryRowModel`. |
| `Dashboard/DashboardStore.swift` | `DashboardStore.shared`: selected time window, cached slow facts (volumes, interface details, GPU/display facts, top processes), refreshed on a slow timer. |
| `Dashboard/SystemCard.swift`, `Dashboard/SystemFacts.swift` | OS / machine facts and Hardware row. |
| `Dashboard/PingTile.swift`, `Dashboard/PingProbe.swift` | Small latency tile; own lightweight probe (`/sbin/ping -c 1 -W 1000 <host>` every few seconds while the page is visible, host = `settings.pingHost`). The Network module has its own full ping monitor; do not depend on it. |
| `Dashboard/ActivityCard.swift` | Top processes (from `ProcessSampler`). |
| `Dashboard/DashboardExport.swift` | JSON export of the current snapshot + facts. |
| `Health/HealthCheckWindow.swift` | Problems-first verdict window. |
| `Health/HealthRunner.swift` | Runs `ModuleRegistry.shared.healthChecks` concurrently with per-check timeout; publishes progress. |
| `Health/HealthScore.swift` | Pure scoring and verdict text. |
| `Health/HealthMonitor.swift` | Background health state: periodic light re-evaluation, badges, notifications. |
| `Health/OwnChecks.swift` | The checks this module contributes itself (security and system basics, see below). |
| `Health/HealthReport.swift` | Builds a `ReportDocument` from results; export HTML/PDF through core `HTMLReport`/`PDFReport`/`ReportExporter`. |

## Types and signatures

```swift
struct RowStatus: Equatable { var severity: Severity; var text: String }   // pill
enum DashboardWindow: Int, CaseIterable { case s60 = 60, m5 = 300, m15 = 900, m60 = 3600 }

enum RowModels {            // pure, unit-tested
    static func cpu(_ s: SensorSnapshot, limits: ThermalLimits, topProcess: String?) -> CPURowModel
    static func gpu(_ s: SensorSnapshot, limits: ThermalLimits, facts: GPUFacts?) -> GPURowModel
    static func memory(_ s: SensorSnapshot, topApps: [ProcessGroup]) -> MemoryRowModel
    static func storage(_ s: SensorSnapshot, volumes: [VolumeUsage]) -> StorageRowModel
    static func network(_ s: SensorSnapshot, link: LinkFacts?, peak: Double) -> NetworkRowModel
    static func battery(_ b: BatteryState?) -> BatteryRowModel?      // nil on desktops
    static func batterySeverity(percent: Double, charging: Bool) -> Severity   // green charging, yellow <20, red <10
    static func gatewayDNSLine(gateway: String?, dns: [String]) -> String?     // collapsed when identical
}

final class HealthRunner: ObservableObject {
    static let shared: HealthRunner
    @Published private(set) var results: [HealthCheckResult]
    @Published private(set) var running: Bool
    @Published private(set) var progress: Double
    func runAll() async            // all definitions, grouped by HealthGroup, each bounded by its timeout
    func cancel()
}
enum HealthScore {
    static func score(_ results: [HealthCheckResult]) -> Int            // 0...100
    static func verdict(_ results: [HealthCheckResult]) -> (severity: Severity, headline: String)
    static func ordered(_ results: [HealthCheckResult]) -> [HealthCheckResult]   // problems first, then by group/order
}
final class HealthMonitor { static let shared: HealthMonitor; func start(); func stop() }
```

## Data sources

- Live values and histories: `SensorHub.shared` (`snapshot`, `history(_:last:)`, `temperatureHistory`). The hub
  records in the background, so charts are already filled when the page opens ("Collecting data…" overlay
  until 15 points exist).
- Slow facts (refresh every 10–30 s off the main thread): volumes via `FileManager`/`URLResourceKey`
  (`volumeTotalCapacityKey`, `volumeAvailableCapacityForImportantUsageKey`); primary interface, IP, router and DNS
  via `SCDynamicStore` (`State:/Network/Global/IPv4`, `State:/Network/Global/DNS`) and `getifaddrs`; Wi-Fi signal
  via CoreWLAN (`CWWiFiClient.shared().interface()?.rssiValue()`), MAC via `IORegistry`; GPU/display facts via
  `MTLCreateSystemDefaultDevice()` and `NSScreen`; machine facts via `MachineInfo.current`.
- Own health checks (unprivileged commands, parse output in pure functions): FileVault (`/usr/bin/fdesetup status`),
  System Integrity Protection (`/usr/bin/csrutil status`), Gatekeeper (`/usr/sbin/spctl --status`), firewall
  (`/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate`), pending macOS updates
  (`/usr/bin/defaults read /Library/Preferences/com.apple.SoftwareUpdate` keys `LastRecommendedUpdatesAvailable`,
  `AutomaticCheckEnabled`; never run `softwareupdate -l` inside a check), uptime (`kern.boottime`), Time Machine
  last backup (`/usr/bin/tmutil latestbackup`, treat failure as "not set up"), thermal pressure and memory
  pressure from the snapshot, last stress/memory test from `TestResultStore`.
  Storage, battery, network, crash, login-item and similar checks come from the other modules' `healthChecks`.

## UI screens and states

- Dashboard: six rows (Battery only when `MachineInfo.current` has a battery), System card, extras (ping tile,
  activity, health card with score and "Run health check"), LIVE indicator, time-window picker, export button.
  Below about 1100 pt width hide the DETAILS column; the page fits the window height without scrolling
  (minimum row height about 210 pt, then scroll). Clicking a row navigates (CPU/GPU → thermal, RAM → memory,
  Storage → storage, Network → network, Battery → power).
- States: collecting (overlay), value unreadable (row detail hidden; footers keep four cells with "—"),
  not connected (network row), no battery (row absent), sensors unavailable (pill "No sensor data", link to
  Settings > Advanced).
- Health Check window: before first run (explanation + Run), running (progress, results appear as they finish),
  finished (headline verdict, score, problems first with advice and jump button, then "All good" items collapsed),
  export (HTML/PDF), re-run. A check that timed out or cannot run shows "Not checked" with the reason.
- Toolbar `health` button: status dot of the last verdict; opens the window.

## User actions

No system changes in this module. Export writes files only where the user chooses (default
`AppPaths.reportsEffective`). Health check results are saved to `health-last.json` in the data folder and
`settings.healthLastSeverity`/`healthLastRun` are updated.

## Module contributions

- Health checks: the "own checks" above (groups `security` and `system`).
- Report section: "Health summary" (verdict, score, problem list) when a result exists.
- Diagnostics: `health-last.json` copy.

## Unit tests

`RowModels` (thresholds, battery colours, gateway/DNS collapsing, hidden rows), network peak auto-scale
(minimum 1 MB/s, via `ChartScale`), `HealthScore` (score, verdict, ordering), parsers for `fdesetup`,
`csrutil`, `spctl`, `socketfilterfw`, `tmutil` outputs, runner timeout behaviour with fake definitions,
JSON export shape, monitor decision "notify only when severity gets worse".

## Acceptance criteria

- Dashboard updates live at the hub rate without visible CPU cost (page idle under ~3 % of one core).
- Each row navigates to its page; status pills and alert outlines follow the thermal limits in settings.
- Health Check completes with every module's checks, lists problems first, exports HTML and PDF.
- Sidebar/toolbar badge and a notification appear when the background state gets worse, and clear when fixed.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### OV-01 Dashboard: one live row per component (CPU, GPU, RAM, Storage, Network, Battery)

Feasibility: **full**

**SMD Win behaviour**

views/Pages/DashboardPage.xaml + MainWindow.DashRows.cs / DashboardLive.cs / Dashboard.cs. Each row = small dial (percent gauge) + big value + short history chart + DETAILS column + status pill. CPU: load %, temperature chart, footer with current clock, package power, hottest core, top process; 'CPU throttled' / 'BD PROCHOT' badge. GPU: load, temperature, VRAM in use, clock (or power draw when clock unavailable), driver version, resolution. RAM: used/total, 'in use', module speed, top-3 apps grouped by name. Storage: disk active-time dial, read/write KB/s, drive temperature, partition usage bars/donut. Network: download/upload with auto-scaling peak (ScaleService, min 1 MB/s), Wi-Fi 4-bar signal (yellow <30%), adapter name, IP, 'Gateway · DNS' collapsed when identical, MAC, 'Not connected'. Battery row only on laptops: percent, state shown once, time left only on battery; green while charging, yellow <20%, red <10%. Detail rows vanish when value unreadable (no dashes); footers keep 4 cells with '—'. Below ~1100 px the DETAILS column hides; dashboard fits viewport height without scroll (min card ~210 px). Clicking a row navigates to its page (DashboardNav.cs: Temp & Stress, RAM, Storage, Network, Power). 'LIVE' indicator, 'Collecting data…' overlay until 15 points.

**macOS mapping**

Same six rows in SwiftUI (Grid + Swift Charts or Canvas sparkline). CPU row: total load + P-cluster/E-cluster split, hottest CPU sensor temp, average P/E frequency (from residency), CPU package power in W, top process; thermal-pressure badge replaces PROCHOT/throttle badge. GPU row: Apple GPU utilisation %, GPU temp, GPU power W, GPU frequency; 'VRAM in use' becomes 'GPU memory in use (shared with RAM)'; driver cell becomes Metal device name / OS build. RAM row: used/total unified memory, memory pressure level (normal/warn/critical), swap used, top-3 apps; 'module speed' cell replaced by 'Unified memory (on-package)'. Storage: internal SSD read/write MB/s, APFS container usage bar, NAND temperature. Network: active interface (Wi-Fi/Ethernet/Thunderbolt), rates, RSSI bars, IP, router·DNS, MAC. Battery row only when AppleSmartBattery exists (MacBooks). Same hide-when-empty, narrow-window and click-to-navigate behaviour.

**APIs and commands**

CPU load: host_processor_info(PROCESSOR_CPU_LOAD_INFO) per core; cluster layout via sysctl hw.nperflevels, hw.perflevel{0,1}.{name,physicalcpu}. Frequency/residency: IOReport (IOReportCopyChannelsInGroup 'CPU Stats' subgroup 'CPU Core Performance States'/'CPU Complex Performance States', IOReportCreateSubscription/CreateSamples/CreateSamplesDelta, IOReportStateGetResidency) combined with DVFS tables from IORegistry AppleARMIODevice 'pmgr' (voltage-states1-sram = E, voltage-states5-sram = P; M4 layout differs, handle generically). Power: IOReport group 'Energy Model' (CPU Energy, GPU Energy, ANE; respect IOReportChannelGetUnitLabel mJ/uJ/nJ). GPU: IOReport 'GPU Stats'/'GPU Performance States' residency, fallback IORegistry IOAccelerator 'PerformanceStatistics' ('Device Utilization %', 'In use system memory'); MTLCreateSystemDefaultDevice().name/currentAllocatedSize. Temps: IOHIDEventSystemClientCreate + IOHIDEventSystemClientSetMatching {PrimaryUsagePage:0xff00, PrimaryUsage:5}, IOHIDServiceClientCopyEvent(kIOHIDEventTypeTemperature=15); SMC keys (Tp**, Tg**) via AppleSMC user client as fallback. Thermal state: ProcessInfo.thermalState + thermalStateDidChangeNotification; `pmset -g therm` for CPU_Speed_Limit. RAM: host_statistics64(HOST_VM_INFO64), sysctl hw.memsize, vm.swapusage, kern.memorystatus_vm_pressure_level / DispatchSource.makeMemoryPressureSource. Disk IO: IORegistry IOBlockStorageDriver 'Statistics' (Bytes (Read)/(Write), Total Time). Space: URLResourceValues.volumeAvailableCapacityForImportantUsage, statfs. Network: getifaddrs AF_LINK if_data (ifi_ibytes/obytes) or sysctl NET_RT_IFLIST2; SCDynamicStore State:/Network/Global/IPv4 + DNS; CoreWLAN CWWiFiClient (rssiValue, ssid). Battery: IOServiceGetMatchingService('AppleSmartBattery') properties, IOPSCopyPowerSourcesInfo/IOPSGetTimeRemainingEstimate. Top processes: proc_listallpids + proc_pid_rusage / proc_pidinfo(PROC_PIDTASKINFO), ri_phys_footprint.

**Privileges**

none. All listed IOReport/HID/SMC/IORegistry/sysctl reads work unprivileged for a non-sandboxed app. SSID needs Location Services consent (macOS 14+); degrade to 'Wi-Fi' without name. proc_pid_rusage for other users' / system processes can fail without root: show what is readable.

**Notes**

Private APIs (IOReport, IOHIDEventSystemClient) need a small C shim target in the SPM package (module map + dlsym or declared prototypes). Sensor names differ per chip generation (pACC/eACC MTR Temp, PMU tdie*, 'gas gauge battery', 'NAND CH0 temp'): group by name prefix, never hardcode a full list. No BD PROCHOT/turbo on Apple Silicon.

### OV-02 Dashboard charts: time window, hover, gridlines, stable scales, background recording

Feasibility: **full**

**SMD Win behaviour**

MainWindow.DashboardLive.cs, ChartDrawing.cs, ChartHover.cs, ChartRangeMenu.cs, DashRange.cs, DashChartFrames.cs, BackgroundRecording.cs. One point per second in ring buffers; smooth Catmull-Rom line with optional fill (ChartShowFill); window 1m (default)/5m/15m/60m, changed from chart right-click menu ('Last 1 min' etc.) and applies to Dashboard only; 'Gridlines' toggle for vertical lines (horizontal always). Hover shows value and '-12s'/'now'. Min/max ('▼ min ▲ max') over the window. Temperature chart scale is steady: ends are multiples of 5 °C at least 10 °C apart, 2 °C margin, grows at once, shrinks only after 20 s inside smaller range. Chart colour mode Accent/LightBlue/Gray; charts stay blue when accent looks like a status colour. Background recording setting Full / Reduced (5 s) / Off while window hidden; gaps interpolated as a straight line up to a max, otherwise left empty; drawing skipped while hidden. Sleep/resume forces refresh so no false '0 KB/s'.

**macOS mapping**

Identical behaviour: 1 Hz ring buffers in an @Observable sampler actor, Canvas-drawn sparkline (cheaper than Swift Charts at 1 Hz x 8 charts), context menu with time ranges + Gridlines, hover via onContinuousHover, same steady temperature scale rule, same background-recording modes. Pause drawing when window is occluded/minimised.

**APIs and commands**

SwiftUI Canvas / TimelineView, .contextMenu, .onContinuousHover; NSWindow.occlusionState + NSApplication.didChangeOcclusionStateNotification to stop redraws; NSWorkspace.didWakeNotification / willSleepNotification to reset rate baselines; DispatchSourceTimer on a utility queue for sampling.

**Privileges**

none

**Notes**

Keep CircularBuffer + interpolation logic as pure Swift, unit-testable (SMD Win has tests for ChartScale/DashRange).

### OV-03 Dashboard status pills, alert outline and background tint

Feasibility: **full**

**SMD Win behaviour**

DashboardLive.cs UpdateComputeStatus/UpdateStatusPill/UpdateCardAlert, DashRows.cs alert outline, MainWindow.Aurora.cs, Services/DisplayFormat.cs StatusRules. Per-row state word (Idle/Normal/Busy/Hot…) coloured by thresholds: temperature colour is normal below limit-10, orange from there, red from the limit (limit from Settings or Auto 90 °C); memory warn 80% / crit 92% (also considers available MB); disk warn 85% / crit 95%. A row outline turns to the status colour only after the value has been critical for a delay (AlertDelay); several sources can target one row and the outline stays while any is active. On Dark theme the window background slowly tints red (4 s in, 6 s out) while CPU/GPU >90 °C or last health check was critical (setting 'Background reacts to problems').

**macOS mapping**

Same pills and delayed outline. Temperature Auto limit for Apple Silicon should be higher-tolerance: Apple SoCs routinely run 95-105 °C under load; use Auto = warn 95 / crit 105 °C for CPU die sensors, and additionally drive status from ProcessInfo.thermalState (.serious = warning, .critical = critical) which is the authoritative throttle signal. Memory status from memory-pressure level rather than raw % (macOS uses RAM aggressively). Disk thresholds unchanged. Background tint: subtle red overlay gradient behind content in dark mode, animated, honoring Reduce Motion.

**APIs and commands**

ProcessInfo.thermalState; kern.memorystatus_vm_pressure_level; SwiftUI .animation + accessibilityReduceMotion environment; NSVisualEffectView/.background(.regularMaterial) for base.

**Privileges**

none

**Notes**

Do not copy the 85/90 °C Windows defaults blindly: they would show permanent warnings on a MacBook Air under load.

### OV-04 Dashboard System card (OS / machine facts) and Hardware row

Feasibility: **full**

**SMD Win behaviour**

DashboardPage.xaml 'System' and 'Hardware' cards, Dashboard.cs PopulateDashboardFromSummary / PopulateDashboardHardwareRowAsync / MarkOldWindowsUpdate. Shows Windows version (large '22H2') + build, architecture, install date, last update (coloured 'check' with day count if >60 days), license type/activation, Secure Boot, TPM, boot mode, BIOS, mainboard, computer name, workgroup, serial number, uptime ('34 min'), power plan, power source, display, Bluetooth. Dates shown short dd.MM.yyyy. Clicking opens System Information (Windows tab or Hardware).

**macOS mapping**

System card: macOS name + version (e.g. 'macOS 27.2') and build, arm64, OS install date, last software update (flag >60 days), SIP on/off, Secure Boot level (Full/Reduced/Permissive), FileVault, firmware (iBoot) version, model name + identifier + model number, computer name (Sharing name) and local hostname, serial number, uptime, energy mode (Low Power / Automatic / High Power), power source (Battery/AC + adapter W), built-in display, Bluetooth present. License/activation -> replaced by 'Activation Lock' status and MDM enrolment (info). Workgroup -> dropped (show local hostname). TPM -> 'Secure Enclave (built-in)'.

**APIs and commands**

ProcessInfo.operatingSystemVersion; sysctl kern.osversion, kern.osproductversion, hw.model, kern.boottime, machdep.cpu.brand_string; IORegistry IOPlatformExpertDevice (IOPlatformSerialNumber, model) and IODeviceTree:/product 'product-name'; `system_profiler -json SPHardwareDataType SPiBridgeDataType SPSoftwareDataType` (boot_rom_version, activation_lock_status, Secure Boot / SIP / 'Allow All Kernel Extensions' under Controller); `csrutil status`; `fdesetup status`; /Library/Receipts/InstallHistory.plist (last update, first entry ~ install date) or `softwareupdate --history`; SCDynamicStoreCopyComputerName / Host.current().localizedName; `pmset -g` (powermode / lowpowermode), IOPSCopyExternalPowerAdapterDetails; `profiles status -type enrollment` for MDM.

**Privileges**

none (all read-only commands above run unprivileged; `bputil -d` would need root and is not required since SPiBridgeDataType reports boot policy).

**Notes**

system_profiler calls take 0.5-3 s: run async once and cache, as SMD Win does with WMI (PrefetchDashboardSlowDataAsync).

### OV-05 Dashboard extras: ping tile, activity (top processes), health card/score, JSON export

Feasibility: **full**

**SMD Win behaviour**

DashboardPage.xaml 'Ping' / 'Ping Statistics' (host 8.8.8.8 default, ms, background tracking setting PingBackgroundTrackingEnabled), 'Top CPU' / 'Top RAM' activity row (top 3 each + process count, refreshed ~3 s, rows reused), Health card (MainWindow.HealthScore.cs: 0-100 score, weighted CPU temp 20% / RAM amount 20% / disk 25% / battery 15% / stability 20%, labels Excellent/Good/Fair/Poor/Critical, arc, sub-score bars; click opens Health Check), 'All systems healthy' text, 'Export' button: 'Export current state as JSON (Data > Reports)' -> SMDWin_Snapshot_yyyyMMdd_HHmmss.json (ChartHover.cs:452).

**macOS mapping**

Keep all four. Ping tile: ICMP to configurable host with last/avg/loss. Activity: top 3 by CPU and by memory footprint, grouped by app (coalesce helper processes by responsible app bundle). Health score: same weights; RAM sub-score uses hw.memsize tiers (8 GB = 60, 16 = 85, >=24 = 100); disk sub-score drops the HDD penalty (internal storage is always NVMe SSD) and uses NVMe 'percentage used'/available spare; battery uses AppleRawMaxCapacity/DesignCapacity; stability uses panic + crash report counts from DiagnosticReports. JSON export to Reports folder.

**APIs and commands**

Ping: unprivileged ICMP datagram socket socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP) (works without root on macOS) or fallback /sbin/ping -c1. Processes: libproc (proc_listallpids, proc_pid_rusage RUSAGE_INFO_V4 ri_phys_footprint, ri_user_time/ri_system_time deltas), NSRunningApplication for names/icons, responsibility_get_pid_responsible_for_pid (private) for grouping. JSON: Codable + JSONEncoder(.prettyPrinted, .sortedKeys).

**Privileges**

none

**Notes**

Network use (ping to 8.8.8.8) matches SMD Win's privacy table; keep the same disclosure.

### OV-06 System Health Check window (problems-first verdict)

Feasibility: **partial**

**SMD Win behaviour**

views/HealthCheckWindow.cs + Services/DiagnosticOrchestrator.cs. Opened from title-bar button (red/orange dot reflects last result; tooltip 'not run yet'). Top row: Verdict card with 'x of y' dial that spins while running, coloured by worst state, text ('Healthy · nothing to fix' / 'Mostly healthy · N things to check' / Warning), legend counts (OK / to check / warnings / info / not tested), footer 'Last run HH:mm · Took N s', 'Run missing tests' button; 'Needs attention' card: 'What to do, most important first', each row with plain explanation and a jump button ('Open firewall', 'Open drivers', 'Open Temp & Stress'…), '+N more' instead of scrolling. Below: 4 group cards SECURITY / STORAGE / HARDWARE / SYSTEM, each with a block strip (green/yellow/red/grey per check) and rows. Checks: Windows activation, Secure Boot & TPM, Firewall, Antivirus, Windows Update (critical if security update pending), Drive health (DriveVerdict Failing=critical, Watch=warning), Free space (85/95%), Drive temperature, Restore points, Drivers (missing = warning only), Processor under load / Graphics under load (read latest stress result from TestResultStore: integrity errors or >=95 °C critical, >=90/88 warning; 'OLD TEST' pill), Processor slowdown (throttle detector), Memory test, Windows Memory Diagnostic history, Battery health (<40 critical, <70 warning), Core services, Uptime (long uptime = reminder), Event log errors, Blue screens (>=2 recent critical), Network adapter errors, Time sync, Hardware errors (WHEA). Nothing is changed on the PC. Results cached a few minutes; 'Re-run' bypasses. 'Copy report' copies all checks as text; right-click a row copies it. Layout compacts in 3 steps instead of scrolling; <1150 px groups go 2x2. Last severity persisted in settings (HealthCheckLast*).

**macOS mapping**

Same window and logic with Mac checks. SECURITY: System Integrity Protection + Secure Boot level (warning if SIP off / Permissive), FileVault (warning if off on a laptop), Firewall (info/warning if off), Gatekeeper + XProtect present and recent (replaces Antivirus), Software Update pending / automatic updates enabled, Activation Lock/MDM (info, replaces Windows activation). STORAGE: SSD health (NVMe SMART critical_warning, available spare, percentage used), free space on Data volume (85/95%), NAND temperature, Time Machine / local snapshot recency (replaces Restore points; warning if no backup destination or last backup >14 days). HARDWARE: third-party kernel extensions / system extensions needing approval (replaces Drivers), CPU under load, GPU under load, thermal throttling (thermalState / CPU_Speed_Limit history), Memory test result, Battery health (max capacity %, cycle count vs design limit, 'Service Recommended' condition). SYSTEM: key launchd jobs failing with non-zero exit (replaces Core services), Uptime, Unified log faults in last days (count), Kernel panics in last 30 days (replaces Blue screens), app crash/hang report count, network interface error counters, time sync (automatic time on + offset), hardware error panics/ 'machine check' or DCP/GPU restart reports (replaces WHEA). Windows Memory Diagnostic -> 'Apple Diagnostics' row as info only with instructions (hold power button > Cmd-D), not tested. Jump actions open in-app pages or System Settings panes via URL.

**APIs and commands**

`csrutil status`; `system_profiler -json SPiBridgeDataType`; `fdesetup status`; `/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate`; `spctl --status`; XProtect version from /Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist; /Library/Preferences/com.apple.SoftwareUpdate.plist (LastRecommendedUpdatesAvailable, RecommendedUpdates, AutomaticCheckEnabled, LastFullSuccessfulDate) with optional explicit `softwareupdate -l`; NVMe SMART via IONVMeSMARTInterface (IOCFPlugIn kIONVMeSMARTUserClientTypeID, SMARTReadData) fallback `system_profiler SPNVMeDataType` / `diskutil info -plist /` (SMARTStatus); `tmutil destinationinfo`, `tmutil latestbackup` (may need Full Disk Access), `tmutil listlocalsnapshots /`; `kmutil showloaded --list-only` filtered to non com.apple, `systemextensionsctl list`; `launchctl print system` / `launchctl list` exit codes; DiagnosticReports: /Library/Logs/DiagnosticReports/*.panic, *.ips, ~/Library/Logs/DiagnosticReports; `log show --last 24h --predicate 'messageType == fault' --style ndjson` (bounded); getifaddrs if_data ifi_ierrors/ifi_oerrors; `sntp -t 2 time.apple.com` for offset, /Library/Preferences/com.apple.timezone.auto.plist and `systemsetup -getusingnetworktime` (admin) for the setting; AppleSmartBattery (CycleCount, AppleRawMaxCapacity, DesignCapacity, DesignCycleCount9C, PermanentFailureStatus), `system_profiler SPPowerDataType` 'Condition'. Open panes: NSWorkspace.open(URL('x-apple.systempreferences:com.apple.Software-Update-Settings.extension')) etc.

**Privileges**

none for the default run. tmutil latestbackup and reading some /Library/Logs entries may need Full Disk Access (TCC) -> row reports 'not readable — grant Full Disk Access' as 'not tested'. systemsetup needs admin -> skip and use sntp offset only. /Library/Logs/DiagnosticReports is readable by admin-group users; standard users see only their own reports.

**Notes**

Partial only because some checks have no Mac equivalent (Windows activation, WHEA counters, Memory Diagnostic history) and are replaced by analogs or info rows. Keep the rule that the dial counts only judged checks and explains the difference. `log show` is slow: cap the window and run it last with a timeout.

### OV-07 Background health state: sidebar/title-bar badges and notification of problems

Feasibility: **full**

**SMD Win behaviour**

MainWindow.Badges.cs, Alerts.cs, Services/NotificationCenter.cs. At start a background check sets badges: BSOD badge on Crashes nav item if recent dumps, throttling badge on Temp & Stress, 'test running' animated badge on pages with an active test (moves to icon corner when sidebar is collapsed), Health button dot. Alerts: Windows notifications for temperature over limit, drive health (SMART), throttling, low disk space on all fixed drives, internet connection lost; per-type cooldown (2 min anti-spam, or 1 h with 'Hide repeated notifications'); in-app notification centre (bell in title bar with unread count, coloured by highest severity, bell swing animation, list grouped today/older with '2 min ago'), 'Send test notification' link, dismiss last alert. Quiet sounds for screenshot, test finished, temperature warning (setting).

**macOS mapping**

Same badges in the SwiftUI sidebar (panic badge on Crashes, thermal badge, running-test badge, health dot on toolbar button). Notifications through Notification Center with the same types and cooldown logic, plus in-app bell popover with history. Sounds via NSSound system sounds, off by setting.

**APIs and commands**

UNUserNotificationCenter (requestAuthorization, add request); NSSound(named:) / AudioServicesPlaySystemSound; SwiftUI .badge on sidebar rows, toolbar item with overlay dot; DiagnosticReports scan at launch on a background Task.

**Privileges**

none (user must allow notifications once; handle denied state with an inline hint and keep the in-app bell working).

**Notes**

UNUserNotificationCenter requires a real .app bundle with CFBundleIdentifier: the SPM executable must be wrapped by a bundling script (Info.plist + ad-hoc codesign). Running the bare binary must not crash: guard with Bundle.main.bundleIdentifier != nil.

