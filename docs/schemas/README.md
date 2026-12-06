# Implementation schemas: rules that apply to every module

Each file in this folder is the complete brief for one feature module. Read this file, then
`docs/CORE_API.md` (every public declaration of the shared core), then your module's schema.
`docs/PLAN.md` gives the overall architecture.

## 1. Ownership and frozen parts

- You own exactly two directories: `Sources/<Target>/` and `Tests/<Target>Tests/`. Create any files and
  sub-folders you like inside them.
- Everything else is frozen: `Package.swift`, `Sources/CheckupCore`, `Sources/CSensors`, `Sources/MacCheckup`,
  other modules, `docs/`, `scripts/`. **If you need a core change, add the helper inside your module instead.**
- A module depends only on `CheckupCore` (and system frameworks). It never imports another feature module.
  No third-party packages.
- Keep the public entry points that the scaffold created: the module enum (`<Name>Module.descriptor`,
  `<Name>Module.id`, `<Name>Module.resourceBundle`), the page view type names and the window ids. The app target
  already references them. The placeholder views live in `<Name>Module.swift`; move them to other files of
  your module if you like, but keep the type names and their `public init`s. You may add pages' internals, windows, toolbar entries, health checks, report
  sections, diagnostics and launch hooks by editing the descriptor in your own `<Name>Module.swift`.
- The sidebar pages are fixed (`PageID` in core). Do not try to add a page id. Extra screens are tabs inside
  your page, sheets, or auxiliary windows (`WindowDescriptor`, opened with `AppRouter.shared.openWindow(id:value:)`).

## 2. Language and platform

- macOS 14+, Apple Silicon only. Swift 6 toolchain, **Swift 5 language mode** (set in Package.swift), SwiftUI
  first, AppKit where SwiftUI cannot do it. Swift Charts is allowed; `Sparkline`, `DialGauge` and `BlockBar`
  from core cover the common cases and keep the look consistent.
- The app is not sandboxed and is ad-hoc signed. Private APIs are allowed, but each private call must fail
  soft: a missing symbol, key or tool results in "not available on this Mac", never a crash.
- No telemetry. Network access only for the features that the schema lists as using the network, and only
  when the user starts that feature (or enabled its background option).
- Never block the main thread: commands, file scans and IOKit sweeps run in `Task`/`Task.detached`; publish
  results on the main actor.

## 3. Page lifetime (important)

SwiftUI may recreate a page view every time the user navigates. Anything that must survive navigation
(a running test, a scan result, a ping history) lives in a module-owned store object
(`final class … : ObservableObject` with a `static let shared`), not in `@State`.
Pages observe `AppRouter.shared.refreshToken` (Cmd-R) to reload and `cancelToken` (Cmd-.) to stop the running
operation, and call `AppRouter.shared.consumeTarget(for:)` in `onAppear`/`onChange(of: targetToken)` to
honour deep links (see section 8).

## 4. Every page state must exist

Each data view has all of: **loading** (use `StateView`/`LoadState.view` from core), **empty**
("No kernel panics in the last 30 days" is a good result, say so), **error** (plain sentence, the technical
text behind a disclosure, a Retry button), **no permission** (what is missing, why, a button that opens the
right System Settings pane via `SettingsPane.open`, and what still works without it) and **not applicable**
(for Windows features with no Mac equivalent: one sentence that explains why, never a dead control).
Rows whose value cannot be read are hidden, they are not shown as dashes.

## 5. Wording

Plain language, problems first. A verdict line comes before figures. Every finding says what it means and
what to do. Technical identifiers (launchd labels, SMART attribute names, log subsystems) are secondary text.
No exclamation marks, no blame, no jargon without an explanation.

## 6. Localization

- All user-visible text goes through `L.s("<prefix>.<area>.<name>", "English fallback", args…)` with `{0}`,
  `{1}` placeholders. Your key prefix is in your schema. Shared words already exist under `core.*`
  (see `Sources/CheckupCore/Resources/Languages/en.json`); reuse them.
- Ship all four packs in `Sources/<Target>/Resources/Languages/{en,ro,de,fr}.json` (flat JSON object, keep the
  `_meta` entry). Every key in `en.json` must exist in `ro`, `de` and `fr` with the same placeholders and a
  real translation (Romanian with diacritics, German, French). The scaffolded test `testLanguageAudit` enforces
  key and placeholder parity; keep it passing.
- Views re-render on language change because the app root is keyed by the current language. Do not cache
  translated strings in stores; cache keys or raw values and translate when rendering.
- Numbers, sizes, durations, dates and temperatures go through `Format.*` (it honours the temperature unit).

## 7. System changes: confirm, journal, revert

Any action that changes the system (pmset, launchctl, deleting files, defaults write, network settings, fan
control, killing a process) follows this sequence:

1. Explain in plain words what will change and show the exact command or file list (`Confirm.ask`).
2. Record a `ChangeRecord` in `ChangeJournal.shared` **before** applying (key = stable identity of the setting,
   `original` = value read from the system right now, `applied` = new value, `temporary` when it should be
   undone at quit). The journal keeps the first original for a key.
3. Apply. Unprivileged when possible; otherwise ONE `CommandRunner.runAdmin(script:prompt:)` call that batches
   every privileged step of the action (one password prompt). Build scripts only with
   `CommandRunner.shellCommand`/`shellQuote`. Never pass secrets on a command line.
