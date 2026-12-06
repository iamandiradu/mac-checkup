# Implementation schema: diagnostics-tools

Target `DiagnosticsFeature` (sources `Sources/DiagnosticsFeature/`), tests `DiagnosticsFeatureTests` (`Tests/DiagnosticsFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Crashes page (stability overview, kernel panics with likely cause, crash detail, analysing another macOS volume), Log page (unified log scan, grouping, knowledge base, charts, export), Extensions & Devices page (system/kernel extensions, device problems), Tools page (repair, clean up and optimize with saved originals and Revert, Auto-Clean, before a reinstall, tests and reports, history, shutdown timer, shell quick actions, permissions banner).

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| SYS-01 | Crashes page: stability overview (last 30 days) | full |
| SYS-02 | Blue screen list -> kernel panic list with likely cause | full |
| SYS-03 | Crash detail card and 'More info' analysis window | full |
| SYS-04 | Analyse another Windows installation (offline) for Events and Crashes | partial |
| SYS-05 | Event Viewer: scan with time range, level filter, search | full |
| SYS-06 | Event grouping, 'Hide harmless', headline per row | full |
| SYS-07 | Event knowledge base with plain-language explanations | full |
| SYS-08 | Selected event card (meaning, steps, page link, search, copy, full message) | full |
| SYS-09 | 'Over time' bar chart of problems | full |
| SYS-10 | 'Last year' calendar heat map | partial |
| SYS-11 | Event export, native viewer and Power History shortcuts | full |
| SYS-12 | Drivers page -> 'Extensions & Devices' with problems first | analog |
| SYS-13 | Selected device/driver detail card and actions | analog |
| SYS-14 | Driver update blocking (global, GPU, per device) | not-applicable |
| SYS-15 | Back up all third-party drivers | analog |
| SYS-30 | Optimize dialog: selectable tweaks with saved originals and Revert | analog |
| SYS-31 | Auto-Clean dialog (junk and cache) | full |
| SYS-32 | Clear temporary files preview dialog and 'old system components' clean-up | analog |
| SYS-33 | Tools page: Repair section | analog |
| SYS-34 | Tools page: Clean up & optimize section and Hibernate toggle | partial |
| SYS-35 | Tools page: Before a reinstall or repair | partial |
| SYS-36 | Tools page: Tests & reports | analog |
| SYS-37 | Tools page: History / recent activity log | full |
| SYS-38 | Shutdown timer | full |
| SYS-39 | PowerShell Quick Actions -> Shell quick actions | full |
| SYS-40 | Administrator / permissions banner | analog |

## Entry points (already scaffolded, keep the names)

- `DiagnosticsModule.descriptor` (id `diagnostics-tools`), pages `ToolsPage` (`PageID.tools`), `LogPage`
  (`PageID.log`, the Event Viewer analog), `CrashesPage` (`PageID.crashes`), `ExtensionsPage`
  (`PageID.extensions`, the Drivers analog); window `crash-detail` (value = report file name).
- Localization key prefix: `diag.` (`diag.crash.`, `diag.log.`, `diag.ext.`, `diag.tools.`). Knowledge-base
  texts use `diag.kb.<id>.title|meaning|steps`.

## Files to create (inside `Sources/DiagnosticsFeature/`)

| File | Content |
|---|---|
| `DiagnosticsModule.swift` | Descriptor, health checks, report sections, diagnostics, `onLaunch` (reverters for optimize tweaks, shutdown-timer restore, temp-change restore). |
| `Crashes/ReportScanner.swift` | Lists `/Library/Logs/DiagnosticReports`, `~/Library/Logs/DiagnosticReports` (+ `Retired`), kinds: `.panic`, `.ips` (crash, hang, cpu_resource, diskwrites), `.spin`, `.hang`, `.diag`, shutdown stalls. |
| `Crashes/IPSParser.swift`, `Crashes/PanicParser.swift` | Pure parsers: `.ips` = one JSON header line + JSON body; panic = `panicString` in the body (or legacy text). |
| `Crashes/PanicCauses.swift` | Likely cause from the panic string (watchdog timeout, kernel data abort in a named kext, thermal/SMC, storage/NVMe, memory, sleep/wake failure, third-party extension), with advice and page link. |
| `Crashes/Stability.swift` | 30-day stability overview (score, per-day counts, top crashing apps). |
| `Crashes/CrashesPage.swift`, `Crashes/CrashDetailWindow.swift` | List with likely cause, detail card, "More info" analysis. |
| `Crashes/OtherVolume.swift` | Analyse another macOS installation: pick a mounted volume, read its DiagnosticReports and logarchive (`log show --archive`/`log collect` on that path) read-only. |
| `Log/LogScanner.swift`, `Log/LogParser.swift` | `log show --style ndjson --last <range> --predicate '<level filter>'` streamed and parsed; time range, level filter, search; needs an admin user (not root). |
| `Log/Grouping.swift`, `Log/Harmless.swift` | Group by process+subsystem+message template, "Hide harmless", headline per row. |
| `Log/KnowledgeBase.swift`, `Log/KnowledgeEntries.swift` | Pattern → plain explanation, steps, page link (at least 60 entries covering storage I/O errors, APFS, kernel memory pressure/jetsam, thermal, sleep/wake failures, USB/Thunderbolt, Wi-Fi/Bluetooth, launchd crash loops, sandbox/TCC denials, Time Machine, Spotlight, GPU restarts, panics, power). |
| `Log/LogPage.swift`, `Log/EventCard.swift`, `Log/OverTimeChart.swift`, `Log/YearHeatMap.swift` | Page, selected event card, bar chart over time, calendar heat map (from the module's own daily problem counters `log-daily.json`, since the unified log does not keep a year). |
| `Log/LogExport.swift` | CSV/HTML export, "Open in Console", Power History shortcut (`AppRouter.openWindow("power-history")`). |
| `Extensions/ExtensionCollector.swift`, `Extensions/ExtensionParsers.swift` | `systemextensionsctl list`, `kmutil showloaded --list-only` (third-party filter), `/Library/Extensions`, DriverKit; devices with problems from `system_profiler -json SPUSBDataType SPThunderboltDataType SPBluetoothDataType` and IOKit (unconfigured USB devices, over-current). |
| `Extensions/ExtensionsPage.swift`, `Extensions/ExtensionCard.swift` | Problems first, detail card and actions, back-up list. |
| `Tools/ToolsPage.swift` | Sections: Repair, Clean up & optimize, Before a reinstall or repair, Tests & reports, History, Shutdown timer, Shell quick actions, permissions banner. |
| `Tools/Repair.swift` | Repair actions (see data sources). |
| `Tools/Optimize.swift`, `Tools/OptimizeTweaks.swift` | Selectable tweaks with saved originals and Revert. |
| `Tools/AutoClean.swift`, `Tools/TempPreview.swift` | Junk and cache clean with preview; "old system components" analog. |
| `Tools/BeforeReinstall.swift` | Checklist and exports before erasing or servicing the Mac. |
| `Tools/TestsReports.swift` | Launchers for tests and reports in other modules (router links). |
| `Tools/HistoryCard.swift` | `ActivityLog` + `ChangeJournal` list with Undo. |
| `Tools/ShutdownTimer.swift` | Timer for shut down / restart / sleep. |
| `Tools/ShellActions.swift` | Curated one-click commands with visible command text and output. |
| `Tools/PermissionsBanner.swift` | Administrator / Full Disk Access / Automation status and how to grant. |

## Types and signatures

```swift
struct DiagnosticReportFile: Identifiable, Codable, Equatable { var id: String /* file name */; var url: URL; var kind: ReportKind; var date: Date; var process: String?; var bundleID: String?; var summary: String? }
enum ReportKind: String, Codable { case panic, crash, hang, spin, cpuResource, diskWrites, shutdownStall, other }
enum IPSParser {                                         // pure
    static func parse(_ text: String) -> IPSReport?      // header (bug_type, app_name, timestamp, os_version) + body JSON
    static func kind(bugType: String, fileName: String) -> ReportKind
}
enum PanicParser { static func parse(_ text: String) -> PanicInfo? }      // panicString, panicked task, kexts in backtrace, OS build
struct PanicCause: Equatable { var id: String; var severity: Severity; var title: String; var explanation: String; var advice: [String]; var page: PageID? }
enum PanicCauses { static func likelyCause(_ info: PanicInfo) -> PanicCause }
enum Stability { static func overview(_ reports: [DiagnosticReportFile], days: Int, now: Date) -> StabilityOverview }   // pure: score 0–100, verdict, per-day buckets
struct LogEvent: Identifiable, Codable, Equatable { var id: String; var date: Date; var level: LogLevel; var process: String; var subsystem: String?; var category: String?; var message: String }
enum LogParser { static func event(ndjsonLine: String) -> LogEvent? }
enum Grouping {
    static func template(_ message: String) -> String    // pure: numbers, hex, UUIDs, paths → placeholders
    static func group(_ events: [LogEvent]) -> [EventGroup]
}
struct KnowledgeEntry { var id: String; var match: (LogEvent) -> Bool; var severity: Severity; var harmless: Bool; var page: PageID? }
enum KnowledgeBase { static func explain(_ event: LogEvent) -> KnowledgeEntry?; static let entries: [KnowledgeEntry] }
final class LogScanner: ObservableObject {
    static let shared: LogScanner
    @Published private(set) var state: LoadState<[EventGroup]>
    @Published private(set) var scanned: Int
    func scan(range: LogRange, minimumLevel: LogLevel, search: String?)
    func cancel()
    static func predicate(minimumLevel: LogLevel, search: String?) -> String     // pure, escapes quotes
}
struct Tweak: Identifiable { var id: String; var title: String; var explanation: String; var risk: Severity; var needsAdmin: Bool; var read: () async -> JSONValue; var apply: () async -> Bool; var revert: (JSONValue) async -> Bool }
enum OptimizeTweaks { static let all: [Tweak] }
enum AutoClean {
    static func scan(home: URL) async -> [CleanCategory]
    static func isAllowed(_ url: URL, home: URL) -> Bool                      // pure allow-list guard
    static func clean(_ selection: [CleanCategory]) async -> CleanSummary
}
enum ShutdownTimer { static func schedule(_ action: PowerAction, after: TimeInterval); static func cancel(); static var pending: (action: PowerAction, at: Date)? { get } }
struct ShellAction: Identifiable { var id: String; var title: String; var explanation: String; var executable: String; var arguments: [String]; var needsAdmin: Bool; var changesSystem: Bool }
```

## Data sources (summary; details per feature below)

- Crash reports are plain files; system-wide reports need an admin user to read. The unified log needs an
  admin user (`log show` refuses standard users): detect with `Permissions.isAdminUser`, otherwise show the
  no-permission state and still offer Console.
- `log show` is slow: always pass a time range and a predicate
  (`messageType >= error` style level filters: `--predicate 'messageType == 16 OR messageType == 17'` for
  error/fault), stream with `CommandRunner.stream`, cap at 50 000 events, show progress and allow cancel.
- Extensions: third-party kernel extensions are rare on Apple silicon (Reduced Security needed) — say so when
  none; system extensions (network, endpoint security, DriverKit) are the usual case. Actions: reveal, open
  the owner app, uninstall guidance (remove the app; `systemextensionsctl uninstall` needs SIP off → not
  offered), "Search online". Driver update blocking has no Mac equivalent (drivers ship with macOS): show the
  one-sentence "not applicable" note. "Back up all third-party drivers" → export a list (JSON/HTML) of
  third-party extensions with versions, team ids and owning apps, plus the kext bundles from
  `/Library/Extensions` copied to a chosen folder when present.
- Repair section (the `sfc`/`DISM`/`chkdsk` analog), each with visible command and live output:
  First Aid verify of the boot volume (`diskutil verifyVolume /`), rebuild Spotlight index
  (`mdutil -E /`, admin), rebuild Launch Services database (`lsregister -kill -r -domain local -domain system
  -domain user`), flush DNS cache, restart Finder/Dock/SystemUIServer (`killall`), reset the font cache
  (`atsutil databases -remove`), clear the quarantine/"damaged app" flag for a chosen app (`xattr -dr
  com.apple.quarantine <app>` after a strong warning), re-run periodic maintenance where the tool exists
  (`periodic daily weekly monthly`, admin; hide when absent), verify system volume seal status
  (`diskutil apfs list` sealed flag / `csrutil authenticated-root status`), "Reinstall macOS" and "Apple
  Diagnostics" as instructions (cannot be started from the app).
- Optimize tweaks (each stores its original in the journal, kind `diagnostics-tools.tweak`): reduce motion,
  reduce transparency, Dock animation speed / auto-hide delay, disable window opening animations
  (`defaults write -g NSAutomaticWindowAnimationsEnabled`), faster Mission Control animation, show file
  extensions, disable `.DS_Store` on network/USB volumes, save panels expanded, screenshot location. Only settings that
  are `defaults` keys or `pmset` values with a clean inverse are allowed. After
  applying, restart only the affected agent (Dock, Finder) after asking. The Hibernate toggle maps to
  `pmset hibernatemode` (0/3/25) with an explanation and journal.
- Auto-Clean categories (allow-list only): user caches (`~/Library/Caches/*` except in-use/critical ones),
  user logs, Trash, Xcode DerivedData/Archives/old simulators (`xcrun simctl delete unavailable`), browser
  caches (not history/cookies/passwords), Homebrew cache (`brew cleanup -n` preview), old iOS device backups
  (listed, off by default), `/Library/Caches` and `/private/var/log` old rotated logs (admin, off by
  default), old macOS installers (`/Applications/Install macOS*.app`), local Time Machine snapshots
  (`tmutil listlocalsnapshots /`, admin, off by default) as the "old system components" analog.
- Before a reinstall: Time Machine status and "Back up now" (`tmutil startbackup`), export lists (apps,
  licenses reminder, Wi-Fi names, printers `lpstat -p`, fonts, Homebrew bundle `brew bundle dump` when brew
  exists, Mac App Store apps), sign-out checklist (Find My, iCloud, iMessage, deauthorize Music), "Erase All
  Content and Settings" link (`SettingsPane`), Recovery key combinations for Apple silicon.
- Shutdown timer: schedule in-app (timer survives navigation, persisted so a relaunch restores it); execute
  with `osascript -e 'tell application "System Events" to shut down|restart|sleep'` after a 60-second
  cancellable countdown notification; no admin.
- Shell quick actions (the PowerShell analog): curated list (show hidden files toggle, purge inactive memory
  hint, list listening ports, list largest folders, uptime, software update list, kernel version, open
  Terminal here…). Read-only ones run directly; changing ones confirm and journal where a clean inverse exists.

## UI screens and states

- Crashes: stability overview (verdict, score, 30-day strip, top offenders), kernel panic list with likely
  cause, app crashes/hangs list, detail card, "More info" window (decoded report, backtrace summary, loaded
  third-party extensions, advice, Copy, Open in Console, Reveal).
- Log: toolbar (range, level, search, Scan/Stop), grouped list with headline and count, "Hide harmless",
  selected event card (meaning, steps, page link, Search online, Copy, full message), Over time chart,
  Last-year heat map, export.
- Extensions & Devices: problems first, groups (System extensions, Kernel extensions, Device problems),
  detail card with actions.
- Tools: cards per section; every action shows what it does, its command, live output, result, and an Undo
  where it applies; History card.
- States: not an admin user (log/system reports), Full Disk Access missing (some reports and caches), nothing
  found (good news wording), scan running/cancelled, admin prompt cancelled.

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Repair actions | Each explains effect and duration; destructive-looking ones (quarantine removal, font cache, Launch Services) have explicit wording | Mostly self-healing caches: stated as not needing revert; logged |
| Optimize tweaks | Checklist with per-tweak explanation and risk; summary before apply | Journal per tweak; "Revert all" and per-item Undo |
| Auto-Clean | Preview with sizes per category and item; admin categories off by default | Trash where possible; permanent deletes stated |
| Hibernate mode, Spotlight rebuild | Yes (admin) | Journal for pmset; rebuild is not revertible (stated) |
| Shutdown timer | Yes + countdown | Cancel any time |
| Shell actions | Changing ones confirm | Journal when an inverse exists |

## Module contributions

- Health checks (group `system`): "Kernel panics in the last 30 days", "App crashes/hangs (stability)",
  "Third-party kernel extensions", "Temporary changes still active" (journal records flagged temporary).
- Badge on the crashes page when a new panic report appears since the last visit.
- Report sections: stability overview, last panics with cause, third-party extensions, changes made by the
  app (journal). Diagnostics: copies of the last 10 panic/crash reports (needsAdmin false; redact user
  paths), `extensions.json`, `change-journal.json`, `tool-activity.json`, optional `log show --last 1h`
  errors (`needsAdmin: false`, skipped for standard users).

## Unit tests

`IPSParser` and `PanicParser` with fixtures (Apple-silicon panic with watchdog, kext data abort, legacy text
panic, app crash `.ips`, hang), `PanicCauses` table, `Stability.overview` buckets and score, `LogParser`
ndjson fixtures (including lines that are not JSON), `Grouping.template`, `KnowledgeBase` (every entry has
texts in all four languages; sample events match the intended entry), `LogScanner.predicate` escaping,
parsers for `systemextensionsctl list` and `kmutil showloaded`, `AutoClean.isAllowed` (rejects anything
outside the allow-list, symlink escapes, home root, Documents/Desktop), tweak round-trip with an in-memory
defaults fake (apply → revert restores the original, including "key did not exist"), shutdown timer
scheduling maths, shell action catalogue sanity (absolute executable paths, no shell metacharacters), heat
map bucketing, CSV export.

## Acceptance criteria

- A kernel panic is shown with a likely cause in plain language and a next step.
- The log scan is cancellable, bounded, and explains the most common error groups.
- Every optimize tweak and setting change can be reverted to the exact original; Auto-Clean never deletes
  outside the allow-list and always previews.
- Features with no Mac equivalent show the short explanation instead of a control.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### SYS-01 Crashes page: stability overview (last 30 days)

Feasibility: **full**

**SMD Win behaviour**

Page 'BSOD / Crash' (views/MainWindow.Crashes.cs, Services/StabilityService.cs, views/StabilityChart.cs). Reads System/Application event logs for 30 days (max 500 per query): blue screens (WER 1001), unexpected shutdowns (Kernel-Power 41, with stop code if the bugcheck param is non-zero, else 'Power loss, freeze or forced power-off'), hardware errors (WHEA 17/18/19/47 -> fatal vs corrected, area RAM / CPU-cache / PCIe), app crashes (Application Error 1000, with faulting module), app hangs (1002). UI: day chart with hover, coloured counter chips (BSOD and shutdown chips always shown, even at 0; others only if >0), a verdict pill (red if any BSOD or fatal hardware error; orange if unexpected shutdowns or more than 5 app crashes/hangs; green 'stable'), 'Other problems' list (newest 6, not blue screens: dot, title, type + detail, date), and a line 'Apps that crash or freeze most often: X (n x)' top 3. Runs in parallel with the dump list; skipped when analysing an offline Windows.

**macOS mapping**

Same card set built from macOS sources: kernel panics, unexpected shutdowns/restarts, app crashes, app hangs/spins, and 'hardware/system' events (GPU restarts, watchdog timeouts, Jetsam low-memory kills, sleep/wake failures). Same verdict rules (panic or fatal hardware -> red; unexpected shutdowns or >5 app crashes/hangs -> orange; else green), same always-visible chips for Panics and Unexpected shutdowns, same 'Other problems' newest-6 list and top-3 crashing apps line. Persist a small daily summary in the app's data folder so history survives report rotation.

**APIs and commands**

Enumerate /Library/Logs/DiagnosticReports and ~/Library/Logs/DiagnosticReports (plus their Retired/ subfolders) with FileManager; classify by extension and by the first-line JSON header of .ips files (app_name, timestamp, bug_type, os_version, incident_id): *.panic / panic-full-* = kernel panic; *.ips = app crash (ExcUserFault_* = non-fatal fault); *.hang / *.spin = hang; *.diag = cpu_resource / wakeups / disk-writes resource reports (minor); JetsamEvent-*.ips = low memory kill; gpuEvent/GPU restart reports; 'Sleep Wake Failure' reports. Unexpected shutdown: /usr/bin/log show --predicate 'eventMessage CONTAINS "Previous shutdown cause"' (code < 0 = abnormal) and pmset -g log; boot list from sysctl kern.boottime plus stored history. Verified on this Mac (macOS 27.2): both DiagnosticReports folders are readable unprivileged by an admin user and contain .ips/.diag/JetsamEvent files.

**Privileges**

none for an admin user (DiagnosticReports and /usr/bin/log show are readable by admin-group users). A standard (non-admin) user only sees ~/Library/Logs/DiagnosticReports: degrade with a note 'system-wide reports need an administrator account'.

**Notes**

bug_type numeric values vary by macOS version; classify primarily by filename/extension and header app_name, treat bug_type as a hint. Whether the 'Previous shutdown cause' kernel line is emitted on every Apple Silicon model must be checked at implementation time; fall back to 'a boot happened without a preceding clean shutdown entry in pmset -g log'. Must call /usr/bin/log by absolute path ('log' is a zsh builtin - bit me during verification).

### SYS-02 Blue screen list -> kernel panic list with likely cause

Feasibility: **full**

**SMD Win behaviour**

Services/CrashService.cs reads minidumps from the folder named in the CrashControl registry key (default %SystemRoot%\Minidump) and MEMORY.DMP; Services/KernelDumpParser.cs + MiniDumpParser.cs natively parse the dump (stop code + name, 4 parameters, crash time validated to 2001..tomorrow else file time, suspected driver, driver list, DriverKind Video/Network/Storage/Usb/Audio/Kernel by file name); falls back to event 1001 text when a dump cannot be parsed. Services/BsodAdvisor.cs maps stop code + culprit kind to: Area, one-line Summary, 3 Steps, and a page to open (rules in order: manual crash, graphics, hardware/WHEA, RAM, disk, network, USB, sleep/power transition, BIOS/ACPI, system files, driver-or-memory, generic driver, unknown). Grid columns: date, stop code, likely cause, what it means, file. Subtitle 'N found in <folder> - click one to see what happened'; first row auto-selected; sidebar badge with the count. Empty state (views/MainWindow.Crashes.cs UpdateCrashEmptyState): the card collapses to one full-width row; text differs between 'no blue screens' and 'Windows recorded N blue screens but did not keep the file'. Pattern line (UpdateCrashPattern) when >=2 crashes: 'X appears in n of m - most likely cause' / 'n of m point to <area>' / 'm with different causes - often RAM, power or overheating'. Buttons: Reload, Open minidump folder.

**macOS mapping**

'Kernel panics' card listing every .panic report, parsed natively, with a PanicAdvisor that returns Area / Summary / 3 Steps / page link. Columns: date, panic type (short), likely cause, what it means, file. Same auto-select, sidebar badge, pattern line across panics (same kext / same area in most of them), and the same two empty states ('No kernel panics' vs 'macOS restarted unexpectedly N times but left no panic report'). Advisor rule groups for Apple Silicon: third-party kext in backtrace (name it; advise update/remove vendor software); watchdog timeout ('userspace watchdog timeout: no successful checkins from <daemon>' -> software/daemon hang, WindowServer -> graphics/display/external monitor); 'Sleep transition timed out' / 'Wake transition timed out' -> sleep/power, peripherals; 'AppleNVMe'/'nvme'/'NAND'/'apfs' -> storage (open Storage); 'SEP Panic' / 'AppleSEPManager' -> Secure Enclave firmware (update/restore firmware, service); 'DCP PANIC' / 'AGX' / 'IOGPU' -> display/graphics; 'AppleT8xxx'/'macOS panic detected by ... SMC' / 'thermal' / 'CATERR'-like 'async abort'/'SError' -> hardware (run Temp & Stress, Apple Diagnostics); 'Data Abort'/'Kernel data abort' with no third-party kext -> kernel/driver or memory; 'Unsupported ... /initproc exited' -> system files (reinstall macOS guidance); Thunderbolt/USB-C ('AppleThunderbolt', 'IOUSBHost', 'AppleTCON','ATC') -> peripherals/dock (unplug test); panic triggered on purpose (NMI / 'DebugNow' / 'user requested') -> not a failure; else Unknown with generic steps.

**APIs and commands**

FileManager over /Library/Logs/DiagnosticReports{,/Retired}/*.panic; file is an .ips: line 1 = JSON header, remainder = JSON whose 'panicString' holds the text. Regex-parse panicString: 'panic(cpu N caller 0x...): <reason>', 'Panicked task ...: <process>', 'Kernel Extensions in backtrace:' block (bundle ids + versions; non com.apple.* = culprit), 'last started kext', 'OS version', 'Kernel version', 'iBoot version', 'Total cpu_usage', 'secure boot?'. Also read loaded third-party kext list. NSWorkspace.activateFileViewerSelecting to reveal the folder.

**Privileges**

none (admin-group read access). Standard users: card shows 'needs an administrator account to read system panic reports'.

**Notes**

Panic text formats change between macOS releases; keep the parser tolerant (raw text always shown under Technical details). No panic file existed on this Mac to validate against - implementers should build fixtures from known Apple Silicon panic samples. Keep the 'guidance, not a certain diagnosis' wording.

### SYS-03 Crash detail card and 'More info' analysis window

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.CrashDetail.cs: right-hand 'What happened' card for the selected crash - meaning, 'What to try' steps (from BsodAdvisor), technical rows (stop code, parameters, file) with wrapping text, a button that navigates to the related SMD Win page ('Open Storage', 'Open RAM Memory', ...), and 'Search online'. Double-click or 'More Info' (ShowCrashMoreInfo in MainWindow.Crashes.cs) opens a 760x680 window: large stop code with friendly name and explanation, what it means + what to do, a 'suspected driver' card coloured by category, the list of drivers found in the dump (or module list for user-mode dumps), read-only selectable monospace rows, bottom buttons 'Copy report' (BuildCrashReport plain text) and WinDbg: open the dump in WinDbg if installed, else offer to install it via winget (CrashService.FindWinDbg / InstallWinDbgAsync / OpenWithWinDbg -z), with a manual-install message when winget is missing.

**macOS mapping**

Same detail card (meaning, What to try, technical rows: panic reason line, panicked task, kexts in backtrace, macOS build, file) with 'Open <page>' navigation and 'Search online' (query = cleaned panic reason + macOS version). 'More info' window: large panic headline + explanation, steps, 'suspected extension' card (third-party kext/dext with vendor, version, owning app if resolvable), list of kexts in backtrace and loaded third-party kexts, full raw panic text (selectable, monospaced), buttons 'Copy report' and 'Open in Console' (replaces WinDbg). For app crashes selected from 'Other problems': show exception type/codes, crashed thread top frames, termination reason from the .ips JSON.

**APIs and commands**

JSONSerialization on .ips body (keys: exception{type,signal,codes}, termination{indicator,namespace}, faultingThread, threads[].frames[], usedImages[]); NSPasteboard for Copy; NSWorkspace.shared.open([reportURL], withApplicationAt: /System/Applications/Utilities/Console.app) ; NSWorkspace.open(URL) for web search (search engine from Settings).

**Privileges**

none

**Notes**

No WinDbg equivalent is needed (no install-debugger flow); Console.app is always present. Symbolication of kernel frames is not attempted.

### SYS-04 Analyse another Windows installation (offline) for Events and Crashes

Feasibility: **partial**

**SMD Win behaviour**

Services/AnalyzedWindows.cs, views/MainWindow.OfflineWindows.cs, views/OfflineWindowsDialog.cs: a header button on both Event Viewer and BSOD pages shows which Windows is being read ('This PC' or 'Windows 11 - D:'); a dialog lists Windows installations found on other drives (version, drive label, last used date) with a 90-day summary of that system's log (starts, clean stops, unexpected stops, blue screens, disk errors, WHEA). Logs are read directly from <drive>\Windows\System32\winevt\Logs\*.evtx and dumps from <drive>\Windows\Minidump. When SMD Win itself runs from WinPE and exactly one Windows is found, it is selected automatically. Stability history is skipped for an offline system.

**macOS mapping**

'This Mac / Other Mac...' source selector on both pages. Sources accepted: (1) another mounted macOS volume or Time Machine/clone backup (reads <vol>/Library/Logs/DiagnosticReports and <vol>/Users/*/Library/Logs/DiagnosticReports, and builds a temporary .logarchive from <vol>/private/var/db/diagnostics + <vol>/private/var/db/uuidtext); (2) a .logarchive produced by 'log collect'; (3) an unpacked sysdiagnose folder (contains system_logs.logarchive and crashes_and_spins/). Dialog lists detected macOS volumes under /Volumes with version (SystemVersion.plist) and last-used date plus a short summary (panics, unexpected shutdowns, app crashes). No auto-select equivalent to WinPE.

