#!/bin/zsh
# One-line build and install of Mac Checkup from source:
#
#   curl -fsSL https://raw.githubusercontent.com/iamandiradu/mac-checkup/main/scripts/install.sh | zsh
#
# Clones (or updates) the repository, builds a release "Mac Checkup.app" for Apple Silicon,
# installs it and opens it. Nothing is run with administrator rights.
#
# Optional environment variables:
#   MAC_CHECKUP_REF   branch or tag to build (default: main)
#   MAC_CHECKUP_DEST  install folder (default: /Applications if writable, else ~/Applications)
#   MAC_CHECKUP_SRC   source folder (default: ~/Library/Caches/mac-checkup-src)
#   MAC_CHECKUP_NO_OPEN=1  do not open the app after installing
set -euo pipefail

REPO_URL="https://github.com/iamandiradu/mac-checkup.git"
REF="${MAC_CHECKUP_REF:-main}"
SRC="${MAC_CHECKUP_SRC:-$HOME/Library/Caches/mac-checkup-src}"
if [ -n "${MAC_CHECKUP_DEST:-}" ]; then
  DEST="$MAC_CHECKUP_DEST"
elif [ -w /Applications ]; then
  DEST="/Applications"
else
  DEST="$HOME/Applications"
fi

say() { print -P "%F{green}==>%f $*"; }
fail() { print -P "%F{red}Error:%f $*" >&2; exit 1; }

# 1. Checks: Apple Silicon, macOS 14+, Swift toolchain, git.
[ "$(uname -m)" = "arm64" ] || fail "Mac Checkup supports Apple Silicon (arm64) Macs only."
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 14 ] || fail "macOS 14 or newer is needed (this Mac has $(sw_vers -productVersion))."
if ! xcrun --find swift >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  fail "The Xcode Command Line Tools are needed. Run: xcode-select --install   then run this command again."
fi

# 2. Source: clone, or update an earlier clone.
if [ -d "$SRC/.git" ]; then
  say "Updating source in $SRC ($REF)"
  git -C "$SRC" fetch --quiet --tags origin
  git -C "$SRC" checkout --quiet "$REF"
  git -C "$SRC" reset --quiet --hard "origin/$REF" 2>/dev/null || git -C "$SRC" reset --quiet --hard "$REF"
else
  say "Downloading source to $SRC ($REF)"
  mkdir -p "${SRC:h}"
  git clone --quiet --branch "$REF" "$REPO_URL" "$SRC"
fi

# 3. Build the app bundle (release, arm64, ad-hoc signed).
say "Building (this takes a few minutes the first time)"
"$SRC/scripts/build-app.sh"
APP="$SRC/build/Mac Checkup.app"
[ -d "$APP" ] || fail "The build did not produce $APP."

# 4. Install: replace the old app. A running copy is not killed, because quitting it normally
#    lets it undo temporary changes (fans, energy mode) first.
while pgrep -f "$DEST/Mac Checkup.app/Contents/MacOS/MacCheckup" >/dev/null 2>&1; do
  print "Mac Checkup is running. Quit it (⌘Q), then press Return to continue." >&2
  read -r _ </dev/tty
done
mkdir -p "$DEST"
rm -rf "$DEST/Mac Checkup.app"
ditto "$APP" "$DEST/Mac Checkup.app"
say "Installed $DEST/Mac Checkup.app"

if [ "${MAC_CHECKUP_NO_OPEN:-0}" != "1" ]; then
  open "$DEST/Mac Checkup.app"
fi
