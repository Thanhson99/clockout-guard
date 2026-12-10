# Testing

## Automated suites

Run the Swift Testing suite, subprocess-based Native Messaging suite, and extension tests with the commands in [README](../README.md). The automated integration tests use disposable data stores. Use invented attendance when adding or sharing fixtures. Use Xcode 16+ for the standard Swift Testing and Xcode build commands.

## Legacy bridge fixtures

For a Chromium end-to-end smoke test, build the extension and debug host, then run:

```sh
node tests/Integration/chromium_fixture.mjs \
  /Applications/Chromium.app/Contents/MacOS/Chromium \
  "$(swift build --show-bin-path)/clockout-native-host"
```

These tests exercise the retired transport and shared parser. The current app does not connect to the bridge. The test starts a temporary browser profile. It verifies PING/PONG before opening Base and confirms that tab absence leaves attendance untouched. It then supplies a fixture calendar for initial sync, a change to an unrelated day, a refresh with a matching saved receipt, and browser closure. It checks that the unaffected day’s verification timestamp stays constant and that heartbeats stop after the browser exits. On recent Google Chrome builds that support DevTools installation, run the same test with:

```sh
node tests/Integration/chromium_fixture.mjs \
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' \
  "$(swift build --show-bin-path)/clockout-native-host" --cdp-install --div-calendar
```

The `--div-calendar` argument exercises the Base DIV adapter with a fixture calendar. Omit it to exercise the semantic table adapter. Add `--site-access` to measure URL visibility in the Chrome worker before opening Base, with Site access set to **On click**, and after restoring the grant while the same fixture tab stays open.

## Historical Chrome diagnostics

1. In **Settings → Data → Connection Diagnostics**, choose **Test Connection**. The app queues a probe for the next worker alarm, normally within 30 seconds. The Chrome toolbar popup can run the check immediately. PONG confirms that Chrome received a reply from the native host.
2. Check **Base.vn Page**, **Attendance Parser** and **Sync Storage** separately. Use **Copy Diagnostic Report** to capture their states and request IDs. The Chrome popup also shows the parser’s specific `calendarDiagnostic` code when available.
3. Select **Refresh Attendance**. Chrome reloads the selected Base tab. The button becomes available after a matching saved or failed receipt, or once 90 seconds have elapsed. A matching saved receipt requires an acknowledged write after the request. Compare the dashboard with Base once attendance is verified.

| Stage | Evidence |
| --- | --- |
| Tab detection | The Chrome popup reports `tabDiscovery` with the Base grant, detection source and fallback tab counts when available. `siteAccessDenied` indicates that Chrome did not grant the Base origin. `metadataUnavailable` means discovery cannot determine whether an opaque tab is on Base. `absent` requires no eligible or opaque tab and the Base grant. A validated top-frame readiness message or acknowledged snapshot can establish tab identity even when Chrome omits `Tab.url`. The worker rechecks after Chrome reports permission changes. |
| Content script and parser | `content` records fallback injection or a missing response. `waiting` indicates incomplete DOM. `unsupportedDOM` means the approved top frame replied with an unsupported calendar. `parsed` means the adapter emitted valid rows. |
| Worker, Host, and local store | `attendance-store` uses the attendance request ID. `saved` requires Native Host acknowledgement of the write. `diagnostic-store` and `local-store` use the check request ID. An absence diagnostic does not create a new attendance issue or erase saved records. The host and app both use `~/Library/Application Support/ClockOut Guard/attendance-v1.json`. |
| SwiftUI | `swiftui` logs the check and attendance request IDs. `swiftui-refresh` follows the separate Refresh UUID. Independent attendance observations do not end that Refresh. Evidence can become stale while the connection remains healthy. |

Use the Chrome service worker console for tab and injection logs, the Base tab console for parser logs, and macOS unified logging for the Native Host and app. These logs use generated IDs, states and error codes.

```sh
/usr/bin/log stream --level debug --style compact \
  --predicate 'subsystem == "vn.clockoutguard" AND category == "Connection"'
```

### Signed-in profile investigation on macOS 26.3

