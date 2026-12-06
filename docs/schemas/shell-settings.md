# Implementation schema: shell-settings

Target `ShellFeature` (sources `Sources/ShellFeature/`), tests `ShellFeatureTests` (`Tests/ShellFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Settings page (general, appearance, alerts, widget and menu bar, advanced, sensors, data and reports), reports folder, window screenshot button, notifications toolbar popover, menu-bar sensor items and floating desktop widget, sensor CSV logging, language packs UI, About/update check, Features/licenses windows, first-start notice, log viewer entry, data folder handling, shell behaviours (start at login, close action), developer panel and self-test.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| OV-14 | Reports folder selection (local and network path) | full |
| OV-15 | Window screenshot button | full |
| OV-16 | Settings page structure: single page, search, auto-save, defaults markers | full |
| OV-17 | Settings > General: start at login, close-button action, language, temperature unit, background monitoring, snapshot after stress | full |
| OV-18 | Settings > Appearance: theme, accent colour, transparency, density, animations, sounds | full |
| OV-19 | Settings > Alerts: notifications and temperature limits | full |
| OV-20 | Settings > Widget & tray: desktop widget and notification-area sensor icons | analog |
| OV-21 | Settings > Advanced: sensor access status, read rate, reduce on battery, search provider | analog |
| OV-22 | Settings > Sensors: sensor logging to CSV and sensor data sharing | analog |
| OV-23 | Settings > Data & reports: settings backup (Export / Import / Reset), open log, data folder display | full |
| OV-24 | Localization: English, Romanian, German, French, importable language packs | full |
| OV-25 | About window, version display and update check | full |
| OV-26 | Features window, licenses window and one-time first-start notice | full |
| OV-27 | Logging (app log, swallowed-error counters, log folder) | full |
| OV-28 | Data folder (portable data, layout, migration) | analog |
| OV-29 | App shell: sidebar navigation, search, title-bar tools, keyboard, start-up | full |
| OV-30 | Developer panel, self-test and unknown-hardware report | full |

## Entry points (already scaffolded, keep the names)

- `ShellModule.descriptor` (id `shell-settings`), page `SettingsPage` (`PageID.settings`), windows `about`,
  `features`, `licenses`, `developer`, toolbar entries `screenshot` (order 20) and `notifications` (order 30).
- Localization key prefix: `shell.` (`shell.settings.`, `shell.about.`, `shell.widget.`, `shell.dev.`).
- The app target (frozen) already provides: the main window, sidebar with search and badges, the toolbar
  host, menu commands (About → window `about`, Settings Cmd-, → `PageID.settings`, Refresh Cmd-R, Cancel
  Cmd-.), theme/language environment, SensorHub start/stop and window-visibility throttling. This module adds
  everything else through its descriptor (`onLaunch`, `onTerminate`, toolbar, windows).

## Files to create (inside `Sources/ShellFeature/`)

| File | Content |
|---|---|
| `ShellModule.swift` | Descriptor; `onLaunch`: status items, floating widget, close-button behaviour, welcome notice, sensor logger, update check schedule, crash-recovery of temporary state, data-folder checks. `onTerminate`: flush logger and settings. |
| `Settings/SettingsPage.swift` | Single scrolling page with section anchors, search field that filters rows, auto-save, "changed from default" marker per row with reset-row. Deep-link targets `general`, `appearance`, `alerts`, `widget`, `advanced`, `sensors`, `data`. |
| `Settings/SettingRow.swift`, `Settings/SettingsIndex.swift` | Row component; searchable index (title + keywords per row, pure). |
| `Settings/Sections/General.swift` | Start at login, close-button action, language, temperature unit, background monitoring, snapshot after stress. |
| `Settings/Sections/Appearance.swift` | Theme, accent colour (`AccentPreset` + custom), translucency, density, animations, sounds, chart options, background reacts to problems. |
| `Settings/Sections/Alerts.swift` | Notifications on/off, hide repeated, per-kind switches, CPU/GPU temperature limits (Auto or manual), system notification permission state. |
| `Settings/Sections/WidgetTray.swift` | Menu-bar items and floating widget configuration. |
| `Settings/Sections/Advanced.swift` | Sensor access status (IOReport / HID / SMC with what each provides), read rate (`UpdateSpeed`), reduce on battery, search provider. |
| `Settings/Sections/Sensors.swift` | Sensor logging to CSV, sharing of sensor data to other apps (local file / local HTTP off by default). |
| `Settings/Sections/DataReports.swift` | Reports folder (local or network path, validation), workshop branding fields, settings Export / Import / Reset, open log, data folder display and "Show in Finder". |
| `Shell/StartAtLogin.swift` | `SMAppService.mainApp` register/unregister (only when `AppVersion.isBundled`; otherwise disabled with a note). |
| `Shell/CloseBehavior.swift` | Close button action: quit / keep running in the menu bar (window delegate hook installed from `onLaunch` on the main window, `NSApp.setActivationPolicy(.accessory)` when hidden). |
| `Shell/Screenshot.swift` | Toolbar button: capture the key window (`CGWindowListCreateImage` for own window id or `NSView.cacheDisplay`; no Screen Recording permission needed for own windows), save PNG to `AppPaths.screenshots`, copy to clipboard, toast with Reveal. |
| `Shell/NotificationsButton.swift` | Toolbar bell with unread badge and popover list (`NotificationHub.shared`), mark all read, clear, jump to page. |
| `Shell/MenuBarItems.swift` | The notification-area sensor icons analog: `NSStatusItem`s showing chosen metrics (CPU temp, CPU load, memory, network, battery W, fan) with a menu (open app, pages, quit). |
| `Shell/FloatingWidget.swift` | The desktop widget analog: borderless always-on-top/desktop-level `NSPanel` with selected metrics and sparklines, draggable, position persisted, opacity, click-through option. |
| `Shell/SensorLogger.swift` | CSV logger. |
| `Shell/SensorSharing.swift` | Writes the latest snapshot as JSON to `<data>/sensors-live.json` (atomic) once per interval when enabled. |
| `Shell/LanguagePacks.swift` | Language list from `LanguageStore`, import a pack (validate, copy to `AppPaths.languages`), export English template, show missing-key count. |
| `Shell/UpdateCheck.swift` | Version check against the releases of `AppVersion.updateRepository` (GitHub API). Empty repository → "Update check is not configured" (the scaffold default). |
| `Shell/DataFolder.swift` | Layout check, portable-mode detection display, migration from an older layout, size per sub-folder, clean old logs/reports. |
| `Windows/AboutWindow.swift`, `Windows/FeaturesWindow.swift`, `Windows/LicensesWindow.swift` | About (version, build date, credits to SMD Win, GPL-3.0, links, update check), features overview, licenses. |
| `Windows/WelcomeNotice.swift` | One-time first-start notice (what the app does, privacy: no telemetry, which features use the network) → sets `settings.welcomeShown`. |
| `Windows/DeveloperPanelWindow.swift` (type `DeveloperPanelWindow`), `Dev/SelfTest.swift`, `Dev/UnknownHardwareReport.swift` | Developer panel (opened from About by Option-click or a hidden shortcut), self-test, unknown-hardware report. |

## Types and signatures

```swift
struct SettingEntry: Identifiable, Equatable { var id: String; var section: SettingsSection; var titleKey: String; var keywords: [String] }
enum SettingsIndex {
    static let entries: [SettingEntry]
    static func search(_ query: String, in entries: [SettingEntry], translate: (String) -> String) -> [SettingEntry]   // pure, diacritic-insensitive
    static func isDefault<T: Equatable>(_ keyPath: KeyPath<AppSettings, T>, in settings: AppSettings) -> Bool
}
enum ReportFolder { static func validate(_ path: String) -> ReportFolderState }       // pure where possible: ok, missing, notWritable, networkUnavailable
final class SensorLogger {
    static let shared: SensorLogger
    var isRunning: Bool { get }
    func start(); func stop()
    static func header(for snapshot: SensorSnapshot) -> [String]                       // pure
    static func row(for snapshot: SensorSnapshot, unit: TemperatureUnit) -> [String]   // pure
    static func fileURL(for date: Date) -> URL                                          // logs/sensors-YYYY-MM-DD.csv
    static func shouldRun(settingOn: Bool, testsRunning: Bool, autoDuringTests: Bool) -> Bool   // pure
}
enum MenuBarMetric: String, Codable, CaseIterable { case cpuTemp, cpuLoad, gpuLoad, memory, network, power, fan, battery }
enum MenuBarText { static func text(for metric: MenuBarMetric, snapshot: SensorSnapshot, unit: TemperatureUnit) -> String? }   // pure
struct ReleaseInfo: Codable, Equatable { var tag: String; var name: String; var url: String; var notes: String; var published: Date? }
enum UpdateCheck {
    static func parseLatest(_ json: Data) -> ReleaseInfo?                                // pure (GitHub releases/latest)
    static func isNewer(_ release: ReleaseInfo, than current: String) -> Bool            // uses AppVersion.compare
    static func check() async -> UpdateResult                                            // notConfigured, upToDate, available(ReleaseInfo), failed(String)
}
enum LanguagePackImport { static func validate(_ data: Data) -> Result<LanguagePackInfo, LanguagePackError> }   // pure: JSON object, _meta.code/name, string values, placeholder sanity
struct SelfTestItem: Identifiable, Equatable { var id: String; var title: String; var severity: Severity; var detail: String }
enum SelfTest { static func run() async -> [SelfTestItem] }
enum UnknownHardwareReport { static func build() async -> String }
```

## Data sources and behaviour notes

- All settings are fields of `AppSettings` in `SettingsStore.shared` (see CORE_API). Module-private values
  (menu-bar metric list, widget position/opacity, per-kind alert switches, auto-log during tests, update check
  last date) use `SettingsStore.shared.value("shell-settings.<name>", default:)`.
- Settings auto-save on change (`SettingsStore.update`). Theme, accent, density and language apply live (the
  app root already observes them). Language change sets `languageManuallySet`.
- Sensor logger: subscribes to `SensorHub.shared` (`subscribe()`), appends one CSV row per snapshot to
  `AppPaths.logs/sensors-<date>.csv` (header written once; columns: time, CPU load, E/P load, CPU/GPU/SSD
  temperature, E/P/GPU frequency, CPU/GPU/system power, memory used %, swap, disk read/write, net down/up,
  battery %, battery W, fan RPMs, thermal pressure). Runs when `settings.sensorLogging` is on, or while
  `AppRouter.shared.runningTests` is non-empty and "log during tests" is on. Files older than 30 days are
  removed. The Thermal page only flips `settings.sensorLogging`.
- Sensor sharing is the analog of sharing sensor data with other tools: a local JSON file only; no network
  listener.
- Sensor access status is the analog of the Windows sensor-driver onboarding: no driver is needed on macOS;
  show which sources work (`SensorHub.shared.sources`) and what is missing on this model.
- Update check: only on user request or, when the "check automatically" switch is on, at most once a day;
  GET `https://api.github.com/repos/<repo>/releases/latest` with a generic User-Agent; no identifiers sent.
  Opening the release page is the only action (no self-update).
- Start at login: `SMAppService.mainApp`. Requires the bundled, signed app; show the state from
  `SMAppService.mainApp.status` and a link to `SettingsPane.loginItems`.
- Data folder: `AppPaths.dataRoot` (Application Support, or the portable "Mac Checkup Data" folder next to the
  app). Show the path, size, "Show in Finder", and explain portable mode. Migration: if a legacy folder name
  exists (`~/Library/Application Support/MacCheckup`), offer to move it.
- Sounds: `NSSound` system sounds for alert/test-finished when `settings.sounds` is on.
- Developer panel: live `SensorSnapshot` dump, IOReport channel names (`IOReportSampler.allChannelNames`), SMC
  key dump, swallowed-error counters (`AppLog`), language audit of loaded packs, registry of modules/pages/
  windows/health checks, buttons to post a test notification and to simulate thermal alerts (dev-only).
  Self-test: data folder writable, settings round-trip, each sensor source, each module descriptor sane,
  language packs complete, command runner works (`/usr/bin/true`). Unknown-hardware report: model identifier,
  chip, sensor names without known mapping (`SensorNaming`), SMC keys count, DVFS table sizes — text the user
  can copy into an issue (no serial number).

## UI screens and states

- Settings: sections General, Appearance, Alerts, Widget & menu bar, Advanced, Sensors, Data & reports; search
  shows matching rows across sections with section labels; empty search result state; rows that do not apply
  on this Mac (battery options on desktops) are hidden; rows that need the bundled app say so when running
  from `swift run`.
- Import settings: file picker → validation error state ("This is not a Mac Checkup settings file") → apply.
  Reset asks for confirmation.
- Notification permission denied: explain and link to `SettingsPane.notifications`; in-app list still works.
- About: version/build/date, origin and licence, update state (checking, up to date, available with notes,
  not configured, failed/offline).

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Change any setting | No (auto-save) | Reset-row marker; Reset all (confirmed); Export/Import |
| Start at login | No | Toggle |
| Import settings / language pack | Validation + confirm replace | Previous settings are backed up to `AppPaths.backups` before import |
| Clean old logs/reports in data folder | Preview | Trash |

No admin rights are used by this module.

## Module contributions

- Health check (group `system`): "Mac Checkup setup" (sensor sources available, notifications allowed when
  alerts are on, data folder writable) — severity info at most.
- Report section: none (branding and app version are added by system-info). Diagnostics: `settings.json`
  is provided by system-info; this module adds `self-test.txt` and `unknown-hardware.txt`.

## Unit tests

`SettingsIndex.search` (all four languages, diacritics), default markers, `ReportFolder.validate`,
`SensorLogger.header/row/shouldRun/fileURL` and CSV escaping, `MenuBarText`, `UpdateCheck.parseLatest/isNewer`
with fixture JSON (pre-release tags, `v` prefix), `LanguagePackImport.validate` (bad JSON, missing `_meta`,
non-string values, placeholder mismatch), settings export/import round-trip in the temp data folder, close
action decision table, data-folder size summary on a temp tree, self-test item aggregation.

## Acceptance criteria

- Every option of the Windows settings page exists, is mapped, or is explained as not applicable; search finds
  rows in the current language.
- Menu-bar items and the floating widget update live, cost almost nothing, and survive main-window close when
  the close action is "keep running".
- Sensor CSV logging produces one well-formed file per day and stops cleanly at quit.
- The first-start notice appears once; About credits SMD Win and shows GPL-3.0.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### OV-14 Reports folder selection (local and network path)

Feasibility: **full**

**SMD Win behaviour**

SettingsService.GetEffectiveReportFolder / TestNetworkPathWritable; Settings shows the report folder path with choose and reset buttons (BtnResetReportFolder). Default Data\Reports (migrated away from Desktop); optional network (UNC) folder with 'Test Connection' that writes and deletes a probe file; falls back silently to the local folder when the share is unreachable.

**macOS mapping**

Default ~/Library/Application Support/Mac Checkup/Reports (or portable Data/Reports); user can pick any folder with NSOpenPanel including a mounted SMB share under /Volumes; 'Test' writes/deletes a probe file; fallback to default when the volume is not mounted. 'Reset' returns to default. 'Open folder' reveals in Finder.

**APIs and commands**

NSOpenPanel(canChooseDirectories), FileManager.isWritableFile + probe write, NSWorkspace.activateFileViewerSelecting; store a plain path (app is not sandboxed, no security-scoped bookmark needed).

**Privileges**

none

### OV-15 Window screenshot button

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Screenshot.cs. Camera button in the title bar: renders only the app window from its own content (other windows on top never appear; background painted first), saves PNG to Data\Screenshots and copies it to the clipboard; right-click opens the folder; flash animation and quiet sound (if enabled).

**macOS mapping**

Toolbar camera button: capture the app's own NSWindow content view to PNG in Data/Screenshots, copy to pasteboard, flash + sound; context menu 'Open folder'.

**APIs and commands**

NSView.bitmapImageRepForCachingDisplay(in:) + cacheDisplay(in:to:) on window.contentView (no Screen Recording permission, unlike CGWindowListCreateImage/ScreenCaptureKit); NSBitmapImageRep.representation(using: .png); NSPasteboard.general.writeObjects([NSImage]).

**Privileges**

none

**Notes**

Views backed by Metal layers (GPU test view) may render blank with cacheDisplay; acceptable, or composite MTKView.currentDrawable snapshot when present.

### OV-16 Settings page structure: single page, search, auto-save, defaults markers

Feasibility: **full**

**SMD Win behaviour**

views/Pages/SettingsPage.xaml, MainWindow.Settings.cs, SettingsTabs.cs, SettingsPolish.cs. One page of cards in two columns (one column <1000 px): General, Appearance, Alerts, Widget & tray, Advanced (+ Sensors and Data & reports cards that can be borrowed by the developer window). Subtitle 'Changes are saved automatically'. Search box (also driven by the sidebar search) filters options by text. Every option that differs from its default gets a small dot and a 'Default' link that restores it; some rows have a 'Recommended' badge; icon tile per row. Page shrinks slightly instead of scrolling on small screens/longer languages (min scale). App card: version/build, portable mode, data folder path, rights. Settings stored in Data\settings.json, written atomically (temp file + rename) under a lock, versioned migrations (SettingsVersion 29) that never wipe user choices; invalid values validated back to defaults on load.

**macOS mapping**

Settings as an in-app page (matching SMD Win navigation) and also reachable via the standard Settings… menu item (Cmd-,). Same cards, search field (.searchable), auto-save, 'changed from default' dot + 'Default' link, 'Recommended' badges. Store as Codable AppSettings in settings.json in the data folder, atomic write, schemaVersion with migration closure list, validation on load.

**APIs and commands**

SwiftUI Form/Grid, .searchable, @Observable SettingsStore; JSONEncoder + Data.write(options: .atomic); Settings scene or CommandGroup(replacing: .appSettings) to route Cmd-, to the page.

**Privileges**

none

**Notes**

JSON file instead of UserDefaults keeps Export/Import/Reset and portable mode trivial.

### OV-17 Settings > General: start at login, close-button action, language, temperature unit, background monitoring, snapshot after stress

Feasibility: **full**

**SMD Win behaviour**

SettingsPage.xaml General card. 'Start with Windows' (registry Run key). 'Close button': 'Minimize to notification area' (keeps running in tray) or 'Exit'. Language list (LangPacksPanel) with import hint; interface and report language. Temperature unit °C/°F (Services/TempUnit.cs: sensors, thresholds and history stay in °C; only display converts; applies to all readings and reports). Background monitoring Full/Reduced/Off with description that updates after the first background period (shows CPU % used while hidden). 'Save snapshot after stress test' (AutoSnapshotOnStress; before/after readings saved to Data\Snapshots, shown on Tools page with Compare/delete). Legacy: StartMinimized, MinimizeToTray.

**macOS mapping**

'Open at login' toggle; 'When the window is closed': 'Keep running in the menu bar' or 'Quit'; Language picker (English, Română, Deutsch, Français + imported packs); °C/°F; Background monitoring Full/Reduced/Off; 'Save snapshot after stress test'.

**APIs and commands**

SMAppService.mainApp.register()/unregister() and .status (shows in System Settings > Login Items); NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed returning false when menu-bar mode is on, with NSApp.setActivationPolicy(.accessory/.regular) toggling the Dock icon; Measurement<UnitTemperature> or simple conversion helper.

**Privileges**

none (SMAppService needs no admin for the main app login item).

**Notes**

SMAppService.mainApp requires the app to run from a proper signed (ad-hoc is accepted) .app bundle; show the status string and a link to Login Items settings if registration fails.

### OV-18 Settings > Appearance: theme, accent colour, transparency, density, animations, sounds

Feasibility: **full**

**SMD Win behaviour**

Services/ThemeManager.cs (1229 lines), MainWindow.Theme.cs, SettingsThumbs.cs, Lift.Dark/Light.xaml, IconsDark/IconsLight.xaml. Theme Light / Dark / System (follows Windows, animates on change) chosen via preview thumbnails; legacy theme names migrated. Accent colour dots: Windows accent (default), Blue, Purple, Teal, Green, Orange, Red, Custom… (colour dialog, validated #RRGGBB); charts stay blue when the accent resembles a status colour. 'Window transparency (Mica)' slider Less..More (Windows 11). Display density Auto (compact on small 13-14" screens, decided at start) / Compact (10% smaller) / Standard. Animations toggle (charts, page changes, screenshot flash, end-of-test tick). Sounds toggle. 'Background reacts to problems'. Colorful nav icons; theme change re-binds icons and code-assigned brushes so nothing keeps old colours.

**macOS mapping**

Theme Light / Dark / System; accent: 'macOS accent' (default) + the same seven presets + Custom via ColorPicker, with the same status-like-accent rule for charts; 'Window translucency' slider controlling a vibrancy material behind the sidebar/content (analog of Mica); density Auto/Compact/Standard via an environment scale factor (Auto = compact when the screen's visible frame height < ~900 pt); Animations toggle (also auto-off when Reduce Motion is on); Sounds; 'Background reacts to problems'.

**APIs and commands**

NSApp.appearance = NSAppearance(named: .aqua/.darkAqua) or nil for System (or .preferredColorScheme); NSColor.controlAccentColor + NSColor.systemColorsDidChangeNotification; SwiftUI ColorPicker, .tint(); NSVisualEffectView (material .sidebar/.underWindowBackground, blendingMode .behindWindow) wrapped in NSViewRepresentable with alpha overlay; Asset-free colour tokens defined in code (semantic palette struct for light/dark) so SPM needs no asset catalog compile; @Environment(\.accessibilityReduceMotion), accessibilityReduceTransparency.

**Privileges**

none

**Notes**

SwiftPM CLI builds handle .xcassets poorly without xcodebuild: define colours and vector icons in Swift (Path-based icons like SMD Win's NavIcons) or use SF Symbols.

### OV-19 Settings > Alerts: notifications and temperature limits

Feasibility: **full**

**SMD Win behaviour**

SettingsPage.xaml Alerts card, SettingsTabs.cs (effective thresholds), Alerts.cs. 'Notifications' master switch (temperature, drive health, throttling, low space, internet connection lost) + 'Send test notification'; 'Hide repeated notifications' (same warning at most once an hour); CPU temperature alert chips Auto / 85 / 90 / 95 / 100° with description 'Auto · 90 °C'; GPU temperature alert the same; note listing other alerts (disk errors, low disk space, thermal throttling, internet loss). Legacy sliders: CPU usage alert %, event days back. Optional network alerts (new app using internet, MB/min, Feodo blocklist) are off by default (Network area).

**macOS mapping**

Same card. Chips Auto / 90 / 95 / 100 / 105° for CPU and GPU with Auto resolved per machine (e.g. 'Auto · 100 °C'), because Apple Silicon normal load temperatures are higher; additional always-on rule: notify when thermalState becomes .serious/.critical. Other alerts: SSD SMART warning, low disk space, thermal throttling, internet lost, battery 'Service Recommended'.

**APIs and commands**

UNUserNotificationCenter; ProcessInfo.thermalStateDidChangeNotification; NWPathMonitor for connectivity loss; DispatchSource/volume capacity polling for low space.

**Privileges**

none

### OV-20 Settings > Widget & tray: desktop widget and notification-area sensor icons

Feasibility: **analog**

**SMD Win behaviour**

views/CompactWidgetWindow.cs, Services/WidgetManager.cs, MainWindow.Tray.cs, SettingsThumbs.cs. 'Desktop widget': always-on-top borderless window with live readings (also toggled by a title-bar Widget button); styles Gauges (segmented 270° arc per value) / Graphs (value + sparkline) / Compact (values on one narrow row); metric chips choose what it shows; 'Show only on alert' (hidden while all readings are within limits); opacity; draggable with saved position validated against current monitors, default bottom-right; pulse outline on alert state transition; click navigates to the sensor's page. 'Notification area icons': up to 8 tray icons, one per reading (temps, load…; not frequency/battery time), text rendered into 16 px icons, per-metric colour (fixed or dynamic thresholds) and font size S/M/L, hover tooltip with min/avg/max, click restores the window on that sensor's page, live preview strip in Settings. Main tray icon with menu, close-to-tray.

**macOS mapping**

Menu bar: MenuBarExtra / NSStatusItem showing chosen readings as compact text (e.g. '62° 18% 7W'), up to 8 metrics in one item or optional separate items, per-metric colour, size S/M/L, tooltip with min/avg/max, click opens a small popover (gauges/graphs) with 'Open Mac Checkup' jumping to the matching page; Settings preview strip. Floating widget: borderless non-activating NSPanel at .floating level, joins all Spaces, same three styles, metric chips, 'Show only on alert', opacity, drag with saved position validated against NSScreen.screens.

**APIs and commands**

NSStatusBar.system.statusItem(withLength:) with attributed title or NSHostingView (more control than MenuBarExtra for multiple coloured values); NSPopover; NSPanel(styleMask: [.borderless, .nonactivatingPanel]) level .floating, collectionBehavior [.canJoinAllSpaces, .fullScreenAuxiliary], isMovableByWindowBackground; NSScreen.screens for position validation; NSApplication.didChangeScreenParametersNotification.

**Privileges**

none

**Notes**

A real WidgetKit desktop widget needs an app-extension target (Xcode project), which conflicts with the SPM-only constraint; the floating panel is the faithful analog of SMD Win's widget anyway. Menu bar space is limited (notch): default to 2-3 metrics.

### OV-21 Settings > Advanced: sensor access status, read rate, reduce on battery, search provider

Feasibility: **analog**

**SMD Win behaviour**

SettingsPage.xaml Advanced card ('For technicians — the defaults suit most PCs'), MainWindow.Settings.cs PawnIO section, SensorStartGuard.cs, SensorSafeNotice.cs. 'Sensor driver' row: LED + status text + 'Install' for PawnIO (signed driver for CPU temp, fans, power limits), first-start welcome offer (non-modal), title-bar banner when missing. Safe sensor mode: marker file written before opening native sensor libraries; if still present next start, sensors are skipped, a notice explains and offers to try again. 'How often the sensors are read' 3 s (Saver) / 1 s (Normal, recommended) / 0.5 s (Fast) -> one level driving sensors/network/power rates (3/5/30, 1/2/10, 0.5/1/5 s); 'Reduce on battery power' uses Saver on battery. 'Driver search provider' Google / drp.su for 'Search online'. 'Administrator privileges' banner with 'Restart as Administrator' when running as standard user.

**macOS mapping**

'Sensor access' row: status LED + text listing which sources work (IOReport power/frequency, HID temperature sensors, SMC fans, battery) — no driver install exists or is needed on macOS, so 'Install' is replaced by a 'Details' popover. Keep the crash-guard: marker file around first init of private-API sensor sources; after a crashed start run in safe mode (public APIs only: host statistics, thermalState, IOPS) with a notice and 'Try sensors again'. Same read-rate chips and 'Reduce on battery power'. Search provider: Google / DuckDuckGo (drp.su is Windows-driver specific). 'Administrator' banner replaced by an info row: 'Mac Checkup runs without administrator rights; a few actions ask for your password when needed' plus Full Disk Access status with a button opening the Privacy pane.

**APIs and commands**

IOPSGetProvidingPowerSourceType / IOPSNotificationCreateRunLoopSource for on-battery; ProcessInfo.isLowPowerModeEnabled + NSProcessInfoPowerStateDidChange to also slow down in Low Power Mode; marker file in data folder; Full Disk Access probe by attempting to read ~/Library/Application Support/com.apple.TCC/TCC.db or /Library/Preferences/com.apple.TimeMachine.plist; NSWorkspace.open('x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles').

**Privileges**

none

**Notes**

PawnIO install, 'Restart as Administrator' and UAC are not applicable. Do not relaunch the GUI as root on macOS.

### OV-22 Settings > Sensors: sensor logging to CSV and sensor data sharing

Feasibility: **analog**

**SMD Win behaviour**

Services/SensorLogger.cs, DashboardLive.cs LogSensorSample, BackgroundMonitor.cs. 'Sensor logging' toggle: readings saved to a daily CSV (Data\Logs\sensors-YYYY-MM-DD.csv) on every tick whatever page is shown and even with the window hidden; path shown; 'Open folder'. monitor_log.csv trimmed to the last 30 days. 'Sensor data sharing': 'Make readings available to other programs (e.g. Rainmeter)' writes values to HKCU\Software\SMDWin\Sensors every 5 s.

**macOS mapping**

Same CSV logging (daily file in Data/Logs, columns: time, CPU %, P/E freq, CPU/GPU temp, CPU/GPU/total power W, RAM %, pressure, fan RPM, battery %, ping ms), retention 30 days, 'Open folder'. Sharing analog: write a small JSON file (Data/sensors.json, atomic replace every 5 s) and optionally mirror to a UserDefaults suite, so tools like SwiftBar/xbar/Übersicht or shell scripts can read it.

**APIs and commands**

FileHandle append on a serial queue; JSONEncoder + atomic write; optional UserDefaults(suiteName:) / `defaults read`; DistributedNotificationCenter post for change notification (optional).

**Privileges**

none

**Notes**

Registry export has no direct equivalent; the JSON file is the documented analog.

### OV-23 Settings > Data & reports: settings backup (Export / Import / Reset), open log, data folder display

Feasibility: **full**

**SMD Win behaviour**

SettingsTabs.cs lines ~540-620, SettingsService.ResetToDefaults. Export -> 'SMDWin-settings-yyyy-MM-dd.json' with toast 'Settings saved to a file'. Import validates the file really is an SMD Win settings file ('This file doesn't contain SMD Win settings.'), confirms 'Replace the current settings and restart SMD Win?', loads and restarts. Reset confirms 'Reset all settings to the defaults and restart SMD Win?' and restarts fully (not to tray). 'Open log' opens the current log; data folder and report folder paths shown; Data\Backups folder exists.

**macOS mapping**

Identical three buttons with the same confirmations; restart by relaunching the bundle. 'Open log' opens today's log in Console/TextEdit; 'Open data folder' reveals in Finder.

**APIs and commands**

NSSavePanel/NSOpenPanel (UTType.json); validation by decoding and checking a marker field (app id + schemaVersion); relaunch via NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: createsNewApplicationInstance = true) then NSApp.terminate; NSWorkspace.open(logURL).

**Privileges**

none

### OV-24 Localization: English, Romanian, German, French, importable language packs

Feasibility: **full**

**SMD Win behaviour**

Services/LanguageService.cs, Languages/{en,ro,de,fr}.json (~4600-4800 lines each; sections Meta, Nav, Dashboard, Settings, Health, SysInfo, Diag, Update, About, Notif, Glossary… and a large 'PageText' section of ~2500 entries keyed by the English text), MainWindow.Language.cs (ApplyLanguage), MainWindow.LanguageAuto.cs (walks the UI and translates unnamed XAML texts by their English text via LiteralTexts; captures English originals first), Services/Tx.cs (display-time translation of code-generated Health/Event texts incl. templates with numbers), LanguageAudit.cs (self-test: placeholder mismatch between translations and English), inline L(en,ro,de,fr) helpers. Built-in packs embedded; extra packs can be imported into Data\Languages and appear in the list (Meta.Name/Code). Language switch is live, no restart; LanguageManuallySet remembers a manual choice (otherwise follows OS). UiCulture per language for dates/numbers. Reports use the same language. Glossary: technical terms on pages get a tooltip explanation in the current language (Services/Glossary.cs, MainWindow.Glossary.cs).

**macOS mapping**

Own runtime localisation layer keeping SMD Win's JSON pack format: bundled en/ro/de/fr JSON in SPM resources (Bundle.module), user packs in Data/Languages, `L.s(section, key, fallbackEnglish)` and `L.t("English text {0}", args)` (PageText-style, keyed by English) so texts fall back to English when missing; language change is live through an @Observable LanguageStore read via @Environment; Locale per language for date/number formatting; default follows Locale.preferredLanguages until manually set. Port existing SMD Win strings where the feature is the same and add Mac-specific ones in all four languages. Include a LanguageAudit unit test (placeholder parity, missing keys). Glossary tooltips via .help().

**APIs and commands**

Bundle.module resources (.process("Resources/Languages")), JSONDecoder, Locale(identifier:), Date.FormatStyle/NumberFormatStyle with explicit locale, SwiftUI .environment(\.locale), .help().

**Privileges**

none

**Notes**

Deliberately not String Catalogs: .xcstrings compilation needs xcodebuild, and runtime switching + importable packs + reports in the chosen language are simpler with the JSON layer. German/French packs in SMD Win have more lines than en/ro; treat en.json as the key source of truth.

### OV-25 About window, version display and update check

Feasibility: **full**

**SMD Win behaviour**

views/AboutWindow.xaml(.cs), Services/AutoUpdateService.cs, AppVersionInfo.cs, build-number.txt. About (opened from the sidebar logo or Settings): animated vector logo (segments light up, pulse line; several animation variants; static when animations off), 'System monitoring & diagnostics', Build number ('Build 57' / 'Build 57 dev'), 'Built on' date, License GPL-3.0 ('Free and open source'), links: GitHub, Licenses (third-party notices window), 'Check for updates', author, 'Windows 10 / 11 · 64-bit'; Esc closes; a hidden gesture opens the Developer Panel. Update check: one request to api.github.com releases/latest only when clicked; semver compare with pre-release suffix stripped; guard refusing to query an unconfigured repo; never throws; dialogs 'Version {0} is available (this one is {1}). Open the download page?' (opens the release page in the browser — nothing is downloaded or installed), 'You're running the latest version ({0}).', 'Update check failed: {0}'. Same version string everywhere (splash, About, Settings, reports, log).

**macOS mapping**

Custom About window (replacing the standard panel via CommandGroup(replacing: .appInfo)): animated logo, 'Mac monitoring & diagnostics', version + build + build date, license, GitHub link, Licenses window (third-party notices and credit to SMD Win as the origin), 'Check for updates' with the same on-click-only GitHub request and dialogs, 'macOS · Apple Silicon'. Developer panel behind the same hidden gesture. Single AppVersion helper used by About, Settings, reports, log.

**APIs and commands**

URLSession.shared.data(from: https://api.github.com/repos/<owner>/<repo>/releases/latest) with a generic User-Agent and 10 s timeout; semantic version compare helper; NSWorkspace.shared.open(html_url); Bundle.main.infoDictionary CFBundleShortVersionString/CFBundleVersion, build date baked by the bundling script into Info.plist; NSAlert or SwiftUI .alert.

**Privileges**

none

**Notes**

Repo owner/name must be configurable; keep the 'unconfigured -> refuse' guard since the new repository has no remote yet. No auto-download/Sparkle, matching SMD Win's principle.

### OV-26 Features window, licenses window and one-time first-start notice

Feasibility: **full**

**SMD Win behaviour**

views/FeaturesWindow.xaml(.cs): localised overview of what the app can do (Features section, 51 strings). views/LicensesWindow.xaml(.cs): third-party components and licences + link to GPL text. views/MainWindow.BetaNotice.cs: one-time notice at first start (beta, no warranty, what the app can change and how to undo it, stress tests heat the hardware), remembered in settings (BetaNoticeShown); start-up dialogs are shown one at a time (beta notice, then safe-sensor notice, then driver offer).

**macOS mapping**

Same three: 'What Mac Checkup can do' sheet, Licenses window, and a one-time welcome/beta notice explaining: no telemetry, which features use the network, every system change is confirmed and revertible, stress tests heat the Mac and drain the battery, and which optional permissions may be requested (Notifications, Location for Wi-Fi name, Full Disk Access, administrator password for specific actions).

**APIs and commands**

SwiftUI sheets/windows; settings flag; queue of start-up notices presented sequentially.

**Privileges**

none

### OV-27 Logging (app log, swallowed-error counters, log folder)

Feasibility: **full**

**SMD Win behaviour**

Services/AppLogger.cs (Serilog wrapper). Rolling daily file Data\Logs\smdwin-YYYYMMDD.log, 7 files kept, line format 'timestamp [LVL] (tid:N) message'; Debug level for beta/debug builds, Information for stable; first line states build/version and log dir; Info/Debug/Warning/Error/Fatal helpers; Swallowed(ex) logs intentionally ignored exceptions at Debug at most 3 times per file:line and counts them (reported in the self-test); LogSection(title, fields); GetRecentLines(n) for the Developer panel (reads while the file is open); UiStallLogger records UI freezes; README asks bug reporters to attach Data\Logs.

**macOS mapping**

Same: AppLog with rolling daily file Data/Logs/maccheckup-YYYY-MM-DD.log (7 kept), same line format and levels, first line with version/build/macOS/model, swallowed(error, #fileID, #line) with the 3-per-site cap and counters, section helper, recentLines(n); mirror to os.Logger (subsystem = bundle id) so Console.app also shows entries. Main-thread stall watchdog (background timer pinging the main queue) logging stalls >250 ms.

**APIs and commands**

os.Logger (OSLog) + FileHandle writer on a serial DispatchQueue with daily rollover; #fileID/#line default arguments; pthread_mach_thread_np or Thread.current for thread id; DispatchSourceTimer watchdog.

**Privileges**

none

**Notes**

No third-party logging dependency needed.

### OV-28 Data folder (portable data, layout, migration)

Feasibility: **analog**

**SMD Win behaviour**

Services/AppPaths.cs. Everything the app writes lives in one 'Data' folder next to the exe (runs from a USB stick); if the exe folder is not writable falls back to %AppData%\SMDWin (probe file test). Sub-items: settings.json, Logs/ (app log, sensors-*.csv, monitor_log.csv), Reports/, Screenshots/, Snapshots/, SmartHistory/, Benchmark/, SelfTest-Results/, Languages/ (imported packs), Backups/, cache/ (keyed by MachineIdentity so data from another PC is not reused), unknown-hardware/, plus state files for revertible changes (optimize-backup.json, startup-original-state.json, service-changes.json, turbo-restore.json, paused-processes.json, tool-activity.json, test-results.json, disk-benchmark-history.json, known_processes.json, net-known-apps.txt, net-blocklist-feodo.txt, sensor-start.pending). One-time consolidation/migration from older locations never overwrites existing data. Bundled resources (languages, smartctl) are extracted to temp and integrity-checked (SHA-256, file locked) before being run elevated. Settings 'Portable Mode' indicator in the sidebar.

**macOS mapping**

Default data folder ~/Library/Application Support/Mac Checkup/ with the same sub-layout (settings.json, Logs, Reports, Screenshots, Snapshots, SmartHistory, Benchmark, Languages, Backups, cache keyed by IOPlatformUUID, and the same revert-state JSON files used by other areas). Portable mode: if a writable 'Mac Checkup Data' folder exists next to the .app (e.g. on an external drive) and the app is not running translocated or from a read-only volume, use it instead and show a 'Portable' indicator. Settings shows the path with 'Open in Finder'. Bundled resources are read in place from the signed bundle (Bundle.module), so no temp extraction/locking is needed.

**APIs and commands**

FileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, create: true); Bundle.main.bundleURL.deletingLastPathComponent(); detect App Translocation by path containing '/AppTranslocation/'; URLResourceValues.volumeIsReadOnly; probe-file writability test; IORegistry IOPlatformUUID for machine identity.

**Privileges**

none

**Notes**

Pure 'next to the exe' default is wrong on macOS (apps in /Applications are not writable by standard users, Gatekeeper translocation, signed bundle must not be modified). Reports default inside the data folder but 'Reveal in Finder' after each export keeps them discoverable.

### OV-29 App shell: sidebar navigation, search, title-bar tools, keyboard, start-up

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.xaml, Navigation.cs, UX.cs, WindowChrome.cs, StartupFade.cs, Services/StartupProgress.cs. Sidebar with categories and pages: Dashboard, System Information, Temp & Stress, Benchmark | Storage, RAM, Power/Battery, Network | Applications, Services, Processes, Startup, Tools | Events, Crashes, Drivers | Settings pinned at bottom; logo opens About; collapse to icons-only ('Toggle icons-only mode'); sidebar search filters pages and also drives the Settings search; tooltips per page. Title bar: Health Check button with state dot, Screenshot, Notifications bell, portable-mode and sensor-driver banners, build info. Keys: Esc closes dialogs/cancels a running benchmark, F5 refreshes the current page. Splash screen showing real start-up steps; window shown after at most 3.5 s even if sensors/dashboard are still loading; content fade-in; window never shows an empty frame. Pages scroll only when needed.

**macOS mapping**

NavigationSplitView with the same grouping (Mac names: Overview: Dashboard, System Information, Temp & Stress, Benchmark | Hardware: Storage, Memory, Power, Network | System: Applications, Background Items (launchd), Processes, Login Items, Tools | Diagnostics: Log, Crashes & Panics, Extensions | Settings), collapsible sidebar, sidebar search, toolbar items (Health Check with dot, Screenshot, Notifications bell), Cmd-R / F5 refresh, Esc cancel, standard menu commands (About, Settings Cmd-,, Check for Updates…). No separate splash: window appears immediately with skeleton placeholders and a small 'Reading sensors…' progress line listing real steps; same 3.5 s cap before showing whatever is ready.

**APIs and commands**

SwiftUI App + WindowGroup, NavigationSplitView, .searchable(placement: .sidebar), .toolbar, .commands / CommandGroup, .keyboardShortcut, .redacted(reason: .placeholder); NSWindow restoration (setFrameAutosaveName).

**Privileges**

none

**Notes**

SPM-only: build with `swift build -c release`, then a script assembles Mac Checkup.app (Contents/MacOS, Info.plist with CFBundleIdentifier, LSMinimumSystemVersion, NSLocationWhenInUseUsageDescription, LSApplicationCategoryType, icon .icns) and runs `codesign --force --deep -s -` (ad-hoc).

### OV-30 Developer panel, self-test and unknown-hardware report

Feasibility: **full**

**SMD Win behaviour**

views/DebugInfoWindow*.cs (tabs: Status, Self-Test, Design, Experimental, Databases, Moved settings; 'Refresh' re-reads status, settings and log tail), MainWindow.SelfTest*.cs / QuickSelfTest.cs / Services/SelfTestService.cs (automated self-test walking pages, taking screenshots, checking untranslated texts, swallowed-error counts, page-load times; output SMDWin_SelfTest_<machine>_b<build>_<date>.zip with report.html + screenshots in Data\SelfTest-Results), Services/UnknownHardwareReport.cs ('Report unknown hardware': components the bundled Data/HardwareDB cpu/gpu/ram/storage JSON does not recognise are saved to unknown-hardware\<PC>-data.json, no personal data), Services/HardwareDatabaseService.cs (bundled hardware DB used for names/specs), Design gallery of all illustrations.

**macOS mapping**

Developer panel (hidden gesture in About) with: Status (sensor sources found, IOReport channel list, HID sensor names, SMC keys readable, settings, log tail), Self-Test (visit every page, record load time, untranslated strings, swallowed-error counts, render each page to PNG, zip with report.html), Design (illustration gallery), Databases. Hardware DB analog: bundled 'apple-silicon.json' mapping chip names/model identifiers to core counts, GPU cores, process node, release year, last supported macOS; 'Report unknown hardware' writes a JSON when the model identifier or chip is not in the table (no serial number included).

**APIs and commands**

IOReportCopyAllChannels for the channel dump; IOHIDServiceClientCopyProperty(kIOHIDProductKey) for sensor names; SMC key enumeration (#KEY count + index read) via AppleSMC user client; ImageRenderer for page snapshots; ditto for zip.

**Privileges**

none

**Notes**

The sensor dump is especially valuable on Apple Silicon because sensor names and IOReport channels differ between M1/M2/M3/M4 families; bug reports should attach it.

