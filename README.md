# Mac Checkup

Mac Checkup is a native macOS diagnostics app for Apple Silicon Macs: live sensors, a problems-first health
check, stress tests, benchmarks, storage / memory / battery / network tools, crash and log analysis with
plain-language explanations, and maintenance tools where every system change is confirmed and can be reverted.

It is the macOS counterpart of [SMD Win](https://github.com/iamandiradu/smdwin), an open-source Windows
diagnostics tool. Mac Checkup carries over SMD Win's features and principles; Windows-only features are mapped
to their macOS analog (Windows Services → launchd agents and daemons, drivers → system and kernel extensions,
power plans → Low Power / High Power Mode and `pmset`, blue screens → kernel panics, Event Viewer → the unified
log, startup apps → Login Items, and so on). See [Credits](#credits).

> Status: scaffold. The shared core, the app shell and the plan are in place; the ten feature modules are
> placeholders that are implemented from `docs/schemas/`.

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
```

The bundled app is needed for system notifications, "Start at login", and the permission prompts (Location for
Wi-Fi names, Local Network, Automation). The app is ad-hoc signed: on another Mac, Gatekeeper asks for
confirmation on first launch (right-click → Open).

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
| `Tests/` | One test target per library |
| `scripts/build-app.sh` | Assembles `build/Mac Checkup.app` |
| `docs/PLAN.md` | Architecture, module map, feature-to-module table, privilege model, limitations |
| `docs/CORE_API.md` | Public API of the shared core |
| `docs/schemas/` | Implementation schema per module (`README.md` there holds the rules common to all modules) |

## Credits

Mac Checkup is derived from the design, feature set and wording principles of
[SMD Win](https://github.com/iamandiradu/smdwin) (GPL-3.0). The macOS implementation is new code written in
Swift; no Windows code is included.

## License

GNU General Public License v3.0, the same license as SMD Win. See [LICENSE](LICENSE).
