#!/usr/bin/env bash
# Build ProximityUnlock.app with swiftc (no Xcode project needed).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="ProximityUnlock"
BUNDLE_ID="io.github.lei1024.proximityunlock"
APP="build/$APP_NAME.app"

mkdir -p build
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 \
  -framework AppKit -framework CoreBluetooth -framework CoreGraphics \
  -framework IOKit -framework ApplicationServices -framework Security \
  -framework ServiceManagement \
  Sources/*.swift -o "build/$APP_NAME"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "build/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/ProximityUnlock.icns "$APP/Contents/Resources/" 2>/dev/null || true

# Ad-hoc sign. The explicit designated requirement keeps the TCC (Accessibility /
# PostEvent) grant valid across rebuilds — otherwise every rebuild changes the
# CDHash and macOS silently revokes the permission.
codesign -f -s - --identifier "$BUNDLE_ID" \
  -r="designated => identifier \"$BUNDLE_ID\"" \
  --entitlements ProximityUnlock.entitlements "$APP"

echo "built: $(pwd)/$APP"