The installed native registration and app resolve to the same store. The registered extension was found in one Chrome profile with the Base host grant recorded and site permission withholding disabled in its saved preferences. The store had fresh heartbeats, a receipt reporting `base: absent`, an older `pageUnavailable` issue, zero attendance rows and no successful save. This establishes that Native Messaging reached the store and that the reported failure was before a successful attendance write. A signed-in DevTools check by the user independently verified the production calendar layout. The read-only Chrome inspection during this investigation returned `noMatchingTab` for the exact attendance route. The patched extension’s tab discovery, top-frame response and attendance write in that signed-in profile remain unverified.

The regression suites cover a URL-filtered query that misses Base, a validated sender after worker restart, a deadline without acknowledgement, and late diagnostics arriving after newer attendance or a newer Refresh request. On Chrome 157.0.8103.79, the isolated DIV fixture sent attendance through Native Host to a running app. The app moved from `baseAbsent` to `verified` in the same process and logged `swiftui-refresh outcome=saved` with the matching request ID. The run used a disposable browser profile and local store.

### Site access and tab URL visibility

Both the source and generated manifests declare `https://checkin.base.vn/*` in `host_permissions`. The installed extension points to the generated manifest and its saved Chrome permissions include the explicit Base origin. The saved settings show no per-extension withholding and no Base entry in the profile’s restricted-site list.

The reported production worker saw 37 tabs, zero visible URLs and a granted Base origin. A read-only Apple Events check during the investigation also counted 37 tabs and found zero tabs on the Base origin. This explains the current observation because Chrome hides URLs outside the narrow host grant. Whether Base was in that same profile during the earlier failure remains unverified.

On Chrome 157.0.8103.79 with a disposable profile, **On click** withheld the grant and hid the open fixture URL. Restoring Site access made `/me` visible and allowed the worker to save the fixture through Native Host without reloading the tab. Chrome popup diagnostics contain counts and flags only.

## Authorized Base DOM and parser investigation

Use your own signed-in session on `https://checkin.base.vn/me`. Wait for the calendar to render. To exercise the shipped parser without persisting attendance, generate the read-only probe:

```sh
npm --prefix extension run probe:base
```

Review `build/base-dom-probe.js`, then run its contents in Chrome DevTools Console on the Base tab. Share the returned JSON only. Run on the current month and, if possible, repeat after selecting an adjacent month. The probe returns bounded candidate paths for the calendar, week rows, day cells and month/year headings. It reports tag names, allowlisted layout classes, sibling positions, date and punch branches, and weekday order when all seven labels are present. Weekday numbers run from Sunday (`0`) to Saturday (`6`). Date and clock markers give only the shape of the label. Class names outside the layout allowlist and all attribute values are excluded.

`base-calendar-div.html` models the production DOM structure. Day cells come from `#summary > .calendar > .body > .week > .cdate`. A single visible `div.main > div.time-frame > div > b` supplies the displayed month and year independently of `#summary`. The parser matches each `DD/MM` label in `.inner > .date-label` to a continuous sequence of four to six full weeks covering that month, and checks any `-past-month`, `-current-month`, or `-next-month` markers against the sequence. `.checkin-info > .ccell > .inner` keeps each `.from` and `.to` pair together. A missing or empty `.to` leaves checkout absent when the punch entry and its check-in validate. A cell with only its validated date label, optionally followed by `span.none`, contributes an empty punches array. Completion depends on a valid checkout time. The older `base-calendar-div-shape.html` remains a negative case.

For a live integration check with the updated components, keep the signed-in Base tab open and run **Test Connection** in the existing extension popup. Check for `parser: parsed` and `sync: saved`, then match the attendance request ID in the Mac report. If validation fails, read `calendarDiagnostic` in the same popup. Codes include `calendar_not_found`, `month_header_missing`, `date_sequence_invalid`, `punch_time_invalid`, and `punch_data_loading`. Compare a completed shift, an open shift and the active day’s displayed punches privately. Use the next month or an adjacent-month cell to verify date assignment before marking the live check verified.

### Punch loading diagnostics