**APIs and commands**

FileManager.mountedVolumeURLs; read <vol>/System/Library/CoreServices/SystemVersion.plist; /usr/bin/log show --archive <path.logarchive> --style ndjson --predicate ...; NSOpenPanel for picking a .logarchive or sysdiagnose folder; DiagnosticReports parsing as above.

**Privileges**

none for user-supplied archives. Reading another volume's /private/var/db/diagnostics usually needs root or Full Disk Access; degrade to DiagnosticReports-only with an explanation.

**Notes**

On Apple Silicon another Mac's internal Data volume is hardware-bound and encrypted; Target Disk Mode is replaced by 'Share Disk' (SMB), so the realistic inputs are backups, external boot volumes, .logarchive files and sysdiagnose folders. Running from a rescue stick (WinPE analog) does not exist on Apple Silicon - omit that branch.

### SYS-05 Event Viewer: scan with time range, level filter, search

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Events.cs + Services/EventLogService.cs. Toolbar: time range buttons 1h / 6h / 24h / 7d / 30d (default range also comes from Settings 'Event days back', 7 days, and the highlighted button follows the range actually scanned with tolerance), level buttons All / Critical / Error / Warning / 'Err+Warn' (default Errors & Warnings; explicit level list so level 0 LogAlways is not matched), free-text search over message, source and ID (applied in C#, never interpolated into the XPath query - injection prevention), Scan button, previous scan cancelled when a new one starts. ScanAsync counts ALL events in the range (cap per log) for the chart and xN counts but fetches the full message text only for the newest events and one representative per older group, within budgets (10 s scan, 5 s describing); flags 'more events than the counting limit' and 'time ran out'; an inaccessible log appears as a row with the reason. Grid columns: When, Level, What happened (headline), Source, EventID, Log. Empty state 'Press Scan to load the event log'. Sidebar/table subtitle 'Newest first'.

**macOS mapping**

'System Log' page over the unified log. Same range buttons and Settings default; level buttons mapped to unified-log types: Critical = Fault, Error = Error, 'Err+Fault' default, All = also Default/Info (no Warning level exists in the unified log - replace the Warning button with 'Notices' = Default-level messages that match a knowledge-base 'watch' pattern). Free-text search applied in memory after fetch (never spliced into the predicate). Streaming scan with cancellation, total-count pass for chart/groups and a capped detailed list, 'time ran out' / 'too many events' flags, and a row explaining when log access is denied. Columns: When, Level, What happened, Process/Subsystem, Category, (no numeric ID - show a short stable hash of the format string as 'ID').

**APIs and commands**

Process running /usr/bin/log show --style ndjson --start '<ISO>' --end '<ISO>' --predicate 'messageType == 16 OR messageType == 17' (16 = error, 17 = fault), parsed line by line (JSONDecoder per line; fields: timestamp, messageType, processImagePath, subsystem, category, formatString, eventMessage, senderImagePath, bootUUID). /usr/bin/log stats --overview for the archive start date. Alternative in-process API: OSLogStore(scope: .system) + OSLogEnumerator with NSPredicate (needs admin user; test under ad-hoc signing before relying on it).

**Privileges**

none for admin-group users (verified: /usr/bin/log show works without sudo here, ~1.2 s for a 3-minute window). Standard users get 'log: Must be admin to run show command' - show an explanation and offer a one-off admin run via osascript.

**Notes**

The unified log is far noisier than the Windows event log (hundreds of thousands of error lines per day) and typically keeps only ~2-4 weeks (this Mac: 30 days, 1.4 GB). Budgets must be stricter: fetch in time slices newest-first, stop at the cap, aggregate counts by (process, subsystem, formatString) while streaming rather than keeping all rows. 30d scans should use a restricted predicate (faults + knowledge-base-matched processes) to stay within the time budget.

### SYS-06 Event grouping, 'Hide harmless', headline per row

Feasibility: **full**

**SMD Win behaviour**

MainWindow.Events.cs ShowEvents + Services/EventTimeline.cs: checkbox 'Group repeats' (on by default) collapses identical events (same log, source, ID, level) into one row with 'xN', showing the newest occurrence, with first/last seen; without grouping only the newest events are listed but all are counted. Checkbox 'Hide harmless' (on by default) hides events the knowledge base marks as routine Windows noise. Row headline (EventText.Headline): KB title if known, else the first sentence of the Windows message (max 140 chars, sentence-end heuristic), else 'source + ID'. First row auto-selected so the right panel is never empty.

**macOS mapping**

Identical: group key = (process name, subsystem, category, formatString, level) - the unified log's formatString is the natural equivalent of an Event ID. 'Group repeats' and 'Hide harmless' default on; hiding is essential on macOS because most error-level lines are routine (sandbox denials, tccd, cfprefsd, CoreAnalytics, etc.). Headline = KB title, else first sentence of eventMessage, else 'process + subsystem'.

**APIs and commands**

Pure Swift aggregation (Dictionary keyed by a struct), no extra system API; formatString comes from the ndjson output.

**Privileges**

none

**Notes**

Messages with <private> redaction are common; the headline should not show a wall of '<private>' - prefer KB titles and collapse redactions.

### SYS-07 Event knowledge base with plain-language explanations

Feasibility: **full**

**SMD Win behaviour**

Services/EventKnowledge.cs loads Data/EventDB/events.json (~200 entries; sources documented in Data/EventDB/SOURCES.md): provider + aliases, event ID, log, severity (routine | watch | serious), title, meaning, steps[], page (which SMD Win page to open). Romanian texts come from events.ro.json (title/meaning/steps only). Lookup by ID + exact provider name, then short name (prefix 'Microsoft-Windows-' stripped). Older fallback rules in Services/EventExplainer.cs (source fragment + ID -> text + weight: shutdowns/boot, hardware, services, applications, known noise, network/time/update/security). Applied in views/MainWindow.EventsKb.cs ApplyEventKnowledge.

**macOS mapping**

New macOS knowledge base (bundled JSON, EN/RO/DE/FR) keyed by process and/or subsystem plus a message pattern (substring or regex on formatString/eventMessage), same fields: severity routine|watch|serious, title, meaning, steps, page. Seed set (target ~150-200 entries): kernel disk I/O errors ('disk0s2: I/O error', AppleNVMe/nvme aborts, apfs corruption/'nx_'... warnings) -> serious, Storage; 'Previous shutdown cause' negative codes -> watch/serious, Power; memorystatus/Jetsam kills -> watch, RAM; thermal pressure / 'cpu thermal level' -> watch, Temp & Stress; WindowServer watchdog / GPU restart (IOGPU/AGX) -> serious, Crashes; launchd 'exited with abnormal code' / 'Service only ran for N seconds. Pushing respawn out' -> watch, Background services; powerd sleep/wake failure, DarkWake storms -> watch, Power; Wi-Fi deauth/roam failures (airportd, wifid) -> watch, Network; mDNSResponder/DNS failures -> watch, Network; bluetoothd disconnect loops; USB enumeration failures/over-current (IOUSBHost) -> watch, Extensions & devices; Thunderbolt link errors; backupd (Time Machine) failures; mds/mdworker index corruption; syspolicyd Gatekeeper blocks and XProtect detections -> serious; softwareupdated failures; plus a large 'routine' list (sandboxd denials, tccd, cfprefsd 'Couldn't open', CoreAnalytics, runningboardd assertions, trustd OCSP noise, etc.).

**APIs and commands**

Bundled JSON resources via Bundle.module (SwiftPM resources); NSRegularExpression / String.contains matching; one file per language with fallback to English.

**Privileges**

none

**Notes**

This is primarily a content-authoring task, not an API problem; it is the largest piece of new intellectual work in this area and should be owned by one agent with a documented SOURCES.md like the original. Windows only localises the KB into Romanian; the Mac spec requires all four languages.

### SYS-08 Selected event card (meaning, steps, page link, search, copy, full message)

Feasibility: **full**

**SMD Win behaviour**

MainWindow.EventsKb.cs ShowEventDetail: title = headline; line 'source - event ID - log'; 'N times - first ... - last ...' for groups; status dot coloured by KB severity (serious/watch/routine) else by level; 'What it means' (KB explanation, plus 'This is a routine Windows message - usually nothing to do' for harmless ones; for unknown events an honest text that it is not in the database yet and that the full message comes from Windows); numbered 'What to do' steps when present; button 'Open <page>' (Crash, Storage, RAM, Temp & Stress, Power, Drivers, Network, Services, Startup, Apps); 'Search online' ('<source> event <id>'); 'Copy' (time, level, source, ID, KB title + explanation, full message) with a toast; 'Full message' box.

**macOS mapping**

Same card: headline; 'process - subsystem/category'; counts with first/last; severity dot; meaning (with the routine note or the honest 'not in the Mac Checkup database yet' text); numbered steps; 'Open <page>' to the mapped Mac Checkup page; 'Search online' (process name + cleaned message, without <private> tokens or user paths); 'Copy'; full message box plus an expandable 'Technical' section (sender image, PID, thread, boot UUID, activity ID).

**APIs and commands**

SwiftUI view state only; NSPasteboard; NSWorkspace.open for search.

**Privileges**

none

**Notes**

Strip usernames/home paths from the online-search query to honour the privacy principle (the search opens the browser; the app sends nothing itself).

### SYS-09 'Over time' bar chart of problems

Feasibility: **full**

**SMD Win behaviour**

Services/EventTimeline.cs + MainWindow.EventsKb.cs: bars aligned to the calendar - 10-minute bars up to 2 h, hourly up to 2 days, else daily; max bar count (newest kept); red = critical + errors, orange = warnings; label under each bar ('Mo 28', '14:00') in the interface language with thinning so labels never overlap, counted back from the newest bar so 'now' is always labelled; on the hourly chart the midnight bar carries the day name; current bar highlighted; legend 'critical / error' and 'warning'.

**macOS mapping**

Identical chart logic ported 1:1 (pure calculation): red = faults + KB-serious errors, orange = other errors / watch notices. Weekday abbreviations for EN/RO/DE/FR.

**APIs and commands**

Swift Charts (BarMark) or a Canvas view; Calendar/DateFormatter with the app's selected locale.

**Privileges**

none

**Notes**

Because raw error volume is huge, the bar height should count grouped problems (or KB-weighted events) rather than raw lines, otherwise every bar saturates.

### SYS-10 'Last year' calendar heat map

Feasibility: **partial**

**SMD Win behaviour**

views/MainWindow.EventsCalendar.cs + Services/EventCalendar.cs: segmented switch between the bar chart and a GitHub-style year calendar (weeks as columns, Mon..Sun rows, month names above). Day colour: red = a blue screen that day (BugCheck 1001 or a dump file dated that day, even if the log was cleared), orange = serious errors, light orange = small problems, neutral = nothing notable, faint = days the log no longer holds. Reads only time/level/source/ID for a year within a 15 s budget, cached 10 minutes. Clicking a day loads that day in the table. The level buttons narrow the map to one level. Footer: legend, 'First serious error in the last year: <date>', 'Blue screens: n (last: date)', 'Days with serious errors in the last 30 days: n', 'The Windows log goes back only to <date>', 'Not every event could be read (very large log)'. Tooltips per day.

**macOS mapping**

Same calendar. Red = kernel panic that day; orange = serious (unexpected shutdown, KB-serious log events, fatal hardware reports); light orange = small problems (app crashes/hangs, watch events); faint = no data. Because the unified log holds only weeks, the year view is fed by three sources: DiagnosticReports file dates (months of history incl. Retired/), pmset -g log, and Mac Checkup's own persisted per-day summary (written after every scan). Footer shows the same statistics plus 'The macOS log goes back only to <date>' taken from log stats. Click a day -> loads that day in the table (if still inside log retention; otherwise lists that day's reports).

**APIs and commands**

FileManager attributes (creation dates of reports); /usr/bin/log stats --overview (start date); /usr/bin/pmset -g log; JSON history file under ~/Library/Application Support/Mac Checkup/; SwiftUI Grid/Canvas for the map.

**Privileges**

none

**Notes**

Partial only because log-event granularity beyond retention is unavailable on first run; crash/panic days are still covered for as long as reports exist.

### SYS-11 Event export, native viewer and Power History shortcuts

Feasibility: **full**

**SMD Win behaviour**

MainWindow.Events.cs ExportEvents_Click: 'Export CSV' writes the filtered events - all occurrences, not only grouped rows. Header buttons: 'Windows Event Viewer' (opens eventvwr.msc), 'Power History' (opens the boot/shutdown/crash/sleep/resume timeline window, views/PowerHistoryWindow*.cs, with views/EventDetailWindow.cs showing one event plus earlier occurrences of the same type). A perfmon overlay is initialised on Scan (MainWindow.PerfmonOverlay.cs).

**macOS mapping**

'Export CSV' (all occurrences in range, UTF-8 with BOM for Excel) via NSSavePanel; 'Open Console' button; 'Power History' button opening the sleep/wake/boot timeline (owned by the Power area) with the same event-detail popup listing earlier occurrences of the same kind.

**APIs and commands**

NSSavePanel + FileHandle streaming CSV writer; NSWorkspace.open(Console.app URL); pmset -g log parsing for the timeline (Power area).

**Privileges**

none

**Notes**

The perfmon overlay has no direct counterpart; optional: overlay CPU/memory-pressure history from the app's own sensor log on the chart.

### SYS-12 Drivers page -> 'Extensions & Devices' with problems first

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.Drivers.cs, MainWindow.DriversAttention.cs, Services/DriverService.cs. WMI device list (Win32_PnPEntity + Win32_PnPSignedDriver: name, class, manufacturer, hardware ID, error code, driver date/version, signed) cached 3-5 min in memory and on disk per machine, warmed in the background at start. 'Needs attention' card at the top from the whole list (not the current filter): devices without a driver, with an error code ('status - code N'), with an unsigned driver ('works, but Windows can't verify who made it'); caption 'All good - All N devices have a working, signed driver' when empty; 2 columns when >4 rows; collapsed to 6 with 'Show all (N)'; button 'Search all N online' opens one search per broken device. Basic view: devices grouped into simplified categories (Graphics, Audio, Network, Bluetooth, USB & input, Storage, System, Printers & imaging, Other) as collapsible cards with icon, counts and an 'N issues' chip; red only on the problem row. Filters: All / Problems / Not installed / Old (>2 years) / Unsigned / Important (graphics, audio, network, bluetooth); live text search (name, vendor, hardware ID, class); counter 'N devices - n with issues - n unsigned'. Age chip is neutral ('<1y', 'Ny', dash when no date) - an old working driver is explicitly not a problem. Advanced view: table of all installed .sys drivers (Device, Provider, Version, Date, Signed) and 'Unsigned' loader with 'No unsigned drivers found' toast (a WMI timeout is not counted as an unsigned driver). Buttons: Scan (invalidate cache), Device Manager.

**macOS mapping**

Page 'Extensions & Devices'. On Apple Silicon all hardware drivers ship inside macOS, so the page lists (a) third-party System Extensions (DriverKit dexts, Network Extensions, Endpoint Security), (b) legacy third-party kernel extensions, and (c) connected/internal devices with the driver that matched them. 'Needs attention' card: system extensions waiting for user approval or in a failed/terminated state; legacy kexts present but not loaded (blocked - Apple Silicon needs Reduced Security + approval), Intel-only kexts (no arm64e slice - can never load), unsigned / not notarized / revoked extensions; orphaned extensions whose owning app is gone; devices on USB/Thunderbolt with no matched driver or enumeration errors. 'All good' text when empty; same collapse-at-6 and 2-column behaviour; 'Search all online'. Basic view: devices grouped by the same categories from the IORegistry with the matched driver bundle and version (Apple built-in drivers show 'Part of macOS <version>' instead of an age chip). Filters: All / Problems / Third-party / Not loaded / Unsigned / Important. Advanced view: table of all loaded kexts and dexts (Name/bundle id, Vendor/team, Version, Type, Signed). Buttons: Scan, 'System Information', 'Login Items & Extensions settings'.

**APIs and commands**

/usr/bin/systemextensionsctl list (verified working unprivileged; parse 'enabled active teamID bundleID (version) name [state]' rows, states e.g. [activated enabled], [activated waiting for user], [terminated waiting to uninstall on reboot]); /usr/bin/kmutil showloaded --list-only (filter non com.apple.*), kmutil inspect; scan /Library/Extensions, /Library/StagedExtensions, /Library/SystemExtensions (Info.plist: CFBundleIdentifier, CFBundleVersion); architecture check via lipo -archs or Mach-O header parse; Security.framework SecStaticCodeCreateWithPath + SecStaticCodeCheckValidity + SecCodeCopySigningInformation (team id, authority), notarization via SecAssessment / spctl -a -t install; IOKit registry walk (IOServiceGetMatchingServices, IORegistryEntryCreateCFProperties: 'IOClass', 'CFBundleIdentifier', 'IOProviderClass', USB 'idVendor'/'idProduct'/'USB Product Name') or system_profiler -json SPUSBDataType SPThunderboltDataType SPBluetoothDataType SPAudioDataType SPDisplaysDataType SPNVMeDataType SPCameraDataType; csrutil status for context.

**Privileges**

none for listing. bputil -d (exact boot security policy) needs root - not required; infer from kext load state.

**Notes**

Windows concepts with no meaning here: 'driver not installed', error codes (CM_PROB), per-device driver dates. Keep the principle 'old but working is fine'. On a clean Apple Silicon Mac the page will usually say 'All good' - that is the correct result, so make the empty state informative (what was checked).

### SYS-13 Selected device/driver detail card and actions

Feasibility: **analog**

**SMD Win behaviour**

MainWindow.Drivers.cs ShowDriverDetailCard: animated right-hand card with name, provider, version, driver date + age badge, status, 'Digitally signed', Device/Hardware ID with Copy, status LED + banner in the state colour ('Driver OK', 'Driver OK - from 2015. Older hardware often has no newer driver, and that's fine', 'Driver not digitally signed', 'Issue: ...'), 'Energy' block with a rough estimated power per category (GPU TDP from the hardware database, ranges for audio/network/bluetooth/storage) and a 'power profile' label. Actions: 'Search Online' (becomes the primary coloured button when the device has a problem; URL built from the hardware ID for the site chosen in Settings: DRP.su or Google), 'Copy' ID, 'Backup' (export this one driver by INF name via Export-WindowsDriver; pnputil fallback), 'Repair' (opens Device Manager), 'Block Auto-Update' (per device), close button.

**macOS mapping**

Detail card: name, vendor (team name + team ID), bundle identifier with Copy, version, type (DriverKit / Network / Endpoint Security / legacy kext / built-in), state banner (active / waiting for approval / not loaded / unsigned / Intel-only), signature and notarization status, owning app (path), for devices: USB vendor:product ID or registry path with Copy and the matched driver. Actions: 'Search online' (primary when there is a problem; query = bundle id or 'USB VID:PID' + device name), 'Copy ID', 'Reveal owning app in Finder', 'Open Login Items & Extensions' (to approve/enable/disable - macOS only allows the user to do this in System Settings), 'How to remove' (drag the owning app to the Trash or use the vendor uninstaller; systemextensionsctl uninstall only works with SIP disabled, so it is not offered). No Energy block for extensions; for devices optionally show the USB 'Current Required/Available (mA)' values instead of an estimate.

**APIs and commands**

NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")); NSWorkspace.activateFileViewerSelecting; NSPasteboard; IORegistry USB properties ('USB Product Name', 'idVendor', 'idProduct', 'UsbPowerSinkAllocation'/'Current Required' where present).

**Privileges**

none

**Notes**

'Backup one driver' and 'Block auto-update for this device' are not applicable on macOS (see separate entries). Estimated-power-per-category was a rough heuristic in SMD Win; do not port the made-up ranges.

### SYS-14 Driver update blocking (global, GPU, per device)

Feasibility: **not-applicable**

**SMD Win behaviour**

Services/DriverUpdateBlocker.cs + MainWindow.DriversBlockMenu.cs + MainWindow.Drivers.cs (BlockGpuDriver_Click, BlockCustomDriver_Click, ToggleGlobalDriverBlock_Click, UnblockDriver_Click): 'Block updates' menu with three options - block the graphics driver (with a chooser when several GPUs exist: 'we do not guess'), block one device (device picker, hardware ID trimmed to VEN_&DEV_), block all driver updates from Windows Update (ExcludeWUDriversInQualityUpdate policy). Per-device blocks use the DenyDeviceIDs policy with 'retroactive = 0' so the installed driver is untouched. 'Driver protection' card with LED 'Auto-update ON / Blocked', list of blocked devices with friendly names and Unblock, 'No blocked drivers currently'; confirmation dialog before each block; empty list disables the policy key.

**macOS mapping**

Card 'Driver updates' explaining in plain language: on Apple Silicon Macs graphics, Wi-Fi, audio and all other built-in drivers are part of macOS and change only with a macOS update, so there is nothing to block per device. Show: current macOS version/build, automatic-update state (with a link to the 'macOS updates' switches), and for third-party system extensions the owning app's own updater. No block list.

**APIs and commands**

ProcessInfo.operatingSystemVersion, sysctl kern.osversion; CFPreferences read of /Library/Preferences/com.apple.SoftwareUpdate; deep link x-apple.systempreferences:com.apple.Software-Update-Settings.extension.

**Privileges**

none

**Notes**

Keep the card rather than deleting it, per the 'clear not applicable explanation' rule. The real control lives in the macOS update switches entry.

### SYS-15 Back up all third-party drivers

Feasibility: **analog**

**SMD Win behaviour**

MainWindow.Drivers.cs BackupAllDrivers_Click and MainWindow.ToolsPlus.cs BackupDriversAsync ('Back up drivers - to a folder, to install them again after a reinstall'): folder picker ('a USB stick is a good place'), runs Export-WindowsDriver -Online elevated (1-3 min), toast 'N drivers saved', warning dialog with the tool output on failure, UAC decline handled silently; logged to tool activity.

**macOS mapping**

'Save extension & device inventory': writes a folder with (1) a readable HTML/JSON list of third-party system extensions and kexts (bundle id, version, vendor, owning app path, download/search link) and (2) the list of installed apps and Homebrew packages, so everything can be reinstalled after an erase. Explains that macOS reinstalls its own drivers and that copying dexts/kexts is pointless (they live in app bundles and must be re-approved).

**APIs and commands**

NSOpenPanel (canChooseDirectories); data from systemextensionsctl/kmutil/app scan; optional /opt/homebrew/bin/brew bundle dump --file <path> when Homebrew exists (present on this Mac); JSONEncoder + HTML template.

**Privileges**

none

**Notes**

Recommend Time Machine as the real pre-reinstall backup in the same row.

### SYS-30 Optimize dialog: selectable tweaks with saved originals and Revert

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.Optimize.cs + views/OptimizeDialog.cs + Services/OptimizeBackup.cs. Tools card row 'Optimize... - 12 tweaks, each selectable and reversible - Telemetry, visual effects and background services'. Dialog 'Optimize for Low-End PC': items in groups Performance / Privacy / Interface (2 cards per row) with 'x / n applied' per group, a discreet status chip per row ('Applied' / 'Not applied') read from the live system state (ReadOptState), an 'Admin' chip + banner when an item needs elevation and the app is not elevated, descriptions limited to two lines with the rest in a tooltip, 'Select / Deselect all', selected count, 'Apply N changes' and 'Revert' buttons, confirmation listing exactly the settings about to change, result in the footer ('N applied', 'N applied, M failed (some require Administrator)', 'N still not applied - protected by Windows or needs a restart'). The 12 tweaks: disable visual animations; disable telemetry (DiagTrack); disable WAP Push; disable Windows Search indexer; disable Xbox services; disable SysMain; disable tips & suggestions; disable activity history; disable advertising ID; High Performance power plan (remembers the previously active plan GUID; many Modern Standby laptops refuse it and the row then stays 'not applied'); disable startup delay; disable News & Interests / Widgets. OptimizeBackup: on the first apply of a setting the ORIGINAL value (exists?, type text vs number, value; service start type) is saved to optimize-backup.json and never overwritten; Revert restores exactly that and removes the entry (a value that did not exist is deleted again; text values stay text); services stopped on apply are started again on revert if they auto-start. Refused changes are logged and shown as not done, never as success.

**macOS mapping**

Same dialog and mechanics ('Optimize this Mac', groups Performance / Privacy / Interface, live Applied/Not applied chips, 'Needs admin' chip, exact-list confirmation, per-item result, original values saved once and restored exactly). Mac tweak set (each maps to the closest Windows item; items with no analog are listed as 'not applicable on macOS' in a collapsed note rather than faked): Interface - 'Reduce motion' and 'Reduce transparency' (animations); 'Faster Dock and window animations' (Dock launch animation off, scale minimize effect, window open animation off); 'Hide recent/suggested apps in the Dock' (News & Interests analog); 'Do not reopen windows at login' (startup-delay analog: faster login). Privacy - 'Stop sharing Mac Analytics with Apple and app developers' (telemetry); 'Turn off personalised ads' (advertising ID); 'Turn off Siri suggestions / Spotlight improvement sharing' (tips & suggestions); 'Clear and limit recent items' (activity history). Performance - 'Turn off Spotlight indexing' (search indexer; strong warning); 'High Power Mode' (power plan: only shown when pmset reports the capability, remembers the previous mode per power source; on Macs without it the row says 'not available on this Mac'; note that Low Power Mode is the opposite switch on the Power page); 'Stop heavy login items' shortcut to the Startup page. Not applicable: WAP Push, Xbox services, SysMain.

**APIs and commands**

CFPreferencesCopyValue/CFPreferencesSetValue + CFPreferencesSynchronize (or /usr/bin/defaults) on: com.apple.universalaccess reduceMotion / reduceTransparency; com.apple.dock launchanim, mineffect, show-recents (then killall Dock); NSGlobalDomain NSAutomaticWindowAnimationsEnabled; com.apple.loginwindow TALLogoutSavesState; com.apple.AdLib allowApplePersonalizedAdvertising; com.apple.assistant.support 'Siri Data Sharing Opt-In Status' and Spotlight suggestion keys; NSGlobalDomain NSRecentDocumentsLimit / com.apple.recentitems; root: /Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist AutoSubmit + ThirdPartyDataSubmit, mdutil -i off /, /usr/bin/pmset -a powermode <0|1|2> (verified on this Mac: 'powermode 2' present and 'pmset -g cap' lists lowpowermode and highpowermode). Backup store: Codable entries {domain, key, existed, plistType, value} in optimize-backup.json; revert deletes keys that did not exist.

**Privileges**

none for per-user defaults; admin-once per Apply/Revert batch for the root items (one osascript prompt running one script). Writing com.apple.universalaccess is TCC-protected on recent macOS (needs Full Disk Access) - if the write is refused, mark 'not applied' and offer 'Open Accessibility > Display'.

**Notes**

Every defaults key above must be validated on macOS 27 by reading it back after the write (the dialog's 'still not applied' path covers keys Apple has moved). MDM-forced keys (CFPreferencesAppValueIsForced) show 'Managed by your organisation'. Do not port tweaks as no-ops just to reach 12.

### SYS-31 Auto-Clean dialog (junk and cache)

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.AutoClean.cs + views/AutoCleanDialog.cs + Services/TempCleanup.cs. Tools row 'Auto-Clean... - Temp files, cache and system junk'. Dialog: scan runs automatically on open; categories grouped by risk - 'Safe to clean': Temp files (ticked), Thumbnail cache (ticked), Windows Update download cache (unticked); 'Review first' (chip 'Review', tooltip explaining the cost, never ticked by default): Prefetch ('apps start a little slower the first time - very little real benefit'), Recycle Bin ('deleted permanently'). Event logs are deliberately no longer offered ('they are the history this app diagnoses from'). Each row shows its size or 'Empty'; footer shows 'Selected: ~X to free', Rescan and 'Clean Now'; confirmation with the total ('cannot be undone'), and a red ConfirmDanger that names the review items included; result '~X freed'; logged to the tool activity list. TempCleanup safety rules: only two fixed folders (%LOCALAPPDATA%\Temp and %WINDIR%\Temp), never the TEMP/TMP variables; each root validated (exists, not a link, named 'Temp', in the expected parent); links never followed; files queued for the next restart (PendingFileRenameOperations) kept; System-attribute files and the app's own folder kept; only files older than 7 days (written AND created); in-use files skipped; folders removed only when left empty and old. Windows Update cache is never cleaned while a restart is pending or the installer is working; update services are stopped for the deletion and restarted.

**macOS mapping**

Same dialog, auto-scan, risk groups, totals, confirmations, logging. 'Safe to clean' (ticked): Temporary files (the per-user temp folder, items older than 7 days); User caches (~/Library/Caches contents, rebuilt by apps; Apple-protected and currently-running apps' caches skipped); Quick Look thumbnail cache (reset through the system tool rather than deleting files). 'Safe' but unticked: old app logs (~/Library/Logs, older than 30 days, never DiagnosticReports - the history the app diagnoses from - and never the unified log); downloaded macOS update leftovers (/Library/Updates, when no update is staged/pending). 'Review first' (unticked, chip + tooltip): Trash ('deleted permanently'); macOS installers ('Install macOS *.app' in /Applications, 12+ GB each); developer junk if present (Xcode DerivedData, old simulator/device support) with a 'rebuilt on next build' tip. No Prefetch analog. Safety rules ported and adapted: fixed validated roots only (resolved once from the system, must be real directories at the expected location, not symlinks); never follow symlinks; skip the app's own folder; age rule 7 days by both modification and creation; skip sockets/pipes and items owned by other users; and - an important Mac difference - deleting a file that is open does NOT fail on macOS, so 'in use is skipped automatically' is not true here: rely on the age rule and skip caches of running apps explicitly. Never clean update leftovers while an update is staged.

**APIs and commands**

Temp root: FileManager.default.temporaryDirectory / confstr(_CS_DARWIN_USER_TEMP_DIR); cache root: confstr(_CS_DARWIN_USER_CACHE_DIR) and ~/Library/Caches; FileManager.enumerator with [.isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey, .totalFileAllocatedSizeKey], options .skipsPackageDescendants off; /usr/bin/qlmanage -r cache; Trash size and emptying through Finder scripting (NSAppleScript: 'tell application "Finder" to count items of trash' / 'empty trash') because ~/.Trash is TCC-protected; NSWorkspace.shared.runningApplications to skip running apps' caches; FileManager.removeItem for cache files; admin shell for /Library/Updates.

**Privileges**

none for temp/caches/logs; Automation consent (Finder) for Trash; admin-once only if /Library/Updates or root-owned installers are selected; Full Disk Access is NOT required if the Finder route is used for the Trash.

**Notes**

Deleted cache files are not recoverable - keep the explicit total + confirmation exactly as in SMD Win (README table). Some subfolders of ~/Library/Caches are protected by TCC/SIP (e.g. com.apple.* containers); count them as skipped, never as errors.

### SYS-32 Clear temporary files preview dialog and 'old system components' clean-up

Feasibility: **analog**

**SMD Win behaviour**

views/CleanPreviewDialogs.cs. TempCleanDialog (Tools -> 'Clear temporary files - User and Windows Temp - shows what is deleted first'): scans the two checked Temp folders, lists each target with a checkbox, short path and size, plus 'the largest items' (top-level folder or file inside Temp each file belongs to), running total of the selection, deletes only after confirmation, skips in-use files and the app's own folder; replaces an earlier 'del /s /q' sent to a command window. ComponentCleanDialog (Tools -> 'Old Windows components - left behind by updates - usually frees 1-5 GB - 5-20 min'): first runs DISM /AnalyzeComponentStore (/English so numbers can be parsed, ~1 min) to show how big the component store is and whether Windows recommends a clean-up, explains what it does ('the updates installed so far can no longer be uninstalled'), and only then runs DISM /StartComponentCleanup inside the page with progress.

**macOS mapping**

'Clear temporary files' dialog identical in behaviour (targets: user temp folder, user caches; checkbox, short path, size, largest items, running total, confirm, per-target result). 'Old system leftovers' dialog as the DISM-component-cleanup analog: analyse first, then act - shows (1) local Time Machine/APFS snapshots on the system volume with dates and approximate reclaimable space, with 'Thin snapshots' (explains they are purgeable anyway and that update snapshots created by macOS cannot be removed); (2) leftover macOS installer apps and (3) /Library/Updates leftovers, each with size and a recommendation ('nothing worth cleaning' when small).

**APIs and commands**

As Auto-Clean for the temp dialog. Snapshots: /usr/bin/tmutil listlocalsnapshots / and listlocalsnapshotdates / (verified unprivileged), /usr/sbin/diskutil apfs listSnapshots <volume> ; thinning: tmutil thinlocalsnapshots / <bytes> 4 or tmutil deletelocalsnapshots <date> (root); volume purgeable space via URLResourceValues volumeAvailableCapacityForImportantUsageKey vs volumeAvailableCapacityKey.

**Privileges**

none for analysis and temp cleaning; admin-once for snapshot thinning/deletion and /Library/Updates.

**Notes**

There is no component store on macOS (the system volume is a sealed snapshot); the analog is honest about typically small gains. Verify whether tmutil thinlocalsnapshots needs root on macOS 27 before deciding the prompt.

### SYS-33 Tools page: Repair section

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.ToolsPlus.cs, MainWindow.Apps.cs WinCmd_Click, MainWindow.xaml (PanelShutdown/Tools). Page subtitle 'Repair, clean up and prepare a PC - what is run here is kept in the history'. 'Repair Windows' card rows: 'Check system files' (sfc /scannow, 5-15 min) and 'Repair Windows image' (DISM RestoreHealth, needs internet) - both confirmed with the estimated duration, run hidden INSIDE the page with a progress panel under the row (percentage parsed from the tool output, '~N min left', 'the app stays usable'), then a result in plain words derived from the output ('System files are in order', 'Damaged system files were found and repaired', 'found damage SFC could not fix - run DISM, then SFC again', 'could not run - try again after a restart', DISM error code) with Windows' own last message underneath; 'Check disk' (chkdsk C: /f /r scheduled for the next restart, in an elevated console); 'Rebuild icon cache' (blank or wrong icons - closes Explorer, deletes the icon cache, restarts Explorer); 'Reset Windows Update' (stops update services, moves SoftwareDistribution and catroot2 aside, restarts services; toast with success or 'a restart and a second try usually help'); 'Reset print queue' (stops the spooler, deletes stuck jobs, restarts; warns that waiting documents are lost). Code also contains Winsock reset and TCP/IP reset actions (restart needed). Every action: confirmation, button disabled while running, entry in the tool activity log ('scheduled for the next restart', 'done - restart needed', ...).

**macOS mapping**

'Repair macOS' card, same in-page progress + plain-language result + history pattern: 'Check system integrity' (SFC analog): confirms the system volume is sealed and booted from the signed snapshot and that SIP is on - result 'macOS system files are intact (sealed)' or 'the system seal is broken / protections are off', with the fix guidance; 'Verify disk (First Aid)' (chkdsk analog): live verification of the startup volume and container with progress, plain result ('The volume appears to be OK' / 'problems found - run First Aid from Recovery' with step-by-step instructions, since the boot volume can only be repaired from Recovery; other volumes get 'Repair' directly); 'Reinstall macOS over the top' (DISM RestoreHealth analog): guidance card explaining it keeps data, with a button to open Software Update / download the full installer and instructions for Recovery - not automated; 'Rebuild icon & Launch Services caches' (wrong icons, wrong 'Open With', duplicate entries - restarts Finder and Dock); 'Rebuild Spotlight index' (search finds nothing or is slow); 'Reset software update' (updates stuck: restarts the update daemon and clears its cached catalog state); 'Reset print queue' (cancels all stuck jobs and restarts the print service; warns that waiting documents are lost; does NOT use the destructive 'Reset printing system'); 'Flush DNS cache / renew network' (Winsock/TCP reset analog).

**APIs and commands**

Seal/SIP: /usr/sbin/diskutil apfs list -plist (verified output shows 'Sealed: Yes' and 'Snapshot Sealed: Yes'), /usr/bin/csrutil status and csrutil authenticated-root status (both verified unprivileged). Verify: /usr/sbin/diskutil verifyVolume / and diskutil apfs verifyContainer (parse progress lines; UI must warn the Mac may pause for a moment), diskutil repairVolume <vol> for non-boot volumes. Caches: /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -r -f -domain local -domain user -domain system then -gc (verified: this build has no -kill flag; -delete requires a reboot, so not used), killall Finder Dock, rm of /Library/Caches/com.apple.iconservices.store (root), qlmanage -r. Spotlight: mdutil -E / (root). Software update: launchctl kickstart -k system/com.apple.softwareupdated (root) then softwareupdate -l. Printing: /usr/bin/cancel -a -x (own jobs) and launchctl kickstart -k system/org.cups.cupsd (root). DNS: dscacheutil -flushcache; killall -HUP mDNSResponder (root). Full installer: softwareupdate --fetch-full-installer or deep link to Software Update.

**Privileges**

none for integrity check and volume verification (admin-group user; fall back to admin prompt if diskutil refuses); admin-once for each of: icon-services cache removal, Spotlight rebuild, software-update reset, cupsd restart, DNS flush.

**Notes**

SFC/DISM have no direct counterparts because the Signed System Volume cannot be modified; the honest mapping is 'verify the seal' + 'reinstall macOS'. Volume verification of a live APFS boot volume can report false warnings on snapshots - word results carefully and always include the raw tool output under the plain-language line, as SMD Win does.

### SYS-34 Tools page: Clean up & optimize section and Hibernate toggle

Feasibility: **partial**

**SMD Win behaviour**

MainWindow.xaml Tools page 'Clean up & optimize' card: 'Auto-Clean...' row, 'Optimize...' row, 'Clear temporary files' row, 'Old Windows components' row (added by MainWindow.ToolsPlus.cs), and a Hibernate row (MainWindow.AutoClean.cs ToggleHibernate_Click / RefreshHibernateStatus): shows 'Hibernate: On/Off' and the size of hiberfil.sys ('Checking hiberfil.sys size...'), toggles with powercfg /hibernate on|off to free that space, button label updated after the change.

**macOS mapping**

Same card with rows Auto-Clean, Optimize, Clear temporary files, Old system leftovers, and a 'Sleep image' row replacing Hibernate: shows the current hibernate mode in plain words (Apple Silicon notebooks: 'Safe sleep - memory is also saved to disk') and the size of the sleep image file; the toggle is offered only on desktop Macs or when the user expands 'Advanced', with a warning that on a notebook turning it off risks losing unsaved work when the battery runs flat; original mode saved and revertible.

**APIs and commands**

/usr/bin/pmset -g (verified: 'hibernatemode 3' on this Mac) and pmset -g cap; file size of /private/var/vm/sleepimage (stat); change with pmset -a hibernatemode <n> (root); original value stored in optimize-backup.json.

**Privileges**

none to display; admin-once to change.

**Notes**

On Apple Silicon the sleep image is managed by the system and deleting it gains little (recreated at next sleep); default presentation should be informational. Coordinate ownership with the Power area to avoid two toggles for the same setting.

### SYS-35 Tools page: Before a reinstall or repair

Feasibility: **partial**

**SMD Win behaviour**

MainWindow.ToolsPlus.cs card 'Before a reinstall or repair': 'Restore point' row whose sub-line shows 'last one: N days ago' or 'none yet - or System Protection is off' (read in the background by RefreshToolsStatusAsync), primary button 'Create' (lifts Windows' one-per-24h limit for this one; on failure a dialog explains System Protection is probably off and where to enable it, with the tool output); 'Back up drivers' (see driver backup entry); 'BitLocker' row with state ('C: is encrypted - note the recovery key before a repair' / 'not protected' / 'not encrypted' / 'not available on this Windows edition') and button 'Recovery key' that shows the key ID + 48-digit password of C:, copies it to the clipboard, or says there is none (not encrypted or TPM-only); then the 'Diagnostic package' block: 'Export package...' creating one ZIP with hardware & system info, SMART of all disks, event log, crash dumps, drivers list, system logs ('Everything about this PC in one file - to send to someone who helps, or to keep with the service record'), 'Last export' date, 'Saved to Data > Reports' (views/MainWindow.ExportDiag.cs, DiagPackageWindow.cs).

**macOS mapping**

Card 'Before a reinstall, erase or repair': 'Snapshot now' (restore point analog) - creates a local APFS/Time Machine snapshot, sub-line shows the newest local snapshot date and the last completed Time Machine backup, with the honest note that local snapshots are kept about 24 hours and are not a backup; button 'Open Time Machine settings' when no backup disk is configured. 'Save extension & app inventory' (driver backup analog). 'FileVault' row (BitLocker analog): state On/Off/encrypting, and guidance - macOS never shows an existing recovery key again, so the row explains where the key may be (written down at setup, iCloud account, or the organisation's MDM) and offers 'Create a new recovery key' behind a strong confirmation (invalidates the old one; disabled on MDM-managed Macs where the key is escrowed). Extra Mac-specific checklist rows, which are what actually matters before an Apple Silicon erase: 'Find My / Activation Lock' status with a warning to sign out before handing the Mac over, and a link to 'Erase All Content and Settings'. Then the same 'Diagnostic package' block: one ZIP with system report (JSON), disk SMART, filtered log export, crash and panic reports, extensions list, power log; 'Last export' date and destination folder shown.

**APIs and commands**

/usr/bin/tmutil localsnapshot (expected to work without root for an admin user - verify) and tmutil listlocalsnapshotdates / (verified unprivileged); Time Machine state from /Library/Preferences/com.apple.TimeMachine.plist (LastDestinationID, Destinations[].SnapshotDates) or tmutil latestbackup (needs Full Disk Access); /usr/bin/fdesetup status (verified unprivileged: 'FileVault is On.'), fdesetup haspersonalrecoverykey (verified: requires root), fdesetup changerecovery -personal (root, interactive credentials) for a new key; Activation Lock: system_profiler SPHardwareDataType -json ('activation_lock_status'); deep links x-apple.systempreferences:com.apple.Time-Machine-Settings.extension and the Transfer or Reset pane; ZIP via /usr/bin/ditto -c -k or the Compression framework; package contents from system_profiler -json, DiagnosticReports copies, /usr/bin/log show export for the last days, pmset -g log.

**Privileges**

none for status rows and snapshot creation (if confirmed); admin-once for 'has recovery key' check and for generating a new FileVault key; optional Full Disk Access for tmutil latestbackup (degrade to the plist).

**Notes**

Showing the existing disk-encryption recovery key is impossible on macOS by design - the biggest functional gap versus BitLocker. Generating a new key is a consequential change: confirm twice, show the key once with Copy, and never write it to logs or the diagnostic package.

### SYS-36 Tools page: Tests & reports

Feasibility: **analog**

**SMD Win behaviour**

MainWindow.ToolsPlus.cs card 'Tests & reports': 'Memory test - Windows Memory Diagnostic - runs at the next restart' (Schedule -> launches MdSched), 'Battery report - wear, capacity and use of the last days' (runs powercfg /batteryreport and opens it in the built-in viewer views/BatteryReportViewer.cs; shown only on machines with a battery; warning dialog with tool output on failure), 'USB monitor - Devices that drop out - power saving checks' (moved here; views/UsbMonitorWindow.cs).

**macOS mapping**

Same card: 'Apple Diagnostics' row (memory-test-at-restart analog): cannot be scheduled from software on Apple Silicon, so the button opens a short illustrated guide (shut down, hold the power button until startup options appear, press Command-D) and offers the app's own RAM test (RAM page) as the in-OS alternative; 'Battery report' (notebooks only): opens the app's battery report built from the battery's own counters and the power log (Power area); 'USB monitor' row opening the USB connect/disconnect monitor (USB area).

**APIs and commands**

Guide only for Apple Diagnostics (no API). Battery: IORegistry AppleSmartBattery properties (CycleCount, AppleRawMaxCapacity, DesignCapacity, Temperature) + pmset -g log + system_profiler SPPowerDataType -json. USB monitor: IOServiceAddMatchingNotification for IOUSBHostDevice add/remove.

**Privileges**

none

**Notes**

Battery report and USB monitor are implemented by other areas; this card only links to them. Hide the battery row on desktop Macs, as SMD Win does.

### SYS-37 Tools page: History / recent activity log

Feasibility: **full**

**SMD Win behaviour**

Services/ToolActivityLog.cs (tool-activity.json in the data folder, last 30 entries: tool, time, note, kind ok|warn|info) + views/MainWindow.ToolsPage.cs RefreshToolActivity: full-width 'History' card merging service changes (each with Undo that puts the service back to its pre-SMD state, toast on success, warning when admin rights are missing) and everything run from Tools, newest first; only the last 3 shown by default with 'Show all (N)' / 'Show less' so the page fits a laptop screen; 'Nothing run from here yet.' when empty; the diagnostic-package card shows 'Last export: <date>' or 'never' taken from the same log.

**macOS mapping**

Identical History card: merges background-service changes, startup-item changes and update-setting changes (each with Undo) with every tool run (Auto-Clean freed X, verify disk result, cache rebuilds, snapshot created...). Last 3 by default, 'Show all (N)'. Same JSON store (30 entries) in ~/Library/Application Support/Mac Checkup/.

**APIs and commands**

Codable + atomic file writes (FileManager.replaceItemAt); SwiftUI list.

**Privileges**

none (Undo inherits the privilege of the original change).

**Notes**

Extending Undo rows to startup and update changes is a small improvement that fits the 'every change revertible' principle.

### SYS-38 Shutdown timer

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.ShutdownTimer.cs + ShutdownTimerWidget.cs: Tools card with presets (15 min, 30 min, ..., 120, 240) and a minutes box, 'Start timer' with a confirmation stating the exact shutdown time and that open apps are closed without saving (uses shutdown /s /f /t), countdown display whose colour goes normal -> attention (under 10 min) -> critical (under 3 min), status 'Timer inactive', Cancel (shutdown /a); the countdown is mirrored in the compact floating widget, which can also cancel it.

**macOS mapping**

Same card: presets + custom minutes, confirmation with the exact time, countdown with the same colour thresholds, mirrored in the compact widget/menu bar item, Cancel. The app keeps its own timer and at zero asks macOS to shut down gracefully (apps with unsaved documents can still ask to save - explained in the confirmation); an optional 'Force (close apps without saving)' checkbox uses the system shutdown command with an admin prompt at start time. The app prevents idle sleep while the timer runs so the countdown is honoured.

**APIs and commands**

DispatchSourceTimer; NSAppleScript 'tell application "System Events" to shut down' (Automation consent) for the graceful path; forced path: osascript 'do shell script "/sbin/shutdown -h +<min>" with administrator privileges' and 'killall shutdown' to cancel; IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep) while active.

**Privileges**

none + Automation consent for the graceful path; admin-once for the forced path.

**Notes**

Default to graceful - a safer default than Windows' /f, consistent with the app's principles.

### SYS-39 PowerShell Quick Actions -> Shell quick actions

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Diagnostics.cs (LoadPsCommands/SavePsCommands/RebuildQuickButtons/RunPsCommandAsync) + PanelPowerShell: a grid of tiles, one per saved command (name up to 2 lines), stored in ps_commands.json with default example commands on first run; single click runs, right-click loads the command into the editor; editor panel toggle with name and command fields, Save / Delete / Clear / New; because commands come from an editable JSON file and run with the app's rights, the exact command is shown and must be confirmed before running; compact status bar and a themed output window (own title bar, draggable) with the result.

**macOS mapping**

'Shell quick actions' panel: same tiles, editor, JSON store (shell_commands.json) with safe default examples (e.g. show uptime, list largest folders in Home, show Wi-Fi details, show battery cycle count), exact-command confirmation before every run, output window with Copy. Commands run as the current user through zsh; a per-command 'Run as administrator' flag triggers the standard admin prompt and is shown as a chip on the tile.

**APIs and commands**

Process(executableURL: /bin/zsh, arguments: ["-lc", command]) with Pipe for stdout/stderr and a timeout; admin variant via NSAppleScript 'do shell script <quoted> with administrator privileges'; Codable JSON store.

**Privileges**

none by default; admin-once per run for commands flagged as administrator.

**Notes**

Unlike SMD Win (always elevated), commands are unprivileged by default - safer and worth stating in the UI.

### SYS-40 Administrator / permissions banner

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.Tools.cs AdminModeBadge_Click and the Tools/Dashboard banner 'Running as User - some features require Administrator. Right-click SMDWin -> Run as administrator.' (dismissible): when not elevated, offers an elevated restart (UAC; cancelling does nothing); when elevated, updates the sidebar label. Optimize shows an 'Admin' chip and banner for items needing elevation; service Undo warns 'SMD Win needs to run as administrator'. README: administrator rights are required to read sensors, SMART data and system settings.

**macOS mapping**

The app never runs as root. Replace the banner with a 'Permissions' strip on the Tools page (and Settings) showing what this session can do and one-click fixes: administrator account (yes/no - needed for system log and reports), Automation for Finder/System Events (Trash, Login Items, graceful shutdown), App Management (uninstalling other apps), optional Full Disk Access (wider leftovers and backup info). Each privileged action asks for the admin password once at the moment it is used, with the exact command shown; items needing it carry a 'Needs admin' chip; declining leaves the item 'not applied' without error noise.

**APIs and commands**

Admin group check: getgrouplist / CSIdentityQuery or `id -Gn`; Automation status via AEDeterminePermissionToAutomateTarget; Full Disk Access probe by attempting to read a TCC-protected path (e.g. ~/Library/Safari/Bookmarks.plist); deep links x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles / Privacy_Automation / Privacy_AppBundles; elevation via NSAppleScript 'do shell script ... with administrator privileges' (arguments built with 'quoted form of', never string-concatenated user input) or, as the documented alternative, an SMAppService.daemon helper.

**Privileges**

none for the banner itself; it documents the admin-once / consent model used by the other features.

**Notes**

osascript elevation prompts once per call (authorization is cached only ~5 minutes within the same process context); batch related privileged steps into one script per user action to avoid repeated prompts.

