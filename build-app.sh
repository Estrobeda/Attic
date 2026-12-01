#!/bin/bash
# Builds "Attic.app" into ./build. Needs Xcode or the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BINDIR="$(swift build -c release --show-bin-path)"
BIN="$BINDIR/Attic"

APP="build/Attic.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Attic"
cp "$BINDIR/AtticAskpass" "$APP/Contents/MacOS/attic-askpass"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Ad-hoc signature so macOS will run it on this Mac. The helper is signed first, as nested code.
codesign --force --sign - "$APP/Contents/MacOS/attic-askpass"
codesign --force --sign - "$APP"

echo "Built: $(pwd)/$APP"
echo "Open it with:  open \"$APP\""
