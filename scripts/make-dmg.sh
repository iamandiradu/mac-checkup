#!/bin/zsh
# Builds "Mac Checkup.app" and packages it as a drag-to-Applications disk image:
#   build/MacCheckup-<version>.dmg (+ .sha256)
# Usage: scripts/make-dmg.sh [--skip-build]
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${1:-}" != "--skip-build" ]; then
  scripts/build-app.sh
fi

APP="build/Mac Checkup.app"
[ -d "$APP" ] || { echo "Missing $APP" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/MacCheckup-${VERSION}.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# Disk image content: the app and a link to /Applications for drag-and-drop install.
ditto "$APP" "$STAGE/Mac Checkup.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG" "$DMG.sha256"
hdiutil create -volname "Mac Checkup ${VERSION}" -srcfolder "$STAGE" \
  -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
codesign --force --sign - "$DMG"
hdiutil verify "$DMG" >/dev/null

(cd build && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "Created $DMG"
cat "$DMG.sha256"
