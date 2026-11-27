#!/bin/sh
# Builds MeetingIsland.app, signs it and launches it.
#
#   ./run.sh            build and launch .build/MeetingIsland.app
#   ./run.sh --install  also copy it to ~/Applications and launch that copy
#                       (needed for "Starta med macOS")
#   ./run.sh --demo     any other arguments go to the app; --demo starts a
#                       test countdown right away
#
# Signed with your first "Apple Development" identity; pick another with
# MEETINGISLAND_CODESIGN_IDENTITY=<hash from `security find-identity -v -p codesigning`>.
# A stable signature is what lets macOS remember the Calendar permission and the
# Keychain item across rebuilds. Without an identity it signs ad-hoc, and macOS
# asks again after every build.
set -e
cd "$(dirname "$0")"
APP=".build/MeetingIsland.app"
INSTALL=0
if [ "${1:-}" = "--install" ]; then
  INSTALL=1
  shift
fi

mkdir -p .build/cache/clang .build/cache/swiftpm
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache/clang"
export SWIFTPM_HOME="$PWD/.build/cache/swiftpm"

swift build -c release --disable-sandbox
BINARY="$(swift build -c release --disable-sandbox --show-bin-path)/MeetingIsland"

IDENTITY="${MEETINGISLAND_CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  # The hash, not the name: two certificates with the same name make codesign fail as ambiguous.
  IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
  echo "run.sh: no Apple Development identity found; signing ad-hoc (macOS will ask for Calendar access again after every build)." >&2
  IDENTITY="-"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BINARY" "$APP/Contents/MacOS/MeetingIsland"
cp Support/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Hardened runtime; the entitlement is what lets EventKit work under it.
codesign --force --options runtime --entitlements Support/MeetingIsland.entitlements --sign "$IDENTITY" "$APP"

pkill -x MeetingIsland 2>/dev/null || true
i=0
while pgrep -x MeetingIsland >/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done

if [ "$INSTALL" = 1 ]; then
  DEST="$HOME/Applications/MeetingIsland.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  ditto "$APP" "$DEST"   # ditto keeps the signature intact
  APP="$DEST"
fi

# `open` detaches the app from this terminal. For live logs, run the binary
# directly instead: .build/MeetingIsland.app/Contents/MacOS/MeetingIsland
open "$APP" --args "$@"
