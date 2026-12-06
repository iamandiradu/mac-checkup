# Implementation schema: power

Target `PowerFeature` (sources `Sources/PowerFeature/`), tests `PowerFeatureTests` (`Tests/PowerFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Power page: battery card, battery health, Low Power Mode, apps using the battery, power use now and monthly cost, battery history viewer, battery test, energy mode card (pmset), sleep timers, keep awake, what keeps the Mac awake / wake reasons, start-up and shut-down, recent starts and stops with Power History window, power check with one-click revertible fixes, UPS card.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| SMP-25 | Power page layout (desktop vs laptop) | full |
| SMP-26 | Battery card: charge, state verdict, figures, runtime estimates | full |
| SMP-27 | Battery health card | full |
| SMP-28 | Battery saver card | analog |
| SMP-29 | Apps using the battery | full |
| SMP-30 | Power use now + monthly energy cost | full |
| SMP-31 | Battery report / history viewer | partial |
| SMP-32 | Battery test window | full |
| SMP-33 | Power plan card (dial, plans, per-source plan) | analog |
| SMP-34 | Processor steps and advanced processor settings (boost, min/max state, USB suspend, PCIe) | analog |
| SMP-35 | 'When the Mac is not used' timers, lid and power button | partial |
| SMP-36 | Keep awake | full |
| SMP-37 | What keeps the PC awake / wake-ups / devices that can wake it | partial |
| SMP-38 | Start-up and shut-down card | analog |
| SMP-39 | Recent starts and stops + Power History window | full |
| SMP-40 | Power check (findings with one-click fixes) and system reports | analog |
| SMP-41 | UPS card | full |
| SMP-42 | Cross-cutting behaviour for this area (notifications, dashboard rows, reports, persistence, languages) (shared: implement the part that concerns this module's pages) | full |

## Entry points (already scaffolded, keep the names)

- `PowerModule.descriptor` (id `power`), page `PowerPage` (`PageID.power`), windows `power-history`,
  `power-check`, `battery-history`.
- Localization key prefix: `power.`

## Files to create (inside `Sources/PowerFeature/`)

| File | Content |
|---|---|
| `PowerModule.swift` | Descriptor, health checks, report sections, diagnostics, `onLaunch` (reverters, battery history sampler, restore temporary changes), `onTerminate` (release keep-awake, restore temporary changes). |
| `Page/PowerPage.swift` | Layout switch desktop vs laptop (`MachineInfo.current`), deep-link targets `battery`, `energy`, `sleep`, `awake`, `history`. |
| `Battery/BatteryCard.swift`, `Battery/BatteryModel.swift` | Charge, state verdict, figures, runtime estimates. |
| `Battery/BatteryHealth.swift` | Health card + pure verdict (capacity %, cycles vs design limit, condition, temperature). |
| `Battery/BatteryHistory.swift`, `Battery/BatteryHistoryWindow.swift` | Own sampler (every 5 min → `battery-history.json`, 90 days) + `pmset -g log` import; charts. |
| `Battery/BatteryTest.swift` | Discharge/charge test (rate, projected runtime) → `TestRecord` kind `battery-test`. |
| `Battery/LowPowerCard.swift` | Low Power Mode (the Battery saver analog), charge limit / optimized charging status. |
| `Battery/EnergyImpact.swift` | "Apps using the battery" from `ProcessSampler` energy figures. |
| `Energy/PowerNow.swift` | Power use now (system, CPU, GPU, adapter) + monthly cost. |
| `Energy/EnergyModeCard.swift`, `Energy/Pmset.swift` | Energy mode per power source; all `pmset` reading/writing and parsing. |
| `Energy/ProcessorNotes.swift` | Processor steps / boost / min-max state / USB suspend / PCIe: Apple-silicon explanation card with the live E/P cluster frequencies. |
| `Sleep/SleepTimers.swift` | Display/computer sleep timers per source, lid and power button behaviour (read-only facts where macOS has no setting). |
| `Sleep/KeepAwakeCard.swift` | Keep awake (core `KeepAwake`, optional duration). |
| `Sleep/Assertions.swift` | What keeps the Mac awake, wake reasons, devices that can wake it. |
| `Boot/StartupCard.swift` | Start-up and shut-down options (auto-boot on lid open/power, restart after power failure, wake for network). |
| `History/PowerEvents.swift`, `History/PowerHistoryWindow.swift` | Starts, stops, sleeps, wakes, unexpected shutdowns. |
| `Check/PowerCheck.swift`, `Check/PowerCheckWindow.swift` | Findings with one-click fixes; system reports. |
| `UPS/UPSCard.swift` | UPS presence and state. |

## Types and signatures

```swift
enum Pmset {                                             // parsing is pure
    static func parseCustom(_ text: String) -> [PowerSource: [String: String]]     // `pmset -g custom`
    static func parseCapabilities(_ text: String) -> Set<String>                    // `pmset -g cap`
    static func parseAssertions(_ text: String) -> [PowerAssertion]                 // `pmset -g assertions`
    static func parseLog(_ text: String) -> [PowerEvent]                            // `pmset -g log` (Sleep, Wake, DarkWake, Start, Shutdown cause)
    static func parseBattery(_ text: String) -> BatteryLine?                        // `pmset -g batt`
    static func parseSchedule(_ text: String) -> [ScheduledEvent]                   // `pmset -g sched`
    static func read() async -> [PowerSource: [String: String]]
    static func set(_ key: String, value: String, source: PowerSource, title: String, temporary: Bool = false) async -> Bool   // journal + admin
}
enum PowerSource: String, Codable, CaseIterable { case battery, ac, ups }          // pmset flags -b, -c, -u
struct PowerAssertion: Equatable { var pid: Int32; var process: String; var type: String; var name: String; var preventsDisplaySleep: Bool; var ageSeconds: Double? }
struct PowerEvent: Codable, Equatable, Identifiable { var id: String; var date: Date; var kind: PowerEventKind; var detail: String; var unexpected: Bool }
enum BatteryVerdict {                                    // pure
    static func state(_ b: BatteryState) -> (severity: Severity, headline: String)
    static func health(maxCapacityPercent: Double?, cycles: Int?, designCycles: Int?, condition: String?, temperatureC: Double?) -> (severity: Severity, headline: String, reasons: [Problem])
    static func runtimeEstimate(percent: Double, watts: Double, fullChargeWh: Double) -> TimeInterval?
}
enum EnergyCost { static func monthly(watts: Double, hoursPerDay: Double, pricePerKWh: Double) -> Double }   // pure
struct PowerFinding: Identifiable, Equatable { var id: String; var severity: Severity; var title: String; var explanation: String; var fix: PowerFix? }
enum PowerCheck { static func evaluate(settings: [PowerSource: [String: String]], assertions: [PowerAssertion], battery: BatteryState?, events: [PowerEvent]) -> [PowerFinding] }   // pure
final class PowerStore: ObservableObject { static let shared: PowerStore /* cached pmset settings, events, assertions, refresh() */ }
```

## Data sources (summary; details per feature below)

- Battery live values: `SensorHub.shared.snapshot.battery` (`BatteryState` from `AppleSmartBattery`: percent,
  charging, watts, cycle count, design/full capacity, temperature, time remaining). More fields via
  `IORegistry.properties(className: "AppleSmartBattery")` and `system_profiler -json SPPowerDataType`
  (condition, maximum capacity, charger wattage).
- `pmset -g custom|cap|assertions|log|batt|sched|therm|ps`, `/usr/bin/pmset -g stats`. Writing: admin
  `pmset -a|-b|-c|-u <key> <value>` through `Pmset.set` (journal kind `power.pmset`, key
  `power.pmset.<source>.<key>`, original value read just before).
- Low Power Mode: `pmset -g custom` `lowpowermode`; set per source with admin `pmset`. High Power Mode
  (`powermode 2`) only where `pmset -g cap` lists it. These are the Windows "power plan" analog: the plan dial
  maps to Low Power / Automatic / High Power per source.
- Windows-only processor settings (boost mode, min/max processor state, USB selective suspend, PCIe link
  power) have no user setting on Apple silicon: show the explanation card, no controls.
- Apps using energy: `ProcessSampler` (`rusage_info_v4` energy/billed energy deltas) grouped by app.
- Power now: `SensorHub` (`systemPower`, `cpuPower`, `gpuPower`, adapter via `SMC.shared.adapterPower()`),
  cost from `settings.electricityPrice`/`currency`.
- Wake reasons and history: `pmset -g log` (large; stream with `CommandRunner.stream`, filter lines, cap the
  time range), previous shutdown cause from `log show --last 24h --predicate 'eventMessage CONTAINS "Previous shutdown cause"'`
  (admin users only; degrade to pmset log), boot time from `kern.boottime`.
- Devices that can wake the Mac: `pmset -g custom` (`womp`, `tcpkeepalive`, `powernap`, `proximitywake`),
  Bluetooth wake from `defaults`; shown as plain switches where a pmset key exists.
- Start-up options: `nvram auto-boot` / `AutoBoot` (read `nvram -p`; changing needs admin `nvram AutoBoot=%00|%03`
  on Apple silicon laptops; show only when supported), `pmset autorestart`, `pmset womp`.
- UPS: `pmset -g ps` / `IOPSCopyPowerSourcesInfo` entries with type UPS; card hidden text "No UPS connected"
  when none.
- System reports (the `powercfg /energy`, `/sleepstudy` analog): saved text of `pmset -g everything`-style
  dumps (`custom`, `assertions`, `log` last 7 days, `stats`) into the reports folder.

## UI screens and states

- Laptop layout: battery card, health, Low Power Mode, apps using the battery, power now + cost, energy mode,
  sleep timers, keep awake, what keeps awake, start-up/shut-down, recent starts/stops, power check, UPS.
  Desktop layout hides battery cards and leads with power now and energy mode.
- States: no battery (cards absent, not empty boxes), value unreadable (row hidden), admin prompt cancelled
  (control returns to the real value), log not readable (standard user: explain, show what pmset gives),
  history still collecting.
- Windows: Power History (timeline + list, filter, unexpected shutdowns highlighted), Power Check (findings
  first, Fix buttons, "Fix all safe"), Battery History (charge and health over time).

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Change energy mode / Low Power Mode / timers / wake options / autorestart | Yes, shows the pmset command; one admin prompt | Journal record per key; Undo link on the card and in Tools > History |
| Power Check "Fix" | Each fix lists its changes | Same journal |
| Keep awake | No | Toggle off; released at quit |
| Battery test | Explains duration, needs unplugging (discharge) | Stop any time |
| Save system reports | No | Files only |

## Module contributions

- Health checks (group `hardware`): "Battery health" (laptops), "Battery service recommended", "Unexpected
  shutdowns in the last 30 days", "Sleep prevented by an app for a long time".
- Notifications: `batteryService`. Badge on the power page when a finding is warning or worse.
- Report sections: battery, energy settings, recent power events. Diagnostics: `pmset-custom.txt`,
  `pmset-assertions.txt`, `power-events.json`, `battery-history.json`.

## Unit tests

All `Pmset` parsers with captured fixtures (laptop on battery, laptop on AC, desktop, with and without
`powermode`), `BatteryVerdict` thresholds (80 % capacity, cycle limit, "Service Recommended"), runtime
estimate, `EnergyCost`, `PowerCheck.evaluate` rules, event classification (unexpected shutdown causes),
history sampler trimming, journal record shape for a pmset change (no command executed in tests: inject a
fake runner), layout decision desktop/laptop.

## Acceptance criteria

- Every change goes through one confirmed admin prompt and can be undone to the exact original value.
- The page is useful on a desktop Mac (no empty battery UI) and for a standard user (no admin).
- "What keeps the Mac awake" names the app in plain words and offers to quit it or open it.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### SMP-25 Power page layout (desktop vs laptop)

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.PowerRedesign.cs, PowerPage.cs: a desktop has one page (Power plan card, When the PC is not used, What keeps the PC awake, Start-up and shut-down; on large screens also Recent starts and stops, Power use now and advanced processor settings open). A laptop has two tabs: 'Battery' (badge 'N % · health M %': charge ring, figures, health, battery saver, apps using the battery, power use) and 'Power & sleep' (the PC page with separate plugged-in / on-battery values, lid, plan per source). Header buttons 'Keep awake' and 'Power check'. Responsive variants for small/big/huge screens. Rule: what cannot be read is not shown (no '—').

**macOS mapping**

Same structure: Mac desktops (mini, Studio, iMac, Pro) get the single page; MacBooks get the Battery and Power & sleep tabs with Battery / Power Adapter columns. Same header actions and the same 'not readable = not shown' rule.

**APIs and commands**

IOPSCopyPowerSourcesInfo/IOPSCopyPowerSourcesList to detect an internal battery; IORegistry AppleSmartBattery presence; SwiftUI adaptive layout.

**Privileges**

none

### SMP-26 Battery card: charge, state verdict, figures, runtime estimates

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.Battery.cs, BatteryCard.cs, BatteryPicture.cs, Services/BatteryService.cs, BatteryCondition.cs, BatteryBlocks.cs: charge ring / battery drawn from blocks (several drawing variants, pulsing block while charging), state in one word (Charging / Fully charged / Plugged in, not charging / Not charging / On battery / Battery low) with an explanatory sentence when needed: charge-limit explanation for plugged-idle, 'shows N % while plugged in and takes no charge', abnormally low voltage (<0.75 nominal: deeply discharged or faulty), 'check the charger and connector first', confirmation over two readings to avoid false alarms right after plugging in. Tiles: charging at X W from the charger / using now X W (whole laptop), time to full / time left at this rate, charge cycles (usually 500–1000), voltage, capacity now of N Wh, plan on battery. Three estimates: now, at full charge with today's capacity, when new (design capacity) with the difference. When the battery reports no power, power is worked out from the charge drop (needs ≥2 % drop, 'worked out in a few minutes'). 'Continuous monitor (5 s)' start/stop; Refresh. Desktop: 'No battery detected' panel with explanation and 'Open Power Options'.

**macOS mapping**

Same card with richer native data: charge %, state verdict including macOS-specific reasons (Optimized Battery Charging hold, 80 % charge limit, 'not charging' due to low-power adapter or heat), adapter wattage and name, charging/discharging power from battery current × voltage, whole-system power, time to full/empty, cycle count against the design cycle limit (1000 on Apple Silicon notebooks), voltage and per-cell voltages, battery temperature, capacity now in Wh. Same three runtime estimates and the same low-voltage/not-charging evaluation with two-reading confirmation. Desktop Macs show the no-battery panel with 'Open Energy settings'.

**APIs and commands**

IORegistry AppleSmartBattery (IOServiceGetMatchingService 'AppleSmartBattery'): CurrentCapacity, MaxCapacity, AppleRawCurrentCapacity, AppleRawMaxCapacity, NominalChargeCapacity, DesignCapacity, CycleCount, DesignCycleCount9C, Voltage, Amperage, InstantAmperage, Temperature, IsCharging, ExternalConnected, FullyCharged, TimeRemaining, AvgTimeToEmpty/AvgTimeToFull, AdapterDetails{Watts,Name,AdapterVoltage,Current}, ChargerData{NotChargingReason, ChargingVoltage/Current}, BatteryData{CellVoltage, LifetimeData}, PowerTelemetryData{SystemPowerIn, SystemLoad, BatteryPower}; IOPSCopyPowerSourcesInfo / IOPSGetPowerSourceDescription (kIOPSIsChargedKey, kIOPSTimeToEmptyKey), IOPSNotificationCreateRunLoopSource for change events; IOPSCopyExternalPowerAdapterDetails; SMC keys via AppleSMC user client (PSTR system power, PDTR DC-in, PPBR battery rail, B0AV/B0AC) as cross-check; x-apple.systempreferences:com.apple.Battery-Settings.extension.

**Privileges**

none

**Notes**

NotChargingReason bit meanings are undocumented; map only the well-known cases and otherwise show the generic sentence.

### SMP-27 Battery health card

Feasibility: **full**

**SMD Win behaviour**

Health block dial with 'Good / Worn / Replace soon', 'Holds now' vs 'When new', 'Wear N %', cycles line, details (maker, made date, chemistry, design capacity, full charge now, serial). If the battery takes no charge the dial stays empty with 'Not confirmed: this figure is reported by the battery itself, which is not taking charge now' (BatteryCondition.HealthTrusted). Messages when capacity/design capacity are not reported ('health cannot be worked out').

**macOS mapping**

Same card: health % = AppleRawMaxCapacity (or NominalChargeCapacity) ÷ DesignCapacity, alongside macOS's own condition (Normal / Service Recommended) and its 'Maximum Capacity' figure so the two never contradict silently; cycles vs design limit; maker, manufacture date, serial, design/full capacity in mAh and Wh. Same 'not confirmed' handling.

**APIs and commands**

AppleSmartBattery properties (above) + 'BatteryData' {ManufactureDate, Serial, DesignCapacity, MaxCapacity}; `system_profiler SPPowerDataType -json` (sppower_battery_health, sppower_battery_health_maximum_capacity, cycle count, serial); IOPSGetPowerSourceDescription kIOPSBatteryHealthKey / kIOPSBatteryHealthConditionKey.

**Privileges**

none

**Notes**

Chemistry is always lithium-ion/polymer; show it as a constant only if reported.

### SMP-28 Battery saver card

Feasibility: **analog**

**SMD Win behaviour**

'Battery saver' card (PowerRedesign + PowerAdvancedService 'Energy saver'): on/off now, threshold at which it turns on by itself (slider incl. 'Never'), switch 'Lower the brightness on battery saver', and a list 'When battery saver is on' (background apps paused, sync less often, some updates wait, screen darker, turns off when plugged in). 'Could not be read' message.

**macOS mapping**

'Low Power Mode' card: state now, when it applies (Never / Always / Only on Battery / Only on Power Adapter) editable per source, and the plain list of what it does on Apple Silicon (lower peak CPU/GPU speed, dimmer display, less background activity, quieter fans). No automatic percentage threshold exists on macOS: the slider is replaced by the four-way choice. 'Slightly dim the display on battery' switch maps to pmset lessbright.

**APIs and commands**

Read: ProcessInfo.processInfo.isLowPowerModeEnabled + NSProcessInfoPowerStateDidChange; `pmset -g custom` (lowpowermode / powermode per 'Battery Power' and 'AC Power', lessbright); IOPMCopyActivePMPreferences / CFPreferences com.apple.PowerManagement. Write: `pmset -b lowpowermode 1` / `pmset -c powermode 0|1` , `pmset -b lessbright 1` through osascript 'with administrator privileges'; originals saved for Revert.

**Privileges**

none to read; admin-once per change (pmset writes require root)

### SMP-29 Apps using the battery

Feasibility: **full**

**SMD Win behaviour**

views/MainWindow.AppDrain.cs: 'Apps using the battery — by processor use, now': list with block bars from CPU-time deltas between two snapshots (first reading says it needs two samples), friendly display names, as many rows as fit.

**macOS mapping**

Same list ranked by energy rather than CPU share: per-process energy delta between two samples, grouped by app, with friendly names and icons; note 'by energy use, now'.

**APIs and commands**

proc_pid_rusage(RUSAGE_INFO_V6) ri_energy_nj / ri_billed_energy, ri_user_time+ri_system_time as fallback; proc_listallpids; NSRunningApplication for names/icons; optional `top -l 2 -stats pid,command,power` parse as fallback.

**Privileges**

none for the user's processes (others unreadable without root; aggregate as 'system')

### SMP-30 Power use now + monthly energy cost

Feasibility: **full**

**SMD Win behaviour**

PowerRedesign 'Power use now': 'Using now about N W — processor + graphics measured, the rest estimated' (desktop) or 'measured by the battery: the whole laptop'; rows Whole laptop / Processor / Graphics card / Rest (est.); 10-minute chart with 'min · avg · max' ('Power draw · last 10 min' or 'Charging power · last 10 min'); session average while on; kWh and cost per month from average W × hours a day (from the power events history, or '/day (assumed)') × 30 at the electricity price and currency from Settings (tooltip shows the formula). 'Cannot be read on this PC right now' when no sensor. Background sampling every 15 s so the chart is not empty when the page opens. Older PC variant: animated power-flow diagram with live CPU/GPU watts, voltages, fans (views/PowerFlowAnimation.xaml, PowerDiag.cs; dev-only now).

**macOS mapping**

Same card, with more measured parts: whole-system power measured on every Apple Silicon Mac (laptop and desktop), split into CPU (E and P clusters), GPU, Neural Engine, memory, and 'rest of the Mac' as measured remainder. Same 10-minute chart, session average, and monthly kWh/cost using hours-on per day derived from the pmset log and the price/currency settings.

**APIs and commands**

IOReport (private, libIOReport): IOReportCopyChannelsInGroup('Energy Model'), IOReportCreateSubscription, IOReportCreateSamples/IOReportCreateSamplesDelta, channels 'CPU Energy', 'GPU Energy', 'ANE', 'DRAM', per-cluster ECPU/PCPU; AppleSMC user client key 'PSTR' (total system power, W), 'PDTR' (adapter input), 'PPBR' (battery); AppleSmartBattery PowerTelemetryData.SystemLoad; UserDefaults for price/currency.

**Privileges**

none

**Notes**

Energy Model channel units differ (mJ / uJ / nJ) per channel: read IOReportChannelGetUnitLabel. SMC key availability varies by model; fall back to battery telemetry or IOReport sum + 'rest estimated'.

### SMP-31 Battery report / history viewer

Feasibility: **partial**

**SMD Win behaviour**

views/BatteryReportViewer.cs: generates `powercfg /batteryreport` (HTML + XML) and shows it in a themed window: top row Design / Full / Health / Cycles (from the language-independent XML), Capacity History chart, Battery Life Estimates, Recent usage timeline, remaining raw sections in a collapsible card; language-independent parsing fallbacks; errors 'Could not generate battery report' / 'Could not load battery charge history'.

**macOS mapping**

'Battery history' window built from two sources: (1) the app's own stored samples (capacity, cycles, health over time, charge curve) kept across sessions; (2) the system power log, which records charge level at every sleep/wake/charge event for the past weeks, giving a recent-usage timeline and discharge-rate estimates without the app having been running. Top row Design / Full / Health / Cycles from AppleSmartBattery. States clearly that long-term capacity history starts when Mac Checkup was first run.

**APIs and commands**

`pmset -g log` (parse lines 'Using Batt/AC (Charge: N%)', Sleep/Wake/DarkWake with timestamps) and `pmset -g batt`; `pmset -g stats`; AppleSmartBattery BatteryData.LifetimeData (TotalOperatingTime, CycleCountLastQmax, temperature min/max) for lifetime figures; own JSON history in Application Support; `system_profiler SPPowerDataType -json`.

**Privileges**

none (pmset -g log is readable unprivileged); the richer /var/db/powerlog database needs root and is not used

**Notes**

macOS has no equivalent of the Windows capacity-history table; historic capacity before first run cannot be reconstructed.

### SMP-32 Battery test window

Feasibility: **full**

**SMD Win behaviour**

views/BatteryTestWindow.xaml(.cs): a battery drain/monitor test window with a charge chart and selectable animation styles (orbit, pulse, wave, particles, matrix, sonar) rendered at 30 fps. Currently hidden: 'the battery test is not offered on the Power page until it is finished' (MainWindow.Battery.cs).

**macOS mapping**

Optional 'Battery run-down test': on battery, keeps the Mac awake with a steady light load and screen on, logs charge %, power and voltage each minute, and reports measured runtime, average W and capacity delivered vs reported capacity; resumable log. Ship behind the same 'not finished' flag if time is short.

**APIs and commands**

IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep), AppleSmartBattery polling, Swift Charts, TimelineView/Canvas for the animation.

**Privileges**

none

**Notes**

Low priority: unfinished and hidden in SMD Win.

### SMP-33 Power plan card (dial, plans, per-source plan)

Feasibility: **analog**

**SMD Win behaviour**

views/PowerDials.cs, MainWindow.PowerRedesign.cs, PowerPlanCards.cs, PowerSimple.cs: half-circle block dial with needle (Saver 4 blocks, Balanced 7, High 10, Ultimate 14, last blocks orange/red); plan buttons Power Saver / Balanced / High Performance / Ultimate (hidden Windows plan created on demand, 'Windows did not create…' on failure) / Custom plan, each with a subtitle. Laptop: source switch Plugged in / On battery with a plan per source ('Plugged in: X · On battery: Y', 'switches by itself' — SMD Win changes the plan when the charger is plugged in or out while it runs). 'Reset to defaults' (Balanced, Normal processor, recommended times) with a confirmation listing the values, and 'Reset' power plans to Windows defaults. Effective Power Mode overlay read.

**macOS mapping**

'Energy Mode' card with the same dial: Low Power (4 blocks) / Automatic (7) / High Power (10, only on Macs that support it: 14/16-inch MacBook Pro with Max/Pro chips per generation, Mac mini with M4 Pro, Mac Studio where exposed). Per-source selection Battery / Power Adapter is native in macOS, so no 'switches by itself' emulation is needed. 'Reset to defaults' restores macOS defaults after a confirmation that lists what changes; every change stores the original value for Revert.

**APIs and commands**

Read: `pmset -g custom` and `pmset -g cap` (presence of 'powermode'/'highpowermode' capability), IOPMCopyPMPreferences / IOPMCopyActivePMPreferences, IOPMFeatureIsAvailable('HighPowerMode'/'LowPowerMode'). Write: `pmset -b powermode 1`, `pmset -c powermode 2`, `pmset -a restoredefaults` via osascript 'do shell script … with administrator privileges'.

**Privileges**

none to read; admin-once per write

**Notes**

Key name changed across macOS versions (lowpowermode vs powermode 0/1/2); detect from `pmset -g cap`. No Ultimate/Custom plan concept.

### SMP-34 Processor steps and advanced processor settings (boost, min/max state, USB suspend, PCIe)

Feasibility: **analog**

**SMD Win behaviour**

views/MainWindow.PowerSimple.cs, PowerAdvanced.cs, Services/PowerAdvancedService.cs, TurboBoost.cs, TurboRestore.cs: three steps Cool & quiet (no Turbo) / Normal (Turbo when needed) / Full speed (always fast) with explanations, 'Custom settings (min–max %)'. Advanced settings per source: Processor Boost Mode (Disabled / Enabled / Aggressive / Efficient Enabled / Efficient Aggressive), Processor State Range min–max sliders (handles cannot cross; choice 'Only while open' vs 'Permanent', previous values logged for manual restore, restored on close when temporary), USB Selective Suspend switch, 'What the plan does now' list incl. PCIe link power saving, hard disk off, idle USB devices.

**macOS mapping**

The three steps map onto Energy Mode: Cool & quiet = Low Power Mode, Normal = Automatic, Full speed = High Power Mode (where available; otherwise the step is disabled with the reason). Advanced panel becomes a read-only 'What macOS does now' list (display sleep, sleep, disk sleep, Power Nap, wake for network, energy mode) plus a clear 'Not applicable on Apple silicon' note for boost mode, min/max processor state, USB selective suspend and PCIe link power saving: macOS manages core frequencies and cluster parking itself and exposes no user control. Temporary-vs-permanent choice kept for the Energy Mode change (temporary changes are restored when Mac Checkup quits).

**APIs and commands**

pmset powermode read/write as above; IOReport 'CPU Stats' (ECPU/PCPU 'CPU Core Performance States' residency) to show live frequency behaviour as evidence that the mode took effect; NSApplication.willTerminate + stored originals (and a restore-on-next-launch marker file in case of a crash).

**Privileges**

admin-once per change

**Notes**

There is no user-controllable turbo, P-state range or boost policy on M1–M4. Do not use undocumented nvram/boot-args tricks.

### SMP-35 'When the Mac is not used' timers, lid and power button

Feasibility: **partial**

**SMD Win behaviour**

PowerSimple/PowerRedesign: one slider or click-to-change value per time: Turn off the screen, Sleep, Then hibernate, Stop the hard disks (HDD only), Closing the lid, Power button action (Do nothing / Sleep / Hibernate / Shut down / Turn off the screen), with plugged-in and on-battery side by side on laptops; 'Saved — X: Y' toast; one explanatory sentence under the settings ('The screen turns off after N and the PC sleeps after M without use', never-sleeps and no-sleep variants) and Sleep vs Hibernate explanations; thin timeline 'Last use → Screen off → Sleep'.

**macOS mapping**

Same card with macOS settings per source: Turn display off after, Sleep after (on Apple Silicon notebooks sleep follows display sleep; show the effective value), Put hard disks to sleep, Prevent automatic sleeping on power adapter when the display is off, Power Nap, Wake for network access. Lid and power-button actions are fixed by macOS and are shown as information (lid closes = sleep unless an external display is connected; power button = sleep/Touch ID) rather than choices. Same summary sentence and timeline.

**APIs and commands**

Read: IOPMCopyActivePMPreferences / `pmset -g custom` (displaysleep, sleep, disksleep, powernap, womp, standby, hibernatemode, lidwake, ttyskeepawake). Write: `pmset -c displaysleep N`, `-b sleep N`, `disksleep`, `powernap`, `womp` via osascript with administrator privileges; originals saved for Revert; CGEventSource.secondsSinceLastEventType for 'last use'.

**Privileges**

none to read; admin-once per write

**Notes**

Lid action and power-button action cannot be changed by supported means.

### SMP-36 Keep awake

Feasibility: **full**

**SMD Win behaviour**

PowerSimple 'Keep awake' header menu: 1 hour / 2 hours / While a test runs / Until turned off; state shown ('off', 'on', 'until HH:mm', 'while a test runs'); the power plan is not touched; ends by itself after the time or when the test ends (or after 2 minutes if no test started).

**macOS mapping**

Identical menu and states, implemented as a power assertion held by Mac Checkup (system and optionally display), released on timeout, test end or quit.

**APIs and commands**

IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep / kIOPMAssertionTypePreventUserIdleDisplaySleep) + IOPMAssertionSetProperty(kIOPMAssertionTimeoutKey) + IOPMAssertionRelease; or ProcessInfo.beginActivity(options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled]).

**Privileges**

none

**Notes**

Cannot prevent lid-close sleep on notebooks; say so in the tooltip.

### SMP-37 What keeps the PC awake / wake-ups / devices that can wake it

Feasibility: **partial**

**SMD Win behaviour**

views/MainWindow.PowerDiag.cs, PowerSimple.cs (sleep strip), Services/PowerDiagnosticsService.cs: three lists/chips with counts: 'Stop sleep' (powercfg /requests by category: keeps the screen on, blocks sleep, away mode, keeps running, performance boost; process/service/driver names cleaned), 'Wake the PC' (wake timers with owner/task and time, last wake-up with source and 'N min ago'), 'Can wake it' (devices armed for wake: keyboard, mouse, network card; 'Only the power button wakes the PC'). Actions: Ignore a request (powercfg /requestsoverride, listed afterwards as 'ignored — cannot stop sleep' with Undo), Close app (confirm: unsaved work is lost), Turn off a wake timer (edits the scheduled task; failure message pointing to Task Scheduler), general switch 'Allow scheduled wake-ups', Block a device from waking (confirm; 'can be allowed again from Device Manager'), 'Go to sleep' button. Summary line ('N things keep the PC awake or wake it', 'Nothing keeps the PC awake'). Card always present: 'Reading…', data, or the reason it could not be read. Sleep-state chips (S3 / Modern Standby / Hibernate / Fast Startup on/off).

**macOS mapping**

Same three lists. 'Stop sleep': live power assertions by process, grouped into Keeps the screen on (PreventUserIdleDisplaySleep), Blocks sleep (PreventUserIdleSystemSleep, PreventSystemSleep, NoIdleSleepAssertion), Background work (BackgroundTask, NetworkClientActive, ExternalMedia), with the assertion's own reason text; kernel-level assertions (USB/Thunderbolt device attached, audio) listed as devices. 'Wake the Mac': scheduled power events and next maintenance wake, last wake with decoded reason (lid open, key/trackpad, power button, RTC/maintenance, network, Bluetooth device). 'Can wake it': Wake for network access, Power Nap, lid open, keyboard/trackpad, Bluetooth HID devices, tcpkeepalive. Actions: Quit app (confirmed), cancel a scheduled wake (admin), turn Wake for network / Power Nap off (admin, revertible), Sleep now. 'Ignore' has no system equivalent: offered as 'hide from this list' with Undo, clearly labelled as not changing macOS behaviour.

**APIs and commands**

IOPMCopyAssertionsByProcess / IOPMCopyAssertionsStatus (IOKit.pwr_mgt) or `pmset -g assertions`; `pmset -g sched` and IOPMCopyScheduledPowerEvents, IOPMCancelScheduledPowerEvent (root); last wake: sysctl kern.wakereason (may be restricted), kern.waketime, kern.sleeptime, `pmset -g log | grep -E 'Wake from|DarkWake'` ('due to EC.LidOpen/…', 'UserActivity Assertion', 'RTC'); `pmset -g custom` womp/powernap/tcpkeepalive/lidwake/proximitywake; NSRunningApplication.terminate(); `pmset sleepnow`; pmset writes via osascript admin.

**Privileges**

none to read and to quit apps/sleep; admin-once to cancel scheduled events or change wake settings

**Notes**

No per-device 'arm for wake' toggle and no requests-override on macOS.

### SMP-38 Start-up and shut-down card

Feasibility: **analog**

**SMD Win behaviour**

PowerSimple BuildStartupTiles: (1) Fast Startup switch with explanation and 'Not fully restarted for N days · Restart now' (confirmation; icon tinted after 14+ days); (2) Hibernate on/off with hiberfil size ('Uses N on C:', 'Off — Fast Startup needs it'); (3) Sleep type (Modern Standby / Classic sleep S3 / No sleep with the likely cause); (4) Reset power plans. Reading errors for HiberbootEnabled when not admin.

**macOS mapping**

(1) 'Last restart: N days ago' with Restart now (confirmed) and the same advice after 14+ days (no Fast Startup on macOS: stated in one line). (2) Hibernation: mode in plain words (hibernatemode 3 = safe sleep, memory also saved to disk; 25 = hibernate; 0 = off), standby on/off, size of the sleep image. (3) Sleep type: always-on low-power sleep on Apple silicon with Power Nap/dark wakes explained. (4) 'Restore default energy settings'. Also 'Start up automatically after a power failure' (desktops) and scheduled start-up shown/readable.

**APIs and commands**

sysctl kern.boottime; `pmset -g custom` (hibernatemode, standby, standbydelay*, autorestart); FileManager attributes of /var/vm/sleepimage; `pmset -g cap`; restart via NSAppleScript 'tell application "System Events" to restart'; `pmset -a restoredefaults`, `pmset -a autorestart 1` via osascript admin.

**Privileges**

none to read; admin-once for writes; Automation consent for restart

**Notes**

Changing hibernatemode is discouraged by Apple; show read-only unless an advanced toggle is explicitly enabled.

### SMP-39 Recent starts and stops + Power History window

Feasibility: **full**

**SMD Win behaviour**

Services/PowerEventsService.cs, PowerOnClock.cs (hours on per day), views/PowerHistoryWindow*.cs. Card 'Recent starts and stops' (last two weeks from the System log): Started (full start), Started (Fast Startup), Started from hibernate, Shut down, Unexpected shut-down — power loss or freeze (Kernel-Power 41), Hibernated, Went to sleep, Woke from sleep — <source>, with 'today/yesterday HH:mm'. Power History window: week view (hourly uptime bars Monday–Sunday with prev/next), month calendar heatmap (4 greens by uptime, red on crash; click a day), day view (24 h bar Running/Sleep/Offline/Crash with event markers, 'now' marker, uptime stats, prev/next day), event table (sortable), filter chips All / Power / Warnings / Crashes / Logon, clear-filter, per-day warnings merged from the sensor log (temperatures/throttle), crash dumps and critical events, stats with crash badge, Refresh, Export CSV. Stability card: unexpected shutdowns in last 30 days.

**macOS mapping**

Same card and window from macOS sources: Started, Shut down, Restarted, Unexpected shut-down (previous shutdown cause not clean: power loss, forced power-button hold, thermal, kernel panic), Went to sleep, Woke — <reason>, Dark wake (maintenance) folded under sleep. Week/month/day views, filters (All / Power / Warnings / Crashes / Login), CSV export, per-day warnings merged from Mac Checkup's sensor log, panic/crash reports and login records.

**APIs and commands**

`pmset -g log` (Sleep, Wake, DarkWake, Start, Restart/Shutdown entries, kept for weeks) ; `log show --last 14d --predicate 'eventMessage CONTAINS "Previous shutdown cause"' --style compact` or OSLogStore(scope:.system) for shutdown cause codes (5 = normal, 3 = hard power-off, 0 = power loss, negative = thermal/battery/hardware); `last reboot`, `last shutdown`, `last` (utmpx via getutxent_wtmp / endutxent) for logins; /Library/Logs/DiagnosticReports/*.panic and *.ips for crashes; sysctl kern.boottime.

**Privileges**

none for pmset log, last and DiagnosticReports; system unified-log queries need an admin user (otherwise the shutdown-cause detail is omitted)

**Notes**

Parse pmset log by fixed tokens only; it is not localized. Unified log retention is limited; pmset log is the primary source.

### SMP-40 Power check (findings with one-click fixes) and system reports

Feasibility: **analog**

**SMD Win behaviour**

PowerSimple BuildPowerFindings + small 'Power check' window: findings with level warn/info/ok, detail and a fix button: '<app> keeps the PC awake', '<task> can turn the PC on' (Turn off), 'This PC cannot sleep', 'The PC never sleeps when plugged in' (Set 1 hour), 'The laptop never sleeps on battery' (Set 15 min), 'The processor never slows down' (Set Normal), 'Windows has not fully restarted for N days' (Restart), 'The network card can wake the PC' (Stop it), and OK lines; summary 'N to look at, M suggestion(s), the rest is fine' / 'Everything looks fine'. Footer link runs the full Windows report: `powercfg /energy` (60 s, progress shown) and `powercfg /sleepstudy` (needs a prior Modern Standby cycle), opened in a built-in viewer; error text passed through.

**macOS mapping**

Same window with Mac findings: an app holds a sleep-blocking assertion for a long time (Quit app), a scheduled event wakes the Mac (Cancel), the Mac never sleeps on power adapter / on battery (Set 1 hour / 15 min), High Power Mode always on on battery (Set Automatic), not restarted for N days (Restart), Wake for network access / Power Nap on a notebook on battery (Turn off), frequent dark wakes overnight with the main cause, low-wattage adapter for this model, battery service recommended. Every fix confirmed and revertible. 'Full report' builds a local HTML report from assertions, pmset stats/log summary and an optional 60 s energy sample.

**APIs and commands**

IOPMCopyAssertionsByProcess (assertion creation time), `pmset -g sched`, `pmset -g custom`, `pmset -g stats`, `pmset -g log` wake-reason histogram, AppleSmartBattery AdapterDetails.Watts vs model, IOReport Energy Model 60 s sample; optional `powermetrics --samplers tasks,cpu_power -n 1 -i 60000` via osascript admin for the deep variant; WKWebView/PDFKit viewer.

**Privileges**

none for the check; admin-once for individual fixes and for the optional powermetrics sample

### SMP-41 UPS card

Feasibility: **full**

**SMD Win behaviour**

MainWindow.Battery.cs LoadUpsInfoAsync: a UPS card appears only if Windows reports one (Win32_UninterruptiblePowerSupply / battery class), queried in background; hidden for the session when the class is unavailable.

**macOS mapping**

UPS card shown only when macOS lists a UPS power source: name, charge %, state (on mains / on UPS battery), time remaining, and the configured shutdown thresholds.

**APIs and commands**

IOPSCopyPowerSourcesInfo + IOPSGetPowerSourceDescription filtering kIOPSTypeKey == kIOPSUPSType (kIOPSNameKey, kIOPSCurrentCapacityKey, kIOPSTimeToEmptyKey, kIOPSPowerSourceStateKey); `pmset -g ups`, `pmset -g batt`.

**Privileges**

none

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

