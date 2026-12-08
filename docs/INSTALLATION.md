# Installation

## Build and launch

Use macOS 14+, Xcode 16+ or compatible Command Line Tools with Swift 6, and Node.js 22.22.2+ with npm. Python 3 is needed for integration tests.

```sh
npm --prefix extension ci
CLOCKOUT_APP_BUNDLE="$PWD/build/reminder-rc/ClockOut Guard.app" ./scripts/build-app.sh
codesign --verify --strict "build/reminder-rc/ClockOut Guard.app"
```

The build packages the executable, icons and versioned `BaseCalendar-v1.js`. It signs the app ad hoc by default. Set `CLOCKOUT_SIGN_IDENTITY` to use a local signing identity. Keep an older bundle available while verifying the candidate.

Quit the running ClockOut Guard from its menu bar, then open the candidate at its actual path.

```sh
open "build/reminder-rc/ClockOut Guard.app"
```

Choose **Connect Base.vn** from the menu bar or **Settings → Data**. Enter credentials directly in the Base sign-in window. The app closes the window when it successfully reads and saves the personal calendar. An existing app-owned WebKit profile can be reused.

## Update and Launch at Login

Use one installed copy at a stable location such as `/Applications/ClockOut Guard.app`. Preserve its bundle identifier and signing identity for updates. Open the final copy, enable **Settings → General → Launch at Login**, and confirm the state in macOS Login Items. Notification authorization is separate.

On first load, the candidate archives legacy dated evidence locally and invalidates pending legacy requests. The previous store remains available for rollback. It does not unregister a browser extension or host. See [Architecture](ARCHITECTURE.md#local-storage-and-migration).

## Development

Run `npm --prefix extension ci` before building the Xcode app scheme. Regenerate the project with `xcodegen generate` when changing its source layout. See [Testing](TESTING.md) for fixture and production trials.