The old DIV adapter used `punch_data_loading` for three different conditions. A cell had no direct `.checkin-info` and no `span.none`, all direct punch blocks were hidden, or the one visible punch block had no visible direct `.ccell`. The extension returned `waiting` for each condition without a deadline. The reported signed-in worker was active and waiting. Chrome Apple Events found the Base tab but declined JavaScript, so the old report could not identify the precise cell or branch in that session.

A complete validated date grid can contain cells with no punch markup. Stable hidden or incomplete punch structures that cannot establish an empty day return `punch_structure_invalid`. Cell-level `aria-busy="true"` can produce `punch_data_loading`. A busy calendar or a structurally incomplete grid retains its separate loading code. Continuous loading becomes `invalidData` with `calendar_loading_timeout` after 30 seconds, and the content script reevaluates subsequent updates.

The Chrome popup and read-only probe show `punchDiagnostic` for these cell-level failures. It contains an allowlisted rule, a zero-based index among validated day cells, flags for the punch block, check-in element and empty marker, a checkout state of `missing`, `empty` or `present`, and a flag for the recognized loading marker. Native Messaging continues to use the existing schema.

The DIV browser regression checks a complete punch, both missing-checkout shapes, a date-only empty cell and a later checkout update through the Native Host store. On macOS 26.3, a separately signed running app shared the isolated store with the fixture and recorded only the prior open shift in History before the warning threshold. The Swift regression verified that the active shift displays as working with no checkout.

## Freshness and days off

| Scenario | Expected result |
| --- | --- |
| Chrome closes | A detected Chrome quit marks the provider unavailable. If there is no process event, the heartbeat expires after 100 seconds and the app updates at that deadline. The active result is unverified and session termination proceeds. |
| Chrome stays open with an unchanged calendar | Heartbeats keep the bridge connected. A day ages out after the default 15-minute evidence limit. |
| A different calendar day changes | Only the changed day acquires a new verification timestamp. |
| The History threshold passes with only a pre-threshold observation | The active result is unverified and History has no unresolved entry based on that observation. The app can prompt for re-verification when an earlier check-in is on record. |
| Day off with verified fresh empty evidence | Day Off with no reminder or session warning. Stale, unavailable, or missing evidence yields Unverified. |
| Day off with a verified check-in | Verified punches remain visible. Automatic reminders and session warnings are suppressed unless the day has a shift override. |

When testing this matrix through the app, use the Chromium fixture and an isolated app data store or a dedicated test account.

## Reminder and startup checks

- Open the signed app from its final installation location. In **General**, toggle Launch at Login and verify the state in **System Settings → General → Login Items & Extensions**. Approve the item if macOS asks. At a safe time, log out and back in. Confirm one running instance and a menu bar icon if enabled. Confirm the dashboard and Chrome stay closed. Disable registration, repeat login, and confirm there is no automatic launch. For an update, replace the signed bundle at the same location and recheck its registration and approval state.
- In **General**, check the notification permission status, grant or deny it, and try **Send test notification**. Verify banner delivery and its Base action when allowed. Verify a non-time-sensitive reminder respects Focus. Check the **Still Working** and **Dismiss Today** actions with a synthetic open shift, including a checkout received while snoozed. A reminder for an earlier shift should have no effect on today's state.
- With early reminders off, check the 18:00 main reminder. Turn early reminders on with a five-minute lead and confirm a 17:55 reminder suppresses the 18:00 duplicate. If the early slot was missed, the 18:00 reminder remains eligible. Snooze from the popover at 18:15 and confirm the deadline is 18:45. A stale observation only asks for verification. Check wake after the end time, a schedule edit, a quiet-hours boundary, restart, and an overnight shift that crosses the configured time zone's midnight.
- Test Vietnamese and English, both appearances, and a physical Retina display. Click the status item twice, click outside the popover, and confirm it closes. Open Settings, traverse the controls using the keyboard, then close it and confirm the status item remains. Use disposable data for reset.

## Release agent, icon and popover rendering

Build into a separate release directory when the everyday app may be running from the repository. Launch a signed probe with a distinct bundle identifier and an isolated home when the daily app shares the release identifier.

