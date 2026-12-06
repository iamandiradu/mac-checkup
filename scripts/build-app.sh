#!/bin/zsh
# Builds a release binary and assembles "build/Mac Checkup.app" (Apple Silicon, ad-hoc signed).
# Usage: scripts/build-app.sh [--open]
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

VERSION="$(sed -n 's/.*static let fallbackVersion = "\(.*\)".*/\1/p' Sources/CheckupCore/Foundation/AppVersion.swift | head -1)"
[ -n "$VERSION" ] || VERSION="0.1.0"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
BUILD_DATE="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

if [ "$(uname -m)" != "arm64" ]; then
  echo "Mac Checkup supports Apple Silicon (arm64) only." >&2
  exit 1
fi

echo "==> swift build -c release --arch arm64"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="$ROOT/build/Mac Checkup.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MacCheckup" "$APP/Contents/MacOS/MacCheckup"

# SwiftPM resource bundles (language packs). Bundle.module looks next to the main bundle's
# resources, so they go into Contents/Resources.
for bundle in "$BIN_DIR"/*.bundle(N); do
  cp -R "$bundle" "$APP/Contents/Resources/"
done

if [ -f "$ROOT/scripts/AppIcon.icns" ]; then
  cp "$ROOT/scripts/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ro</string><string>de</string><string>fr</string></array>
  <key>CFBundleDisplayName</key><string>Mac Checkup</string>
  <key>CFBundleName</key><string>Mac Checkup</string>
  <key>CFBundleExecutable</key><string>MacCheckup</string>
  <key>CFBundleIdentifier</key><string>com.maccheckup.app</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>MCBuildDate</key><string>${BUILD_DATE}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>LSRequiresNativeExecution</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>GPL-3.0. Based on SMD Win.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>macOS only shows Wi-Fi network names to apps with Location access. Mac Checkup uses it to show the name of your network and of nearby networks. Your location is never read or sent anywhere.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Mac Checkup looks for devices on your local network when you run the network scanner, the speed test between two computers or the router checks.</string>
  <key>NSBonjourServices</key><array><string>_maccheckup-speed._tcp</string><string>_services._dns-sd._udp</string></array>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Mac Checkup lists connected Bluetooth devices and their battery level on the System Information page.</string>
  <key>NSAppleEventsUsageDescription</key><string>Mac Checkup asks System Events and Finder to list and change login items and to reveal files, only when you ask for it.</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> codesign (ad-hoc)"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Built: $APP"
lipo -archs "$APP/Contents/MacOS/MacCheckup"
if [ "${1:-}" = "--open" ]; then open "$APP"; fi
