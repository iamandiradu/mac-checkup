# Implementation schema: system-info

Target `SystemInfoFeature` (sources `Sources/SystemInfoFeature/`), tests `SystemInfoFeatureTests` (`Tests/SystemInfoFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

System Information page (whole Mac on one screen), vector hardware drawings, Hardware PDF report, HTML diagnostic/health report composed from every module's report sections, diagnostic package (ZIP) built from every module's contributions, workshop branding on reports.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| OV-08 | System Information page (whole machine on one screen) | full |
| OV-09 | Hardware drawings (vector illustrations of the detected hardware) | full |
| OV-10 | System Information PDF export (Hardware report) | full |
| OV-11 | Reports: HTML diagnostic/health report | full |
| OV-12 | Diagnostic package (ZIP of logs and system details) | full |
| OV-13 | Workshop branding on reports (computer service mode) | full |

## Entry points (already scaffolded, keep the names)

- `SystemInfoModule.descriptor` (id `system-info`), page `SystemInfoPage` (`PageID.systemInfo`), window
  `diagnostic-package` (`DiagnosticPackageWindow`).
- Localization key prefix: `sysinfo.`

## Files to create (inside `Sources/SystemInfoFeature/`)

| File | Content |
|---|---|
| `SystemInfoModule.swift` | Descriptor: page, window, report sections, diagnostics, health checks. |
| `Inventory/HardwareInventory.swift` | `HardwareInventory` model (machine, chip, memory, graphics, displays, storage, network interfaces, audio, cameras, Bluetooth, USB/Thunderbolt, battery, OS). |
| `Inventory/InventoryCollector.swift` | Collects from IOKit, sysctl, Metal, NSScreen, CoreWLAN, CoreAudio, AVFoundation device discovery and `system_profiler -json` (slow parts, cached). |
| `Inventory/SystemProfilerParser.swift` | Pure parsers for `system_profiler -json SPHardwareDataType SPDisplaysDataType SPStorageDataType SPMemoryDataType SPUSBDataType SPThunderboltDataType SPBluetoothDataType SPAudioDataType SPCameraDataType SPNVMeDataType SPPowerDataType`. |
| `Inventory/InventoryStore.swift` | `InventoryStore.shared` (`LoadState<HardwareInventory>`, cached to `AppPaths.cache`, refresh). |
| `Page/SystemInfoPage.swift`, `Page/Sections/*.swift` | One screen, card per component, copy-to-clipboard per value, search/filter. |
| `Drawings/*.swift` | Vector drawings (SwiftUI `Canvas`/`Shape`): MacBook, iMac, Mac mini, Mac Studio, Mac Pro, chip, memory, SSD, display, battery; selected from `MachineInfo.current.formFactor`. |
| `Reports/HardwareReport.swift` | `ReportDocument` for the Hardware PDF. |
| `Reports/FullReportComposer.swift` | HTML/PDF diagnostic report: own sections + `ModuleRegistry.shared.collectReportSections()`. |
| `Reports/Branding.swift` | Workshop branding from settings → `ReportBranding`. |
| `Package/DiagnosticPackageWindow.swift`, `Package/PackageBuilder.swift` | Checklist of contributions, redaction switch, progress, ZIP via `/usr/bin/ditto -c -k --keepParent`. |

## Types and signatures

```swift
struct HardwareInventory: Codable, Equatable { /* nested structs per component, all fields optional */ }
enum SystemProfilerParser {
    static func hardware(_ json: Data) -> MachineSection?
    static func displays(_ json: Data) -> [DisplayInfo]
    static func storage(_ json: Data) -> [DiskInfo]
    static func usb(_ json: Data) -> [BusDevice]
    static func thunderbolt(_ json: Data) -> [BusDevice]
    static func bluetooth(_ json: Data) -> [BluetoothDevice]
    static func audio(_ json: Data) -> [AudioDevice]
}
final class InventoryStore: ObservableObject {
    static let shared: InventoryStore
    @Published private(set) var state: LoadState<HardwareInventory>
    func load(force: Bool = false) async
}
enum HardwareReport { static func document(_ inv: HardwareInventory, branding: ReportBranding) -> ReportDocument }
enum FullReportComposer {
    static func compose(includeModules: Bool = true) async -> ReportDocument
    static func export(_ format: ReportFormat, to url: URL) async throws      // enum ReportFormat { case html, pdf }
}
enum PackageBuilder {
    struct Options { var selected: Set<String>; var redact: Bool; var destination: URL }
    static func build(_ options: Options, progress: @escaping (Double, String) -> Void) async throws -> URL
    static func redact(_ text: String, userName: String, hostName: String, serials: [String]) -> String   // pure
}
```

## Data sources

Fast facts first (shown immediately): `MachineInfo.current`, `Sysctl` (`hw.model`, `machdep.cpu.brand_string`,
`hw.memsize`, `hw.perflevel0.physicalcpu`, `hw.perflevel1.physicalcpu`, `kern.osproductversion`, `kern.osversion`,
`kern.boottime`), `IORegistry` (`IOPlatformExpertDevice`: serial, model number, `AppleARMPE`; `AppleSmartBattery`),
Metal device name and `recommendedMaxWorkingSetSize`, `NSScreen` (resolution, scale, refresh, HDR, colour space),
CoreWLAN interface, `getifaddrs`. Slow facts in the background: `system_profiler -json …` (10–20 s timeout per
data type, run in parallel, cache the result with the OS build as cache key). Marketing model name:
`system_profiler SPHardwareDataType` `machine_name` plus the model identifier table shipped in the module
(fallback to the identifier). Serial numbers are shown masked by default with a reveal toggle and are always
removed when `redact` is on.

## UI screens and states

- System Information page: header (drawing of this Mac, name, chip, memory, macOS), then cards. Buttons:
  Refresh, Copy all, Hardware PDF, Full report (HTML / PDF), Diagnostic package.
- States: loading (fast facts visible, slow cards show a spinner), partial (a `system_profiler` type timed out:
  the card says so and offers Retry), error, redacted view.
- Diagnostic package window: list of contributions from all modules (`ModuleRegistry.shared.diagnostics`) with
  title/detail/"needs admin" mark, "Remove personal details" switch (default on), destination, Create, progress
  per item, result with "Show in Finder". Contributions marked `needsAdmin` are off by default.

## User actions

No system changes. Files are written only to the chosen destination (default `AppPaths.reportsEffective`,
file names from `ReportExporter.defaultURL`). The package is built in a temporary folder that is removed
afterwards.

## Module contributions

- Report sections: Machine, Processor, Memory, Graphics and displays, Storage devices, Network interfaces,
  Peripherals, Operating system.
- Diagnostics: `system-info.json` (inventory), `system_profiler.txt` (mini profile), `app-log` (last log
  files from `AppPaths.logs`), `settings.json` (redacted).
- Health check: "macOS version supported" (informational; compares the installed major version with the
  versions the module knows as current; no network).

## Unit tests

`SystemProfilerParser` with JSON fixtures for each data type (including missing keys and empty arrays),
model-identifier table lookup, redaction (user name, host name, serials, MAC and IP addresses), report
document structure (sections present, no empty tables), branding on/off, package file naming, drawing
selection per form factor.

## Acceptance criteria

- The page shows the fast facts in under one second and never blocks while `system_profiler` runs.
- Hardware PDF and the full HTML/PDF report open correctly, contain every module's sections and the workshop
  branding when enabled.
- The diagnostic package contains the selected contributions; with redaction on, no user name, host name,
  serial number, MAC or IP address appears in any text file.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### OV-08 System Information page (whole machine on one screen)

Feasibility: **full**

**SMD Win behaviour**

views/SystemInfoView*.cs (Cards, Hero, HeroDevices, MachineLayout, TableLayout, Windows), SpecSheet.cs, InfoCardBuilder. Single page: machine header (drawing of the computer, name, serial, chassis, motherboard, PC name, 'running for {uptime}') + Windows/license/power/boot box + 'To check · N' list (drive almost full, Windows support ended, no update for N days, 'x of y protections active'; hidden or 'Nothing needs attention' when empty). Rows, one per component with icon, name, three fact cells and a state mark: Processor (cores drawn as blocks, frequency, cache), Memory (board slots drawn: module with capacity vs dotted free slot, speed, channels), Storage (per drive: health and temperature labels), Graphics (VRAM as blocks per GB, type, driver + date coloured when old), Monitors, Power supply / Battery, Network (Wi-Fi, LAN, mobile broadband, Bluetooth with connected state, Wi-Fi generation derived from name), USB/peripherals with type labels, Windows (timeline installed -> last update -> today, build), Protection (five protections as on/off labels, antivirus, boot mode), audio devices. Clicking a component name searches the web for it. Header buttons: 'Copy all' (text of everything) and 'Export PDF'. Data read on first display and refreshed if reopened after >1 minute; scan list ticks rows as readings finish. Adaptive: column count by width, narrow window keeps two facts per row, compact density, big 3-box header collapses to one-line strip on low windows. Follows theme and language.

**macOS mapping**

Same page. Machine header: Mac drawing by form factor (MacBook Air/Pro, Mac mini, iMac, Mac Studio, Mac Pro), marketing name ('MacBook Pro (14-inch, Nov 2024)'), model identifier (Mac16,1), model number, serial, computer name, uptime; macOS box: version/build, timeline installed -> last update -> today, energy mode, startup disk. Rows: Chip (Apple M-series name, P-cores and E-cores drawn as two block groups, max P/E frequency, cache sizes, Neural Engine), Memory (single unified block drawing with size; label 'Unified memory, on-package, not upgradeable'; no slots/channels; memory type/manufacturer when system_profiler reports it), Storage (internal Apple SSD: capacity, SMART, wear, temperature; external volumes with protocol USB/Thunderbolt), Graphics (integrated GPU core count, Metal family; memory shown as shared), Displays (built-in Liquid Retina XDR resolution/refresh/HDR, externals with connection), Power adapter (W, name) / Battery (health %, cycles, condition), Network (Wi-Fi with PHY mode Wi-Fi 6/6E/7, Ethernet, Thunderbolt Bridge, Bluetooth version + connected devices), Thunderbolt/USB ports and peripherals, Audio devices, Camera, Protection (SIP, Secure Boot level, FileVault, Firewall, Gatekeeper as 5 labels). 'To check' list: disk almost full, macOS version no longer receiving security updates (table of supported majors bundled), no update for N days, 'x of 5 protections active', battery 'Service Recommended'. Copy all + Export PDF. Web search on component name.

**APIs and commands**

`system_profiler -json SPHardwareDataType SPMemoryDataType SPNVMeDataType SPStorageDataType SPDisplaysDataType SPPowerDataType SPAirPortDataType SPNetworkDataType SPBluetoothDataType SPUSBDataType SPThunderboltDataType SPAudioDataType SPCameraDataType SPiBridgeDataType SPSoftwareDataType` (one async call, cached); sysctl machdep.cpu.brand_string, hw.perflevel*.{physicalcpu,l1dcachesize,l2cachesize}, hw.memsize, hw.model; IORegistry IOPlatformExpertDevice, IODeviceTree:/product (product-name), AppleARMIODevice pmgr DVFS tables for max freq; Metal MTLDevice (name, recommendedMaxWorkingSetSize, hasUnifiedMemory); CGDisplay / NSScreen (maximumFramesPerSecond, maximumExtendedDynamicRangeColorComponentValue), CoreDisplay names via NSScreen.localizedName; CoreWLAN CWInterface.activePHYMode; IOBluetooth (IOBluetoothDevice.pairedDevices) ; AVCaptureDevice.DiscoverySession for cameras (listing only, no capture); Core Audio AudioObjectGetPropertyData(kAudioHardwarePropertyDevices). Marketing name: IORegistry product-name, fallback bundled model-identifier table. NSPasteboard for Copy all; NSWorkspace.open for search URL.

**Privileges**

none. IOBluetooth paired-device listing triggers a Bluetooth TCC prompt (NSBluetoothAlwaysUsageDescription in Info.plist) -> fall back to SPBluetoothDataType output which needs no prompt.

**Notes**

Motherboard, BIOS, chassis, memory slots/channels, VRAM, driver dates, license are not applicable on Apple Silicon and must be replaced as described, not rendered as dashes.

### OV-09 Hardware drawings (vector illustrations of the detected hardware)

Feasibility: **full**

**SMD Win behaviour**

Services/HardwareArt.cs (+ .Computers.cs, .Devices.cs), Services/ArtCatalog.cs, views/HardwareIllustrations.cs, ArtPicture.cs, DimmPicture.cs, DeviceSketch.cs, BatteryPicture.cs. Illustrations are data: a box + ordered shapes (Rect with radius, Polygon, Text) with colour ROLES (Substrate, Lid, Die, Gold, Accent, Ok/Warn/Crit, Muted…) resolved at draw time per theme. Styles chosen from the detected hardware: CPU package by place and vendor (LaptopIntel, DesktopAmd, Server, Entry, and already an 'ArmSoc' style: large die with visible cores and memory next to it), short model engraved on the lid, P/E core counts; GPU cards by vendor; DIMM modules; disks (HDD/SSD/NVMe/USB) ; monitors; computers (desktop, laptop, all-in-one, mini PC); peripherals (headphones etc.). Each has a stable key ('cpu.ArmSoc', 'gpu.desktop.NVIDIA') in a catalog used by pages, a developer gallery and tests. DeviceSketch: animated line drawing of this computer on the Benchmark page (fans spin with load, glow with temperature, callouts per tested part), animation only while visible and when animations are on.

**macOS mapping**

Port the role-based shape model to Swift (struct Illustration { box, [Shape] }, enum Role) rendered with SwiftUI Canvas/Path so one drawing serves screen and PDF (CGContext). Mac catalog: 'chip.M-series' SoC (die with P-core and E-core clusters, GPU area, on-package memory chips beside it, chip name M1/M2/M3/M4 + Pro/Max/Ultra engraved), 'memory.unified', 'ssd.apple-nand' and external 'disk.usb'/'disk.thunderbolt', 'display.builtin'/'display.external', 'battery', computers: 'mac.macbook-air', 'mac.macbook-pro' (notch), 'mac.mini', 'mac.imac', 'mac.studio', 'mac.pro', plus peripherals. Select by hw.model / product-name. Gallery in the developer panel and a test that walks the catalog.

**APIs and commands**

SwiftUI Canvas, Path, GraphicsContext.resolve(Text); Core Graphics CGContext for PDF reuse; TimelineView(.animation) gated by accessibilityReduceMotion and the Animations setting.

**Privileges**

none

**Notes**

Use own original drawings (generic line art); do not reproduce Apple product imagery or logos.

### OV-10 System Information PDF export (Hardware report)

Feasibility: **full**

**SMD Win behaviour**

views/SystemInfoView.Pdf.cs (PdfSharp). Save dialog, file 'SMDWin_SystemInfo_yyyyMMdd_HHmm.pdf', default folder = effective report folder. Document title 'Hardware report', author 'SMD Win'. Default template 'OnePage' ('like the app'): same cards as on screen with component icons in two columns, header with machine title/subtitle, rows without a value omitted, shared pagination engine (moves a block to a new page before drawing if it does not fit), footer 'Generated by SMD Win' or '{Workshop} · made with SMD Win' + 'Page N'. Older templates 'Technical' and 'Summary' (cover + at-a-glance chips) exist in code but settings force OnePage. Errors shown in a dialog in 4 languages.

**macOS mapping**

NSSavePanel -> 'MacCheckup_SystemInfo_yyyyMMdd_HHmm.pdf'. Draw with Core Graphics PDF context using a small PdfKit-like helper (header, footer, two-column card flow, pagination) reusing the illustration renderer; A4 or US Letter by locale. Footer branding identical ('{Workshop} · made with Mac Checkup'). Ship the single OnePage template.

**APIs and commands**

CGContext(url:mediaBox:) / CGPDFContext beginPDFPage/endPDFPage, Core Text (CTLine/CTFramesetter) for text, or SwiftUI ImageRenderer.render(rasterizationScale:renderer:) into a PDF CGContext per page; NSSavePanel; PDFKit only for preview (PDFView) if a preview sheet is wanted; NSPrintInfo.shared.paperSize for default paper.

**Privileges**

none

**Notes**

A shared 'ReportKit' module should serve this PDF, the stress-test PDF and any other report so headers/footers/branding stay identical.

### OV-11 Reports: HTML diagnostic/health report

Feasibility: **full**

**SMD Win behaviour**

Services/ReportService.cs GenerateDiagnosticReportAsync: self-contained HTML (inline CSS, print media rules) titled 'System Diagnostic Report', header with workshop line (ReportBranding.HtmlLine), computer name, generated date, app version, overall badge ('All tests passed' / 'Issues found'), one card per check phase with PASS/WARNING tag, summary, key/value detail rows and duration, footer 'Auto-generated report.'; texts in en/ro/de/fr chosen by the app language. Settings mention 'Health report' among the outputs that carry workshop details. Other HTML outputs in other areas (battery report viewer) save to Data\Reports.

**macOS mapping**

Same self-contained HTML generated from the Health Check results (and optionally System Information), saved to the Reports folder and revealed/opened; add 'Save as HTML' and 'Save as PDF' buttons to the Health Check window next to 'Copy report'. Same localisation and branding.

**APIs and commands**

Swift string templating with HTML escaping helper; FileManager write; NSWorkspace.shared.open(fileURL) / activateFileViewerSelecting; for PDF of the same content reuse ReportKit (Core Graphics) rather than WKWebView printing to stay dependency-light.

**Privileges**

none

**Notes**

Replace emoji icons in the HTML with inline SVG so rendering is identical everywhere.

### OV-12 Diagnostic package (ZIP of logs and system details)

Feasibility: **full**

**SMD Win behaviour**

views/DiagPackageWindow.cs + MainWindow.ExportDiag.cs; opened from Settings > Data & reports 'Create file' (and 'Open log'). Window 'Generate Diagnostic Package': checklist of modules with descriptions and Select all / Deselect all, status line, note that the ZIP is saved to the report folder and can be uploaded to an AI assistant. Output SMDWin_Diag_yyyy-MM-dd.zip built in a temp folder: hardware_info.txt (with workshop lines), smart_data.txt, event_log.txt (System+Application, last 3 days, all levels), crash_dumps.txt, drivers_info.txt (problem devices), network_info.txt, startup_services.txt, windows_logs/ (CBS, DISM, Setup, Windows Update), smdwin_logs/ (app log + sensor CSV), system_info_summary.txt (OS, license, TPM, Secure Boot, installed apps), Reliability Monitor records, critical event providers (WHEA, Kernel-Power, disk, display, USB, WLAN, SCM; 90 days), WER reports, LiveKernelReports listing, raw commands (systeminfo, driverquery, pnputil, bcdedit, fltmc, wmic…). README warns the files contain serial numbers, Wi-Fi name, MAC addresses, public IP.

**macOS mapping**

Same window and module checklist, output MacCheckup_Diag_yyyy-MM-dd.zip. Modules: hardware_info.txt (system_profiler mini/full), smart_data.txt (NVMe SMART), unified_log.txt (errors+faults last 3 days), panics/ (copies of .panic and recent .ips crash/hang reports), extensions.txt (kmutil showloaded third-party, systemextensionsctl list), network_info.txt (ifconfig, scutil --dns, scutil --nwi, networksetup -listallhardwareports, Wi-Fi details), login_items_launchd.txt (LaunchAgents/LaunchDaemons listings, sfltool dumpbtm if admin), macos_logs/ (/var/log/install.log tail, wifi.log, shutdown causes from pmset -g log), app_logs/ (Mac Checkup log + sensor CSV), system_summary.txt (sw_vers, SIP, FileVault, Secure Boot, firewall, installed apps), power.txt (pmset -g, -g assertions, -g log excerpt, battery), raw_commands.txt (system_profiler -detailLevel mini, sysctl hw machdep, diskutil list, diskutil apfs list, df -h, vm_stat, top -l1 -n15, kextstat-equivalent, nvram -p filtered). Same privacy warning; offer a 'Remove serial numbers / MAC / SSID' redaction toggle.

**APIs and commands**

Process (Foundation) runner with timeout and output cap for: /usr/sbin/system_profiler, /usr/bin/log show --last 3d --predicate '(messageType == error OR messageType == fault)' --style compact, /usr/bin/pmset, /usr/sbin/scutil, /sbin/ifconfig, /usr/sbin/networksetup, /usr/bin/kmutil, /usr/bin/systemextensionsctl, /usr/sbin/diskutil, /usr/bin/sw_vers, /usr/sbin/sysctl, /usr/bin/vm_stat; FileManager copies from /Library/Logs/DiagnosticReports and ~/Library/Logs/DiagnosticReports; ZIP via `/usr/bin/ditto -c -k --sequesterRsrc --keepParent` (no third-party zip dependency).

**Privileges**

none by default. `log show` returns full system data only for admin-group users; `sfltool dumpbtm` and some /var/log files need root -> optional 'Include protected data' button running a single osascript 'do shell script … with administrator privileges' (admin-once), otherwise those modules write a 'skipped: needs administrator' note.

**Notes**

Do not use `sysdiagnose` (root, huge, slow). Bound log show output (size cap, 60 s timeout) because the unified log can be gigabytes.

### OV-13 Workshop branding on reports (computer service mode)

Feasibility: **full**

**SMD Win behaviour**

Services/ReportBranding.cs + Settings 'Include service details in reports' switch (WorkshopMode) revealing Name, Phone, 'Address or website' fields (saved on Enter, small 'saved' confirmation). Shown on: Hardware report PDF, Stress test PDF, diagnostic package, Health report. Format 'Workshop · phone' prefix/lines; HTML header line; PDF footer '{Workshop} · made with SMD Win'. Empty name = unbranded. Migration turned the switch on for users who already had a name.

**macOS mapping**

Identical: three text fields behind a toggle in Settings > Advanced, ReportBranding helper used by ReportKit (PDF footer/header), HTML report header and diagnostic package hardware_info.txt.

**APIs and commands**

SwiftUI TextField with .onSubmit; settings store (Codable JSON).

**Privileges**

none