```sh
export CLOCKOUT_APP_BUNDLE="$PWD/build/release/ClockOut Guard.app"
export CLOCKOUT_PROBE_DIR="$PWD/build/release/probes"
./scripts/build-app.sh
./scripts/build-termination-probes.sh
plutil -p "$CLOCKOUT_APP_BUNDLE/Contents/Info.plist"
codesign --verify --strict "$CLOCKOUT_APP_BUNDLE"
swiftc -parse-as-library tests/Integration/session_ux.swift -o build/session-ux
probe_home="$(mktemp -d)"
build/session-ux "$CLOCKOUT_APP_BUNDLE" "$probe_home" bundle
build/session-ux "$CLOCKOUT_PROBE_DIR/ClockOut Guard probe lsui.app" "$probe_home" visual
```

The visual probe launches one signed agent with a disposable home and preference domain. It switches among check-in, checkout and offline in the same preview window, checks that AppKit's close path leaves the preview visible, and presses **Close preview**. It verifies an automatic production-style reminder and closes it with synthetic verified attendance. It writes one sanitized `reminder-preview.png` and checks agent metadata and the menu bar icon.

For the everyday signed install, verify these desktop behaviors with the old copy quit and the new copy launched from its intended location:

- Check for one menu bar item, zero ordinary windows, and no persistent Dock or Cmd+Tab entry. Open and close Settings. Check Tab/Shift-Tab and Space, VoiceOver labels, click outside the popover, then use Quit and check that the process ends.
- Place a bright window and then a dark window behind the menu bar popover in both system appearances. Confirm the text and enabled Refresh button are readable before clicking any control. Repeat with Reduce Transparency, Increase Contrast, and Reduce Motion enabled through Accessibility settings. Inspect a physical Retina screen where available.
- Check the icon in Finder, Get Info, and System Settings Login Items. Enable Launch at Login, log out at a safe time, and verify the same installed bundle launches without opening Chrome. Check notification delivery under Focus separately.

The unit tests inject times and test notification eligibility independent of macOS delivery. The scheduler keeps one task for the next relevant shift, freshness, or calendar boundary. The native app reevaluates after its own storage operations and lifecycle events.

## Manual session-end checks on macOS

Use disposable signed probes. Save your work before any disruptive manual test. Run one mode at a time.

```sh
export CLOCKOUT_APP_BUNDLE="$PWD/build/release/ClockOut Guard.app"
export CLOCKOUT_PROBE_DIR="$PWD/build/release/probes"
./scripts/build-app.sh
./scripts/build-termination-probes.sh
open "$CLOCKOUT_PROBE_DIR/ClockOut Guard probe regular.app" --args --termination-probe
# Repeat with ClockOut Guard probe lsui.app.
```

The automated smoke uses the same signed probes and an isolated home. The warning mode sends an AppKit Quit to the probe and verifies that it exits after the simulated warning deadline.

```sh
swiftc -parse-as-library tests/Integration/session_ux.swift -o build/session-ux
probe_home="$(mktemp -d)"
build/session-ux "$CLOCKOUT_PROBE_DIR/ClockOut Guard probe lsui.app" "$probe_home" menu
build/session-ux "$CLOCKOUT_PROBE_DIR/ClockOut Guard probe regular.app" "$probe_home" restart-warning
build/session-ux "$CLOCKOUT_PROBE_DIR/ClockOut Guard probe regular.app" "$probe_home" relaunch
```

Quit App should exit normally. To exercise the warning through an AppKit app quit without ending the system session, add `--simulate-session-warning` to the probe. Click **Continue** to exit immediately, or wait for the same result after 12 seconds. **Keep Working** cancels that request, and **Open Base.vn** cancels it and opens Base. For the real Apple-menu trials, omit the simulation argument. Use `--guard-off` for a baseline and the one-use override to verify the next recognized session request proceeds.

```sh
/usr/bin/log show --last 1d --style compact \
  --predicate 'subsystem == "vn.clockoutguard" AND (category == "TerminationProbe" OR category == "SessionEnd")'
```

