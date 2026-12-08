# Troubleshooting

Start with **Settings → Data**. Check the Base.vn connection status and the most recent verification time.

| Symptom | Likely cause | Check and safe action |
| --- | --- | --- |
| No attendance | Page still loading, an unverified session, blank day or unsaved reading | Run Refresh, check the last verification time, and compare the day privately. |
| Authentication required or expired | The app’s profile has no valid session | Use **Connect Base.vn** or **Sign in again**. If SSO refuses embedded login, contact your organization or Base about its supported sign-in flow. |
| Refresh times out | Slow page or stalled WebKit load | Wait for the terminal status. Refresh allows 30 seconds. Check connectivity and provider diagnostics before retrying once. |
| Network unavailable | Base cannot be reached from the current network | Confirm that Base opens over HTTPS. Reconnect to the network or approved VPN if needed. Cached times may still be visible. |
| Stale attendance | The current record crossed the freshness threshold or the provider became unavailable | Check **Last verified**, then refresh Base.vn. Cached punches are visible while verification is unavailable. |
| Unsupported calendar | Markup has changed or validation found an ambiguous grid or punch | Wait for the layout to settle and refresh. Record the parser code. Use the redacted probe in [Testing](TESTING.md#authorized-base-dom-and-parser-investigation) only if needed. |
| App opens the wrong copy or seems duplicated | An older bundle is running or a second path was launched | Quit from the menu bar, then open the intended signed bundle from its stable path. Check the bundle path before changing Login Items. |
| Unexpected Dock icon | An old regular build or the regular termination probe is running | Verify the running copy and inspect its plist for `LSUIElement=true`. Quit that copy and launch the intended release from its actual path. |
| Notification missing | Permission, Focus, quiet hours, reminder eligibility or a completed shift | Check notification authorization, use **Send test notification** and review the shift and reminder settings. |
| Launch at Login fails | Approval pending, bundle moved or signing changed | Open the stable installed bundle, check Settings and macOS Login Items, then approve or toggle registration from that copy. |
| Verification reminder without a missing checkout | The provider failed to confirm current attendance or the cache aged out | Refresh Base.vn. Only fresh verified open punches use missing-checkout wording. |
| Reminder panel absent | Notification-only mode is active, known Focus suppressed it, or the reminder has been cleared | Select a panel mode in Reminders. For an existing reminder, choose **Show Reminder** in the notification or menu bar. Check notification permission and Focus first. |
| WebKit process stops | The embedded content process ended while loading | Wait for the failure or timeout, then retry. If repeated, share the terminal stage and the app version. |

For reports, include the app version, macOS build, provider and sanitized stage names or error codes. See [diagnostic commands](TESTING.md) and [reporting guidance](../SECURITY.md).

## Base sign-in does not proceed

| Status in the sign-in window | What to do |
| --- | --- |
| Base rejected sign-in credentials | Check the official Base page’s feedback. The app uses this status for HTTP 401 on a submitted sign-in. |
| Sign-in redirected to an unsupported destination | Capture the request ID and route categories. The app does not follow unapproved sign-in redirects. |
| A JavaScript error occurred | Try **Reload sign-in**. If it persists, share the fixed error events and check whether the network allows Base’s reCAPTCHA resources. |
| The WebKit process stopped | Reload the sign-in page to try again in the same profile. |
| Base did not confirm sign-in | Retry from the status strip. The timeout log distinguishes loading the login page, waiting for a submit navigation and waiting for a redirect. |
| SSO flow unsupported | Confirm the identity provider’s supported sign-in method with your organization or Base. Google may reject embedded OAuth. No supported external-browser return flow has been verified for this integration. |

The 0.1.0 (6) candidate permits the reCAPTCHA subframe that the previous developer policy canceled. If sign-in still fails, keep Base’s own error visible and use the [sanitized diagnostic steps](TESTING.md#base-account-sign-in-regression).


## A reminder fires at an unexpected time

Compare **Next check-in reminder** and **Next checkout reminder** with your work timezone and any custom reminder times. Check optional early checkout, quiet hours and the persisted snooze deadline. The previous engine could use a 17:55 early alert to cover an 18:00 checkout and only offered its panel on demand. The main checkout time now has its own slot. A reminder may appear shortly after that time if a Base refresh is still resolving.

If a reminder keeps returning, use **Verify** to refresh the current Base session, **Snooze** to set a deadline from the action time, or acknowledge the shift explicitly. Closing the panel leaves the reminder unresolved. If Base is offline or expires, the panel indicates that the result cannot be verified. To check the panel immediately, use its preview under Reminders. Review macOS Notifications and Focus separately for notification delivery.
