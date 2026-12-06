# Mac Checkup: plan

Mac Checkup is a native macOS diagnostics app for Apple Silicon Macs. It carries over every feature of
[SMD Win](https://github.com/iamandiradu/smdwin) (an open-source Windows diagnostics tool, WPF/.NET 8, GPL-3.0); Windows-only
features are mapped to their macOS analog instead of being dropped. This document is the architecture and the
contract between the shared core (built and frozen in the scaffold commit) and the ten feature modules
(implemented in parallel from `docs/schemas/<id>.md`).

## 1. Principles carried over from SMD Win

- **Plain language, problems first.** A verdict before figures; every finding says what it means and what to do.
- **Every system change is confirmed and revertible.** The original value is saved before the change.
- **No telemetry.** Network is used only by the same kinds of features as in SMD Win (public IP, speed test,
  ping/trace/DNS tools, optional blocklist, update check) and only when the user starts them.
- **Unprivileged first.** Root only for one-off, clearly shown commands; everything degrades without it.
- Languages: English, Romanian, German, French. Light and dark theme. Reports as PDF and HTML.

## 2. Platform and build

| Item | Decision |
|---|---|
| Hardware | Apple Silicon (arm64) only |
| OS | macOS 14 or newer (`platforms: [.macOS(.v14)]`) |
| Language | Swift 6 toolchain, **Swift 5 language mode** on all Swift targets (avoids strict-concurrency friction across ten parallel implementers) |
| UI | SwiftUI (`NavigationSplitView`), AppKit where needed (status items, panels, window hooks) |
| Build | Swift Package Manager only, no `.xcodeproj`; `swift build`, `swift test`, `scripts/build-app.sh` |
| Distribution | Outside the App Store, not sandboxed, ad-hoc signed; private IOKit/IOReport/SMC APIs allowed |
| Dependencies | None beyond the macOS SDK |

## 3. Architecture

```
MacCheckup (executable)            app shell: window, sidebar, toolbar host, menu commands, helper dispatch
  ├── DashboardFeature             ┐
  ├── SystemInfoFeature            │
  ├── ThermalFeature               │
  ├── BenchmarkMemoryFeature       │  ten feature modules, each: one library target + one test target,
  ├── StorageFeature               │  disjoint directories, depends ONLY on CheckupCore
  ├── PowerFeature                 │
  ├── NetworkFeature               │
  ├── SoftwareFeature              │
  ├── DiagnosticsFeature           │
  └── ShellFeature                 ┘
        └── CheckupCore (library)  models, sensor hub, commands, journal, settings, log, localization,
              └── CSensors (C)     design system, reports, module/plugin contracts; C shim for private APIs
```

The app shell never references feature types except in `Sources/MacCheckup/AllModules.swift`, which lists the
ten `ModuleDescriptor`s. A descriptor carries everything a module plugs in:

| Descriptor field | Purpose |
|---|---|
| `pages` | Sidebar pages (`PageID` is a closed enum in core; pages are fixed) |
| `windows` | Auxiliary windows opened by id through `AppRouter.shared.openWindow(id:value:)` |
| `toolbar` | Toolbar entries of the main window |
| `healthChecks` | Checks run by the System Health Check window |
| `reportSections` | Sections for the combined HTML/PDF report |
| `diagnostics` | Files contributed to the diagnostic package |
| `onLaunch` / `onTerminate` | Start monitors, register reverters, restore temporary changes, clean up |
| `helperMain` | Privileged one-shot entry (`MacCheckup --helper <module> …`), see section 6 |

Modules never import each other. They interact only through core services: `SensorHub`, `AppRouter`,
`NotificationHub`, `ChangeJournal`, `ActivityLog`, `TestResultStore`, `SettingsStore`, `ModuleRegistry`
(details and the list of navigation targets: `docs/schemas/README.md` section 8).

### Core contents (`Sources/CheckupCore`, API listed in `docs/CORE_API.md`)

| Folder | Content |
|---|---|
| `Foundation/` | `JSONValue`, `Severity`, `Problem`, `LoadState`, `AppPaths`, `AppVersion`, `AppLog`, `MachineInfo`, `Sysctl`, `IORegistry`, `Format`, `TestSupport` |
| `Settings/` | `AppSettings` (tolerant decoding, validation), `SettingsStore` (atomic save, export/import/reset, module values) |
| `Localization/` | `LanguageStore`, `L`, `LanguageAudit` |
| `Commands/` | `CommandRunner` (run, stream, timeout, output cap, admin via osascript, AppleScript) |
| `Journal/` | `ChangeJournal` (revertible changes), `ActivityLog` |
| `Sensors/` | `SensorHub` (one sampler for the whole app, histories, boost, visibility throttling, crash guard), `IOReportSampler`, `HIDTemperature`, `SMC`, `HostStats`, `BatteryReader`, `ProcessSampler`, `RingBuffer`, `ChartScale`, `KeepAwake` |
| `UI/` | `Theme`, `Palette`, `StatusPill`, `StatusDot`, `SectionCard`, `FactRow`, `MetricRow`, `ProblemList`, `StateView`, `PageHeader`, `BlockBar`, `Sparkline`, `DialGauge`, `Confirm` |
| `Reports/` | `ReportDocument` model, `HTMLReport`, `PDFReport`, `ReportExporter`, `ReportBranding` |
| `Module/` | `ModuleDescriptor`, `ModuleRegistry`, `PageID`, health-check types, `TestResultStore`, `AppRouter`, `SettingsPane`, `Permissions`, `NotificationHub`, `PrivilegedHelper` |

`CSensors` wraps the private pieces behind a small C API returning plain CF containers: IOReport
subscription/sampling/delta (`-lIOReport`), `IOHIDEventSystemClient` temperature services, AppleSMC user
client (read, key enumeration, write).

### Sensor sources on Apple silicon (verified on a Mac16,8, M4 Pro)

| Data | Source | Privilege |
|---|---|---|
| Temperatures (CPU P/E cores, GPU, SSD, battery, ambient) | IOHID temperature services; SMC keys as supplement | none |
| CPU frequency and residency per core/cluster | IOReport "CPU Stats / CPU Core Performance States" + DVFS tables from the `pmgr` registry node (`voltage-states*`) | none |
| GPU frequency/active ratio | IOReport "GPU Stats / GPU Performance States" | none |
| Power: GPU, ANE, DRAM | IOReport "Energy Model" | none |
| Power: CPU | IOReport "CPU Energy" (or cluster channels); when these read zero for unprivileged processes (seen on macOS 27) the SMC key `PHPC` is used | none |
| Power: whole system, adapter | SMC `PSTR`, `PDTR` | none |
| Fans | SMC `F<n>Ac/Mn/Mx/Tg` | none (writes: root) |
| CPU load, memory, network, disk rates | Mach host statistics, `getifaddrs`, IOKit block-storage statistics | none |
| Battery | `AppleSmartBattery` registry entry | none |
| Processes | libproc (`proc_pid_rusage`) | none (limited for other users' processes) |

## 4. Module map

| Module id | SPM target | Test target | Directories | Pages (`PageID`) | Windows | Schema |
|---|---|---|---|---|---|---|
| `dashboard-health` | `DashboardFeature` | `DashboardFeatureTests` | `Sources/DashboardFeature`, `Tests/DashboardFeatureTests` | `dashboard` | `health-check` | `docs/schemas/dashboard-health.md` |
| `system-info` | `SystemInfoFeature` | `SystemInfoFeatureTests` | `Sources/SystemInfoFeature`, `Tests/SystemInfoFeatureTests` | `system-info` | `diagnostic-package` | `docs/schemas/system-info.md` |
| `thermal-stress` | `ThermalFeature` | `ThermalFeatureTests` | `Sources/ThermalFeature`, `Tests/ThermalFeatureTests` | `thermal` | `fan-control` | `docs/schemas/thermal-stress.md` |
| `benchmark-memory` | `BenchmarkMemoryFeature` | `BenchmarkMemoryFeatureTests` | `Sources/BenchmarkMemoryFeature`, `Tests/BenchmarkMemoryFeatureTests` | `benchmark`, `memory` | none | `docs/schemas/benchmark-memory.md` |
| `storage` | `StorageFeature` | `StorageFeatureTests` | `Sources/StorageFeature`, `Tests/StorageFeatureTests` | `storage` | `drive-tests` | `docs/schemas/storage.md` |
| `power` | `PowerFeature` | `PowerFeatureTests` | `Sources/PowerFeature`, `Tests/PowerFeatureTests` | `power` | `power-history`, `power-check`, `battery-history` | `docs/schemas/power.md` |
| `network` | `NetworkFeature` | `NetworkFeatureTests` | `Sources/NetworkFeature`, `Tests/NetworkFeatureTests` | `network` | `network-app-detail` | `docs/schemas/network.md` |
| `software` | `SoftwareFeature` | `SoftwareFeatureTests` | `Sources/SoftwareFeature`, `Tests/SoftwareFeatureTests` | `applications`, `background-items`, `processes`, `login-items` | `process-analyzer`, `pinned-process` | `docs/schemas/software.md` |
| `diagnostics-tools` | `DiagnosticsFeature` | `DiagnosticsFeatureTests` | `Sources/DiagnosticsFeature`, `Tests/DiagnosticsFeatureTests` | `tools`, `log`, `crashes`, `extensions` | `crash-detail` | `docs/schemas/diagnostics-tools.md` |
| `shell-settings` | `ShellFeature` | `ShellFeatureTests` | `Sources/ShellFeature`, `Tests/ShellFeatureTests` | `settings` | `about`, `features`, `licenses`, `developer` | `docs/schemas/shell-settings.md` |

Module summaries:

- **dashboard-health**: Dashboard (live row per component, charts, status pills, System card, ping tile, activity, health score, JSON export), System Health Check window that runs every module's health checks problems-first, background health state with sidebar/toolbar badges and notifications.
- **system-info**: System Information page (whole Mac on one screen), vector hardware drawings, Hardware PDF report, HTML diagnostic/health report composed from every module's report sections, diagnostic package (ZIP) built from every module's contributions, workshop branding on reports.
- **thermal-stress**: Temp & Stress page: live temperatures, clock speeds, power, fans, all-sensors table, My charts, CPU/GPU/combined/full-system stress tests with integrity checks, thermal safety stop, throttling detection, Fan Control window, energy-mode (Low/High Power) toggle as the Turbo Boost analog, stress records and stress PDF report.
- **benchmark-memory**: Benchmark page (processor, memory, storage, graphics tests, 0-10 marks, pre-checks, run flow, results, last 10 runs) and RAM page (live usage, memory hardware/configuration view, top processes by memory, Basic/Advanced memory tests, Apple Diagnostics guidance).
- **storage**: Storage page with five tabs and shared drive picker: per-disk overview, health strip and single drive verdict, SMART/NVMe health with explanations, history and endurance forecast, self-tests, surface scan with watchdog, disk benchmark and history, extra drive tests, maintenance (TRIM, First Aid), space usage treemap, largest files and safe clean-up.
- **power**: Power page: battery card, battery health, Low Power Mode, apps using the battery, power use now and monthly cost, battery history viewer, battery test, energy mode card (pmset), sleep timers, keep awake, what keeps the Mac awake / wake reasons, start-up and shut-down, recent starts and stops with Power History window, power check with one-click revertible fixes, UPS card.
- **network**: Network page and tools: connection path, traffic chart, interfaces, public IP, per-app usage and connections, app block/unblock, alerts, step-by-step diagnosis, ping monitor, traceroute with map, DNS lookup/test, port scanner, LAN scanner, LAN and internet speed tests, Wi-Fi live/saved/channel analysis, firewall viewer, quick fixes.
- **software**: Installed applications (list, insight, uninstall with leftovers, updates, unused detection), Login Items and startup impact with boot time history, launchd agents and daemons (the Windows Services analog) with recent problems, Undo and quick switches, software update controls, Process Monitor with actions, Process Analyzer window and pinned process widget.
- **diagnostics-tools**: Crashes page (stability overview, kernel panics with likely cause, crash detail, analysing another macOS volume), Log page (unified log scan, grouping, knowledge base, charts, export), Extensions & Devices page (system/kernel extensions, device problems), Tools page (repair, clean up and optimize with saved originals and Revert, Auto-Clean, before a reinstall, tests and reports, history, shutdown timer, shell quick actions, permissions banner).
- **shell-settings**: Settings page (general, appearance, alerts, widget and menu bar, advanced, sensors, data and reports), reports folder, window screenshot button, notifications toolbar popover, menu-bar sensor items and floating desktop widget, sensor CSV logging, language packs UI, About/update check, Features/licenses windows, first-start notice, log viewer entry, data folder handling, shell behaviours (start at login, close action), developer panel and self-test.

## 5. Feature-to-module table (every inventory feature)

Feasibility: **full** = same capability on macOS; **partial** = works with stated limits; **analog** = mapped
to the closest macOS concept; **not-applicable** = no Mac equivalent, the UI explains why in one sentence.
The complete description, macOS mapping, APIs and privileges of each feature are in the owning module's schema.

### Overview, reports, settings, shell (30 features)

| ID | Feature | Module | Feasibility |
|---|---|---|---|
| OV-01 | Dashboard: one live row per component (CPU, GPU, RAM, Storage, Network, Battery) | dashboard-health | full |
| OV-02 | Dashboard charts: time window, hover, gridlines, stable scales, background recording | dashboard-health | full |
| OV-03 | Dashboard status pills, alert outline and background tint | dashboard-health | full |
| OV-04 | Dashboard System card (OS / machine facts) and Hardware row | dashboard-health | full |
| OV-05 | Dashboard extras: ping tile, activity (top processes), health card/score, JSON export | dashboard-health | full |
| OV-06 | System Health Check window (problems-first verdict) | dashboard-health | partial |
| OV-07 | Background health state: sidebar/title-bar badges and notification of problems | dashboard-health | full |
| OV-08 | System Information page (whole machine on one screen) | system-info | full |
| OV-09 | Hardware drawings (vector illustrations of the detected hardware) | system-info | full |
| OV-10 | System Information PDF export (Hardware report) | system-info | full |
| OV-11 | Reports: HTML diagnostic/health report | system-info | full |
| OV-12 | Diagnostic package (ZIP of logs and system details) | system-info | full |
| OV-13 | Workshop branding on reports (computer service mode) | system-info | full |
| OV-14 | Reports folder selection (local and network path) | shell-settings | full |
| OV-15 | Window screenshot button | shell-settings | full |
| OV-16 | Settings page structure: single page, search, auto-save, defaults markers | shell-settings | full |
| OV-17 | Settings > General: start at login, close-button action, language, temperature unit, background monitoring, snapshot after stress | shell-settings | full |
| OV-18 | Settings > Appearance: theme, accent colour, transparency, density, animations, sounds | shell-settings | full |
| OV-19 | Settings > Alerts: notifications and temperature limits | shell-settings | full |
| OV-20 | Settings > Widget & tray: desktop widget and notification-area sensor icons | shell-settings | analog |
| OV-21 | Settings > Advanced: sensor access status, read rate, reduce on battery, search provider | shell-settings | analog |
| OV-22 | Settings > Sensors: sensor logging to CSV and sensor data sharing | shell-settings | analog |
| OV-23 | Settings > Data & reports: settings backup (Export / Import / Reset), open log, data folder display | shell-settings | full |
| OV-24 | Localization: English, Romanian, German, French, importable language packs | shell-settings | full |
| OV-25 | About window, version display and update check | shell-settings | full |
| OV-26 | Features window, licenses window and one-time first-start notice | shell-settings | full |
| OV-27 | Logging (app log, swallowed-error counters, log folder) | shell-settings | full |
| OV-28 | Data folder (portable data, layout, migration) | shell-settings | analog |
| OV-29 | App shell: sidebar navigation, search, title-bar tools, keyboard, start-up | shell-settings | full |
| OV-30 | Developer panel, self-test and unknown-hardware report | shell-settings | full |

### Thermal, stress, benchmark (37 features)

| ID | Feature | Module | Feasibility |
|---|---|---|---|
| TP-01 | Temp & Stress page layout: CPU card + GPU card with dial and three live charts | thermal-stress | full |
| TP-02 | Live temperatures (CPU package, per-core, GPU, hot spot, VRM, chipset, NVMe, battery) | thermal-stress | full |
| TP-03 | Live clock speeds (CPU frequency, per-core frequency bars, GPU clock) | thermal-stress | full |
| TP-04 | Live power (CPU package, cores/uncore breakdown, GPU, system power, battery W) | thermal-stress | full |
| TP-05 | Fan speeds card and fan rows in the sensor table | thermal-stress | full |
| TP-06 | Fan Control window (presets, per-fan sliders, thermal safety) | thermal-stress | partial |
| TP-07 | All sensors table (Now / Min / Max / Avg, collapsible groups, two-column layout) | thermal-stress | full |
| TP-08 | 'My charts': click a sensor to chart it (4 slots) | thermal-stress | full |
| TP-09 | Chart range, chart marks, Reset Min/Max | thermal-stress | full |
| TP-10 | Stress test plan bar: what / intensity / stop after / Start | thermal-stress | full |
| TP-11 | CPU stress test with integrity checks | thermal-stress | full |
| TP-12 | GPU stress test with integrity checks and driver-reset detection | thermal-stress | full |
| TP-13 | CPU + GPU combined test | thermal-stress | full |
| TP-14 | Full-system ('System' / Max Load) stress: CPU + GPU + RAM + disk | thermal-stress | full |
| TP-15 | Intensity: Standard vs Long/Endurance (80 %) | thermal-stress | full |
| TP-16 | Automatic stop after chosen time, with result toast and progress on cards | thermal-stress | full |
| TP-17 | Thermal safety stop during stress | thermal-stress | full |
| TP-18 | Stop on sleep, keep-awake during tests | thermal-stress | full |
| TP-19 | Stress banner, live stats and 'Top processes' card | thermal-stress | full |
| TP-20 | Sensor logger (CSV) with auto-start during stress | thermal-stress | full |
| TP-21 | Throttling detection with plain explanation | thermal-stress | partial |
| TP-22 | Turbo Boost / processor boost mode toggle (temporary or permanent) | thermal-stress | analog |
| TP-23 | Sensor driver onboarding (PawnIO) and safe sensor mode | thermal-stress | analog |
| TP-24 | Temperature unit, thresholds and alerts used by this page | thermal-stress | full |
| TP-25 | Stress test record for the Health check | thermal-stress | full |
| TP-26 | Stress test PDF report | thermal-stress | full |
| TP-27 | Benchmark page: 0–10 marks, general mark, performance class | benchmark-memory | full |
| TP-28 | Benchmark tests: processor | benchmark-memory | full |
| TP-29 | Benchmark tests: memory | benchmark-memory | full |
| TP-30 | Benchmark tests: storage (with drive picker) | benchmark-memory | full |
| TP-31 | Benchmark tests: graphics (with adapter picker) | benchmark-memory | full |
| TP-32 | Benchmark pre-checks (tiles) and 'Turbo for the test' switch | benchmark-memory | full |
| TP-33 | Benchmark run flow: banner, steps, live values, Esc to stop, cooling pause | benchmark-memory | full |
| TP-34 | Benchmark results: final banner, advice, suspect values, Copy results, Run again | benchmark-memory | full |
| TP-35 | Raw benchmark values saved (last 10 runs) | benchmark-memory | full |
| TP-36 | Legacy quick CPU and GPU benchmark windows | benchmark-memory | not-applicable |
| TP-37 | Motherboard voltages, VCore, BD PROCHOT and dGPU-specific rows | thermal-stress | analog |

### Storage, memory, power (42 features)

| ID | Feature | Module | Feasibility |
|---|---|---|---|
| SMP-01 | Storage page shell: five tabs + shared drive picker | storage | full |
| SMP-02 | Storage Overview: one card per disk | storage | full |
| SMP-03 | Health strip per disk (verdict, temperature, SMART in short, usage) | storage | full |
| SMP-04 | Single drive verdict used everywhere (DriveVerdict) | storage | full |
| SMP-05 | Extra storage checks (why a drive is slow though SMART is fine) | storage | partial |
| SMP-06 | Disk activity charts (all drives + per disk) | storage | full |
| SMP-07 | SMART tab: verdict + full explained table | storage | full |
| SMP-08 | SMART self-tests (short / extended / abort) | storage | partial |
| SMP-09 | SMART history, degradation alerts and endurance forecast | storage | full |
| SMP-10 | Surface scan (read test of the whole drive) | storage | partial |
| SMP-11 | Surface scan watchdog | storage | full |
| SMP-12 | Disk benchmark (sequential, 4K random, queue depth, latency) | storage | full |
| SMP-13 | Benchmark history and comparison | storage | full |
| SMP-14 | More drive tests: real capacity, sustained write, access time | storage | full |
| SMP-15 | Maintenance cards: TRIM, file-system check, APM | storage | analog |
| SMP-16 | 'Free up space' card and Clean up shortcut | storage | full |
| SMP-17 | Space usage: scan, treemap, largest files | storage | full |
| SMP-18 | Space usage: recommendations and safe clean-up | storage | full |
| SMP-19 | RAM page: usage card (live) | benchmark-memory | full |
| SMP-20 | RAM page: modules / slots view | benchmark-memory | analog |
| SMP-21 | RAM configuration card and checks | benchmark-memory | analog |
| SMP-22 | RAM page: top processes by memory | benchmark-memory | full |
| SMP-23 | Memory tests (Basic / Advanced sequence) | benchmark-memory | full |
| SMP-24 | Windows Memory Diagnostic button | benchmark-memory | analog |
| SMP-25 | Power page layout (desktop vs laptop) | power | full |
| SMP-26 | Battery card: charge, state verdict, figures, runtime estimates | power | full |
| SMP-27 | Battery health card | power | full |
| SMP-28 | Battery saver card | power | analog |
| SMP-29 | Apps using the battery | power | full |
| SMP-30 | Power use now + monthly energy cost | power | full |
| SMP-31 | Battery report / history viewer | power | partial |
| SMP-32 | Battery test window | power | full |
| SMP-33 | Power plan card (dial, plans, per-source plan) | power | analog |
| SMP-34 | Processor steps and advanced processor settings (boost, min/max state, USB suspend, PCIe) | power | analog |
| SMP-35 | 'When the Mac is not used' timers, lid and power button | power | partial |
| SMP-36 | Keep awake | power | full |
| SMP-37 | What keeps the PC awake / wake-ups / devices that can wake it | power | partial |
| SMP-38 | Start-up and shut-down card | power | analog |
| SMP-39 | Recent starts and stops + Power History window | power | full |
| SMP-40 | Power check (findings with one-click fixes) and system reports | power | analog |
| SMP-41 | UPS card | power | full |
| SMP-42 | Cross-cutting behaviour for this area (notifications, dashboard rows, reports, persistence, languages) | benchmark-memory, storage, power | full |

### Network (24 features)

| ID | Feature | Module | Feasibility |
|---|---|---|---|
| NET-01 | Network page shell: header buttons + tool tab bar | network | full |
| NET-02 | Overview: connection path (This PC -> Adapter -> Router -> DNS -> Internet) | network | full |
| NET-03 | Overview: traffic chart (download/upload, selectable window, peak) | network | full |
| NET-04 | Overview: adapters table | network | full |
| NET-05 | Overview: Public IP card (ipwho.is with ipapi.co fallback) | network | full |
| NET-06 | Overview: 'Active connections' top-apps card | network | full |
| NET-07 | Apps tool: per-app network usage, connections, grouping, export | network | partial |
| NET-08 | Apps tool: per-app Block / Unblock (firewall) | network | analog |
| NET-09 | App network detail window | network | partial |
| NET-10 | Network alerts (new app online, MB/minute threshold, Feodo Tracker blocklist) | network | full |
| NET-11 | Network diagnosis (step-by-step checks + automatic diagnosis on outages) | network | full |
| NET-12 | Ping monitor (continuous latency chart, loss, uptime, outage log, background tracking) | network | full |
| NET-13 | Traceroute (roles, owners, delay chart, world map) | network | full |
| NET-14 | DNS lookup / DNS test | network | full |
| NET-15 | Port scanner (with plain-language meaning and risk) | network | full |
| NET-16 | LAN scanner (devices on the local network) | network | full |
| NET-17 | LAN speed test (gateway latency + TCP throughput between two machines) | network | full |
| NET-18 | Internet speed test (download, upload, ping, jitter) | network | full |
| NET-19 | Wi-Fi: Live tab (current connection, signal history, nearby networks, router identity) | network | full |
| NET-20 | Wi-Fi: Saved networks with passwords + CSV export | network | partial |
| NET-21 | Wi-Fi: Channel analysis (all access points, interference, recommendations) | network | full |
| NET-22 | Firewall rules viewer + allow/block toggle | network | analog |
| NET-23 | Quick fixes (Flush DNS, Release / renew IP, Winsock reset, MTU test) | network | analog |
| NET-24 | Network settings, notifications and cross-page hooks | network | full |

### System tools (Windows-specific areas mapped to macOS) (40 features)

| ID | Feature | Module | Feasibility |
|---|---|---|---|
| SYS-01 | Crashes page: stability overview (last 30 days) | diagnostics-tools | full |
| SYS-02 | Blue screen list -> kernel panic list with likely cause | diagnostics-tools | full |
| SYS-03 | Crash detail card and 'More info' analysis window | diagnostics-tools | full |
| SYS-04 | Analyse another Windows installation (offline) for Events and Crashes | diagnostics-tools | partial |
| SYS-05 | Event Viewer: scan with time range, level filter, search | diagnostics-tools | full |
| SYS-06 | Event grouping, 'Hide harmless', headline per row | diagnostics-tools | full |
| SYS-07 | Event knowledge base with plain-language explanations | diagnostics-tools | full |
| SYS-08 | Selected event card (meaning, steps, page link, search, copy, full message) | diagnostics-tools | full |
| SYS-09 | 'Over time' bar chart of problems | diagnostics-tools | full |
| SYS-10 | 'Last year' calendar heat map | diagnostics-tools | partial |
| SYS-11 | Event export, native viewer and Power History shortcuts | diagnostics-tools | full |
| SYS-12 | Drivers page -> 'Extensions & Devices' with problems first | diagnostics-tools | analog |
| SYS-13 | Selected device/driver detail card and actions | diagnostics-tools | analog |
| SYS-14 | Driver update blocking (global, GPU, per device) | diagnostics-tools | not-applicable |
| SYS-15 | Back up all third-party drivers | diagnostics-tools | analog |
| SYS-16 | Startup Manager -> Login Items & background items list | software | full |
| SYS-17 | Startup entry detail card, enable/disable, remove with backup | software | partial |
| SYS-18 | Boot time history and 'what slowed the start' | software | partial |
| SYS-19 | Windows Services page -> launchd agents and daemons | software | analog |
| SYS-20 | Service recent problems and 'Changed from the app' with Undo | software | full |
| SYS-21 | Service quick switches (Updates, Search index, SysMain, Telemetry) | software | partial |
| SYS-22 | Windows Update blocking (on/off, pause, stay on this version, restore script) | software | partial |
| SYS-23 | Installed Applications list, filters and summary | software | full |
| SYS-24 | Selected application card: insight, actions, notes | software | full |
| SYS-25 | Uninstall with leftovers clean-up | software | full |
| SYS-26 | Application updates (winget) and Unused detection | software | partial |
| SYS-27 | Process Monitor: live list, tabs, summary cards | software | partial |
| SYS-28 | Process actions: kill, suspend/resume, location, parent, pin | software | full |
| SYS-29 | Process Analyzer window and pinned process widget | software | partial |
| SYS-30 | Optimize dialog: selectable tweaks with saved originals and Revert | diagnostics-tools | analog |
| SYS-31 | Auto-Clean dialog (junk and cache) | diagnostics-tools | full |
| SYS-32 | Clear temporary files preview dialog and 'old system components' clean-up | diagnostics-tools | analog |
| SYS-33 | Tools page: Repair section | diagnostics-tools | analog |
| SYS-34 | Tools page: Clean up & optimize section and Hibernate toggle | diagnostics-tools | partial |
| SYS-35 | Tools page: Before a reinstall or repair | diagnostics-tools | partial |
| SYS-36 | Tools page: Tests & reports | diagnostics-tools | analog |
| SYS-37 | Tools page: History / recent activity log | diagnostics-tools | full |
| SYS-38 | Shutdown timer | diagnostics-tools | full |
| SYS-39 | PowerShell Quick Actions -> Shell quick actions | diagnostics-tools | full |
| SYS-40 | Administrator / permissions banner | diagnostics-tools | analog |

Totals: 173 features: 120 full, 28 analog, 23 partial, 2 not-applicable.

## 6. Privilege model

| Level | Used for | Mechanism |
|---|---|---|
| None (default) | All monitoring, most tools | Public APIs, IOKit, IOReport, HID, SMC read, unprivileged command-line tools |
| Admin user (no prompt) | Reading the unified log and system DiagnosticReports | `log show` requires membership of the admin group; detected with `Permissions.isAdminUser`; standard users get a clear "no permission" state |
| User consent (TCC) | Wi-Fi names (Location), LAN tools (Local Network), login items (Automation), other apps' data (Full Disk Access, App Management), notifications | Requested only when the feature is opened; every feature works in a reduced form when denied; deep links through `SettingsPane` |
| Root, one-off | `pmset`, `launchctl` for system domains, `mdutil`, firewall changes, some clean-ups | `CommandRunner.runAdmin`: `osascript` `do shell script … with administrator privileges`; one script per user action, shown before running; cancel = nothing changes |
| Root, own code | SMC fan writes, raw-device read scan | `PrivilegedHelper`: the app binary re-run as `MacCheckup --helper <module> <args>` through `runAdmin`; dispatches to that module's `helperMain`, no UI, validates arguments, exits |

A persistent privileged daemon (`SMAppService.daemon`) is deliberately not part of this version: it needs a
Developer ID signature to be trustworthy and adds an always-running root component. The one-off model covers
every feature; the cost is one password prompt per privileged action. If a signed distribution is added later,
`CommandRunner.runAdmin` is the single place to swap the transport.

No passwords or secrets are ever placed on a command line or written to the log.

## 7. Data and storage

Data root: `~/Library/Application Support/Mac Checkup` (`AppPaths.dataRoot`). Portable mode: if a folder named
`Mac Checkup Data` exists next to the `.app`, it is used instead. Tests set `MACCHECKUP_DATA_DIR` through
`TestSupport.useTemporaryDataFolder()`.

| Path (under the data root) | Content | Owner |
|---|---|---|
| `settings.json` | `AppSettings` including module values | core |
| `change-journal.json`, `tool-activity.json` | Revertible changes, activity history | core |
| `test-results.json`, `notifications.json` | Test records, in-app notification list | core |
| `Logs/` | App log (daily files, 7 kept), sensor CSV logs | core, shell-settings |
| `Reports/` | Default export folder (user can choose another, including a network path) | system-info and others |
| `Screenshots/`, `Snapshots/` | Window screenshots, sensor snapshots after stress | shell-settings, thermal-stress |
| `SmartHistory/`, `Benchmark/` | SMART samples, benchmark history | storage, benchmark-memory |
| `Languages/` | User-imported language packs | core loads, shell-settings imports |
| `Backups/` | Settings backups, removed launchd plists | shell-settings, software |
| `cache/<machine id>/` | Re-creatable caches, temp files of tests | any module |
| `<module files>.json` | Module-owned state (for example `battery-history.json`, `boot-history.json`, `app-notes.json`) | that module |

All JSON writes are atomic (`AppPaths.writeJSON`); loads are tolerant (unknown keys ignored, damaged file →
defaults + log line, never a crash).

## 8. Localization

SMD Win ships importable JSON language packs and switches language at runtime; Mac Checkup keeps that model
instead of String Catalogs, because String Catalogs need Xcode's build step (SwiftPM command-line builds do not
compile `.xcstrings`) and cannot load user-supplied packs or switch language live.

- Each target ships `Resources/Languages/{en,ro,de,fr}.json`: a flat `key → text` object plus `_meta`.
- `L.s(key, englishFallback, args…)` looks up the current language, then English, then the inline fallback;
  `{0}`, `{1}` placeholders.
- Modules register their bundle in the descriptor (`LanguageStore.shared.register(bundle:)`); user packs in
  `<data>/Languages` override built-in texts.
- Switching language re-renders the whole UI (`.id(language.current)` on the app root).
- `LanguageAudit` (run by a test in every target) fails the build's tests when a key or placeholder is missing
  in any of the four languages.
- Key prefixes: `core.`, `dash.`, `sysinfo.`, `thermal.`, `bench.`, `storage.`, `power.`, `net.`, `soft.`,
  `diag.`, `shell.`.

## 9. Theming and design system

`Theme` is resolved from settings (system/light/dark, accent preset or custom colour, translucency, density,
animations) and injected as `\.theme`. Status colours come only from `Severity` (ok, info, warning, critical,
notTested) through `Palette`, in both appearances; an accent that looks like a status colour is adjusted
(`looksLikeStatusColor`). Modules build pages from core components (`PageHeader`, `SectionCard`, `MetricRow`,
`StatusPill`, `ProblemList`, `StateView`, `Sparkline`, `DialGauge`, `BlockBar`) so all pages look alike and
honour density and "reduce animations". Charts keep stable scales (`ChartScale`) and never animate data points.

## 10. Reports

- Model: `ReportDocument` → `ReportSection` → rows / tables / figures; `plainText` for "Copy all".
- Renderers in core: `HTMLReport` (single self-contained file, light/dark aware, print-friendly) and
  `PDFReport` (Core Graphics/CoreText, pagination, header with optional workshop branding, footer with page
  numbers and app version).
- Each module returns its sections through `descriptor.reportSections`; system-info composes the full report
  (`ModuleRegistry.shared.collectReportSections()`), the Hardware PDF and the diagnostic package (ZIP of the
  modules' `diagnostics` contributions, with optional redaction of personal details).
- Modules also export their own focused reports (stress test PDF, health check HTML/PDF, CSV exports) with
  the same renderers and `ReportExporter` (default file names, destination panel, reveal in Finder).

## 11. Revertible-change journal

`ChangeJournal` (`change-journal.json`) stores one `ChangeRecord` per changed setting:

| Field | Meaning |
|---|---|
| `key` | Stable identity, prefixed with the module id (`power.pmset.ac.displaysleep`) |
| `module`, `kind` | Owner and reverter name (`<module-id>.<name>`) |
| `title`, `detail` | Plain-language description and the exact command or path |
| `original` | Value before Mac Checkup FIRST touched the key; never overwritten by later changes |
| `applied` | Value set now |
| `temporary` | Undo automatically at quit, and at next launch if the app crashed |
| `needsAdmin` | Reverting will ask for the password |

Flow: confirm → read original → `record` → apply → verify → activity entry. Revert: `ChangeJournal.revert(id)`
calls the reverter registered by the owning module for that `kind` (registered in `onLaunch`), removes the
record on success. If a setting is back at its original value the module calls `forget(key:)`. The Tools page
lists all records with Undo; each module also shows Undo next to the changed control. File deletions are not
journaled: they go to the Trash or are previewed as permanent.

## 12. Testing strategy

- `swift test` runs everything; one test target per library.
- Core: logic tests (formatting, settings round-trip and migration, journal, localization audit, ring buffers,
  IOReport interpretation, DVFS parsing, report rendering, helper dispatch) plus a hardware smoke test that
  only prints what the current Mac exposes and never fails on missing sensors.
- Modules: parsers and decision logic are pure functions tested with fixtures embedded in the tests; no test
  needs admin rights, network, a GUI session, a battery or fans; no test changes the system; the data folder
  is redirected to a temp directory.
- Each module keeps `testDescriptorIsWired` and `testLanguageAudit`.
- Manual acceptance per module follows the "Acceptance criteria" of its schema on a real Mac
  (`scripts/build-app.sh --open`).

## 13. Known limitations (stated in the UI where they apply)

- Apple Silicon only; Intel Macs are not supported.
- No per-core voltage, motherboard rails, VCore or PROCHOT flag exist on Apple silicon; throttling is inferred
  from thermal pressure, `pmset -g therm` and frequency behaviour.
- CPU power can be unavailable through IOReport for unprivileged processes on recent macOS; the SMC value is
  used then, and on models without it the row is hidden.
- Detailed SMART attributes for the internal SSD need the NVMe SMART interface or an installed `smartctl`;
  otherwise only the overall status is shown. Internal SSDs have no user-startable self-test.
- Memory is soldered unified memory: no slot/module view; the user-space memory test covers free memory only
  (Apple Diagnostics is the full test).
- Fan control depends on firmware accepting manual mode and needs the admin password per change.
- Turbo Boost, processor min/max state, USB selective suspend, PCIe link power, driver update blocking and
  similar Windows controls have no Mac equivalent; Low Power / High Power Mode is the closest analog.
- The macOS application firewall filters incoming connections only; per-app outgoing blocking is not possible
  without a system extension.
- Per-process GPU use and per-process network totals for other users' processes are limited without root.
- The unified log and system crash reports need an admin user; the log keeps days to weeks, not a year (the
  year heat map is built from the app's own daily counters).
- Wi-Fi network names need Location permission; saved Wi-Fi passwords need the user's keychain approval each time.
- Third-party kernel extensions and system extensions cannot be unloaded or removed by the app (SIP).
- The update check reads `iamandiradu/mac-checkup` releases without signing in, so it works only while that repository is public.
- Ad-hoc signing: Gatekeeper warns on other Macs; "Start at login" and system notifications need the bundled app.

## 14. Status

Integrated on 2026-12-06 (version 0.1.0). All ten modules are implemented and registered in
`Sources/MacCheckup/AllModules.swift`.

- `swift build`: passes with no warnings. `swift test`: 594 tests, 0 failures (11 module and core targets plus
  `IntegrationTests`).
- `IntegrationTests` check that every `PageID` is provided by exactly one module (17 pages), that module, window,
  health-check, toolbar and diagnostic ids are unique, that every feature module contributes health checks,
  report sections and diagnostic-package files, that the helper dispatcher rejects unknown modules, that ro, de
  and fr contain every English key, and that switching language changes the page titles.
- `scripts/build-app.sh` builds `build/Mac Checkup.app` (arm64, ad-hoc signed, 11 resource bundles). The app was
  opened, ran for about 10 s with no errors in its log or crash reports, and quit cleanly.
- Integration fix: `core.close` and `core.stop` were used by the network module but missing from the core packs;
  added in all four languages.

| Module | Tests | Status | Main open points |
|---|---|---|---|
| dashboard-health | 70 | done | Time Machine local snapshots not checked; time-sync needs network |
| system-info | 40 | done | Bluetooth via `system_profiler`; model and macOS support tables need manual updates |
| thermal-stress | 52 | done | Throttle reasons inferred (no per-reason register on Apple silicon) |
| benchmark-memory | 43 | done | Score references are uncalibrated estimates (calibrated on one Mac) |
| storage | 91 | done | ATA SMART and Thunderbolt paths not checked on hardware; raw scan needs admin |
| power | 47 | done | Battery run-down test not in the acceptance pass; pre-install capacity history unavailable |
| network | 51 | done | Per-app traffic sampled; outbound blocking not possible; Wi-Fi names need the bundled, signed app |
| software | 73 | done | SMAppService items of other apps read-only; per-app App Store updates not possible |
| diagnostics-tools | 47 | done | Another volume's unified log not readable; panic parsing tested with synthetic reports only |
| shell-settings | 53 | done | Menu-bar items, floating widget and screenshot not verified at runtime; update check reads `iamandiradu/mac-checkup` |
| core | 21 | frozen | |

### Hardware acceptance pass (passed on 2026-12-06, Mac16,8, M4 Pro, macOS 27.2)

Run each from the bundled app, then Undo where it applies, and check the change journal is empty afterwards:
fan presets and back to automatic; energy mode from Temp & Stress, Benchmark and Power; a short CPU, GPU and
combined stress test; the full benchmark; the Basic and Advanced memory tests; a surface scan with and without
the administrator password; one `pmset` change; Flush DNS and a firewall toggle; one Optimize tweak and one
Auto-Clean; disabling and re-enabling a LaunchAgent; the language picker through all four languages; the HTML
and PDF combined report; the diagnostic package with and without redaction.

Result: every item passed when run by the maintainer on real hardware on 2026-12-06. Fixes found while testing
and included since: dropdown arrows and all accent-coloured elements follow the chosen accent; more space under
page headers; Login Items could not be turned off (doubled quotes in the AppleScript, error -2740).
