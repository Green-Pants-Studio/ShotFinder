#!/bin/bash
# Assembles the SwiftPM-built ShotFinderApp binary into a proper macOS .app bundle.
# A SwiftUI app with MenuBarExtra must run as a bundle, not a loose executable.
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ShotFinder"
BUNDLE_ID="com.isaiahmcpeak.shotfinder"

echo "Building ShotFinderApp ($CONFIG)..."
if [ "$CONFIG" = "release" ]; then
    swift build -c release --product ShotFinderApp
    BIN="$ROOT/.build/release/ShotFinderApp"
else
    swift build --product ShotFinderApp
    BIN="$ROOT/.build/debug/ShotFinderApp"
fi

APP="$ROOT/build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSPhotoLibraryUsageDescription</key><string>ShotFinder reads your iPhone screenshots from Photos so you can search them by their text and meaning. Everything stays on your Mac.</string>
</dict>
</plist>
PLIST

# Ad-hoc code-sign so macOS will run it locally without Gatekeeper complaints.
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "  (ad-hoc signing skipped)"

echo "Built: $APP"
