#!/bin/bash
# Builds "Attic.app" into ./build. Needs Xcode or the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Attic"

APP="build/Attic.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Attic"
cp Info.plist "$APP/Contents/Info.plist"
# Ad-hoc signature so macOS will run it on this Mac.
codesign --force --sign - "$APP"

echo "Built: $(pwd)/$APP"
echo "Open it with:  open \"$APP\""
