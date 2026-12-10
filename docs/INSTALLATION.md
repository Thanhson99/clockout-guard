# Installation

## Install from a release

Use macOS 14 or later. A notarized download is not published yet. When a download is available, select the DMG from [GitHub Releases](https://github.com/Thanhson99/clockout-guard/releases). The asset name identifies the CPU architecture if it contains only one slice.

1. Open the DMG and drag **ClockOut Guard** into **Applications**.
2. Open **ClockOut Guard** from Applications or Spotlight.
3. Select **Base.vn** and continue. Enter credentials directly on the Base.vn sign-in page.
4. After the calendar is verified and saved, set work hours, days and optional macOS permissions. Select **Finish**.

ClockOut Guard continues running in the menu bar. Opening it again shows the current dashboard. If Base.vn expires the session, choose **Sign in again** on the dashboard. Your local attendance and preferences remain available.

## Updating an installed copy

Quit the running app, replace the bundle in Applications, and open the replacement. The bundle identifier stays `vn.clockoutguard.app`. Keep the prior bundle available while validating the upgrade. Recheck the dashboard, History, **Settings**, notification permission, and macOS **Login Items**. An automatic login launch keeps the app in the menu bar.

The switch from ad hoc signing to Developer ID can affect macOS trust and authorization. Verify an upgrade in a disposable macOS account before distributing it. Check whether the app still opens the existing WebKit profile and whether permissions or registration need approval. Keep the old app data intact. A new Base sign-in may be required if macOS or Base.vn cannot reuse the session.

## Developer builds

Use Xcode 16+ or compatible Command Line Tools with Swift 6, Node.js 22.22.2+ with npm, and Python 3 for integration tests.

```sh
npm --prefix extension ci
./scripts/build-app.sh
codesign --verify --strict "build/ClockOut Guard.app"
```

The app bundles the native executable, icon resources and versioned calendar parser. The local builder signs ad hoc by default. Regenerate the Xcode project with XcodeGen when its listed sources change. The Core Swift package discovers new Core sources automatically.

## Distribution builds

The packaging script compiles Release slices, checks the architectures and app resources, creates a drag-to-Applications DMG, attaches it read-only to recheck the bundle, and emits SHA-256. Universal 2 is the default. Use `arm64` or `x86_64` for a single-architecture build with that architecture in its name.

```sh
npm --prefix extension ci
scripts/package-macos.sh internal universal
```

An `-internal.dmg` is an ad hoc local test artifact. Keep it off public Releases.

For a distribution candidate, load a **Developer ID Application** identity into the keychain and configure a `notarytool` keychain profile. Set `CLOCKOUT_SIGN_IDENTITY` to the identity or its certificate hash and `CLOCKOUT_NOTARY_PROFILE` to the keychain profile name. Then run `scripts/package-macos.sh release universal`. Optionally set `CLOCKOUT_SIGN_KEYCHAIN` to use a dedicated keychain. Release mode enables the hardened runtime, waits for Apple to accept the app and the DMG, staples both tickets, verifies Gatekeeper assessment, and only then writes the output. [Apple distribution guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

### GitHub release draft

Configure the `macos-release` Actions environment with reviewer approval and restrict it to `main`. Supply `MACOS_DEVELOPER_ID_P12_BASE64`, `MACOS_DEVELOPER_ID_P12_PASSWORD`, `APPLE_NOTARY_KEY_BASE64`, `APPLE_NOTARY_KEY_ID`, and `APPLE_NOTARY_ISSUER_ID` as environment secrets. The workflow imports them into an ephemeral keychain. Keep signing assets outside this repository.

Create a version tag at the reviewed `main` SHA and manually dispatch **macOS release draft** on `main` with that tag. The workflow verifies the tag and tests, signs and notarizes, and creates a draft prerelease with the verified DMG and checksum. Only publish the draft after clean-machine install, upgrade, login startup and authenticated Base.vn checks on the intended architectures.
