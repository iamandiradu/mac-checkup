# Implementation schema: software

Target `SoftwareFeature` (sources `Sources/SoftwareFeature/`), tests `SoftwareFeatureTests` (`Tests/SoftwareFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Installed applications (list, insight, uninstall with leftovers, updates, unused detection), Login Items and startup impact with boot time history, launchd agents and daemons (the Windows Services analog) with recent problems, Undo and quick switches, software update controls, Process Monitor with actions, Process Analyzer window and pinned process widget.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| SYS-16 | Startup Manager -> Login Items & background items list | full |
| SYS-17 | Startup entry detail card, enable/disable, remove with backup | partial |
| SYS-18 | Boot time history and 'what slowed the start' | partial |
| SYS-19 | Windows Services page -> launchd agents and daemons | analog |
| SYS-20 | Service recent problems and 'Changed from the app' with Undo | full |
| SYS-21 | Service quick switches (Updates, Search index, SysMain, Telemetry) | partial |
| SYS-22 | Windows Update blocking (on/off, pause, stay on this version, restore script) | partial |
| SYS-23 | Installed Applications list, filters and summary | full |
| SYS-24 | Selected application card: insight, actions, notes | full |
| SYS-25 | Uninstall with leftovers clean-up | full |
| SYS-26 | Application updates (winget) and Unused detection | partial |
| SYS-27 | Process Monitor: live list, tabs, summary cards | partial |
| SYS-28 | Process actions: kill, suspend/resume, location, parent, pin | full |
| SYS-29 | Process Analyzer window and pinned process widget | partial |

## Entry points (already scaffolded, keep the names)

- `SoftwareModule.descriptor` (id `software`), pages `ApplicationsPage` (`PageID.applications`),
  `BackgroundItemsPage` (`PageID.backgroundItems`, the Windows Services analog), `ProcessesPage`
  (`PageID.processes`), `LoginItemsPage` (`PageID.loginItems`, the Startup Manager analog); windows
  `process-analyzer` (value = pid) and `pinned-process` (value = pid).
- Localization key prefix: `soft.` (`soft.apps.`, `soft.bg.`, `soft.proc.`, `soft.login.`).

## Files to create (inside `Sources/SoftwareFeature/`)

| File | Content |
|---|---|
| `SoftwareModule.swift` | Descriptor, health checks, report sections, diagnostics, `onLaunch` (reverters, resume suspended processes list, boot-time sample), `onTerminate` (resume processes suspended from the app). |
| `Apps/AppScanner.swift`, `Apps/AppModel.swift` | Installed apps from `/Applications`, `/System/Applications`, `~/Applications` (+ Spotlight `NSMetadataQuery` `kMDItemContentType == com.apple.application-bundle`): name, version, bundle id, size, architecture (arm64 / Intel-only needing Rosetta / universal), source (App Store receipt, identified developer, unsigned), last used (`kMDItemLastUsedDate`), install date. |
| `Apps/ApplicationsPage.swift`, `Apps/AppCard.swift`, `Apps/AppNotes.swift` | List, filters, summary, selected app card with insight, actions and user notes (`app-notes.json`). |
| `Apps/Uninstaller.swift`, `Apps/Leftovers.swift` | Uninstall with leftovers clean-up (preview, to Trash). |
| `Apps/Updates.swift` | Update sources: App Store (`mas` if installed, else open App Store Updates), Homebrew (`brew outdated --json=v2` when brew exists), Sparkle feed hint; "Unused" detection. |
| `Login/LoginItemsPage.swift`, `Login/LoginItemsCollector.swift` | Open-at-login apps (System Events AppleScript `get the name of every login item` / `SMAppService` status for own), LaunchAgents with `RunAtLoad`, background task management items (`sfltool dumpbtm`, needs admin → optional). |
| `Login/LoginItemActions.swift` | Enable/disable/remove with backup. |
| `Login/BootHistory.swift` | Boot time history and "what slowed the start". |
| `Launchd/LaunchdCollector.swift`, `Launchd/PlistModel.swift` | Agents and daemons from `/Library/LaunchAgents`, `/Library/LaunchDaemons`, `~/Library/LaunchAgents`, `/System/Library/Launch*` (read-only, hidden by default); state from `launchctl print gui/<uid>` / `system`, `launchctl print-disabled`, `launchctl list`. |
| `Launchd/BackgroundItemsPage.swift`, `Launchd/ServiceCard.swift`, `Launchd/ServiceKnowledge.swift` | List with problems first, explanations for well-known labels, vendor grouping. |
| `Launchd/ServiceActions.swift` | Start/stop (`kickstart`, `kill`), enable/disable (`launchctl enable|disable`, `bootout|bootstrap`), "Changed from the app" with Undo, quick switches. |
| `Launchd/SoftwareUpdateControls.swift` | The Windows Update blocking analog: automatic check/download/install switches (`defaults read/write /Library/Preferences/com.apple.SoftwareUpdate`, `softwareupdate --schedule`), deferral explanation; restore script export. |
| `Processes/ProcessesPage.swift`, `Processes/ProcessStore.swift` | Live list, tabs (Apps / Background / All), summary cards, search, tree. |
| `Processes/ProcessActions.swift` | Quit, force quit, suspend/resume, reveal, parent, pin. |
| `Processes/ProcessAnalyzerWindow.swift`, `Processes/PinnedProcessWindow.swift`, `Processes/ProcessDetails.swift` | Analyzer (history charts, open files and ports via `lsof -p`, code signature via `codesign -dv`, launch arguments, sample via `/usr/bin/sample <pid> 3`) and the small always-on-top pinned widget. |

## Types and signatures

```swift
struct InstalledApp: Identifiable, Codable, Equatable { var id: String /* path */; var name: String; var bundleID: String?; var version: String?; var sizeBytes: UInt64?; var arch: AppArch; var source: AppSource; var lastUsed: Date?; var installed: Date?; var isSystem: Bool }
enum AppInsight { static func evaluate(_ app: InstalledApp, now: Date) -> [Problem] }          // pure: Intel-only, unsigned, unused > 180 days, very large, 32-bit leftovers
enum Leftovers {
    static func candidates(bundleID: String, name: String, home: URL) -> [URL]                  // pure path list (Application Support, Caches, Preferences, Containers, Group Containers, Logs, LaunchAgents, Saved Application State, HTTPStorages, WebKit)
    static func isSafe(_ url: URL, bundleID: String, home: URL) -> Bool                         // pure guard: must contain the bundle id or exact app name component, never a shared folder root
}
struct LaunchItem: Identifiable, Codable, Equatable { var id: String /* domain/label */; var label: String; var domain: LaunchDomain; var plistURL: URL?; var program: String?; var arguments: [String]; var runAtLoad: Bool; var keepAlive: Bool; var disabled: Bool; var pid: Int32?; var lastExitStatus: Int32?; var vendor: String?; var isApple: Bool }
enum LaunchDomain: String, Codable { case userAgent, globalAgent, globalDaemon, systemAgent, systemDaemon }
enum LaunchctlParser {                                  // pure
    static func list(_ text: String) -> [(pid: Int32?, status: Int32, label: String)]
    static func printDisabled(_ text: String) -> [String: Bool]
    static func printService(_ text: String) -> ServiceRuntime      // state, last exit code, runs, program
}
enum LaunchPlist { static func parse(_ data: Data, url: URL, domain: LaunchDomain) -> LaunchItem? }
enum ServiceProblems { static func evaluate(_ item: LaunchItem, fileExists: (String) -> Bool) -> [Problem] }   // pure: missing program, crash loop (non-zero exit + KeepAlive), unsigned, world-writable plist
enum LoginImpact { static func estimate(_ item: LoginEntry, sample: ProcessSample?) -> ImpactLevel }           // pure: low / medium / high
enum BootHistory {
    static func parseBootEvents(_ text: String) -> [BootRecord]                                  // from `log show` / pmset log lines
    static func slowest(_ records: [BootRecord]) -> BootRecord?
}
final class ProcessStore: ObservableObject {
    static let shared: ProcessStore
    @Published private(set) var processes: [ProcessSample]
    @Published private(set) var groups: [ProcessGroup]
    @Published private(set) var suspended: Set<Int32>
    func start(); func stop()
}
enum ProcessActions {
    static func quit(pid: Int32) -> Bool                 // NSRunningApplication.terminate, else SIGTERM
    static func forceQuit(pid: Int32) -> Bool            // SIGKILL after confirm
    static func suspend(pid: Int32) -> Bool              // SIGSTOP, remembered, resumed at quit
    static func resume(pid: Int32) -> Bool               // SIGCONT
    static func isProtected(_ p: ProcessSample) -> Bool  // pure: pid 0/1, WindowServer, loginwindow, kernel_task, launchd, this app
}
```

## Data sources (summary; details per feature below)

- Processes: core `ProcessSampler` (libproc: CPU %, memory footprint, threads, disk I/O, energy), app identity
  via `NSRunningApplication`/`ProcessSampler.appBundlePath`, per-process network is not available here (link to
  Network > Apps). GPU per process is not exposed on macOS: column omitted with a footnote.
- Other users' and system processes: details limited without root; show what libproc returns, mark the rest
  "needs administrator" (no prompt for a list).
- launchd changes: user agents with `launchctl bootout gui/<uid>/<label>` / `bootstrap gui/<uid> <plist>` /
  `enable|disable gui/<uid>/<label>` (unprivileged); global agents/daemons need admin (`system/<label>`).
  Apple items under `/System` are read-only (SIP): show them only with the "Show system items" switch and
  never offer actions. Journal kinds `software.launchd`, `software.login-item`, `software.defaults`.
- Removing a login item or agent plist: move the plist to `AppPaths.backups/launchd/<timestamp>/` (admin `mv`
  for global ones) and record the original path; Undo moves it back and bootstraps it.
- Quick switches (the "Updates, Search index, SysMain, Telemetry" analog): Spotlight indexing (`mdutil -s /`,
  `mdutil -i on|off /` admin), automatic macOS updates (`defaults`), Share Mac Analytics (open the settings
  pane; not scriptable safely), Siri suggestions → link. Each is a revertible switch or an honest link.
- Boot time: `sysctl kern.boottime`; history sampled at each app launch into `boot-history.json` (boot
  timestamp, loginwindow time from `log show --predicate 'process == "loginwindow"' --last boot` when the user
  is admin, count of login items); "what slowed the start" ranks login items by `LoginImpact`.
- Uninstall: quit the app, move the bundle to the Trash (`NSWorkspace.recycle`), then offer leftovers preview;
  App Store / system apps and apps protected by SIP are not offered. Apps with their own uninstaller
  (detected `Uninstall*.app`, pkg receipts via `pkgutil --pkgs`/`--files`) get a hint to use it.

## UI screens and states

- Applications: summary tiles (count, total size, Intel-only, unused, updates), filters, sortable list,
  selected card (insight first, actions: Open, Show in Finder, Uninstall, Search online, Notes).
- Login Items: grouped (Open at login / Background agents / Daemons), impact pill, enable switch, detail card,
  boot time history chart.
- Background items: problems first, state pill (running / stopped / disabled / failing), "Changed from the
  app" section with Undo, quick switches, recent problems.
- Processes: tabs, summary cards (CPU, memory, energy, count), list with live sparkline for the selected row,
  context menu actions, Process Analyzer and pin.
- States: Automation permission missing for login items (explain + `SettingsPane.automation`; LaunchAgents
  still listed), App Management permission needed to modify other apps (`SettingsPane.appManagement`), Full
  Disk Access for some leftovers, empty filters, admin cancelled.

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Uninstall app + leftovers | Preview of every path and size | Trash (Put Back) |
| Disable/enable login item or launchd job | Yes for global/daemons (admin), plain toggle for user agents with Undo toast | Journal; Undo |
| Remove login item/agent | Yes | Backup + journal |
| Software update switches, Spotlight indexing | Yes (admin) | Journal; restore script export |
| Quit / force quit / suspend process | Force quit and protected names confirm; protected system processes are refused | Suspend is resumed at app quit; kill is not revertible (stated) |

## Module contributions

- Health checks (group `system`): "Login items" (many high-impact or broken items), "Background items failing"
  (crash loops, missing programs), "Apps needing Rosetta / unsigned apps" (info), "Runaway process" (one
  process > 90 % of a core for minutes, from `ProcessSampler` history).
- Report sections: installed apps summary + list, login items, non-Apple launchd items, top processes.
- Diagnostics: `apps.json`, `launchd-items.json`, `login-items.json`, `processes.txt`.

## Unit tests

`LaunchctlParser` and `LaunchPlist` with fixtures (dictionary and array `KeepAlive`, `ProgramArguments` only,
disabled overrides), `ServiceProblems`, `Leftovers.candidates/isSafe` (never returns shared roots such as
`~/Library/Caches` itself; rejects prefix collisions like `com.foo` vs `com.foobar`), `AppInsight`, app
architecture detection from a Mach-O header fixture, `LoginImpact`, `BootHistory` parsing, `brew outdated`
JSON parser, `ProcessActions.isProtected`, process grouping/tree building, journal record shapes with a fake
command runner, `ServiceKnowledge` lookups.

## Acceptance criteria

- Nothing under `/System` is ever modified; every launchd or login change can be undone from the page and
  from Tools > History.
- Uninstall never deletes a path that fails `Leftovers.isSafe`; everything goes to the Trash.
- The process list stays responsive with 600+ processes and updates at the settings rate.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### SYS-16 Startup Manager -> Login Items & background items list

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Startup.cs + Services/StartupManagerService.cs. Sources: HKCU/HKLM Run keys (with StartupApproved state), extra legacy locations (RunServices, Active Setup, shell service objects, Explorer Run, Winlogon Userinit/Shell), Startup folders (user + all users), Task Scheduler tasks with logon/startup triggers (schtasks, ~12 s, loaded as stage 2 after the fast list is already shown; stale results discarded), and - only with the 'With services' segment - third-party auto-start services (Microsoft services never included). Noise filtered (LooksLikeRealCommand), exe path extracted from quoted/argument/\??\ commands, publisher from file version info (cached). Each entry: name, publisher, command, where (friendly label + exact registry key in tooltip), enabled, impact rating High/Medium/Low/unknown estimated from the size of the program, IsBroken when the target file is missing, IsSystemEntry, 'New' when the file appeared in the last 14 days, measured delay. Grid columns Program / Impact / Measured delay / Where, sorted enabled first, then impact, then name; search by name/publisher/command; 'Apps only / With services' segmented control (Active Setup entries only in the advanced view); counters 'N entries - n on', footer 'n on - n off', High impact count (orange if >0), Broken entries count (red if >0); empty state 'No auto-start apps or services found'; list cached on simple page return; Refresh. Warning once per session when the app is elevated under a different account than the interactive user (Services/AccountMismatchDetector.cs) because HKCU then belongs to the admin.

**macOS mapping**

'Startup' page listing everything that starts at login or boot: (1) Login Items (apps opened at login); (2) per-user LaunchAgents (~/Library/LaunchAgents); (3) all-users LaunchAgents (/Library/LaunchAgents); (4) LaunchDaemons (/Library/LaunchDaemons) - shown only with the 'With background services' segment; (5) app-embedded background items registered through SMAppService / Background Task Management; (6) legacy mechanisms: cron jobs, login/logout hooks, 'Reopen windows when logging back in'. Apple's own /System/Library items are never listed here. Each entry: display name (from the owning app when resolvable via AssociatedBundleIdentifiers / path containment), developer (code-signing team), command (Program/ProgramArguments), where (friendly label + plist path tooltip), enabled (plist Disabled key + launchd disabled database + BTM state), runs at load vs on demand, impact (see boot-time entry: CPU time since launch and resident size, falling back to bundle size), Broken when the executable is missing, 'New' when the plist/executable was created in the last 14 days. Same sort, search, counters, footers, empty state and cache. Fast user switching note replaces the account-mismatch warning (the app always acts on the console user).

**APIs and commands**

PropertyListSerialization over the three launchd folders (Label, Program, ProgramArguments, RunAtLoad, KeepAlive, Disabled, StartInterval, AssociatedBundleIdentifiers, LimitLoadToSessionType); /bin/launchctl print-disabled gui/<uid> and system (verified unprivileged); /bin/launchctl print gui/<uid> for loaded state; Login Items via Apple Events to System Events ('get the properties of every login item': name, path, hidden); /usr/bin/sfltool dumpbtm for the authoritative Background Task Management list incl. SMAppService items (disposition flags enabled/allowed, developer name, team id, parent identifier) - needs root; embedded helpers discoverable unprivileged by scanning /Applications/*.app/Contents/Library/{LoginItems,LaunchAgents,LaunchDaemons}; /usr/bin/crontab -l; CFPreferences com.apple.loginwindow (LoginHook, LogoutHook, TALLogoutSavesState); SecStaticCode for the developer; proc_pidpath / FileManager for target checks.

**Privileges**

none for LaunchAgents/Daemons plists, disabled DB and embedded-helper scan. Automation consent (TCC prompt 'control System Events') for classic Login Items. admin-once (osascript 'with administrator privileges') for sfltool dumpbtm - optional enrichment; degrade without it.

**Notes**

On this Mac /Library/LaunchDaemons has 16 third-party daemons (MDM, security agent, updaters) - on managed Macs mark items delivered by configuration profile/MDM as 'managed by your organisation' and do not offer to disable them.

### SYS-17 Startup entry detail card, enable/disable, remove with backup

Feasibility: **partial**

**SMD Win behaviour**

MainWindow.Startup.cs ShowStartupDetail: 'Selected' card with name, pill ('File not found' red / High impact orange / Medium / Low / Impact unknown), plain explanation text per case (broken: 'does nothing and can be removed'; high impact: 'still opens normally when you click it - turning it off only stops the automatic start'; system entry: 'usually best left on'; default: 'turning it off does not uninstall it'), command, publisher, file ('found - size' / 'missing'), where, status ('On at start' / 'Off'), notes 'kept in a backup folder' and 'changes apply at the next sign-in'. Buttons and context menu: Disable at start / Enable at start (toggle also inline in the row), Remove entry, Open folder. Double-click asks for confirmation before toggling. StartupManagerService.SetEnabled: registry Run entries via StartupApproved; entries Windows does not honour (Active Setup, Winlogon, shell extensions) are not switchable at all; services remember their exact original start type incl. Delayed Start (Services/StartupOriginalStateStore.cs) and restore it on re-enable. After a toggle the list is re-read and a program that re-adds itself (Edge 'Startup boost') is explained rather than silently shown on again. Remove never deletes irreversibly: shortcuts are moved to a backup folder and deleted registry values saved to a file ('Removed entries'). Extra buttons: Task Manager, msconfig. Footer text 'Disabling startup programs does not uninstall them.'

**macOS mapping**

Same card and texts adapted ('Starts automatically when you log in. Turning it off here does not uninstall it.'). Enable/Disable per type: user LaunchAgent -> launchctl disable/enable gui/<uid>/<label> plus bootout/bootstrap so it takes effect now; /Library LaunchAgent -> same in the gui domain (no root); LaunchDaemon -> launchctl disable/enable system/<label> + bootout/bootstrap (admin prompt); classic Login Item -> remove via System Events while saving {path, hidden} so Enable re-adds it; SMAppService/BTM items of other apps -> cannot be switched by another app: button becomes 'Open Login Items settings'; Apple and MDM-managed items -> not switchable (explained). Original state (plist Disabled key, disabled-DB entry, loaded or not) saved per item before the first change and restored exactly. After a toggle re-read and explain self-reinstalling items (e.g. Google/Microsoft updaters re-register their agents on next app launch). Remove: move the plist to ~/Library/Application Support/Mac Checkup/Removed Startup Items/ (with original path recorded) after bootout - restorable from a 'Removed entries' list; never rm. Broken entries explained and removable. Confirm on double-click. Buttons: Reveal in Finder, Activity Monitor, Login Items settings.

**APIs and commands**

/bin/launchctl enable|disable|bootout|bootstrap <domain>/<label> [plist]; NSAppleScript to System Events ('delete login item', 'make new login item at end with properties {path:..., hidden:...}'); FileManager.moveItem for backups (admin shell 'mv' for /Library paths via osascript do shell script ... with administrator privileges, arguments passed with 'quoted form of'); JSON store for original states and removed entries; NSWorkspace.open for x-apple.systempreferences:com.apple.LoginItems-Settings.extension and Activity Monitor.

**Privileges**

none for user-domain items; admin-once per change for system-domain daemons and for moving plists out of /Library; Automation consent for Login Items.

**Notes**

Partial because third-party SMAppService items can only be toggled by the user in System Settings. Verify at implementation time that 'launchctl disable gui/<uid>/<label>' needs no elevation on macOS 27 (expected: it does not for the caller's own GUI domain).

### SYS-18 Boot time history and 'what slowed the start'

Feasibility: **partial**

**SMD Win behaviour**

Services/BootTimeService.cs reads Diagnostics-Performance event 100 (last 10 boots): total boot ms, MainPath ('Windows part': kernel + drivers + boot-critical services; firmware POST is not measurable), PostBoot ('After sign-in'), time spent waiting at the sign-in screen (already excluded). MainWindow.Startup.cs LoadBootTimeAsync/BuildBootHistoryChart: summary 'Last boot / Average / Slowest', a column chart old->new with blue below average and orange above, dotted average line, date under each column, tooltip with both parts, a note 'Windows marked the last start as slower than usual', Refresh, friendly 'not available' state when the log is disabled. Services/StartupDelayService.cs reads events 101/102/103 (app / driver / service 'took longer than usual to start', DegradationTime) for 30 days - largest delay per file, count, last time - shown as the 'Measured delay' column and in the summary card 'What slowed the start' ('program/service/driver - measured by Windows - 3 days ago'). Summary card (MainWindow.SoftwareSummaries.cs) when nothing is selected: 'What slowed the start', 'Suggestions' ('N programs slow the start noticeably ... turning them off is reversible'; 'N broken entries - the file no longer exists' with a 'Clean' link and confirmation), 'Added recently' (pill New).

**macOS mapping**

Boot time card: for each recent boot show 'Until login window' and 'Login to desktop ready', last/average/slowest, same chart. macOS has no built-in boot performance log, so: derive past boots from the unified log (kernel boot marker -> loginwindow started -> user session/Dock/Finder launched) within log retention, and persist every measured boot in the app's own history so the chart grows over time; show 'history starts when Mac Checkup first ran' when short. 'What slowed the start' analog: for login-time items measure, on the current session, each startup item's process start time relative to login, CPU time consumed in its first minutes and footprint, and rank them (labelled 'measured by Mac Checkup'); Measured column shows CPU seconds at login instead of a Windows delay. Same summary card: suggestions for heavy items (reversible), broken entries with 'Clean' (moves them to backup after confirmation), 'Added recently'.

**APIs and commands**

sysctl kern.boottime; /usr/bin/log show --predicate 'process == "loginwindow" OR (process == "kernel" AND eventMessage BEGINSWITH "Darwin Kernel Version")' --style ndjson over the retention window (boundaries by bootUUID field); NSWorkspace/NSRunningApplication.launchDate for Dock/Finder; libproc proc_pidinfo(PROC_PIDTBSDINFO).pbi_start_tvsec for process start times; proc_pid_rusage (ri_user_time + ri_system_time, ri_phys_footprint) for same-user processes, /bin/ps -axo pid,lstart,time,rss,comm (setuid root, verified) for root daemons; JSON history file.

**Privileges**

none (admin-group user for log show).

**Notes**

The exact loginwindow log lines to anchor on must be chosen empirically on macOS 27; firmware/iBoot time before the kernel is not measurable (same caveat as POST on Windows). Per-item 'slowed the start' is an estimate by the app, not an OS measurement - say so in the UI.

### SYS-19 Windows Services page -> launchd agents and daemons

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.AppsServices.cs, MainWindow.Apps.cs, Services/WinServicesService.cs. Three views via segmented control: 'Key services' (curated known list with friendly descriptions), 'Non-Microsoft' (not under System32 / not Microsoft-signed - what msconfig's 'Hide all Microsoft services' leaves; 'the first place to look when a PC behaves oddly'), 'All services'. Grid: Service, Status, Start (type), Risk; search; current selection kept on reload. Selected card: display name, internal name, description (dictionary text, else WMI text, else 'No description provided by Windows'), advice by risk level - 'no' (needed by Windows or security - keep), 'safe' (safe to set Manual/Disabled, can be turned back on), other ('change only if you know this PC does not need it') - with a coloured risk pill, status, start type, publisher, file path, 'Depends on' and 'Needed by' (read from the SCM in the background, discarded if the selection changed). Buttons: Start (disabled when running or Disabled), Stop, start-type buttons Automatic / Manual / Disabled (current one highlighted), 'services.msc'. Every change needs confirmation (ConfirmServiceChange) and is logged. A hard-coded CriticalServices set can never be stopped or disabled regardless of UI input. Delayed-start flag preserved when restoring Automatic.

**macOS mapping**

'Background services' page listing launchd jobs. Views: 'Key services' (curated, explained list of well-known macOS daemons/agents: Spotlight mds, Time Machine backupd, softwareupdated, bluetoothd, cupsd, sharingd/AirDrop, photoanalysisd, cloudd/bird (iCloud), mDNSResponder, coreaudiod, WindowServer, etc.), 'Non-Apple' (labels not starting com.apple. and plist outside /System - the first place to look), 'All'. Columns: Service (friendly name + label), Status (Running with PID / Not running / last exit code), Starts (At boot/login - Keep alive / On demand / Disabled), Risk. Selected card: friendly name, label, description (dictionary, else derived from owning app, else 'No description provided'), advice by risk (Apple system = 'needed by macOS - keep it as it is'; third-party = 'change only if you know you do not need it'; curated safe list = 'safe to turn off, can be turned back on'), status, start mode, developer (signing team), program path, domain (system / user), instead of dependencies: 'Provides' (MachServices, sockets), 'Triggered by' (WatchPaths, StartInterval/StartCalendarInterval, QueueDirectories) and owning app. Buttons: Start (kickstart), Stop, Enabled / Disabled (two states - launchd has no 'Manual'; on-demand is defined by the job itself), 'Activity Monitor'. Confirmation + change log for every change; a protected set (all com.apple.* security/system-critical jobs, and by default every com.apple.* label not on the curated safe list, plus MDM/security-agent jobs) can never be stopped or disabled, enforced in the service layer.

**APIs and commands**

/bin/launchctl print system and print gui/<uid> (verified unprivileged: 442 system services listed) parsed for label, state, pid, 'last exit code', 'runs', 'spawn type'; /bin/launchctl list (user domain: PID, last exit status, label); /bin/launchctl print-disabled; plist parsing of /System/Library/Launch{Daemons,Agents}, /Library/Launch{Daemons,Agents}, ~/Library/LaunchAgents; actions: launchctl kickstart [-k] <domain>/<label>, launchctl kill SIGTERM <domain>/<label> or bootout, launchctl enable|disable; SecStaticCode for developer; proc_pidpath.

**Privileges**

none for listing and for user-domain (gui/<uid>) jobs; admin-once per action (osascript with administrator privileges) for system-domain start/stop/enable/disable.

**Notes**

KeepAlive jobs restart immediately after Stop - the card must say so ('macOS restarts this service by itself; use Disable to keep it off'). SIP prevents disabling many Apple system daemons even as root; treat those as protected rather than failing. Three start types collapse to two.

### SYS-20 Service recent problems and 'Changed from the app' with Undo

Feasibility: **full**

**SMD Win behaviour**

Services/ServiceProblemsService.cs: Service Control Manager events from the last 7 days - 7031/7034 (stopped unexpectedly) and 7000/7009/7011/7022/7023/7024 (did not start / failed) grouped per service and kind, newest first, max 6. views/MainWindow.SoftwareSummaries.cs DrawServicesSummary (shown when no service is selected): 'Recent problems' rows (service, 'stopped unexpectedly'/'did not start' - 'N times' - time ago, pill Crashed/Did not start, click selects the service), 'Changed from SMD Win' rows from Services/ServiceChangeLog.cs (Data\service-changes.json: name, display name, from -> to, date; a second change keeps the first 'from' so Undo returns to the pre-SMD state; Undo link per row, removes the entry on success, warns when admin rights are missing), 'Services of other makers' ('N services - not part of Windows - n running' with a Show link), or 'No service problems in the last 7 days.' / 'Reading the event log...'. The same change rows also appear in Tools -> History with Undo.

**macOS mapping**

Same summary card. 'Recent problems' from launchd: jobs whose last exit code is non-zero or that were killed by a signal, jobs being throttled/respawned ('Service only ran for N seconds. Pushing respawn out'), jobs that failed to spawn (missing executable, bad plist), and daemon crash reports in DiagnosticReports during the last 7 days, grouped per label with count and last time; pills 'Crashed' / 'Did not start'; click selects the job. 'Changed from Mac Checkup' from service-changes.json with Undo (restores the saved enabled/disabled + loaded state; first 'from' kept). 'Non-Apple services: N - n running' with Show. Green 'No service problems in the last 7 days.' when clean.

**APIs and commands**

/usr/bin/log show --last 7d --style ndjson --predicate 'process == "launchd" AND (eventMessage CONTAINS "exited with abnormal code" OR eventMessage CONTAINS "exited due to" OR eventMessage CONTAINS "Pushing respawn out" OR eventMessage CONTAINS "Could not find and/or execute program")'; launchctl print <domain>/<label> ('last exit code', 'runs'); DiagnosticReports scan by process name; Codable JSON store with atomic writes.

**Privileges**

none to read; Undo needs the same privilege as the original change (admin-once for system domain).

**Notes**

Exact launchd message wording should be confirmed on macOS 27 and matched loosely (several variants across releases).

### SYS-21 Service quick switches (Updates, Search index, SysMain, Telemetry)

Feasibility: **partial**

**SMD Win behaviour**

views/MainWindow.ServiceToggles.cs: 'Quick switches' card ('Common changes, one click each - all reversible') with toggle switches: Updates (Windows Update, see blocking entry), Search index (WSearch - 'Indexes files for fast search'), SysMain ('Preloads the apps you use often'), Telemetry (DiagTrack + related - 'Sends usage data to Microsoft'), 'Pause feature updates'. Switch state is synced from the start type, not the running status; the Updates switch asks the blocker for its real state; labels refreshed after any change or Undo; each toggle goes through ToggleServiceFull/ToggleTelemetryFull (stop + set start type, record in ServiceChangeLog).

**macOS mapping**

Quick switches card with Mac equivalents, each showing the real current state, confirmed, logged and revertible: 'Automatic updates' (see macOS update entry); 'Spotlight indexing' (off = no file search results; shown per volume state); 'Share Mac Analytics' (diagnostics & usage data sent to Apple and to app developers); 'App preloading (SysMain)' shown as a disabled row with a one-line explanation that macOS manages memory compression and app caching itself and there is nothing to switch; 'Stay on this macOS version' informational row (see update entry). Rows are disabled with 'Managed by your organisation' when a configuration profile/MDM controls them.

**APIs and commands**

Spotlight: /usr/bin/mdutil -s / (status, unprivileged) and mdutil -i on|off / (root). Analytics: read /Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist keys AutoSubmit and ThirdPartyDataSubmit; write via 'defaults write' as root. Managed detection: /usr/bin/profiles status -type enrollment (verified: reports MDM enrollment on this Mac), CFPreferencesAppValueIsForced(key, domain).

**Privileges**

admin-once per switch change (osascript with administrator privileges); reading state needs none.

**Notes**

SysMain has no analog; Spotlight and Analytics are close analogs. Turning Spotlight off also breaks search inside Mail/Finder - say so in the confirmation, like the Windows text does for Start/Explorer/Outlook.

### SYS-22 Windows Update blocking (on/off, pause, stay on this version, restore script)

Feasibility: **partial**

**SMD Win behaviour**

Services/WindowsUpdateBlocker.cs + MainWindow.ServiceToggles.cs ToggleWindowsUpdate_Click / BlockCurrentWinVersion_Click. Turning updates off no longer disables services (that broke Settings with error 0x80070422); instead: (1) 'Pause updates' stretched to 10 years (FlightSettingsMaxPauseDays + pause dates) so Settings shows 'Updates paused until...'; (2) group policy NoAutoUpdate=1 and no forced restart with a signed-in user; (3) previous values saved once (a second 'off' must not overwrite them) and restored exactly on 'on'; a self-elevating Restore-WindowsUpdate.bat plus state JSON written to C:\ProgramData\SMDWin so updates can be restored without SMD Win; PCs blocked by the old service-disable method are migrated first. Each step returns a StepResult (step, ok, critical, detail). RestartPending() detects updates installed before the block that still ask for a restart and the UI says so ('or it looks as if the block did not work'). PausedUntil shown. 'Pause feature updates' button blocks upgrading past the current Windows version (TargetReleaseVersion policy, 3 values; unblock deletes all 3) with tooltip 'No feature upgrades. Security updates still install.' and the pinned version displayed. README table: restore script stays on the PC.

**macOS mapping**

'macOS updates' control. Off = stop macOS from checking, downloading and installing updates by itself: set AutomaticCheckEnabled, AutomaticDownload, AutomaticallyInstallMacOSUpdates to false and App Store AutoUpdate to false; by default leave 'Security Responses and system files' (ConfigDataInstall, CriticalUpdateInstall - XProtect/Gatekeeper data) ON with a separate, clearly warned checkbox. Original values of every key saved once to /Library/Application Support/Mac Checkup/software-update-original.json and a standalone restore script written next to it (restore-macos-updates.command, works without the app, asks for the admin password). On = restore exactly the saved values. Step results reported per key. Show a pending-update notice when an update is already downloaded/staged ('this update was prepared before automatic updates were turned off'). 'Stay on this macOS version' row: informational - macOS never installs a new major version without the user agreeing, and deferring the upgrade offer is only possible through MDM; shows current version and whether a major upgrade is being offered. If the Mac is MDM/DDM-managed (enrollment detected, or DDM enforcement keys present) the whole control is read-only with 'Updates are managed by your organisation'.

**APIs and commands**

Read: CFPreferencesCopyValue / defaults read /Library/Preferences/com.apple.SoftwareUpdate (verified keys present here: AutomaticDownload, AutomaticallyInstallMacOSUpdates, ConfigDataInstall, CriticalUpdateInstall, DDM* keys) and /Library/Preferences/com.apple.commerce (AutoUpdate); /usr/sbin/softwareupdate --schedule (verified: prints 'Automatic checking for updates is turned on'). Write (root): softwareupdate --schedule on|off; defaults write /Library/Preferences/com.apple.SoftwareUpdate <key> -bool <v>; defaults write /Library/Preferences/com.apple.commerce AutoUpdate -bool <v>. Pending updates: softwareupdate -l (network, slow - run on demand). Managed check: profiles status -type enrollment; CFPreferencesAppValueIsForced.

**Privileges**

admin-once for Off and admin-once for On (single osascript 'do shell script ... with administrator privileges' running one generated script that applies all keys and writes the state file and restore script).

**Notes**

There is no true 'block' on macOS: the user can still install manually and Apple can still push Rapid Security Responses if those two keys stay on. A 10-year pause and per-version pinning do not exist locally. This Mac is DEP/MDM enrolled with DDM-enforced updates, so it is a live test case for the 'managed' read-only state. Do not attempt softwareupdate --ignore (removed for unmanaged Macs).

### SYS-23 Installed Applications list, filters and summary

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Apps.cs, MainWindow.AppsServices.cs, Services/AppsService.cs, AppSizeEstimator.cs. Reads uninstall registry entries (skips Windows components/updates), fixes install dates rewritten by updaters (the program folder's creation date becomes 'installed', the registry date 'updated'), driver packages recognised and kept in their own 'Drivers - N' filter (hidden when none) and out of all counts. Sizes: declared EstimatedSize, else measured in the background from the install folder (cached per folder with its last-change stamp in app-sizes.json; skips drive roots, Windows, Program Files itself, user profiles; gives up above 300 000 files or 20 s) and marked as estimated. Top stats: installed programs count, total GB used, installed in the last 30 days, possibly unwanted (orange only if >0). Filter chips: All, Large (1 GB+), Recent (30 days, newest first), Possibly unwanted (name matches a list of bloat hints - 'common preinstalled trials, vendor utilities and promo apps - a hint for the technician, not a rule'), Unused (not started for 90+ days, longest unused first), Updates, Drivers. Search by name or publisher with a clear button. Table: Application (icon or coloured initial tile, note marker), Version, Installed, Size with a proportional size bar; default sort by size; subtitle 'N programs - X GB'. Summary card when nothing is selected: 'Largest', 'Installed recently' (pill New), 'Possibly unwanted - N' (pill 'Check it'). Buttons: Reload, 'Programs & Features'.

**macOS mapping**

'Applications' page. Scan /Applications (incl. Utilities and one level of vendor subfolders), ~/Applications, /Applications/Setapp etc.; /System/Applications listed separately as 'Part of macOS' (excluded from counts and not removable). Per app: name, bundle id, version (CFBundleShortVersionString), developer (signing team), source (Mac App Store receipt / identified developer / unsigned), architecture (Apple Silicon, Universal, Intel-only = needs Rosetta, iOS app), installed date (date added) and updated date (bundle modification), size on disk measured in the background and cached per bundle with its modification stamp. Stats and chips: All, Large (1 GB+), Recent (30 days), Possibly unwanted (Mac hint list: known scareware/'cleaner' and adware names, trial antivirus, browser toolbars/updaters left without their app - worded as a hint, not a rule), Unused (90+ days), Updates, and 'Intel-only' replacing the Windows 'Drivers' chip (hidden when none). Same search, table with size bars, default sort by size, and the same three-part summary card. Buttons: Reload, 'Open Applications folder'.

**APIs and commands**

FileManager enumeration of *.app + Bundle(url:).infoDictionary; URLResourceValues (.addedToDirectoryDateKey, .contentModificationDateKey, .totalFileAllocatedSizeKey via FileManager.enumerator for bundle size); Spotlight attributes via MDItemCreate/MDItemCopyAttribute or NSMetadataQuery (kMDItemLastUsedDate, kMDItemUseCount - verified present for Safari on this Mac, kMDItemDateAdded); NSWorkspace.shared.icon(forFile:); Mach-O header / Bundle.executableArchitectures for architecture; _MASReceipt/receipt presence for App Store; SecStaticCodeCopySigningInformation for team name. (system_profiler SPApplicationsDataType -json gives obtained_from/arch_kind/signed_by too but takes 10+ s - use only as a cross-check.)

**Privileges**

none

**Notes**

kMDItemLastUsedDate is missing when Spotlight indexing is off or the app was never launched by LaunchServices - then show a dash with the reason in a tooltip (the SMD rule: what cannot be found stays '-', never a guess) and exclude the app from 'Unused'.

### SYS-24 Selected application card: insight, actions, notes

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.AppDetail.cs + Services/AppInsight.cs + AppNotesStore.cs. 'Selected' card: icon (fallback coloured square with the initial), name, pill, publisher, version, 'Installed' (first install, with 'updated' date next to it), 'Installed for', Size (what the installer reported) and 'On disk' (real folder size read in the background within a 5 s budget; 'at least X' when partial; null for shared folders), 'Last run' (from Prefetch file times), 'Running now' (processes started from the program folder, count; click jumps to Process Monitor), 'Starts with Windows' (matches Startup Manager entries from the program folder; row is a link to Startup Manager), Signature of the main exe (signed / untrusted / unsigned via Services/FileSignatureService.cs + AuthenticodeVerifier.cs), Location, Uninstaller, Registry key. Stale background results are discarded if another program was selected meanwhile. Actions: Uninstall, 'Change / Repair' (runs the installer's modify command), Open folder, Search online, 'More...' menu: Copy details, Open in Registry Editor (writes regedit's LastKey then starts it), Check for a newer version (web search), context menu 'Update with winget'. 'Note' box: a free-text technician note per program, saved automatically on focus loss/selection change to app-notes.json keyed by name + publisher (survives updates; atomic write; empty note deletes); programs with a note get a marker in the table.

**macOS mapping**

Same card: icon, name, pill (App Store / Identified developer / Unsigned / Intel-only), developer, version + build, Installed and Updated dates, 'Installed for', 'On disk' (bundle size) plus 'Data' (size of its support folders found by bundle id, read in the background with a time budget), 'Last opened' (Spotlight last-used date), 'Running now' (click -> Processes page filtered to the app), 'Opens at login' (link to Startup page when a login/background item belongs to this app), Signature (valid Developer ID + notarized / App Store / ad-hoc / unsigned / damaged), Architecture, Location, Bundle identifier. Actions: Uninstall (see next entry), Reveal in Finder, Search online, 'More...': Copy details, 'Show app data folders' (replaces Open in Registry Editor: reveals ~/Library/Application Support/<id>, Containers, Preferences plist), 'Check for a newer version' (App Store page for store apps, Sparkle/Homebrew result otherwise, else web search). 'Change / Repair' has no macOS equivalent - omitted (for App Store apps offer 'Open in App Store' to reinstall). Notes box identical, stored in app-notes.json keyed by bundle id (fallback name + developer), atomic writes, marker in the table.

**APIs and commands**

NSWorkspace.shared.runningApplications (bundleURL match) + proc_pidpath prefix match for helper processes; Security.framework: SecStaticCodeCreateWithPath, SecStaticCodeCheckValidity(kSecCSCheckAllArchitectures | strict), SecCodeCopySigningInformation, SecAssessmentCreate (or /usr/sbin/spctl -a -vv -t exec <app>) for Gatekeeper/notarization status; NSWorkspace.activateFileViewerSelecting; macappstore:// URLs; NSPasteboard; Codable JSON with replaceItemAt for atomic writes.

**Privileges**

none. Reading sizes inside ~/Library/Containers of other apps can trigger the macOS 'access data from other apps' consent or be denied without Full Disk Access - then 'Data' shows a dash with the reason.

**Notes**

Change/Repair and Registry Editor are the two sub-features with no counterpart; everything else maps.

### SYS-25 Uninstall with leftovers clean-up

Feasibility: **full**

**SMD Win behaviour**

MainWindow.AppsServices.cs UninstallApp_Click + Services/AppsService.Uninstall + MainWindow.AppsPlus.cs. Uninstall asks for confirmation (the toolbar button stays neutral; red appears only on the confirm action), runs the program's own uninstaller, then WatchUninstallAsync waits up to 20 minutes for the uninstall key to disappear and looks for leftovers (FindLeftovers): the install folder, folders named after the program (or maker\name) under Program Files / AppData / LocalAppData / ProgramData, and the same names under HKCU/HKLM\Software. Safety rules: the maker folder only when no other installed program has that maker; folders of programs sharing the same name start are kept; nothing inside the Windows folder is ever proposed; shared folders and big system makers' folders never proposed; a key inside another found key is removed with it. Leftovers are shown with sizes and removed only after confirmation: folders go to the Recycle Bin, registry keys are exported to a .reg backup first. 'Programs & Features' button opens the Windows applet.

**macOS mapping**

Uninstall = confirmation, quit the app if running, move the .app to the Trash (recoverable), then show leftovers found by bundle identifier and exact app name: ~/Library/Application Support/<id|name>, ~/Library/Caches/<id>, ~/Library/Preferences/<id>.plist (+ ByHost), ~/Library/Containers/<id>, ~/Library/Group Containers/<team>.<group> (only when no other installed app shares that team/group), ~/Library/Saved Application State/<id>.savedState, ~/Library/HTTPStorages/<id>, ~/Library/WebKit/<id>, ~/Library/Logs/<name>, ~/Library/LaunchAgents plists whose program lived in the app, and system-wide items /Library/Application Support/<name>, /Library/LaunchDaemons|LaunchAgents plists and /Library/PrivilegedHelperTools/<id>* belonging to the app, plus installer receipts (pkgutil). Safety rules ported: never propose anything under /System, never a whole vendor folder when another installed app shares the vendor, never Apple (com.apple.*) data, exact-id matches only (no fuzzy substring matches). Leftovers listed with sizes, unticked system-wide items by default, removed only after confirmation by moving to the Trash (system-wide ones via one admin prompt into a dated backup folder). Apps with a vendor uninstaller (detected by an 'Uninstall*.app' or uninstall script next to/inside the bundle) get a hint to use it first. Apps under /System/Applications cannot be removed (button disabled, explained).

**APIs and commands**

NSRunningApplication.terminate(); FileManager.trashItem(at:resultingItemURL:) or NSWorkspace.shared.recycle; for root-owned bundles fall back to Finder via NSAppleScript ('tell application "Finder" to delete POSIX file ...', which shows the system authentication dialog); /usr/sbin/pkgutil --pkgs / --pkg-info / --files and --forget (root) for receipts; launchctl bootout before moving plists; FSEvents/DispatchSource not needed since the app performs the move itself.

**Privileges**

none for user-owned apps and ~/Library leftovers; macOS 'App Management' consent (TCC, macOS 13+) is requested the first time another developer's app bundle is modified/deleted; admin-once for root-owned apps (Finder prompt) and for /Library leftovers; Automation consent if the Finder route is used.

**Notes**

Everything is recoverable from the Trash - stronger than the Windows flow. Mac App Store apps are owned by root:wheel, so expect the admin prompt for them.

### SYS-26 Application updates (winget) and Unused detection

Feasibility: **partial**

**SMD Win behaviour**

MainWindow.AppsPlus.cs. Updates: once per session, in the background, runs 'winget upgrade' and parses the table by column positions taken from the header line (so localized headers do not matter): name, id, installed, available. Matches rows to installed programs by name with the installed version as confirmation. 'Updates' chip lists programs with a newer version; context menu 'Update with winget' updates one; 'Update all' button appears only in the Updates filter when the list is non-empty and winget is not busy. The whole feature is hidden when winget is not on the PC. Unused: last start for every program from Prefetch (AppInsight.LastRunOnly; 'Known' only when the program has a main exe and Windows keeps prefetch files); 'Unused' = not started for 90+ days.

**macOS mapping**

Updates from three sources, merged per app: (1) Homebrew casks - only when brew exists (present at /opt/homebrew/bin/brew on this Mac): 'brew outdated --cask --greedy --json=v2' matched to apps by cask artifact name/bundle path; 'Update' runs 'brew upgrade --cask <token>', 'Update all' runs them sequentially with progress; (2) Sparkle - apps whose Info.plist has SUFeedURL: fetch the appcast and compare versions; action = open the app (its own updater) or the download page; (3) Mac App Store apps: no public per-app API - show 'Open App Store updates' (macappstore://showUpdatesPage). Updates chip and 'Update all' (Homebrew items only) behave as on Windows; the chip is hidden when no source is available. Unused = kMDItemLastUsedDate older than 90 days (unknown when the attribute is missing).

**APIs and commands**

Process /opt/homebrew/bin/brew (also check /usr/local/bin/brew) with HOMEBREW_NO_AUTO_UPDATE=1 and JSON output; URLSession for Sparkle appcast XML (XMLParser, sparkle:version / sparkle:shortVersionString); NSWorkspace.open(macappstore://showUpdatesPage); MDItemCopyAttribute(kMDItemLastUsedDate).

**Privileges**

none (Homebrew must not run as root).

**Notes**

Network use: Homebrew already contacts its API on 'outdated'; Sparkle appcast checks contact each vendor's server - this is the same kind of feature as winget but more hosts, so run it only when the user opens the Updates chip or presses 'Check for updates', and list it in the privacy table. App Store update detection is deliberately not attempted (mas is not installed and uses private APIs).

### SYS-27 Process Monitor: live list, tabs, summary cards

Feasibility: **partial**

**SMD Win behaviour**

views/MainWindow.Processes.cs + Services/ProcessMonitorService.cs. Header 'Live - what is using the computer right now'. Four top cards (CPU %, Memory %, Disk KB/s, Network KB/s), each with a mini line chart (one point per second while the page is open, time window chosen by right-click and shared with the process details) and the biggest consumer for that resource (the I/O one is named 'I/O' because it includes network and pipes). Tabs Apps / Background / All: Apps = processes owning a visible top-level window, each row including its helper processes summed ('- N processes'; a windowless process joins its nearest windowed ancestor, but shells/system hosts never adopt other programs); helpers then leave Background. Columns: Process (icon, description, 'NEW' badge = first time seen on this computer, from Services/KnownProcessesService.cs known_processes.json, seeded silently on first run), PID, CPU, Memory (private working set like Task Manager), I/O, Network, (GPU % per process from the GPU Engine counters when available); numeric sorting with direction toggle and header indicators; search by name, publisher or PID; refresh-interval chips; first load asks for 20 processes then 50; total CPU uses the same 'utility' measure as Task Manager and per-process values are scaled to it; first reading falls back to the sum of the list. Unsigned executables are marked (signature checked with a per-tick budget and cache so the first refresh does not freeze; the app's own unsigned exe is not flagged). System processes marked; parent shown as 'PID X (ended)' when gone. 'light' snapshot mode for Dashboard/Stress cards skips GPU and network. Button 'Task Manager'. Footer 'Sorted by CPU - right-click for actions - double-click: analyze'. Stress page shows top processes grouped by exe and labels itself 'SMDWin (stress test)' while a test runs (MainWindow.StressProcesses.cs).

**macOS mapping**

'Processes' page, same layout: four cards (CPU %, Memory used/pressure, Disk MB/s, Network KB/s) with 1 Hz mini charts and biggest consumer; tabs Apps / Background / All where Apps = NSRunningApplication with activationPolicy .regular, each row summing its helpers (XPC services, renderers, GPU helpers grouped by bundle containment and parent chain; launchd/loginwindow/Finder/Dock never adopt). Columns: Process (icon, friendly name, NEW badge from known_processes.json keyed by executable path + team id, seeded silently on first run), PID, CPU %, Memory (physical footprint - the number Activity Monitor shows), Disk (read+write bytes/s), Network, and 'Energy' (per-process power from the kernel's billed energy counters) instead of GPU %, which macOS does not expose per process. Same sorting, search (name, developer, PID), refresh chips, staged first load, signature marking (unsigned / ad-hoc, with a per-tick verification budget and cache; the app's own ad-hoc signature is not flagged), system processes marked (com.apple platform binaries), parent 'PID X (ended)'. Light snapshot mode for other pages. Button 'Activity Monitor'. Mac Checkup labels itself '(stress test)' while a test runs.

**APIs and commands**

libproc: proc_listallpids, proc_pidpath (verified to work for root processes unprivileged), proc_pidinfo(PROC_PIDTBSDINFO / PROC_PIDTASKALLINFO), proc_pid_rusage(RUSAGE_INFO_V4/V6: ri_user_time, ri_system_time, ri_phys_footprint, ri_diskio_bytesread/byteswritten, ri_billed_energy / ri_energy_nj, ri_pkg_idle_wkups) - verified here that proc_pid_rusage on a root process (pid 1) fails with EPERM without root, so use it for same-user processes and fall back for the rest to /bin/ps -axo pid,ppid,uid,pcpu,rss,time,comm (setuid root, verified) and one /usr/bin/top -l 2 -n 0-style sample (top is setuid root, verified) for memory/power columns. Totals: host_processor_info (CPU), host_statistics64 + sysctl hw.memsize and kern.memorystatus_vm_pressure_level (memory), IOKit IOBlockStorageDriver 'Statistics' (disk bytes), getifaddrs if_data (network). Per-process network: /usr/bin/nettop -P -L 1 -x -J bytes_in,bytes_out (not setuid; verify it runs unprivileged) or sampling deltas. Apps: NSWorkspace.shared.runningApplications. Signature: SecCodeCopyGuestWithAttributes(kSecGuestAttributePid) + SecCodeCheckValidity + SecCodeCopySigningInformation.

**Privileges**

none; root-owned processes show CPU/memory through the setuid tools but no disk-I/O/energy detail (dash with tooltip 'needs administrator').

**Notes**

Partial only for per-process GPU % (no public API on Apple Silicon; replaced by Energy) and for I/O detail of root processes. Apple Silicon CPU % should be computed against all cores (P+E) like Activity Monitor's per-process figure (can exceed 100 %).

### SYS-28 Process actions: kill, suspend/resume, location, parent, pin

Feasibility: **full**

**SMD Win behaviour**

MainWindow.Processes.cs context menu: Analyze process, Kill process (confirmation; ProcessMonitorService.KillProcess returns a readable error), Suspend process / Resume process (Services/PausedProcesses.cs: every pause is recorded in memory and in a file in Data, identified by PID + start time so a reused PID is never touched; all paused processes are resumed automatically when SMD Win closes, and at next start if the previous session ended abnormally; pause counts tracked because each suspend needs its own resume), Open file location, Select parent process (scrolls to it or says it ended), Pin as Widget. Double-click = analyze. On the Power page the 'Top consumers' list also offers Details / Analyze / Kill (MainWindow.AppDrain.cs).

**macOS mapping**

Same context menu: Analyze, Quit / Force quit (confirmation; apps get a polite quit first, then force), Pause / Resume (recorded with PID + start time in paused-processes.json; resumed automatically on app quit and at next launch after an abnormal exit; never touches a reused PID), Reveal in Finder, Select parent process, Pin as widget. Root-owned or other users' processes: action offered with an admin prompt for Force quit; Pause not offered for system-critical processes (WindowServer, loginwindow, launchd, kernel_task) with an explanation.

**APIs and commands**

NSRunningApplication.terminate() / forceTerminate(); kill(pid, SIGTERM/SIGKILL); kill(pid, SIGSTOP) / kill(pid, SIGCONT); process identity = pid + proc_pidinfo(PROC_PIDTBSDINFO).pbi_start_tvsec/usec; NSWorkspace.activateFileViewerSelecting([URL(fileURLWithPath: proc_pidpath)]); applicationWillTerminate + launch-time recovery for auto-resume; osascript 'do shell script "/bin/kill -9 <pid>" with administrator privileges' for root processes.

**Privileges**

none for the user's own processes; admin-once for processes owned by root/other users.

**Notes**

SIGSTOP on a GUI app makes macOS show it as 'Not Responding' - mention it in the confirmation.

### SYS-29 Process Analyzer window and pinned process widget

Feasibility: **partial**

**SMD Win behaviour**

views/ProcessAnalyzerWindow.xaml(.cs): per-PID window with the process's real icon, four charts (CPU %, memory MB = private working set, network sent/received KB/s for this process only via ETW with TCP-statistics fallback, disk read/write KB/s) from one point per second kept up to an hour, averages over the displayed window, max/current stat labels, right-click menu to pick the time window (same options for all charts, shared setting), rounded scale labels, loading overlay until the first sample, tabs Modules (loaded modules with path/size, Refresh) and Threads (id, state, start time, CPU time), 'Pin as widget' (brings the existing widget to front if that PID is already pinned; new widgets are offset so they do not stack). Everything is measured by PID from one handle, never by process name (same-name processes like msedge/svchost would otherwise be confused). views/PinnedProcessWindow.xaml(.cs): small always-on-top floating widget per PID with CPU %, RAM, disk read + write and 60 s charts, PID under the name, session maximum for CPU/RAM, draggable, themed, 'Process ended' state (charts stay, widget fades); several widgets can coexist; holding the handle prevents PID reuse confusion.

**macOS mapping**

Analyzer window per PID: icon, name, path, developer; four charts (CPU %, memory footprint MB, network in/out KB/s, disk read/write KB/s) sampled at 1 Hz for up to an hour with the same window menu, averages, max labels and loading state; tabs 'Threads' (thread id, name, state, CPU time, priority) and 'Open files & libraries' replacing Modules (open file descriptors and sockets for same-user processes; loaded libraries when obtainable), plus 'Sample process' button that saves a 3-second call-stack sample for the technician. 'Pin as widget' with the same de-duplication and offset. Pinned widget: floating always-on-top panel per PID (CPU %, memory, disk R/W, 60 s charts, session maxima, 'Process ended' fade), identity checked by PID + start time each tick.

**APIs and commands**

proc_pid_rusage deltas (CPU, footprint, disk I/O); nettop sampling filtered to the PID for network; proc_pidinfo(PROC_PIDLISTTHREADS) + proc_pidinfo(PROC_PIDTHREADINFO) for threads (same-user); proc_pidinfo(PROC_PIDLISTFDS) + proc_pidfdinfo(PROC_PIDFDVNODEPATHINFO / PROC_PIDFDSOCKETINFO) for open files; /usr/bin/vmmap --summary <pid> or /usr/bin/sample <pid> 3 -file <path> for libraries/stack samples (same-user, non-protected processes only); NSPanel with level .floating, styleMask .nonactivatingPanel, isMovableByWindowBackground for the widget; Swift Charts or Canvas for charts.

**Privileges**

none for the user's own processes. Module list / sampling of Apple platform binaries and other users' processes is blocked by SIP/task-port restrictions - show 'not available for system processes'.

**Notes**

Loaded-module listing (the Windows Modules tab) requires a task port and is the weak spot; the open-files tab is the reliable substitute.

