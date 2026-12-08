<p align="center"><img src="docs/icon.png" alt="Mac Checkup app icon" width="128"></p>

<h1 align="center">Mac Checkup</h1>

Mac Checkup is a native macOS diagnostics app for Apple Silicon Macs: live sensors, a problems-first health
check, stress tests, benchmarks, storage / memory / battery / network tools, crash and log analysis with
plain-language explanations, and maintenance tools where every system change is confirmed and can be reverted.

It is the macOS counterpart of [SMD Win](https://github.com/iamandiradu/smdwin), an open-source Windows
diagnostics tool. Mac Checkup carries over SMD Win's features and principles; Windows-only features are mapped
to their macOS analog (Windows Services → launchd agents and daemons, drivers → system and kernel extensions,
power plans → Low Power / High Power Mode and `pmset`, blue screens → kernel panics, Event Viewer → the unified
log, startup apps → Login Items, and so on). See [Credits](#credits).

> Status: all ten feature modules are implemented and integrated (version 0.1.2). Tested on real hardware
> (Mac16,8, M4 Pro, macOS 27.2): the hardware acceptance pass in [`docs/PLAN.md`](docs/PLAN.md#14-status)
> passed on 2026-12-06. See [Known limitations](#known-limitations).

![Dashboard: live row per component with temperature, load and history](docs/screenshots/dashboard.png)

## Screenshots

| | |
|---|---|
| ![System Information](docs/screenshots/system-info.png) | ![Temperatures & Stress](docs/screenshots/temp-stress.png) |
| **System Information:** the whole Mac on one screen | **Temp & Stress:** sensors, fans, stress tests, energy mode |
| ![Benchmark](docs/screenshots/benchmark.png) | ![Storage](docs/screenshots/storage.png) |
| **Benchmark:** pre-checks and 1-10 marks per part | **Storage:** drives, volumes, activity, maintenance |
| ![Memory](docs/screenshots/memory.png) | ![Power](docs/screenshots/power.png) |
| **Memory:** usage, unified memory, top apps, memory test | **Power:** battery health, runtime, Low Power Mode |

Screenshots are from an M4 Pro MacBook Pro. Serial numbers, model number, IP and MAC addresses, device and
computer names, dates, battery figures and app lists are blurred.

## Install

One line, in Terminal. It downloads the source, builds the app for your Mac, installs it in `/Applications`
(or `~/Applications`) and opens it:

```sh
curl -fsSL https://raw.githubusercontent.com/iamandiradu/mac-checkup/main/scripts/install.sh | zsh
```

It needs the Xcode Command Line Tools (`xcode-select --install`) and asks for no administrator password. Run the
same line again to update. Options: `MAC_CHECKUP_REF=v0.1.2` builds a tag, `MAC_CHECKUP_DEST=<folder>` picks the
install folder.

Or download the disk image from [Releases](https://github.com/iamandiradu/mac-checkup/releases) and drag the app
to Applications. It is not notarized, so on first launch right-click the app and choose Open.

## Features

Sidebar pages (17) and what they map to from SMD Win:

| Group | Page | What it does |
|---|---|---|
| Overview | Dashboard | Live row per component (CPU, GPU, memory, storage, network, battery), health score with NVMe wear, ping tile, top apps, System Health Check window that runs every module's checks problems-first, HTML/PDF export |
| Hardware | System Information | The whole Mac on one screen, vector hardware drawings, Hardware PDF, combined HTML/PDF report from every module, diagnostic package (ZIP, optional redaction) |
| Hardware | Temp & Stress | Temperatures, clocks, power, fans, all sensors; CPU / GPU / combined / full-system stress tests with integrity checks, thermal safety stop, throttling detection; Fan Control window; Low/High Power Mode as the Turbo Boost analog |
| Hardware | Benchmark | Processor, memory, storage and Metal graphics tests with 0-10 marks, pre-checks and history |
| Hardware | Memory | Live usage, memory configuration, top processes, Basic/Advanced memory tests, Apple Diagnostics guidance |
| Hardware | Storage | Per-disk overview and verdict, NVMe/ATA SMART with explanations, history and endurance forecast, self-tests, surface scan, disk benchmark, First Aid, space map, largest files, safe clean-up |
| Hardware | Power | Battery health and history, battery test, apps using energy, energy mode and `pmset` timers with Undo, wake reasons, start-up/shut-down history, power check with revertible fixes, UPS |
| Hardware | Network | Connection path, traffic, interfaces, public IP, per-app usage and connections, alerts, step-by-step diagnosis, ping, traceroute with map, DNS tools, port and LAN scanners, speed tests, Wi-Fi live/saved/channels, firewall, quick fixes |
| System | Applications | Installed apps, uninstall with leftovers (to the Trash), updates, unused apps |
| System | Background Items | launchd agents and daemons (the Windows Services analog), recent problems, Undo |
| System | Processes | Process monitor with actions, Process Analyzer window, pinned process widget |
| System | Login Items | Login items and startup impact, boot time history (the startup apps analog) |
| System | Tools | Repair (First Aid, cache rebuilds), clean up and Optimize with saved originals and Revert, Auto-Clean, before-a-reinstall export, shutdown timer, shell quick actions |
| Diagnostics | Log | Unified log scan (the Event Viewer analog), grouping, knowledge base with plain explanations, charts, export; .logarchive and sysdiagnose input |
| Diagnostics | Crashes | Stability overview, kernel panics (the BSOD analog) with likely cause, app crash details, another volume's reports |
| Diagnostics | Extensions & Devices | System and kernel extensions (the drivers analog), device problems |
| Settings | Settings | General, appearance (light/dark), alerts, menu-bar items and floating widget, sensors and CSV logging, reports folder, language packs, About/update check, developer panel |

Every system change is confirmed, its original value is saved in the change journal, and it has an Undo. Temporary
changes (fan mode, energy mode during a test) are put back at quit or, after a crash, offered at the next launch.

## Requirements

- A Mac with Apple Silicon (arm64). Intel Macs are not supported.
- macOS 14 or newer.
- To build: Xcode 16 or newer (or the matching Command Line Tools) with a Swift 6 toolchain. The project uses
  Swift Package Manager only; there is no Xcode project.

## Build and run

```sh
swift build                 # debug build of everything
swift test                  # all unit tests
swift run MacCheckup        # run from the command line (some features need the bundled app, see below)
scripts/build-app.sh        # release build → build/Mac Checkup.app (arm64, ad-hoc signed)
scripts/build-app.sh --open # same, then open the app
scripts/make-dmg.sh         # build the app, then package build/MacCheckup-<version>.dmg (+ .sha256)
scripts/install.sh          # build from a fresh clone and install (what the one-line install runs)
```

The bundled app is needed for system notifications, "Start at login", and the permission prompts (Location for
Wi-Fi names, Local Network, Automation). The app is ad-hoc signed: on another Mac, Gatekeeper asks for
confirmation on first launch (right-click → Open).

## Privileges

Mac Checkup runs as a normal user. Readings come from unprivileged sources: IOReport (power, frequency,
residency), IOHIDEventSystemClient (temperatures), the AppleSMC user client (fans, SMC keys), the IOKit registry
(including the NVMe and ATA SMART plug-ins), `sysctl`, Metal and the usual command-line tools.

Actions that need root ask for the administrator password once per action, through
`osascript … with administrator privileges`, and show the exact commands first. Without the password the
feature is skipped or a reduced, unprivileged version runs. The actions that can ask are:

| Area | Actions |
|---|---|
| Thermal | Manual fan speed and back to automatic (the app's own binary in `--helper` mode writes the SMC keys); energy mode (`pmset powermode` / `lowpowermode`) |
| Benchmark | Energy mode during a run and its revert |
| Storage | Raw whole-disk surface scan and access-time test (helper mode); deleting local Time Machine snapshots; removing `/Library/Updates` leftovers; `smartctl` self-tests that refuse to run unprivileged |
| Power | `pmset` settings (sleep timers, Low Power Mode, wake on network, Power Nap, auto restart, restore defaults), cancelling a third-party scheduled wake, `nvram AutoBoot`, restoring temporary changes |
| Network | Flush DNS, renew DHCP, advanced network reset (backed up), Application Firewall changes, `pfctl` read |
| Software | Automatic-update switch, Spotlight indexing, LaunchDaemons and `/Library/LaunchAgents` changes, system-wide app leftovers, force quitting other users' processes, optional `sfltool dumpbtm` |
| Diagnostics & Tools | Spotlight rebuild, hibernate mode, High Power tweak, print queue and software-update resets, icon cache rebuild, maintenance scripts, system cache clean-up, forced shutdown timer, admin shell actions; a standard user can scan the unified log once as administrator |
| System Information | Optional "Include protected data" in the diagnostic package (read-only: `sfltool dumpbtm`, tails of `wifi.log` and `system.log`, a listing of system crash reports) |

There is no installed privileged helper or daemon, and nothing stays running as root.

## Privacy and network use

No telemetry, no accounts, no analytics. Nothing is sent unless one of the features below runs. Each one runs only
while its page or tool is in use, except where noted.

| Endpoint | Used by | When |
|---|---|---|
| Ping host from Settings (default `8.8.8.8`) | Dashboard ping tile | Every 3 s while the Dashboard is open (optional background tracking) |
| `1.1.1.1`, `8.8.8.8` (ICMP), DNS lookup of `www.apple.com` | Network page connection path, Wi-Fi live latency, network health check | While shown, or when the Health Check runs |
| `time.apple.com` (`sntp`) | Time-sync health check | When the Health Check runs |
| `https://www.google.com/generate_204`, `http://captive.apple.com/hotspot-detect.html`, DNS of `google.com` | Network diagnosis | When you start the diagnosis |
| `https://ipwho.is`, fallback `https://ipapi.co` | Public IP card | When you open or refresh it |
| `https://ipinfo.io/<ip>/json` | Traceroute map (hops not found in the bundled geo table) | When you run a traceroute |
| `https://speed.cloudflare.com`, fallbacks `link.testfile.org`, `proof.ovh.net`, `httpbin.org` | Internet speed test | When you start it |
| `https://feodotracker.abuse.ch/downloads/ipblocklist.txt` | Optional connection blocklist alerts | Only if you turn it on |
| `https://api.github.com/repos/<repo>/releases/latest` | Update check (`iamandiradu/mac-checkup`) | Only when you click Check for updates in About |
| Hosts and addresses you type | Ping, traceroute, DNS lookup/test (`1.1.1.1`, `8.8.8.8`, `9.9.9.9`), port scanner, LAN scanner and LAN speed test (local network only) | When you run them |
| `support.apple.com`, `developer.apple.com`, search engine links | Help links | Only opened in your browser when you click them |

Location permission is used only so macOS shows Wi-Fi network names; the location itself is never read or sent.

## Principles

- Plain language, problems first.
- Every system change is confirmed, the original value is saved, and there is an Undo.
- No telemetry. The network is used only by features that need it (public IP, speed test, ping / traceroute /
  DNS tools, optional blocklist, update check) and only when you start them.
- Unprivileged by default. The administrator password is asked only for single, clearly shown actions.
- English, Romanian, German and French; light and dark theme; reports as PDF and HTML.

## Data

Everything the app stores is in `~/Library/Application Support/Mac Checkup` (settings, logs, reports, history,
saved originals of changed settings). Portable mode: create a folder named `Mac Checkup Data` next to the app
and it is used instead.

## Project layout

| Path | Content |
|---|---|
| `Package.swift` | Targets: `CSensors` (C shim for IOReport / IOHID / SMC), `CheckupCore`, ten feature libraries, `MacCheckup` app |
| `Sources/CheckupCore` | Shared core: models, sensor hub, command runner, change journal, settings, log, localization, design system, reports, module contracts |
| `Sources/<Name>Feature` | One feature module each (depends only on `CheckupCore`) |
| `Sources/MacCheckup` | App shell (window, sidebar, toolbar, menu commands) |
| `Tests/` | One test target per library, plus `IntegrationTests` (every page reachable once, unique ids, every module feeds the Health Check / report / diagnostic package, all four languages complete) |
| `scripts/build-app.sh` | Assembles `build/Mac Checkup.app` |
| `scripts/make-dmg.sh` | Packages the app as a drag-to-Applications disk image |
| `scripts/install.sh` | One-line build and install from GitHub |
| `docs/PLAN.md` | Architecture, module map, feature-to-module table, privilege model, limitations |
| `docs/CORE_API.md` | Public API of the shared core |
| `docs/schemas/` | Implementation schema per module (`README.md` there holds the rules common to all modules) |

## Known limitations

- Apple Silicon only; Intel Macs are not supported. Tested on real hardware on one model (M4 Pro, macOS 27.2);
  other Apple Silicon generations (M1 to M3) have not been tried yet.
- Apple Silicon has no VCore, voltage rails, PROCHOT or per-reason throttle register: throttling is inferred from
  thermal pressure, `pmset -g therm` and frequency drops. Max CPU/GPU frequencies come from the DVFS tables.
- Fan control depends on the firmware accepting manual mode. If it refuses, the window turns read-only and the
  fans go back to automatic.
- Benchmark marks are first estimates, not calibrated across M1 to M4, and cannot be compared with SMD Win marks.
- The internal Apple SSD has no user-startable self-test, and Apple's controller rejects the NVMe error-log page.
  The ATA SMART path and Thunderbolt NVMe extras were not checked on hardware. USB enclosures need `smartctl`.
- Memory is soldered: no slot view; the memory test covers free memory only (Apple Diagnostics is the full test
  and must be started by the user at boot).
- The Application Firewall filters incoming connections only, so per-app outgoing blocking is not possible.
  Per-app traffic is sampled from `nettop` / `lsof`, not the private NetworkStatistics framework.
- Wi-Fi names need Location permission and the LAN scan needs Local Network permission; both only work from the
  bundled app.
- The unified log keeps days to weeks: the year heat map and history start at Mac Checkup's first run. A
  standard user needs one administrator prompt to scan it. Another Mac's volume cannot be log-scanned directly;
  use a `.logarchive` or sysdiagnose.
- Other apps' SMAppService background items can only be switched in System Settings. Time before the kernel
  starts cannot be measured. App Store updates open the App Store instead of updating per app.
- Kernel and system extensions cannot be unloaded or removed by the app (SIP).
- Windows-only items with no Mac equivalent (processor min/max state, USB selective suspend, driver update
  blocking, Xbox services, SysMain…) are shown as "Not applicable on macOS" with an explanation.
- Ad-hoc signing: Gatekeeper warns on other Macs (right-click, Open).

## To do for the maintainer

- ❗ Have native speakers review the Romanian, German and French texts. They were machine-written; key parity is
  checked by tests, wording is not.
- ❗ Repeat the hardware acceptance pass from `docs/PLAN.md` (section 14) on other Apple Silicon generations
  (M1 to M3) when one is available.

## Credits

Mac Checkup is derived from the design, feature set and wording principles of
[SMD Win](https://github.com/iamandiradu/smdwin) (GPL-3.0). The macOS implementation is new code written in
Swift; no Windows code is included.

## License

GNU General Public License v3.0, the same license as SMD Win. See [LICENSE](LICENSE).