Test before and after shift end using fresh open evidence for the active shift. A previous-day record and stale evidence should leave session termination unimpeded. Record the mode, prompt visibility, callback, reply and actual Apple-menu result. The `SessionEnd` log includes `userConfirmed`, `timedOut`, `unavailable`, `skipped`, and `userCancelled`. AppKit's quit callback may have no system reason. In that case, the app exits normally. A timeout or callback from the simulated test establishes the app's response only.

| Action on macOS 26.3 (25D125) | Regular | `LSUIElement=true` |
| --- | --- | --- |
| Apple menu → Shut Down | Manual check pending | Manual check pending |
| Apple menu → Restart | Manual check pending | Manual check pending |
| Apple menu → Log Out | Manual check pending | Manual check pending |
| Sleep and Lock Screen | Manual check pending | Manual check pending |

Actual login after logout, notification actions and Focus delivery on the daily installation also require interactive verification.

### Observed on macOS 26.3 (25D125)

- Release 0.1.0 (2) passed strict signature verification. The packaged plist specifies `LSUIElement=true`, NSWorkspace returned the custom application icon, and the packaged ICNS includes 16, 32 and 1024 pixel representations. Runtime probes used signed copies with separate identifiers and stores.
- The live popover rendered distinct Light, Dark and high-contrast variants. The bright and dark composites matched in each case. All sampled surface pixels had alpha of at least 0.99, and the four palettes passed the 4.5:1 text and 3:1 control-boundary checks. Refresh remained available with stale data, and a pending request prevented a duplicate. Settings received key-window status and closed with the app still in accessory mode. The window server did not grant key status to the popover for every focus-request capture. Verify foreground popover navigation and the system accessibility toggles interactively.
- A signed copy with fresh settings started in accessory mode with zero visible application windows. A second process using the same store exited. The app reacquired its instance lock after forced process death in an isolated test. An idle sample showed 0.0% CPU and about 16 MB according to `top`. A point-in-time `leaks` scan reported zero leaked bytes.
- The native menu probe opened and closed the popover via the status item, left the app running after closing Settings, and verified the same PDF template in Light and Dark appearances. It rasterized the mark at 18×18 and 36×36 with clear margins. Physical Retina inspection and outside-click dismissal remain manual checks.
- Ordinary AppKit Quit finished in about 0.3 seconds in both regular and LSUIElement modes. Simulated shutdown in regular mode and restart in LSUIElement mode each continued automatically after about 12.2 seconds.
- A separate signed `SMAppService.mainApp` diagnostic registered successfully. After an in-place bundle version update at the same path, macOS still reported `enabled`. Unregistering returned `notRegistered`. Actual launch after login remains a manual check.
- Chrome 157 ran a DIV fixture through Native Host to a running copy of the release. The dashboard became verified, Refresh saved, and History contained only the prior open shift before the warning threshold. The production Base session was outside this regression run. Local notification authorization on the separate diagnostic bundle was `notDetermined`.

## Native-only release candidate

WKWebView is the runtime provider. Build the candidate separately from the daily bundle.

```sh
npm --prefix extension ci
CLOCKOUT_APP_BUNDLE="$PWD/build/reminder-rc/ClockOut Guard.app" ./scripts/build-app.sh
tests/Integration/base_webkit.sh
# Optional, verifies the public sign-in redirect from a new profile without signing in.
tests/Integration/base_webkit.sh --production-login-page
```

The integration probe uses the bundled TypeScript parser and the Swift WebKit provider against an injected loopback fixture. It starts separate processes with a dedicated named WebKit profile. It tests migration and request correlation, delayed rendering, an empty month, an open punch, checkout appearing in a later observation, disconnect, expired login, HTTP failures, a simulated WebKit process termination callback, duplicate refreshes, cancellation and a slow response that arrives after the deadline. The test server uses a synthetic persistent session cookie and the test app discards its website data during cleanup.

On macOS 26.3, the fixture session persisted across process relaunch and served the calendar to an unattached WebKit view. The same fixture returned authentication required after clearing the profile. On production, an empty profile reached Base Account at `/a/login`, and the headless provider ended in `authenticationRequired`. Authenticated production attendance, SSO/MFA, real WebKit process termination and background behavior after sleep/wake still need the desktop trial.

