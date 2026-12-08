# Architecture

```mermaid
flowchart TD
    Base["Authorized Base personal calendar"] --> WK["Short-lived WKWebView"]
    WK --> Parser["Bundled BaseCalendar-v1.js"]
    Parser --> Sync["Request coordinator and Swift validation"]
    Sync --> Store["Per-profile atomic JSON snapshot"]
    Store --> Model["Main-actor model"]
    Legacy["One-time legacy archive"] -. Display and History .-> Model
    Model --> UI["Menu bar, Settings and History"]
    Model --> Policy["Reminder Engine and Shutdown Guard"]
```

## App and session

AppKit owns one menu bar item and a transient SwiftUI popover. The app starts in accessory mode and acquires a per-store instance lock. The visible authentication window appears on a user action. The same persistent `WKWebsiteDataStore` identifier is used for sign-in and offscreen reads. Only authenticated, validated attendance and a successful save establish the connection. Disconnect clears website data for that dedicated profile and creates a new profile.

The coordinator correlates every refresh with a UUID and permits one request at a time. Navigation, DOM readiness and parsing have separate stages or elapsed-time diagnostics. The total deadline is 30 seconds, including network retries after two and four seconds. A cancellation or timeout stops the current load, releases the coordinator’s view and rejects its late response. App lifecycle and request timers work while the popover is closed.

## Scheduling and evidence

The scheduler refreshes after sign-in, on startup with a known profile, after wake or network recovery, near the reminder boundary, by user request and once after an eligible unresolved checkout reminder. AppKit’s sleep and inactive-session notifications cancel offscreen work. No continuous browser or directory poll is needed.

The parser is bundled at build time. WebKit validates the exact personal route, evaluates only the packaged script in an isolated content world, and passes dated rows to independent Swift validation. Snapshot rows carry a workday, provider, verification timestamp, time zone and punch values. The engine uses Base’s Vietnam time for punches and the configured schedule zone for shift boundaries. A missing checkout requires fresh evidence. A verified blank day is distinct from unavailable evidence.

## Local storage and migration

The repository worker does disk I/O off the UI thread. Writers serialize via a file lock and atomically rename a private temporary file. Native data stays in `NativeBase/<profile>/attendance-v1.json` under the app’s support directory.

On first load, the app archives dated evidence from the legacy snapshot under `NativeBase/LegacyImport`. It drops legacy bridge diagnostics and invalidates pending requests in the original file while preserving its attendance. The archived cache is display-only and can seed history. It cannot establish a current verified shift or overwrite an empty native observation. Settings, history and the existing WebKit profile survive the upgrade. The old bridge code remains in Git history and its regression tooling remains in the checkout. The client runtime has no heartbeat, browser discovery or host registration dependency.


## Reminder scheduling and History

The 2.0 policy plans check-in and checkout independently. A key includes the workday, work timezone, shift start/end, reminder kind and configured reminder time. `reminders-v2` persists the last presented slot, repeat anchor, snooze, acknowledgment and dismissal. Missed repeat slots coalesce to the latest due slot. A persisted snooze or dismissal from the older checkout ledger migrates into the corresponding checkout key. A low-risk, nonactivating panel and an independently authorized macOS notification consume the same occurrence.

The scheduler exposes the calculated next slot for each kind, prefetches attendance near it when the session permits and requests bounded live verification when evidence still needs refreshing. Failure keeps the evidence unverified. A manual acknowledgment records the action time and shift key without writing Base data. Positive Native observations clear the corresponding reminder. Quiet hours, sleep, expired catch-up windows and day changes suppress or defer presentation.

`history-v3` keeps past unresolved and resolved entries keyed by workday. Migration preserves old unresolved days as imported evidence. Native observation of a valid checkout resolves the day and updates its source. Month filtering uses the starting workday, even for overnight shifts. The Dashboard count only includes unresolved days in the work timezone’s current month.
