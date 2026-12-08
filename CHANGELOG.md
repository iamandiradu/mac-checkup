# Changelog

## 0.1.2 (2026-12-08)

**Added**
- App icon: a blue rounded square with a gauge ring and a pulse line. `scripts/make-icon.swift` draws it with
  Core Graphics and writes `scripts/AppIcon.icns`, which the app build includes.

## 0.1.1 (2026-12-06)

Fixes found while testing on real hardware (Mac16,8, M4 Pro, macOS 27.2). The hardware acceptance pass in
`docs/PLAN.md` passed.

**Fixed**
- Login Items could not be turned off or added back: the AppleScript had doubled quotes and failed with
  error -2740 ("A identifier can't go after this"). The same bug broke moving an app to the Trash through Finder
  when a normal move was refused.
- The accent colour chosen in Settings now reaches everything: dropdown and menu arrows (they were red),
  the sidebar selection, outlines, dots and badges that use the accent, and links (they were always blue).
- More space under every page header. The Power page header had no padding: the title touched the window edge
  and the buttons on the right were cut off.

**Added**
- One-line build and install from source:
  `curl -fsSL https://raw.githubusercontent.com/iamandiradu/mac-checkup/main/scripts/install.sh | zsh`
- `scripts/make-dmg.sh` builds the drag-to-Applications disk image with its SHA-256 checksum.
- Check for updates (About) reads the releases of `iamandiradu/mac-checkup`.

## 0.1.0 (2026-12-06)

First version: all SMD Win features carried over to Apple Silicon macOS, in ten modules (Dashboard and Health
Check, System Information and reports, Temp & Stress, Benchmark and Memory, Storage, Power, Network, Software,
Diagnostics and Tools, Settings). Windows-only features are mapped to their macOS analog.
