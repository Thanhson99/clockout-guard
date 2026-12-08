# Shutdown Guard

ClockOut Guard can display a best-effort warning when AppKit delivers a recognized shutdown, restart or logout request and the current scheduled shift has fresh evidence of an open punch. Ordinary Quit proceeds normally. Unknown reasons allow termination to proceed. Force Quit, forced power-off, sleep and Lock Screen are outside the policy.

For a recognized request that should warn, the app defers the termination reply. **Continue** permits it immediately. **Keep Working** cancels the current request. **Open Base.vn** cancels it and opens Base for manual checkout. A 12-second deadline allows the request to continue if the user takes no action. If the warning is unavailable, termination proceeds.

The one-time exception applies to the next eligible request within its configured window. Reminder Snooze operates independently. The normal app launches as an accessory. A separate regular-mode probe is available for comparison.

On macOS 26.3 (25D125), ordinary AppKit Quit finished in both modes. Simulated shutdown and restart produced the bounded timeout response. Real Apple-menu **Shut Down**, **Restart** and **Log Out** remain pending. A simulated callback establishes the app’s reply behavior. See the [manual matrix](TESTING.md#manual-session-end-checks-on-macos).

The app records `NSWorkspace.willPowerOffNotification` for diagnosis. This signal has no termination reply and never starts a warning on its own. macOS can omit the event reason or the callback, particularly across session configurations. The everyday shutdown was reported to display no warning. A local SessionEnd entry records an unclassified request, which the app allowed to proceed. The entry does not identify its initiating action. A disconnected provider, stale evidence, a completed shift, a rest day or an armed exception can also let an eligible request proceed without a warning.
