# Implementation schema: storage

Target `StorageFeature` (sources `Sources/StorageFeature/`), tests `StorageFeatureTests` (`Tests/StorageFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Storage page with five tabs and shared drive picker: per-disk overview, health strip and single drive verdict, SMART/NVMe health with explanations, history and endurance forecast, self-tests, surface scan with watchdog, disk benchmark and history, extra drive tests, maintenance (TRIM, First Aid), space usage treemap, largest files and safe clean-up.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| SMP-01 | Storage page shell: five tabs + shared drive picker | full |
| SMP-02 | Storage Overview: one card per disk | full |
| SMP-03 | Health strip per disk (verdict, temperature, SMART in short, usage) | full |
| SMP-04 | Single drive verdict used everywhere (DriveVerdict) | full |
| SMP-05 | Extra storage checks (why a drive is slow though SMART is fine) | partial |
| SMP-06 | Disk activity charts (all drives + per disk) | full |
| SMP-07 | SMART tab: verdict + full explained table | full |
| SMP-08 | SMART self-tests (short / extended / abort) | partial |
| SMP-09 | SMART history, degradation alerts and endurance forecast | full |
| SMP-10 | Surface scan (read test of the whole drive) | partial |
| SMP-11 | Surface scan watchdog | full |
| SMP-12 | Disk benchmark (sequential, 4K random, queue depth, latency) | full |
| SMP-13 | Benchmark history and comparison | full |
| SMP-14 | More drive tests: real capacity, sustained write, access time | full |
| SMP-15 | Maintenance cards: TRIM, file-system check, APM | analog |
| SMP-16 | 'Free up space' card and Clean up shortcut | full |
| SMP-17 | Space usage: scan, treemap, largest files | full |
| SMP-18 | Space usage: recommendations and safe clean-up | full |
| SMP-42 | Cross-cutting behaviour for this area (notifications, dashboard rows, reports, persistence, languages) (shared: implement the part that concerns this module's pages) | full |

## Entry points (already scaffolded, keep the names)

- `StorageModule.descriptor` (id `storage`), page `StoragePage` (`PageID.storage`), window `drive-tests`.
- Localization key prefix: `storage.`

## Files to create (inside `Sources/StorageFeature/`)

| File | Content |
|---|---|
| `StorageModule.swift` | Descriptor, health checks, report sections, diagnostics, `onLaunch` (SMART history sample, low-space monitor, temp-file cleanup, reverters). |
| `Model/DiskModel.swift` | `PhysicalDisk`, `VolumeInfo`, `APFSContainer`, `SmartData`, `SmartAttribute`. |
| `Sources/DiskutilParser.swift` | Pure parsers for `diskutil list -plist`, `diskutil info -plist <id>`, `diskutil apfs list -plist`. |
| `Sources/DiskCollector.swift` | Runs diskutil, merges IOKit facts (`IOMedia`, `IONVMeController`, `IOBlockStorageDriver` statistics). |
| `Sources/SmartReader.swift` | NVMe SMART: `IONVMeSMARTInterface` plugin when reachable; else `smartctl -j -a` when installed (search `/opt/homebrew/bin`, `/usr/local/bin`); else `system_profiler -json SPNVMeDataType` (`smart_status`) → "basic health only". |
| `Sources/SmartctlParser.swift` | Pure parser for smartctl JSON (NVMe log and ATA attributes for external SATA drives). |
| `Health/DriveVerdict.swift` | The single verdict used everywhere. |
| `Health/SmartExplain.swift` | Plain-language name/meaning/limit per attribute. |
| `Health/SmartHistory.swift` | Daily samples in `AppPaths.smartHistory`, degradation alerts, endurance forecast. |
| `Health/ExtraChecks.swift` | "Slow though healthy" checks (nearly full, snapshots, thermal throttling, external bus speed, FileVault converting, Spotlight indexing). |
| `Page/StoragePage.swift` | Shell: five tabs (Overview, Health/SMART, Tests, Benchmark, Space) + shared drive picker. |
| `Page/OverviewTab.swift`, `Page/HealthStrip.swift`, `Page/ActivityCharts.swift`, `Page/SmartTab.swift` | Tabs. |
| `Page/TestsTab.swift`, `Page/DriveTestsWindow.swift` | UI for self-tests, surface scan and the extra drive tests. |
| `Engine/SurfaceScan.swift`, `Engine/ScanWatchdog.swift` | Read test of the whole device or volume file space. |
| `Engine/DiskBenchmark.swift`, `Engine/BenchmarkHistory.swift` | Sequential, 4K random, queue depth, latency; history and comparison. |
| `Engine/MoreTests.swift` | Real capacity (for removable media), sustained write, access time. |
| `Maintenance/Maintenance.swift` | TRIM status, First Aid (`diskutil verifyVolume` / `repairVolume`), snapshots thinning. |
| `Space/SpaceScanner.swift`, `Space/Treemap.swift`, `Space/LargestFiles.swift` | Scan, squarified treemap layout, largest files. |
| `Space/Recommendations.swift`, `Space/Cleaner.swift` | Recommendations and safe clean-up. |

## Types and signatures

```swift
struct PhysicalDisk: Identifiable, Codable, Equatable { var id: String /* disk0 */; var model: String; var sizeBytes: UInt64; var isInternal: Bool; var isSolidState: Bool; var busProtocol: String; var removable: Bool; var volumes: [VolumeInfo]; var smart: SmartData? }
struct SmartData: Codable, Equatable { var source: SmartSource; var overallOK: Bool?; var temperatureC: Double?; var percentageUsed: Double?; var availableSparePercent: Double?; var spareThresholdPercent: Double?; var dataWrittenBytes: Double?; var dataReadBytes: Double?; var powerOnHours: Double?; var powerCycles: Double?; var unsafeShutdowns: Double?; var mediaErrors: Double?; var criticalWarning: Int?; var attributes: [SmartAttribute] }
enum SmartSource: String, Codable { case nvmeInterface, smartctl, systemProfiler, none }

enum DiskutilParser {                                   // pure
    static func list(_ plist: Data) -> [PhysicalDisk]
    static func info(_ plist: Data) -> VolumeInfo?
    static func apfs(_ plist: Data) -> [APFSContainer]
}
enum SmartctlParser { static func parse(_ json: Data) -> SmartData? }
struct DriveVerdictResult: Equatable { var severity: Severity; var headline: String; var reasons: [Problem] }
enum DriveVerdict { static func evaluate(disk: PhysicalDisk, history: [SmartSample], freeFraction: Double?) -> DriveVerdictResult }   // pure
enum SmartHistory {
    static func append(_ sample: SmartSample, to store: URL)
    static func alerts(_ samples: [SmartSample]) -> [Problem]                       // pure: spare dropping, media errors rising, wear jump
    static func forecast(_ samples: [SmartSample]) -> EnduranceForecast?            // pure: linear fit of percentageUsed → date at 100 %
}
final class StorageStore: ObservableObject {
    static let shared: StorageStore
    @Published private(set) var disks: LoadState<[PhysicalDisk]>
    @Published var selectedDiskID: String?
    func reload() async
}
final class SurfaceScan: ObservableObject {
    static let shared: SurfaceScan
    @Published private(set) var state: ScanState          // idle, running(progress, MB/s, slowBlocks, errors), finished(result), stopped
    func start(target: ScanTarget)                        // .device(bsdName) needs admin read of /dev/rdiskN; .volumeFiles(URL) is unprivileged
    func stop()
    static func classify(blockMillis: Double) -> BlockSpeed   // pure: fast, ok, slow, verySlow, failed
}
enum Treemap { static func layout(_ items: [(id: String, weight: Double)], in rect: CGRect) -> [(id: String, rect: CGRect)] }   // pure, squarified
final class SpaceScanner: ObservableObject {
    static let shared: SpaceScanner
    @Published private(set) var state: LoadState<SpaceNode>
    func scan(root: URL)                                  // FileManager enumerator with allocated sizes, skips other volumes, cancellable
    func cancel()
}
struct CleanItem: Identifiable, Equatable { var id: String; var title: String; var explanation: String; var paths: [URL]; var bytes: UInt64; var risk: Severity; var toTrash: Bool }
enum Cleaner {
    static func candidates(home: URL) async -> [CleanItem]
    static func clean(_ items: [CleanItem]) async -> CleanResult
    static func isSafeToDelete(_ url: URL, home: URL) -> Bool   // pure allow-list guard, unit-tested
}
```

## Data sources (summary; details per feature below)

- Disks and volumes: `/usr/sbin/diskutil list -plist`, `info -plist`, `apfs list -plist`; capacity from
  `URLResourceKey` (`volumeAvailableCapacityForImportantUsageKey`); activity from `SensorHub` (totals) and
  per-disk `IOBlockStorageDriver` "Statistics" via `IORegistry`.
- Temperature: `SensorHub.shared.snapshot.ssdTemp` (HID "NAND" sensors) for the internal drive.
- TRIM: `system_profiler -json SPNVMeDataType`/`SPSerialATADataType` `spnvme_trim_support`; on Apple internal
  SSDs TRIM is always on (state it; `trimforce` is not offered for internal drives).
- First Aid: `diskutil verifyVolume <id>` streamed live (unprivileged for most volumes; the live boot volume
  verify freezes I/O briefly — warn), `repairVolume` only for non-boot volumes with confirmation; boot volume
  repair → instructions for Recovery.
- SMART self-tests: only through `smartctl -t short|long|-X` when smartctl is installed and the drive supports
  it; otherwise the card explains that Apple's internal SSD has no user-startable self-test and offers the
  surface scan and Apple Diagnostics instead.
- Surface scan has two modes. **File-space scan** (default, unprivileged): reads every readable file of the
  volume in large blocks with `F_NOCACHE` and times each block. **Raw device scan** (external drives and
  non-boot disks): `/dev/rdiskN` needs root, so the reader runs through the core helper mechanism: set
  `descriptor.helperMain` to accept only `scan <bsdName> <startBlock>`; it opens the device read-only, reads
  4 MiB blocks, prints one line per block (`<index> <milliseconds> <ok|err>`) and stops on SIGTERM. The page
  starts it with `CommandRunner.runAdmin(script: PrivilegedHelper.command(module: StorageModule.id, …))`
  redirected to a temp file that the page tails (runAdmin returns only at the end). Both modes are read-only.
- Benchmark and write tests use temp files on the chosen volume (`F_NOCACHE`, `F_FULLFSYNC` at the end), bounded
  by free space, always removed; never on a volume with less than 10 % or 5 GB free.

## UI screens and states

- Shared drive picker on top (physical disks with their volumes); tabs keep the selection.
- Overview: card per disk (model, size, bus, internal/external, health strip, volumes with usage bars,
  APFS container sharing explained), activity charts, "Free up space" card.
- Health/SMART: verdict first, then the explained table (name, value, meaning, status), history chart,
  endurance forecast, data source line ("Detailed health data needs smartctl" with install hint when only
  basic status is available).
- States: loading, no SMART access (basic status only), external drive without SMART pass-through, unreadable
  volume (locked FileVault/encrypted: "Unlock in Finder"), no permission for Space scan folders (Full Disk
  Access hint via `SettingsPane.fullDiskAccess`), scan running / stopped / finished, benchmark running.

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Surface scan, benchmark, more tests | Note on duration and battery; write tests list the temp-file size | Stop any time; temp files removed (also on next launch) |
| First Aid verify | Yes for the boot volume (brief freeze) | Read-only |
| First Aid repair (non-boot) | Yes, strong wording | Not revertible; logged in `ActivityLog` |
| Clean-up (caches, logs, Trash, old iOS backups list, Xcode derived data, downloads older than N) | Preview with sizes, per-item checkboxes, risk note | To Trash when possible; permanent deletes say so |
| Delete local Time Machine snapshots (`tmutil thinlocalsnapshots`) | Yes (admin) | Not revertible; explained |

## Module contributions

- Health checks (group `storage`): "Drive health" per internal disk (worst `DriveVerdict`), "Free space"
  (boot volume < 10 % warning, < 5 % critical), "SMART trend" (history alerts), "Last surface scan".
- Notifications: `driveHealth` when a verdict gets worse, `lowDiskSpace`. Badge on the storage page.
- `TestRecord` kind `surface-scan`. Report sections: disks, health, volumes. Diagnostics: `disks.json`,
  `smart-history.json`, `diskutil-list.txt`.

## Unit tests

Parsers with plist/JSON fixtures (internal APFS layout with sealed system volume, external exFAT stick,
encrypted volume), `DriveVerdict` matrix (critical warning bits, spare below threshold, wear > 90 %, media
errors, temperature, nearly full), SMART explanations exist for every NVMe field, history alerts and forecast
maths, `ScanWatchdog` (stall detection), block classification, benchmark statistics (percentile latency,
IOPS), fake-capacity detection logic on a simulated device, `Treemap.layout` (areas proportional, inside
bounds), `Cleaner.isSafeToDelete` (refuses anything outside the allow-list, symlink escapes, home root),
recommendation rules, low-space thresholds.

## Acceptance criteria

- Every screen shows the same verdict for a disk (one function).
- Works without smartctl and without admin rights, stating what is limited and why.
- No test ever writes outside its temp file; clean-up never deletes outside the allow-list; everything is
  previewed first.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### SMP-01 Storage page shell: five tabs + shared drive picker

Feasibility: **full**

**SMD Win behaviour**

Storage page has tabs Overview / SMART / Surface Scan / Benchmark / Space usage (views/MainWindow.StorageTabs.cs StorageTab_Click). SMART, Surface and Benchmark share a drive picker drawn as a row of buttons (picture by drive kind, letter, model + size, state dot); up to 4 drives one-line buttons, 5+ icon-only with tooltip; choosing a drive on one tab selects it on the others (views/MainWindow.DiskButtons.cs). Refresh button invalidates the cached disk list (external disk plugged/unplugged). Disk list is not refreshed during a running scan so the selection cannot jump. Drives that do not answer in time (spinning-up external) are read in background and left out (Services/DriveSnapshot.cs).

**macOS mapping**

Same five tabs. Drive picker lists physical disks (internal Apple SSD, Thunderbolt/USB externals, SD cards, disk images excluded) with the APFS volumes/mount points they carry instead of drive letters. Shared selection state across tabs. Auto-refresh on mount/unmount but frozen while a scan/benchmark runs.

**APIs and commands**

DiskArbitration (DASessionCreate, DARegisterDiskAppearedCallback/DisappearedCallback, DADiskCopyDescription: kDADiskDescriptionDeviceProtocolKey, MediaWholeKey, DeviceInternalKey, MediaRemovableKey); IOKit registry IOMedia/IOBlockStorageDevice ('Device Characteristics' -> Medium Type, 'Protocol Characteristics' -> Physical Interconnect / Location); `diskutil list -plist`, `diskutil apfs list -plist` as fallback; URLResourceValues volume keys read on a background queue with timeout.

**Privileges**

none

**Notes**

On Apple Silicon the internal disk is always one NVMe (AppleANS3NVMeController) with an APFS container: synthesized disks (disk3) must be mapped back to the physical store (disk0) via APFSPhysicalStores.

### SMP-02 Storage Overview: one card per disk

Feasibility: **full**

**SMD Win behaviour**

One card per physical disk (views/MainWindow.StoragePage.cs, DiskCards.cs): title band with disk identity + drive letters; icon by type (SATA SSD/NVMe/HDD/USB stick/external; the HDD drawing animates, platter spins and head moves with activity, views/HddMotion.cs); model name (2 lines, full in tooltip), state mark and word (Healthy / Needs attention / Failing); interface, serial, capacity top right; for USB drives the link (speed, transfer mode, bridge chip; slow link in amber) and a note that USB adapters report their own serial. Partitions: thin proportional map (min visible width for tiny EFI, letter in segment, used vs free shading) + one row per partition (letter, label, FS, size, usage bar, free space in yellow/red when low, 'Clean up' button on nearly full partitions, click opens Explorer). GPT/MBR label. ≤2 disks single column, ≥3 two columns; cards fit visible height (tight layout).

**macOS mapping**

One card per physical disk: drawing by kind (Apple internal SSD, external NVMe/SSD, HDD, USB stick, SD card), model, state word, protocol (Apple Fabric / PCIe / Thunderbolt / USB with negotiated speed), serial, capacity. Partition map becomes container/volume map: for APFS show the container with its volumes sharing space (Macintosh HD, Data, Preboot, Recovery, VM, snapshots) plus purgeable space; for HFS+/exFAT/FAT externals a classic partition map. Row click reveals the volume in Finder; 'Clean up' jumps to Space usage for nearly full volumes. Partition scheme label GUID/MBR/APFS.

**APIs and commands**

DiskArbitration descriptions; `diskutil apfs list -plist` (Containers, Volumes, CapacityInUse, Roles, Snapshots); URLResourceKey.volumeTotalCapacityKey / volumeAvailableCapacityKey / volumeAvailableCapacityForImportantUsageKey (purgeable = important − available); IORegistry IOUSBHostDevice 'Device Speed'/'USBSpeed', Thunderbolt IOThunderboltPort link speed; `system_profiler SPNVMeDataType SPUSBDataType SPThunderboltDataType SPStorageDataType -json`; NSWorkspace.shared.activateFileViewerSelecting.

**Privileges**

none

**Notes**

APFS volumes share free space, so per-volume 'free' must be shown as container free, not summed. Sealed System volume is read-only; show it but never offer cleanup.

### SMP-03 Health strip per disk (verdict, temperature, SMART in short, usage)

Feasibility: **full**

**SMD Win behaviour**

Under each disk card a strip of always-available info (views/MainWindow.StorageHealth.cs): (1) dial with one figure labelled 'health' or 'life left' + verdict word, reason in tooltip; (2) temperature with zone (SSD normal <55 °C, too hot ≥70; HDD normal <46, too hot ≥55) and thin scale bar, 'Not reported by the drive' when missing; (3) SMART in short: read errors, replaced sectors, unstable sectors / spare left, unsafe shutdowns with tooltips + 'All N values ›' link to the SMART tab; (4) usage: data written/read, powered-on time, times turned on. Disk without SMART gets one sentence, never an invented 100 %. Temperature refreshed every 10 s without waking sleeping HDDs (smartctl -n standby).

**macOS mapping**

Same four-cell strip. NVMe fields map directly: Percentage Used -> life left, Available Spare (+threshold), Media and Data Integrity Errors -> read errors, Unsafe Shutdowns, Data Units Read/Written (×512,000 bytes), Power On Hours, Power Cycles, Composite Temperature. Thresholds for SSD zones kept. External USB disks with no SMART pass-through get the one-sentence explanation.

**APIs and commands**

IOKit NVMe SMART user client: IOServiceMatching('IONVMeController') / property 'NVMe SMART Capable', IOCreatePlugInInterfaceForService with kIONVMeSMARTUserClientTypeID + kIONVMeSMARTInterfaceID -> SMARTReadData (nvme_smart_log), GetIdentifyData; temperature fallback via IOHIDEventSystemClient (PrimaryUsagePage 0xff00, usage 5, sensors named 'NAND CH0 temp'); ATA externals over Thunderbolt/SATA: IOATASMARTInterface (kIOATASMARTUserClientTypeID); optional `smartctl -a -j` if found in /opt/homebrew/bin or /usr/local/bin.

**Privileges**

none for internal NVMe SMART via the IOKit plug-in (works unprivileged on macOS); smartctl path also unprivileged for internal disk

**Notes**

USB-attached SATA/NVMe enclosures do not expose SMART on macOS without a third-party SAT driver; treat as 'no SMART' unless bundled/installed smartctl succeeds. No smartctl is installed on this machine, so native IOKit path is primary.

### SMP-04 Single drive verdict used everywhere (DriveVerdict)

Feasibility: **full**

**SMD Win behaviour**

Services/DriveVerdict.cs: one verdict per disk used by Storage, SMART, Dashboard, System Info, Surface Scan, Health check, notifications and reports. Figure = min(SMART score, SSD life left); labelled 'life left' when wear decides. Failing = critical counter (unreadable/pending sectors, NVMe critical warning, spare at threshold), score <60 % or life ≤10 %. Needs attention = score <90 %, life ≤30 %, or other out-of-range value. Wear alone is not a problem; current temperature and past hot time are excluded. Figure capped (≤80 % with a warning, ≤40 % when critical); 0 % with no problem means 'not worked out'. Windows-logged disk errors add a warning (often cable/adapter on externals). SMART predict-failure flag counts.

**macOS mapping**

Port the verdict as a pure Swift function with the same thresholds and caps, fed from NVMe SMART log (critical_warning bits, available_spare vs threshold, percentage_used, media_errors) and ATA attributes for external SATA. Kernel-logged I/O errors for the disk (unified log) add the warning tier.

**APIs and commands**

Pure Swift model + unit tests (port SMDWin.Tests cases); inputs from IONVMeSMARTInterface / IOATASMARTInterface; `diskutil info -plist` 'SMARTStatus' (Verified/Failing) as the predict-failure flag.

**Privileges**

none

### SMP-05 Extra storage checks (why a drive is slow though SMART is fine)

Feasibility: **partial**

**SMD Win behaviour**

Services/StorageChecks.cs, read-only notes on the disk card: link check (SATA II instead of III; NVMe on fewer PCIe lanes or older generation than supported); partitions not 4K-aligned; TRIM off for SSDs; disk errors Windows logged in last 30 days attributed to the drive (softer wording for USB/SD since disk numbers shift); SMR hard disks; firmware versions with known serious bugs.

**macOS mapping**

Link check for externals: USB device negotiated at lower speed than it supports (e.g. USB 3 drive on 480 Mb/s), Thunderbolt link width/speed; internal Apple SSD has no link to check. TRIM status per disk (always on internally; external SSDs show 'TRIM Support: No' unless trimforce enabled). Alignment check dropped (not applicable to GPT/APFS created by Disk Utility) and explained only if an MBR external is misaligned. Disk I/O errors from the unified log in the last days attributed by BSD name. SMR/known-firmware table kept for external models.

**APIs and commands**

IORegistry: IOUSBHostDevice 'Device Speed' vs bcdUSB / 'kUSBCurrentSpeed', IOThunderboltSwitch 'Link Speed'; `system_profiler SPNVMeDataType SPSerialATADataType -json` ('TRIM Support'); OSLogStore(scope: .system) or `log show --last 7d --predicate 'process == "kernel" AND (eventMessage CONTAINS "I/O error" OR eventMessage CONTAINS "disk" AND eventMessage CONTAINS "error")'`; DiskArbitration for BSD name mapping.

**Privileges**

none for IORegistry; reading system-scope unified log needs an admin user (log show works for admin group without sudo); otherwise degrade with 'could not read the log'

**Notes**

`log show` over 30 days is slow (minutes); limit to 7 days by default and cache 60 s like the original.

### SMP-06 Disk activity charts (all drives + per disk)

Feasibility: **full**

**SMD Win behaviour**

Shared 'Disk activity' card under the tabs (not on Space usage): read + write KB/s, one point per second, up to 60 minutes, gaps where there were no reads; time window buttons 60 s / 5 min / 15 min / 1 h. Each disk card has its own chart with read/write of that disk, response time (ms), busy %, and peak in tooltip; an idle disk keeps a zero line; a disk with no counter keeps the old card without an empty chart (views/MainWindow.StorageDiskActivity.cs, StorageCharts.cs, Services/PerDiskActivityReader.cs, NtDiskReader.cs). Same chart reused on Benchmark and Surface Scan tabs.

**macOS mapping**

Same charts fed once per second from IOBlockStorageDriver statistics deltas: bytes read/written, operations, total time read/write -> average response time = Δtime/Δops; busy % derived from Δ(total time)/interval capped at 100. Kept in a shared 3600-point ring buffer so every tab shows the same history.

**APIs and commands**

IOKit: IOServiceGetMatchingServices('IOBlockStorageDriver'), property 'Statistics' {Bytes (Read), Bytes (Write), Operations (Read/Write), Total Time (Read/Write), Latent Read/Write Time, Errors (Read/Write), Retries}; parent IOMedia for BSD name; Swift Charts or Canvas for drawing.

**Privileges**

none

**Notes**

'Errors (Read)/(Write)' and 'Retries' counters from the same dictionary are a free extra health signal.

### SMP-07 SMART tab: verdict + full explained table

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Smart.cs + Models/SmartInfoRow.cs, NvmeHealthRow.cs: verdict in words ('All N SMART values within limits' / 'N of M values need attention') plus the important attributes; full table of every attribute with value, raw, threshold, OK/WARNING status and a plain-language explanation per attribute (PageText strings such as Runtime Bad Block, End-to-End Error Count); NVMe health log rows (critical warning, spare, % used, data units, power cycles, hours, unsafe shutdowns, media errors coloured when >0, error log entries, temperature) with note 'read directly from the NVMe Health Log'. Lifetime written/read decoded per vendor units (Services/LifetimeData.cs). Message when SMART cannot be read (USB sticks, RAID/USB controllers) including smartctl's own reason. USB bridge fallbacks (JMicron/ASMedia/Realtek -d options) tried only after normal forms fail (Services/SmartctlService.cs).

**macOS mapping**

Same tab: verdict sentence, key values, and full table with per-row explanation in four languages. For the internal Apple SSD show every NVMe SMART/Health log field; add Identify data (model, firmware, serial, capacity, NVMe version). External Thunderbolt NVMe same path; external SATA via ATA SMART attribute table (reuse the attribute-ID explanation catalogue). Clear 'this drive does not report health data' band for USB sticks/SD cards/USB bridges.

**APIs and commands**

IONVMeSMARTInterface (SMARTReadData, GetIdentifyData, GetLogPage for error log 0x01); IOATASMARTInterface (SMARTReadData, SMARTReadDataThresholds, SMARTReturnStatus); `diskutil info -plist diskN` SMARTStatus; `system_profiler SPNVMeDataType -json`; optional bundled/installed smartctl 7.4+ (`smartctl -a -j /dev/diskN`, `-d sntjmicron` etc.) to cover USB bridges.

**Privileges**

none

**Notes**

Apple's internal controller returns a standard-format log but some fields (e.g. host read/write commands) can be zero on some models: show 'not reported' rather than 0.

### SMP-08 SMART self-tests (short / extended / abort)

Feasibility: **partial**

**SMD Win behaviour**

Buttons 'Short test (~2 min)', 'Extended test (hours)', 'Abort' (views/MainWindow.Smart.cs, SmartctlService.StartSelfTest). Test runs on the drive controller; progress polled every 15 s ('Test running… ~N% complete' only if the drive reports a percentage); result from the self-test log kept visible; only one test tracked at a time ('A self-test is already running on another drive'); buttons disappear with a short explanation when the device cannot self-test; grid updated only if the tested disk is still selected.

**macOS mapping**

Offer self-tests only where supported: external SATA drives via ATA SMART execute-offline-immediate, and NVMe drives that advertise Device Self-test (OACS bit 4) via smartctl when available. Apple internal SSDs do not support the NVMe self-test command: hide the buttons and show the explanation, and point to the Surface/read scan and Apple Diagnostics instead.

**APIs and commands**

IOATASMARTInterface.SMARTExecuteOffLineImmediate(extendedTest:) + SMARTReadData self-test status byte; NVMe: Identify Controller OACS check via GetIdentifyData, then `smartctl -t short|long|-X` (smartctl 7.4+) if installed; polling timer 15 s.

**Privileges**

none for ATA plug-in; smartctl self-test on some devices may require root (admin-once via osascript)

**Notes**

Without smartctl there is no public NVMe admin pass-through for the self-test opcode on macOS.

### SMP-09 SMART history, degradation alerts and endurance forecast

Feasibility: **full**

**SMD Win behaviour**

Services/SmartHistoryService.cs: saves a SMART snapshot per disk at most once per hour (also checked against the last snapshot on disk across restarts) into the portable Data folder; key = serial (+ model for USB since adapters share serials). Surface-scan results are stored in the same history. CheckDegradation compares the newest snapshot with earlier ones: reallocated sectors increased, pending increased, wear dropped significantly -> alert band on the disk card and a notification. TryEnduranceForecast: 'About 25 GB written per day — at this pace about 9 years left' only with ≥2 readings ≥ a day (forecast ≥3 days) apart, >1 % worn and a reported life value; never a made-up figure. Remaining-life estimate sits in the health tooltip; visible red row only when ≤1 year.

**macOS mapping**

Identical: JSON history in ~/Library/Application Support/Mac Checkup/smart-history, hourly cap, same degradation rules mapped to NVMe fields (media errors increased, available spare dropped, percentage used jumped, critical warning appeared) and ATA fields for externals; same endurance sentence from Data Units Written deltas and Percentage Used; UNUserNotification / in-app notification when degradation is detected.

**APIs and commands**

Foundation Codable + FileManager; IONVMeSMARTInterface for readings; UserNotifications (UNUserNotificationCenter) for alerts; pure-Swift forecast with unit tests.

**Privileges**

none

**Notes**

History only grows while the app runs (no background agent), same as SMD Win.

### SMP-10 Surface scan (read test of the whole drive)

Feasibility: **partial**

**SMD Win behaviour**

views/MainWindow.SurfaceScan.cs, SurfaceScanVisuals.cs: reads the whole physical disk unbuffered (FILE_FLAG_NO_BUFFERING, sector-aligned buffer, 1 MB blocks on HDD/USB, 4 MB on SSD), read-only. Shows a block map (legend states how much one square represents), colours by response time, histogram in 6 bins (<10, 10–30, 30–120, 120–500, >500 ms, read error), 'Read speed along the drive' curve with right-click range menu (whole disk / scanned / last N minutes), list of problems with neighbouring slow/unreadable blocks merged into zones, current speed, temperature and health of the chosen disk shown before and during the scan, count of sectors already remapped per SMART. Start button toggles to red Stop; 'Scan stopped by user'. Result saved to SMART history and can raise a degradation alert. Non-media error codes are logged. Recommended as the only check for USB sticks/cards.

**macOS mapping**

Same UI. Engine reads the raw device /dev/rdiskN sequentially with F_NOCACHE, 4 MB blocks (1 MB on HDD/USB), timing every block. For the internal Apple SSD and any disk when the user declines admin rights, fall back to an unprivileged 'file-level read scan': read every file on the chosen volume uncached and report unreadable/slow files (explained as covering used space only).

**APIs and commands**

open('/dev/rdiskN', O_RDONLY) + fcntl(F_NOCACHE, 1) + pread with posix_memalign buffer; DKIOCGETBLOCKSIZE / DKIOCGETBLOCKCOUNT ioctls for geometry; privileged reader as a small root helper (SMAppService.daemon + XPC streaming timings) or one-off `osascript ... with administrator privileges` launching a bundled reader CLI that streams JSON lines; fallback FileManager enumerator + read(2) with F_NOCACHE.

**Privileges**

helper (root needed to open /dev/rdisk*); unprivileged fallback scans files only

**Notes**

On Apple Silicon the internal volume is hardware-encrypted, but raw reads still exercise every NAND-mapped LBA through the controller, so the timing map is meaningful; unreadable blocks return EIO. SSD reads of unmapped (trimmed) LBAs are served instantly, which should be explained.

### SMP-11 Surface scan watchdog

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.SurfaceWatch.cs: every minute during the scan SMART is re-read; too hot (HDD ≥55 °C, SSD ≥70 °C) pauses the scan until the drive cools by 5 °C; 8 or more sectors reallocated since the scan began stops the scan with advice to copy data off first. Disks without SMART are scanned as before.

**macOS mapping**

Same watchdog: pause on NVMe composite temperature ≥70 °C (resume at −5 °C); stop when media errors grow by ≥8 or available spare falls / critical warning appears during the scan (ATA reallocated count for external HDDs).

**APIs and commands**

IONVMeSMARTInterface.SMARTReadData / IOATASMARTInterface on a 60 s timer; IOHIDEventSystemClient NAND temperature as fallback.

**Privileges**

none

### SMP-12 Disk benchmark (sequential, 4K random, queue depth, latency)

Feasibility: **full**

**SMD Win behaviour**

Services/DiskBenchmarkService.cs, views/MainWindow.DiskBenchRun.cs, StorageBench.cs. Full mode (internal): 512 MB file, 3 sequential write + 3 read passes (averages skip pass 1 to avoid SLC warm-up), 4K random read (2000 ops) and write (500 ops) on a 256 MB file, latency test (1000 ops; P50/P95/P99/min/avg/max in µs), queue-depth tests (sequential Q8, 4K Q32 read/write). Quick mode auto for removable (128 MB, 1 pass) with an 'Extended' checkbox to force Full. Unbuffered + write-through I/O. Pre-checks free space (file + reserve of 2 %/≥1 GB); slow-write calibration switches to a reduced variant and warns ('Writing to this drive is very slow…' with causes and advice); 5-minute watchdog; leftover test files older than 1 h cleaned. Live screen: two segmented dials (read, write) with auto-extending scale, chart with X = data transferred, stage pills (Write/Read/Random 4K/Latency/queue), min/max under dials; one button starts and stops. Results card: dials, per-pass chart, test table with block bars and the 'typical range' for the drive type, footer with latencies, previous run and difference, rating. Cache warnings: speed looks like SSD but latency like HDD (SSHD / USB bridge cache). 'about 1 min' note.

**macOS mapping**

Same test plan and screens on the chosen volume (test file in a hidden folder at the volume root or user-chosen folder when the root is not writable). Reference 'typical ranges' updated for Apple internal SSDs (M1–M4 classes), Thunderbolt NVMe, USB SSD, HDD, SD card. Rating and warnings retained (drop SSHD wording; keep USB-bridge cache warning and slow-write warning, add 'drive nearly full' and 'base-model single-NAND SSD' notes).

**APIs and commands**

POSIX open/pread/pwrite with fcntl(F_NOCACHE) and fcntl(F_FULLFSYNC)/F_BARRIERFSYNC for write-through, posix_memalign buffers, mach_absolute_time/ContinuousClock for latency, DispatchQueue.concurrentPerform or N threads for QD8/QD32, fcntl(F_PREALLOCATE) for the test file; URLResourceKey.volumeAvailableCapacityKey; statfs for device and block size; Swift Charts/Canvas for dials.

**Privileges**

none

**Notes**

APFS is copy-on-write and the internal SSD is encrypted; results are file-system level like the original. Exclude the test folder from Time Machine/Spotlight (.metadata_never_index) and always delete on stop/crash recovery.

### SMP-13 Benchmark history and comparison

Feasibility: **full**

**SMD Win behaviour**

Services/DiskBenchHistory.cs: last 20 runs per disk in disk-benchmark-history.json (key = model + capacity); 'previous run' and difference shown in the results footer; only runs of the same kind (Quick vs Full) are compared; cancelled/failed runs do not enter history. DiskAdvancedService gives the percentile vs typical drives of that class.

**macOS mapping**

Identical JSON history in Application Support keyed by serial/model+capacity; same comparison rules and percentile vs class reference table.

**APIs and commands**

Foundation Codable, FileManager.

**Privileges**

none

### SMP-14 More drive tests: real capacity, sustained write, access time

Feasibility: **full**

**SMD Win behaviour**

views/DriveTestsWindow.cs + Services/DriveTests.cs (Storage → Benchmark → More drive tests). Each test: description, drive picker, Start/Stop, progress, plain-word result. (1) Real capacity for USB sticks/cards: fills free space with deterministic data (SplitMix64 per 8-byte word by position + seed), reads back uncached, finds where data stops being correct (fake-capacity sticks). (2) Sustained write: one big file, speed per second, detects SLC-cache size and after-cache speed; never fills the drive (leave 10 % + 5 GB). (3) Access time for hard disks: random reads over the whole disk, average without worst 2 %. Test files always deleted, also on stop or failure.

**macOS mapping**

Same window and three tests. Real capacity and sustained write are file-based and port directly. Access time: on a mounted external HDD use random uncached reads across a large span; whole-device random reads when the privileged reader is available.

**APIs and commands**

pwrite/pread with F_NOCACHE + F_FULLFSYNC, deterministic SplitMix64 generator in Swift, statfs free space; raw /dev/rdiskN random pread via the root helper for whole-disk access time; DiskArbitration to restrict capacity test to removable/external media.

**Privileges**

none for capacity and sustained write; helper/admin-once for whole-disk access time (file-based fallback without it)

**Notes**

exFAT/FAT32 sticks: split the fill into ≤4 GB files on FAT32.

### SMP-15 Maintenance cards: TRIM, file-system check, APM

Feasibility: **analog**

**SMD Win behaviour**

Overview maintenance row (views/MainWindow.StorageTabs.cs, StorageShortcuts.cs, Services/DiskAdvancedService.cs): TRIM status per NTFS drive (fsutil DisableDeleteNotify) and a 'run TRIM now' action (Optimize-Volume -ReTrim, output filtered to the useful lines, status list refreshed after); Partition health: chkdsk /scan (online, non-destructive, up to 10 min, parsed summary, Stop toggle, drive combo); APM level for HDDs (smartctl -g apm, without waking a sleeping disk).

**macOS mapping**

TRIM card: status per SSD (internal always on; externals show whether TRIM is supported) with explanation that macOS trims continuously and that `trimforce` for third-party SSDs is a manual system change (link/instructions only, not automated). File-system check card: 'First Aid (verify)' per volume/container using a live, non-destructive verify with streamed, summarized output and a Stop button; repair is offered only as 'open Disk Utility' or an explicit confirmed repairVolume for external volumes. APM card: shown only for external ATA HDDs; otherwise replaced by 'put hard disks to sleep' (pmset disksleep) info.

**APIs and commands**

`system_profiler SPNVMeDataType SPSerialATADataType -json` (TRIM Support); `diskutil verifyVolume <mount>` and `diskutil apfs verifyContainer`/`fsck_apfs -n -l` with Process + Pipe streaming; `diskutil repairVolume` (externals, confirmed); `pmset -g custom` disksleep; NSWorkspace open Disk Utility.

**Privileges**

none for verifyVolume on most volumes (diskutil asks for admin when required); admin-once for verifying the boot container if denied

**Notes**

Live verify of the boot volume briefly freezes I/O; warn in the confirmation. No manual 'retrim' exists on macOS.

### SMP-16 'Free up space' card and Clean up shortcut

Feasibility: **full**

**SMD Win behaviour**

Overview 'Free up space' card and the per-partition 'Clean up' button open the same dialog and safe rules as Tools → Auto-Clean (one copy of the clean-up code) (views/MainWindow.StorageShortcuts.cs, AutoCleanDialog.cs). Total shown and confirmed before deleting; deleted temp files are not recoverable.

**macOS mapping**

Same card: estimate of safely reclaimable space (user caches, logs, Trash, Xcode DerivedData etc.) with a button opening the shared clean-up preview dialog; total shown and confirmed.

**APIs and commands**

Shared CleanupEngine (see Space usage clean-up); FileManager size enumeration with URLResourceKey.totalFileAllocatedSizeKey.

**Privileges**

none (user-level locations); Full Disk Access improves coverage

### SMP-17 Space usage: scan, treemap, largest files

Feasibility: **full**

**SMD Win behaviour**

views/SpaceView.cs, SpaceView.Map.cs, Services/SpaceTree.cs, MftScanner.cs, NtfsMft.cs, LargeFileCategory.cs. Bar: partitions as pills (name, usage bar, free), Scan / Stop / Scan again, status ('N files · S s', 'NTFS index'). KPIs: Free after cleanup, Safe to remove, Check first, Scanned ('not yet' before first scan). Map: squarified treemap, area = size, coloured by category (Documents & media, Downloads, Programs & app data, Games, Windows, Safe to remove, Archives, Disk images & installers, Other; hatched pattern variants), light/dark colours. Modes: 'Folders' (large folders show their content inside, click to drill, breadcrumb path, items <0.4 % folded into 'Smaller items') and 'Largest files' (50 largest; filters All / Videos & media / Disk images & installers / Archives / Older than 1 year). Selected file panel: size, type, last changed (today/yesterday/N days/months/years ago), category hint, Open folder, Copy path, Move to Recycle Bin (confirmation, warning for program/game files). Context menu: Open in Explorer, Show inside parent, recycle folder (confirm with size and file count; protected system folders refuse: drive root, Windows, Program Files, ProgramData, Users, own profile). Fast scan from the NTFS MFT when it fits in free memory, otherwise folder-by-folder at background priority; 'little free memory, slower scan used'; watchdog stops the scan if the window is blocked >8 s; stopped scans are ignored on arrival and memory released. Sparse/compressed files use real allocated size. Scanning overlay with progress and current step.

**macOS mapping**

Same view on a chosen volume or folder. Categories renamed for macOS: Documents & media, Downloads, Applications & app data (~/Library/Application Support, /Applications), Games, macOS (System, Library, private), Developer (Xcode, simulators, Homebrew, node_modules), Safe to remove, Archives, Disk images & installers (.dmg/.pkg/.iso/.ipsw), Other. Fast path uses bulk attribute enumeration; sizes are allocated sizes; APFS clones and sparse files handled; skip the read-only System volume duplicates and firmlink loops; show purgeable space and local Time Machine snapshots as their own blocks. Actions: Show in Finder, Copy path, Move to Trash (recoverable), protected-folder rules (/, /System, /Library, /Applications root, /Users, home root, ~/Library root). Prompt for Full Disk Access with a plain explanation when protected folders are unreadable, and scan what is allowed without it.

**APIs and commands**

getattrlistbulk(2) (ATTR_CMN_NAME, ATTR_FILE_ALLOCSIZE, ATTR_CMN_MODTIME, ATTR_CMN_OBJTYPE) or fts(3) / FileManager.enumerator with URLResourceKey.totalFileAllocatedSizeKey, isVolumeKey, isSymbolicLinkKey; searchfs not needed; QoS .utility + Task cancellation; UTType for file kind; NSWorkspace.activateFileViewerSelecting, NSPasteboard, FileManager.trashItem(at:resultingItemURL:) / NSWorkspace.recycle; `tmutil listlocalsnapshots /`, URLResourceKey.volumeAvailableCapacityForImportantUsageKey; TCC Full Disk Access deep link x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles; DispatchSource.makeMemoryPressureSource to abort on memory pressure.

**Privileges**

none; Full Disk Access (user-granted TCC) for complete results (Mail, Messages, other containers, Time Machine)

**Notes**

No MFT equivalent, but getattrlistbulk scans ~1M files in a few seconds on Apple SSDs. Hard links/clones can make the sum exceed used space; reconcile with statfs and show the difference as 'System & snapshots'.

### SMP-18 Space usage: recommendations and safe clean-up

Feasibility: **full**

**SMD Win behaviour**

Services/SpaceCleanup.cs, TempCleanup.cs, views/CleanPreviewDialogs.cs. Recommendations panel with checkboxes in two groups: 'Safe to remove' (Temporary files, Windows Update cache, Recycle Bin 'emptied, cannot be undone', Browser caches, Thumbnail cache 'rebuilt by Windows') ticked via 'Select safe', deleted directly; 'Check first' (Installers in Downloads any age; Old downloads not used in 90+ days) unticked by default and moved to the Recycle Bin. 'Clean up' asks for confirmation listing the total; shows 'N freed. Scan again to update the map'. Safety rules for temp: only two fixed folders (not TEMP/TMP variables), folder identity verified, links never followed, files pending rename at reboot kept, System-attribute and the app's own files kept, only files older than 7 days, in-use files skipped and counted in the log, empty old folders removed deepest first.

**macOS mapping**

Same two groups. Safe to remove: user caches (~/Library/Caches/* older than 7 days, excluding the app's own and CloudKit/essential bundles on a deny-list), user logs (~/Library/Logs, DiagnosticReports older than 30 days), Trash (permanent, flagged 'cannot be undone'), browser caches (Safari, Chrome, Firefox, Edge cache folders only), QuickLook thumbnail cache (rebuilt by macOS), Xcode DerivedData and old simulator caches, software-update leftovers (/Library/Updates, admin). Check first (moved to Trash): .dmg/.pkg/.zip installers in Downloads, downloads untouched for 90+ days, old iOS device backups, large Mail downloads. Same safety rules: fixed known folders resolved via FileManager URLs (never $TMPDIR indirection), verify not a symlink, never follow links, age ≥7 days by both creation and modification, skip files in use, never touch /System or other apps' containers data. Because caches are deleted (not revertible), the dialog states it and lists the total; everything user-owned goes to Trash so it is recoverable.

**APIs and commands**

FileManager.urls(for: .cachesDirectory / .trashDirectory / .downloadsDirectory), FileManager.removeItem and trashItem; URLResourceKey.contentAccessDateKey/creationDateKey/contentModificationDateKey/isSymbolicLinkKey; `qlmanage -r cache`; `xcrun simctl delete unavailable` (optional, confirmed); `tmutil thinlocalsnapshots / <bytes> 4` (admin, optional item); osascript with administrator privileges for /Library/Updates and system caches only.

**Privileges**

none for user-level items; admin-once for system-level items (optional, clearly labelled); Full Disk Access for Safari/Mail caches

**Notes**

Do not copy Windows' 'emptying Recycle Bin' silently: on macOS emptying Trash with FDA missing can fail for some items; report skipped count.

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

