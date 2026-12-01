#!/bin/bash
# Builds "build/Calendar Sync.app" with the Command Line Tools alone (no Xcode project).
# "./build.sh install" also copies it to ~/Applications and starts it.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Calendar Sync.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
# Swift 5 mode: the app is single-threaded AppKit, and Swift 6's concurrency checks add nothing here.
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$APP/Contents/MacOS/Calendar Sync"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Signed with the certificate from make-cert.sh when there is one: macOS then sees every build as the same app
# and keeps its permissions. Without it the signature changes per build, and macOS asks for them again.
IDENTITY="Calendar Sync Local Signing"
security find-identity -p codesigning | grep -q "$IDENTITY" || IDENTITY="-"
codesign --force --sign "$IDENTITY" "$APP"
echo "built $APP"

if [ "${1:-}" = "install" ]; then
  # ~/Applications: writable without admin rights, and macOS doesn't guard it the way it guards /Applications.
  DEST="$HOME/Applications"
  # Waits for the running copy to be gone: opening the app while it is still quitting fails.
  pkill -x "Calendar Sync" && while pgrep -xq "Calendar Sync"; do sleep 0.2; done || true
  mkdir -p "$DEST"
  rm -rf "$DEST/Calendar Sync.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/Calendar Sync.app"
  echo "installed and started $DEST/Calendar Sync.app"
fi
