# Security

## Data and permissions

ClockOut Guard reads the visible personal Base calendar. The legacy Chrome extension requests one Base origin and the permissions needed for injection, storage, timers and Native Messaging. The host accepts only the registered extension origin and validates message framing and attendance fields. The app uses macOS notification and Login Items APIs only for the corresponding features.

Attendance stays in the local macOS account. The app’s dedicated WebKit profile owns its session and website data. The app does not extract credentials, cookies or session tokens. Base’s official checkout remains a user action. See [Privacy](docs/PRIVACY.md) for storage and deletion.

## Reporting a vulnerability

Contact the repository owner privately. If GitHub offers **Report a vulnerability** in the repository’s Security tab, use it. Otherwise request a private channel without describing the vulnerability in a public issue. Include the affected revision, component and a minimal reproduction with invented data. Share stage names, error codes and generated request IDs only when needed.

## Before publishing

Review tracked, staged and ignored files, and scan every outgoing commit. Build artifacts, session files, personal screenshots, attendance or account data, environment secrets, certificates and private keys belong outside Git. A fixture must contain invented dates and punch times even if it contains no employee identifier. Removing a file at the branch tip does not remove its earlier Git objects. Stop publication if an outgoing commit contains sensitive data and coordinate remediation with the owner.
