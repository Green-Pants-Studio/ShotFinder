# Release Plan

How ShotFinder gets from source to a demo user's Mac, cleanly.

## Distribution: notarized Developer ID `.dmg`

We ship a signed and notarized disk image. The user double-clicks it, drags ShotFinder to Applications, and opens it with no Gatekeeper warning. This keeps the app non-sandboxed, so it can search any folder the user points it at (the App Store's sandbox would break that), while still clearing macOS's security bar.

Requires an Apple Developer account (available) and a Developer ID Application certificate.

### One-time setup

1. In the Apple Developer portal, create a **Developer ID Application** certificate and install it in the login keychain.
2. Create an app-specific password for notarization, or an App Store Connect API key, and store it with `notarytool store-credentials` under a profile name (e.g. `shotfinder-notary`). Never commit these.
3. Confirm the signing identity name: `security find-identity -v -p codesigning`.

### Build, sign, notarize, staple

The release build script (`build-app.sh --release-signed`) will:

1. Build the app in release configuration.
2. Assemble the `.app` bundle.
3. Code-sign every nested binary and the bundle with the Developer ID identity, using the **hardened runtime** (`--options runtime`) and the entitlements the app needs.
4. Build a `.dmg` containing the app and an Applications symlink.
5. Submit the `.dmg` to `notarytool` and wait for acceptance.
6. `stapler staple` the ticket onto the `.dmg` so it validates offline.

The result is a `.dmg` that any user can open normally.

### Entitlements

The app is not sandboxed. It needs, at minimum:

- Hardened runtime (required for notarization).
- Photos access is gated by the `NSPhotoLibraryUsageDescription` Info.plist string (already present); no entitlement is required for read access on a non-sandboxed app.

If we ever move to the App Store, this section changes substantially (sandbox + security-scoped bookmarks for folders + PhotoKit review).

## Versioning

- `CFBundleShortVersionString` is the user-facing version (semver, e.g. `0.2.0`).
- `CFBundleVersion` is the build number, monotonically increasing.
- Tag each release in git (`v0.2.0`) so a build maps to a commit.

## Pre-release checklist

- [ ] All tests pass (`swift test`).
- [ ] Release build has zero warnings.
- [ ] Version and build number bumped.
- [ ] Signed with Developer ID + hardened runtime.
- [ ] Notarized and stapled.
- [ ] Fresh-machine smoke test: install from the `.dmg`, grant permissions, index a folder, search, preview, drag out.
- [ ] Git tagged.

## Demo-user onboarding

A short README for demo users lives alongside the `.dmg`: what the app does, that it is fully local, which permissions it will ask for and why, and how to add source folders.
