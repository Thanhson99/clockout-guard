#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
configuration="${CONFIGURATION:-release}"
swift build -c "$configuration" --product ClockOutGuard "$@"
bin="$(swift build -c "$configuration" --show-bin-path "$@")"
bundle="${CLOCKOUT_APP_BUNDLE:-$root/build/ClockOut Guard.app}"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin/ClockOutGuard" "$bundle/Contents/MacOS/ClockOutGuard"
install -m 644 app/ClockOutGuard/Resources/Info.plist "$bundle/Contents/Info.plist"
install -m 644 app/ClockOutGuard/Resources/StatusMark.pdf "$bundle/Contents/Resources/StatusMark.pdf"
install -m 644 app/ClockOutGuard/Resources/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
"$root/scripts/build-native-calendar.sh" "$bundle/Contents/Resources/BaseCalendar-v1.js"
/usr/bin/codesign --force --sign "${CLOCKOUT_SIGN_IDENTITY:--}" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
