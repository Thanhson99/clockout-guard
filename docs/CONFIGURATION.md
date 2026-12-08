# Configuration

Open **Settings** from the menu bar or use **Cài đặt** in Vietnamese.

| Pane | Controls | Fresh setup |
| --- | --- | --- |
| General | Launch at Login, system/Light/Dark appearance, language, and notification permission | System appearance and Vietnamese. Enable Login Items and allow notifications when desired. |
| Work Schedule | Schedule time zone, weekdays, start and end, overnight shift, holidays, leave, per-day overrides, and missing-checkout delay | Monday to Friday, 08:30–18:00, Asia/Ho_Chi_Minh, zero minutes of delay |
| Reminders | End-of-shift reminder, optional early reminder, Snooze, persistent panel, per-shift limit and quiet hours | End-of-shift on, early off, 5-minute lead when first enabled, 30-minute Snooze, up to four per shift, persistent panel and quiet hours off |
| Shutdown | Session-end warning, preview and one-time exception | Warning enabled |
| Data | Base connection, diagnostics, Refresh and local reset | Base.vn connects through the dedicated WKWebView profile after sign-in. |

The schedule controls shift boundaries. Base punch minutes are interpreted in Vietnam time and workday keys follow the date displayed by Base. Use a per-date override to replace the default shift for an exceptional day. If the calendar has no fresh evidence, a scheduled day off or an unfilled punch may still display as unverified.

The reminder at the configured end time remains active when early reminders are off. An early reminder delivered within 10 minutes of the end covers that main reminder. **Still Working** calculates a deadline from the action time. **Dismiss Today** applies to the active shift. Verified checkout clears the pending reminder. Snoozing does not change the session-end warning policy.

Attendance verification ages after 15 minutes by default. The dashboard can show the last cached times alongside a freshness warning. A missing checkout requires a valid open punch confirmed at or after the configured threshold.

See [Base integration](BASE_INTEGRATION.md), [Installing at a stable path](INSTALLATION.md#update-and-launch-at-login) and [Shutdown Guard](SHUTDOWN_GUARD.md).

Enable **Keep reminder panel open** to show **Show Reminder** in the notification and menu bar for an active reminder. Open the panel when you want it. It closes after confirmed checkout, Snooze or Dismiss Today. macOS handles notification delivery under Focus.
