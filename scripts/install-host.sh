#!/bin/bash
set -euo pipefail
umask 077

if [[ $# -ne 1 || ! "$1" =~ ^[a-p]{32}$ ]]; then
    printf 'Usage: %s CHROME_EXTENSION_ID\n' "$0" >&2
    exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
swift build -c release --product clockout-native-host
bin="$(swift build -c release --show-bin-path)"
support="$HOME/Library/Application Support/ClockOut Guard"
manifests="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
install -d -m 700 "$support"
mkdir -p "$manifests"

# Stage each file on the same filesystem as its final destination.
work="$(mktemp -d "$support/.host.XXXXXXXX")"
manifest=""
trap 'rm -rf -- "$work"; if [[ -n "$manifest" ]]; then rm -f -- "$manifest"; fi' EXIT
manifest="$(mktemp "$manifests/.clockout.XXXXXXXX")"
install -m 700 "$bin/clockout-native-host" "$work/clockout-native-host"
printf 'chrome-extension://%s/\n' "$1" > "$work/allowed-origin"
/usr/bin/plutil -create xml1 "$manifest"
/usr/bin/plutil -insert name -string 'vn.clockout_guard.host' "$manifest"
/usr/bin/plutil -insert description -string 'ClockOut Guard local attendance bridge' "$manifest"
/usr/bin/plutil -insert path -string "$support/clockout-native-host" "$manifest"
/usr/bin/plutil -insert type -string stdio "$manifest"
/usr/bin/plutil -insert allowed_origins -json "[\"chrome-extension://$1/\"]" "$manifest"
/usr/bin/plutil -convert json "$manifest"
mv -f -- "$work/clockout-native-host" "$support/clockout-native-host"
mv -f -- "$work/allowed-origin" "$support/allowed-origin"
mv -f -- "$manifest" "$manifests/vn.clockout_guard.host.json"
printf '%s\n' 'ClockOut Guard native host installed.'
