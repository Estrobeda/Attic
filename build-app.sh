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
# Signing. Local builds are only ad-hoc signed (enough for macOS to run them on this Mac).
# The GitHub Build action sets SIGN_IDENTITY to the release signing certificate; then every build
# gets the same identity, so macOS keeps Privacy & Security permissions across updates.
# The requirement pins the bundle ID and the signing root (signing/ca.sha1), not the leaf certificate,
# so the leaf can be rotated. --timestamp (Apple's time server, needs network) proves each signature predates
# the leaf's expiry, so shipped builds stay valid after the leaf expires. See the attic-private repository.
BUNDLE_ID="local.attic.app"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  CA_SHA1="$(tr -d '[:space:]' < signing/ca.sha1)"
  sign() { # path, identifier
    codesign --force --timestamp --sign "$SIGN_IDENTITY" --identifier "$2" \
      -r="designated => identifier \"$2\" and certificate root = H\"$CA_SHA1\"" "$1"
    codesign --verify --strict -R="identifier \"$2\" and certificate root = H\"$CA_SHA1\"" "$1"
    echo "Signed $1: satisfies requirement (root $CA_SHA1)"
  }
  # The helper is signed first, as nested code.
  sign "$APP/Contents/MacOS/attic-askpass" "attic-askpass"
  sign "$APP" "$BUNDLE_ID"
else
  echo "SIGN_IDENTITY not set: ad-hoc signing (local build)."
  codesign --force --sign - "$APP/Contents/MacOS/attic-askpass"
  codesign --force --sign - "$APP"
fi

echo "Built: $(pwd)/$APP"
echo "Open it with:  open \"$APP\""
