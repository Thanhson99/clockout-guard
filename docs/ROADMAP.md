# Roadmap

## Completed

- Native macOS menu bar app, local attendance cache and History, with bilingual Settings and configurable reminders.
- Chrome MV3 data path and Native Messaging Host, including the verified Base calendar structure, recovery diagnostics and fixture runs.
- Bounded AppKit session warning, signed local bundles, fixture and policy tests, and device checklists.

## Experimental

- The native-only candidate uses app-owned WKWebView login, background refresh and an isolated cache. Persistent fixture login and offscreen reading have been verified. [Authenticated production verification](TESTING.md#production-trial) is the migration gate.

## In progress

- Verify production relaunch, Chrome fully closed, session expiry and recovery, and SSO/MFA for the native provider.
- Complete Apple-menu shutdown, restart and logout checks, Login Items startup, and notification delivery on the everyday install.

## Planned

- Promote the native-only candidate after authenticated Base acceptance.
- Validate a signed and notarized distribution workflow.
- Add GitHub screenshots once they can be produced with entirely invented attendance and reviewed for sensitive data.
