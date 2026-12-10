# Changelog

## [Unreleased]

All milestones below are in the development branch. The source bundle identifies as 0.1.0 (12).

### Added

- First-run provider selection and work schedule setup using the native Base.vn sign-in session.
- Drag-to-Applications DMG packaging and a manual, signed and notarized release draft workflow.

- Independent check-in and checkout reminders, repeating nonmodal panel, action-time snooze and shift-scoped manual acknowledgment.
- Month/year and all-time History with imported and Native sources and checkout reconciliation.

- Initial macOS menu bar app with Settings, attendance verification, History, schedule overrides, notifications and a local JSON store.
- Chrome Native Messaging with origin and schema validation, targeted connection diagnostics and a fixture harness.
- Base DIV calendar adapter, with month-header scope and date continuity validation and a redacted DOM probe.
- Experimental app-owned WKWebView connection with persistent login, bounded refresh, isolated caching and an opt-in switch.

### Changed

- The native-only candidate uses WebKit for sign-in and attendance. It archives legacy evidence and retires pending legacy requests without removing previous installs.

- Accessory app lifecycle, application icon, and opaque Light/Dark popover with distinct stale data and refresh feedback.
- Reminder settings distinguish scheduled end, optional early alerts and Snooze. Session-end warnings are bounded and ordinary Quit exits.
- Development bundles package the shared TypeScript calendar parser for both providers.

- The reminder scheduler requests bounded verification and distinguishes unavailable evidence from a confirmed open punch. The optional persistent panel uses the same reminder ledger.

### Fixed

- Focus the dashboard on the active workday and separate it from floating reminder actions. Wait for the next reminder slot after launching or resuming between slots.

- Group the shift time, attendance and latest verification in one reminder card. Separate the main Base actions from snooze and skip, and show the scheduled repeat time.

- Explain missing check-in, missing checkout and verification failures separately. Preview all three with simulated data and a dedicated Close preview button.

- Keep reminder actions on one line and fall back to one column when labels need more room. Size the panel to its content and keep it within the visible display area.
- Preserve a saved notification-only or persistent-panel choice when upgrading reminder settings.

- Preserve the main checkout reminder when an optional early reminder has already fired.

- Allow Base Account’s reCAPTCHA in approved WebKit subframes. Provide bounded sign-in, a retained WebKit popup for approved routes and safe per-request diagnostics.

- Recover Base tab detection when Chrome withholds tab URLs, and correlate refresh outcomes with saved Native Host receipts.
- Accept confirmed empty attendance cells and an empty or absent checkout field without indefinitely waiting for punches.
- Preserve unchanged attendance verification timestamps across ambient observations and ignore out-of-order bridge diagnostics.
