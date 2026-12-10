# ClockOut Guard

**A macOS menu bar reminder for your own Base.vn attendance.**

ClockOut Guard reads your authorized Base calendar, displays the last verified IN/OUT, and reminds you when checkout needs attention. Checkout itself is a manual action in Base.

**0.1.0 (12), native-only release candidate** · **macOS 14+** · **Vietnamese and English**

## Install on macOS

A notarized installer is not published yet. When one is available:

1. Download `ClockOutGuard-<version>-macOS.dmg` from [GitHub Releases](https://github.com/Thanhson99/clockout-guard/releases).
2. Open the disk image and drag **ClockOut Guard** to **Applications**.
3. Open **ClockOut Guard**, choose **Base.vn**, and sign in on the Base.vn page.
4. Choose your work hours, reminder settings and optional macOS permissions, then select **Finish**.

Open ClockOut Guard again from Finder or Spotlight to show the dashboard. A previously verified account keeps its work schedule and history if Base.vn asks you to sign in again. See [Installation and upgrades](docs/INSTALLATION.md).

## How it works

```mermaid
flowchart LR
    Base["Personal Base calendar"] --> WebKit["App-owned WKWebView"]
    WebKit --> Sync["Bounded native sync"]
    Sync --> Cache["Private per-profile cache"]
    Cache --> Model["Attendance model"]
    Archive["Imported legacy cache"] -. Display only .-> Model
    Model --> UI["Menu bar and History"]
    Model --> Policy["Reminders and session warnings"]
```

- WebKit keeps a persistent app-owned session. The bundled parser runs in an isolated content world on the personal calendar route.
- The default reminders are 08:30 for check-in and 18:00 for checkout, Monday–Friday in Asia/Ho_Chi_Minh. Unresolved reminders repeat every five minutes in repeating-panel mode. Snooze defaults to 30 minutes and optional early checkout alerts are off for new configurations. Only verified Base evidence confirms attendance.
- The reminder clearly distinguishes fresh missing attendance from unavailable verification. Open **Settings → Reminders → Preview reminder panel** to switch among check-in, checkout and offline examples. The preview uses simulated data and closes with **Close preview**.
- The app supports custom schedules, overnight shifts, month-scoped and all-time History, a persistent nonmodal reminder panel, and Light/Dark appearance.
- Shutdown Guard is best effort for recognized AppKit requests. The Apple-menu shutdown, restart and logout matrix remains open.

## Developer documentation

Install Xcode 16+ or compatible Command Line Tools, Node.js 22.22.2+ with npm, and Python 3 for the integration tests. Build a local app bundle:

```sh
npm --prefix extension ci
./scripts/build-app.sh
codesign --verify --strict "build/ClockOut Guard.app"
```

Use [the distribution guide](docs/INSTALLATION.md#distribution-builds) to create a local DMG or prepare a signed release draft.

### Testing

```sh
swift test --disable-xctest
swift build --product clockout-native-host
python3 tests/Integration/native_host.py "$(swift build --show-bin-path)/clockout-native-host"
npm --prefix extension test
npm --prefix extension run build
tests/Integration/base_webkit.sh
```

The extension and host tests preserve regression coverage for the legacy format and tooling. The native release bundle packages the parser resource and the macOS executable. See [Testing](docs/TESTING.md) for current fixture, production and manual evidence.

## Project guides

[Architecture](docs/ARCHITECTURE.md) · [Base integration](docs/BASE_INTEGRATION.md) · [Configuration](docs/CONFIGURATION.md) · [Troubleshooting](docs/TROUBLESHOOTING.md)

[Security](SECURITY.md) · [Privacy](docs/PRIVACY.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE)