### Production trial

1. Quit the daily ClockOut Guard copy before opening the preview, since both bundles use the same app identifier. Open the popover or **Settings → Data → Base.vn** and choose **Connect Base.vn**.
2. Sign in directly in the window. If your organization uses SSO or MFA, follow its normal prompts. Record the successful sign-in or the specific provider error. A Google account can return `disallowed_useragent` for embedded login. Microsoft sign-in depends on the tenant and still needs testing.
3. After the window closes, compare the dashboard and missing-checkout history with the personal calendar. Quit Chrome after saving browser work. Click **Refresh** and verify success, correct attendance and no opening browser windows.
4. Quit and reopen ClockOut Guard from the same location. Verify that the profile remains signed in and the launch refresh updates the dashboard with Chrome still closed. Test sleep/wake and recovery after disconnecting the network. Near a reminder boundary, verify a background read completes and reminders respect fresh checkout evidence.
5. To check expiry, sign out through the organization's supported flow or wait for the session to expire. Refresh should finish and offer in-app sign-in. Use **Disconnect** to clear the app's own session, then confirm the previous attendance history remains available. Reopen the connection window to sign in again.
6. If a step fails, record the stage and time. Keep the previous app bundle available until the trial passes. Keep all attendance and account details out of reports.

```sh
/usr/bin/log show --last 30m --style compact \
  --predicate 'subsystem == "vn.clockoutguard" AND category == "NativeBase"'
```

The native refresh deadline is 30 seconds end to end, including network retries after two and four seconds. Only the current request may publish its result. A failed or cancelled refresh keeps the prior cache, and unavailable or aged evidence does not produce a verified open shift.


## Background sync and reminder acceptance

| Test | Expected result |
| --- | --- |
| Upgrade with a pending legacy request | The dated cache and history are preserved. The legacy request is invalidated and late bridge writes have no effect on the current app. |
| At 18:00 with missing or stale evidence | Wait for one bounded refresh if the selected provider is reachable. Show a verification prompt when evidence is still unavailable. |
| Verified open punch at 18:00 | Show the checkout reminder. Native can make one follow-up read about five minutes later. |
| Verified checkout or verified empty day | Suppress the reminder and clear any active panel. |
| Still Working at 18:15, default interval | Snooze to 18:45. Reevaluate the active shift then. |
| Notification denied or Focus active | macOS authorization controls the notification. A panel is independent of notification delivery and respects Focus when Focus status is available to the app. |
| Persistent reminder | The panel opens automatically in a panel mode. It can also open via **Show Reminder** in the notification or menu bar. Confirm it stays nonmodal and that Snooze, Dismiss Today, or a verified checkout closes it. Closing the panel itself leaves the app available. |

For the real 18:00 check, keep the current RC running and confirm the configured schedule time zone, end-of-shift reminder and macOS notification permission. Record whether delivery occurred and whether the wording requested verification or reported a verified open shift. Keep the manual result pending until observed.

The reported shutdown attempt on the everyday install did not display a warning. A local SessionEnd entry records `request=unclassified outcome=unavailable`. The entry does not identify the initiating Apple-menu action. For the next controlled manual run on macOS 26.3 (25D125), record the `NSWorkspace` notice alongside the AppKit callback and outcome. The workspace notice is diagnostic. It does not intercept the request. The regular and LSUIElement manual matrix above remains pending.

The signed 0.1.0 (4) preview passed the bundle, menu bar and ordinary AppKit Quit checks on macOS 26.3. The regular shutdown simulation and accessory restart simulation each continued after about 12.6 seconds. No Apple-menu session end was run by automation.

The earlier dual-provider preview passed 31 Swift tests, 57 extension tests, 8 Native Host tests, the Chrome DIV fixture, and the WebKit fixture suite. A fresh WebKit profile reached the production sign-in page and finished a headless request with `authenticationRequired`. The fixture exercised authorized WebKit reads across relaunch. Actual authenticated Base reads, Chrome fully closed on the desktop, notification and panel behavior under Focus, and real sleep/wake still require the production trial.