4. Verify by reading the value back; on failure tell the user and `forget` the record if nothing changed.
5. Add an `ActivityLog.shared.add(tool:note:kind:)` entry.
6. Register a reverter for each of your kinds in the descriptor's `onLaunch`
   (`ChangeJournal.shared.registerReverter(kind: "<module-id>.<name>") { record in … }`) so the Tools > History
   card and your own "Undo" links can revert it. Journal keys and kinds are prefixed with your module id.

Deleting user data is the exception to "revertible": move to the Trash (`NSWorkspace.shared.recycle` /
`FileManager.trashItem`) when possible; when a permanent delete is the point (caches), list the items and
sizes first and say that it cannot be undone. If the user cancels the admin prompt
(`CommandResult.cancelledByUser`) nothing is changed and no error is shown.

## 8. Cross-module contracts (the only ways modules interact)

| Mechanism | Use |
|---|---|
| `SensorHub.shared` | Live sensor snapshots and histories (CPU/GPU load, temperatures, clusters, power, memory, disk and network rates, battery, fans). Do not create a second sampler for these. Use `beginBoost()/endBoost()` while a test needs fast sampling. |
| `AppRouter.shared.navigate(to:target:)` | Jump to another page. Target strings each page must accept: storage `overview`, `smart`, `tests`, `space`, `benchmark`; network `overview`, `apps`, `diagnose`, `ping`, `trace`, `dns`, `ports`, `lan`, `speed`, `wifi`, `firewall`, `fixes`; power `battery`, `energy`, `sleep`, `awake`, `history`; thermal `stress`, `sensors`; memory `test`; benchmark `run`; tools `repair`, `clean`, `optimize`, `autoclean`, `reinstall`, `tests`, `history`, `shutdown`, `shell`; log `search:<text>`; crashes `<report file name>`; applications `<bundle id>`; processes `<pid>`; background-items `<launchd label>`; settings `general`, `appearance`, `alerts`, `widget`, `advanced`, `sensors`, `data`. Unknown targets are ignored. |
| `AppRouter.shared.openWindow(id:value:)` | Open an auxiliary window by id (ids are listed per module in PLAN.md). |
| `AppRouter.shared.setBadge(_:for:)` | A module sets the sidebar badge of its own pages only. |
| `AppRouter.shared.setTestRunning(_:on:)` | Mark a long test as running (sidebar shows activity; the shell keeps the app alive and starts sensor logging if enabled). |
| `NotificationHub.shared.post` | User-facing alerts (in-app list and system notification). Pick the matching `AlertKind`; the hub applies cooldowns. |
| `ModuleDescriptor.healthChecks` | Each module contributes `HealthCheckDefinition`s for its area. The Health Check window (dashboard-health) runs them all. A check is fast (target under 5 s, hard timeout in the definition), never prompts for a password, never changes anything, and returns `notTested` with a reason when it cannot run. |
| `ModuleDescriptor.reportSections` | Each module returns `ReportSection`s (current state of its area) for the HTML/PDF report composed by system-info. |
| `ModuleDescriptor.diagnostics` | Each module contributes `DiagnosticContribution`s (files written into a given folder, honouring `redact`) for the diagnostic package built by system-info. |
| `TestResultStore.shared` | Finished tests are saved as `TestRecord` (`kind`: `cpu-stress`, `gpu-stress`, `system-stress`, `memory-test`, `benchmark`, `surface-scan`, `battery-test`). Other modules read `latest(kind:)`. |
| `SettingsStore.shared` | Shared settings are fields of `AppSettings`. Module-private settings use `value("<module-id>.<name>", default:)` / `setValue`. `settings.sensorLogging` is the one shared switch for CSV sensor logging: thermal-stress flips it from its page, shell-settings owns the logger. |
| `ChangeJournal.shared`, `ActivityLog.shared` | Section 7. The Tools page (diagnostics-tools) lists both. |

## 9. Tests

- XCTest. Every test class starts with `override class func setUp() { TestSupport.useTemporaryDataFolder() }`
  so nothing touches the real data folder.
- Separate **parsing and decision logic** from I/O: parsers take `String`/`Data`/dictionaries and return
  models; verdict functions take models and return `Severity`/`Problem`. These are tested with fixtures
  embedded in the test source (string literals). Tests must pass on any Mac, including one without a battery,
  fans or Wi-Fi, and in CI without a GUI session, without network and without admin rights.
- Tests never run privileged commands, never change system settings, never need network, and finish quickly
  (the whole module suite under about 20 seconds).
- Keep the two scaffolded tests (`testDescriptorIsWired`, `testLanguageAudit`); update the page count if the
  schema changes it (it should not).

## 10. Definition of done for a module

1. `swift build` and `swift test` pass for the whole package with no new warnings in your module.
2. Every feature in your schema's feature list is implemented, mapped as described, or shows the stated
   "not applicable" explanation. Nothing is silently dropped.
3. All page states (section 4) exist; all system changes follow section 7.
4. Health checks, report sections and diagnostic contributions listed in the schema are provided.
5. Four language packs are complete.
6. Commit locally in logical steps. Never push.
