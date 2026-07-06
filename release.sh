#!/bin/bash
# Build, sign (Developer ID + hardened runtime), notarize, and staple a distributable .dmg.
# See docs/RELEASE.md for one-time setup (certificate, notarytool credentials).
#
# Usage:
#   ./release.sh                      # build + sign + notarize + staple
#   SKIP_NOTARIZE=1 ./release.sh      # build + sign only (local testing)
#
# Required environment (or edit the defaults below):
#   SIGN_IDENTITY   Developer ID Application identity, e.g. "Developer ID Application: Name (TEAMID)"
#   NOTARY_PROFILE  notarytool keychain profile name created with `store-credentials`
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ShotFinder"
BUNDLE_ID="com.isaiahmcpeak.shotfinder"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
NOTARY_PROFILE="${NOTARY_PROFILE:-shotfinder-notary}"

APP="$ROOT/build/$APP_NAME.app"
DMG="$ROOT/build/$APP_NAME.dmg"

# 1. Build the .app bundle via the existing assembler (release config).
"$ROOT/build-app.sh" release

# 2. Re-sign the bundle with Developer ID and the hardened runtime (required for notarization).
#    --deep signs nested code; --options runtime enables the hardened runtime; --timestamp is
#    required by the notary service.
echo "Signing with: $SIGN_IDENTITY"
codesign --force --deep --options runtime --timestamp \
    --sign "$SIGN_IDENTITY" "$APP"

# Verify the signature is valid and accepted by Gatekeeper's static rules.
codesign --verify --strict --verbose=2 "$APP"

# 3. Build a .dmg with an Applications symlink for drag-to-install.
echo "Building disk image..."
rm -f "$DMG"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"

# Sign the .dmg itself so it validates before mounting.
codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"

if [ "${SKIP_NOTARIZE:-0}" = "1" ]; then
    echo "SKIP_NOTARIZE set; built and signed but not notarized: $DMG"
    exit 0
fi

# 4. Notarize the .dmg and staple the ticket so it validates offline.
echo "Submitting to notary service (this can take a few minutes)..."
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

echo "Stapling ticket..."
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "Release ready: $DMG"