### Native-only candidate results on macOS 26.3 (25D125)

- The signed 0.1.0 (5) bundle contains the macOS executable and `BaseCalendar-v1.js`. Bundle, accessory menu bar, first-run connection action and stale-cache Refresh availability probes passed. Foreground key-window focus remains an interactive check.
- 31 Swift, 57 extension and 8 legacy host tests passed. The WebKit fixture verified persisted login across processes, an attendance DOM arriving after 6.5 seconds, empty and open punches, later checkout, HTTP 401 and 403, offline, timeout, cancellation, mismatched requests and isolated disconnect.
- Migration preserved Settings and History, invalidated pending legacy refresh fields, and ignored later writes from the bridge. An empty native observation took precedence over the legacy display copy.
- A clean profile reached the public production Base Account login route and an offscreen request ended in `authenticationRequired`. Authenticated production attendance, production relaunch and sleep/wake, and operation with Chrome fully closed on the desktop remain pending.

### Base Account sign-in regression

On the public Base login page, the password button is an `Account.login` control inside the form. The production page loads Google reCAPTCHA. A baseline probe on macOS 26.3 reproduced the old navigation policy rejecting the reCAPTCHA subframe before any credentials were submitted. The new policy allows HTTPS `www.google.com/recaptcha/` frames initiated by Base Account or the approved reCAPTCHA origin. Google reCAPTCHA is not an allowed main-frame or popup destination.

Use `tests/Integration/base_webkit.sh --production-only` to check the public login route and reCAPTCHA response in an empty WebKit profile. The general fixture run exercises an actual loopback POST, redirect to a calendar, a popup using the same profile, rejected credentials, blocked navigation, JavaScript failure, cancellation after submission, and timeouts. It also exercises relaunch with the fixture session, disconnect, expiry, and the distinct WebKit process termination outcome.

For the manual account trial, open the new bundle, choose **Connect Base.vn**, and type credentials directly into Base. The app shows a status strip and **Reload sign-in** when another attempt is needed. Credential entry before submission is user-paced. Navigation and submitted sign-in have a deadline. Attendance verification has its own 30-second deadline. Successful connection means a validated calendar was saved, and only then does the app close the sign-in window.

If sign-in stalls, share the request ID from **Settings → Data → Technical details** and the matching events from this log. Never copy the form, DevTools network payload, redirect URL, or browser storage.

```sh
/usr/bin/log show --last 15m --info --style compact \
  --predicate 'subsystem == "vn.clockoutguard" AND category == "NativeBase"'
```

