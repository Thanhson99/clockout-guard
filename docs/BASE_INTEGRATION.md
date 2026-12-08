# Base.vn integration

## Sign in and refresh

Choose **Connect Base.vn** in the menu bar or **Settings → Data**. The app opens Base’s own login page in a separate WebKit profile. Supply credentials, SSO or MFA directly to Base and its supported identity providers. A validated and saved personal calendar completes the connection. **Refresh** uses an on-demand offscreen WebView in the same profile.

A login redirect or HTTP 401 requires sign-in. HTTP 403 shows that the account cannot access attendance. Session recovery is explicit. **Sign in again** reopens the login window, and **Disconnect** clears the app-owned profile’s website data while preserving local attendance history. The app never opens a sign-in window as an automatic retry.

## Parser and permissions

The app reads the personal calendar at [Base Checkin](https://checkin.base.vn/me). It validates the month and year, consecutive dated cells and the check-in/checkout pairs. A validated empty day supplies an empty array. An open punch can omit checkout. Ambiguous rows and unavailable pages never establish verified data.

SSO policies can reject embedded login, including Google’s `disallowed_useragent`. Some organizations require Microsoft MFA or SAML. No supported browser-to-app return flow for this integration has been verified. Identity restrictions are resolved through your organization and Base, then retested in the app. [Base Account sign-in guidance](https://help.base.vn/support/solutions/articles/63000277601-base-account-c%C3%A1c-l%E1%BB%97i-th%C6%B0%E1%BB%9Dng-g%E1%BA%B7p-khi-%C4%91%C4%83ng-nh%E1%BA%ADp)

See the [production trial](TESTING.md#production-trial) for authenticated relaunch, an offscreen refresh with Chrome fully closed, and reminder verification.