The diagnostic events contain a generated request ID, fixed route categories, approved hostnames, outcome codes and available HTTP status. Unknown hosts are reported as `unapproved`. A JS error observer emits a fixed event and never forwards the exception text. HTTP status for main-frame navigation is observable. A successful subframe response establishes resource access only. Complete the [production trial](#production-trial) with your own authorized account, relaunch the app and repeat with Chrome fully closed.

The 0.1.0 (6) candidate on macOS 26.3 received an HTTP 2xx response for the public reCAPTCHA subframe. The loopback suite passed form POST, popup, late calendar rendering, account errors, session persistence and cancellation. The Swift, extension and legacy host suites passed 31, 57 and 8 tests respectively. No real credentials were submitted. Authenticated production attendance and a repeat with Chrome fully closed remain unverified.


## Reminder Engine 2.0

In **Settings → Reminders**, check the two upcoming times and the work timezone. An optional early checkout reminder no longer consumes the main checkout slot. A default check-in and checkout are due at **08:30** and **18:00**. The panel can appear after a bounded verification if a fresh Base response is needed. In repeating-panel mode unresolved occurrences use a five-minute cadence anchored to the scheduled slot or snooze deadline. **Still Working** at 18:15 with a 30-minute interval is due at 18:45.

Use **Preview reminder panel** for a labeled UI test without reading Base or changing production attendance. The signed visual probe advances the evaluation clock in an isolated app home and exercises automatic panel presentation and verified dismissal. Test real delivery separately on an unlocked Mac. Check sleep/wake, Focus, full-screen Spaces, notification permission and VoiceOver before relying on those behaviors. The app suppresses automatic panels when authorized Focus status says notifications are silenced. When Focus status is unavailable, the panel remains nonactivating. macOS may still suppress notification delivery or affect window visibility. ClockOut Guard must be running to present its panel.

During the real trial, compare Base evidence privately. Try verified check-in, open checkout, confirmed checkout after Verify, and offline/expired-auth outcomes. Manual acknowledgment stops that reminder for the shift without verifying attendance. Check January rollover with an overnight shift anchored in December. A December unresolved entry remains available in **All time** after rollover, and a later verified checkout changes its History status to resolved.

The signed 0.1.0 (7) build passed the isolated AppKit reminder and menu bar smoke checks on macOS 26.3 (25D125). The injected clock opened the panel at 18:00 and reused it at 18:05. Resigning key focus kept it visible, and closing it preserved the reminder. Light, Dark, and increased-contrast render checks passed. Foreground activation requires an interactive session. Live Base-backed delivery at 18:00 and macOS notification delivery remain unverified.

### Reminder wording and upgrade

Unit tests cover verified missing IN and OUT, stale and unavailable evidence, and in-progress verification. The normal panel uses short action labels. Snooze follows the saved setting. **Skip today** asks for shift-scoped confirmation and keeps manual acknowledgment separate from Base verification.

The dashboard focuses on the current workday and marks cached evidence. Upcoming reminder times are in Settings. Launch or resume between enabled repeat slots should leave the panel hidden until the next slot. The reminder card shows the workday, scheduled reminder time and last verification, with check-in shown when verified for a missing checkout. The production panel is nonmodal and has no window close control. Opening Base hides it without acknowledging attendance.

The preview disables attendance actions. Its only dismissal control is **Close preview**. The signed build 11 smoke on macOS 26.3 checked a simulated 18:02 resume, panel opening at 18:05, the blocked window-close path, and dismissal on simulated verified checkout. It captured one isolated preview. Foreground keyboard traversal, VoiceOver, physical display handoff, authenticated attendance, macOS notification delivery, and real shutdown interception remain unverified.

The main actions use one row at the preferred 720 pt width when all labels fit. On smaller viewports or with larger accessibility text, the layout uses two columns or one column based on the measured labels. The preview keeps **Close preview** in its own row. The visual probe also checks that hiding the panel keeps the next slot, incomplete attendance keeps the active reminder, a five-minute snooze reopens on schedule, and a confirmed skip suppresses only the current reminder without recording attendance.

Preference migration uses the explicit current style when present. An older saved off choice stays notification-only, an older on choice stays persistent, and a missing pair uses the current persistent default. The policy suite covers decoding, saving and rescheduling with a custom snooze interval.

## Onboarding and disk-image validation

The loopback suite covers a fresh profile, an invalid calendar, a validated save, interrupted setup, saved work hours after reopen, and expiry without deleting attendance. The signed AppKit probe can exercise the Welcome window and reopen without contacting Base.vn:

```sh
probe_home="$(mktemp -d)"
build/session-ux "$CLOCKOUT_PROBE_DIR/ClockOut Guard probe lsui.app" "$probe_home" onboarding
```

Run `scripts/package-macos.sh internal universal` to validate both executable slices, the disk image and its checksum with no signing credentials. The local smoke opens a copy from the disk image with a separate bundle identifier and user home.

The internal build 12 image verified both `arm64` and `x86_64` slices. On Intel macOS 26.3, the isolated installation copy opened the Welcome window, reused it on reopen and kept the accessory activation policy. One Welcome screenshot was captured. Apple Silicon execution, actual login launch, a Developer ID upgrade and production Base.vn sign-in remain unverified.

For distribution acceptance, install the notarized image in a disposable macOS account. Test Finder and Spotlight reopen, restart and login launch, and replacement of an earlier installed bundle on both architectures. Confirm notification permissions, the WebKit profile, reminders, settings and History. Check authenticated Base.vn only after the account owner signs in. Keep production acceptance separate from the loopback and internal image results.
