#!/bin/bash
set -euo pipefail

support="$HOME/Library/Application Support/ClockOut Guard"
manifests="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
rm -f -- "$manifests/vn.clockout_guard.host.json" "$support/clockout-native-host" "$support/allowed-origin"
printf '%s\n' 'Native host removed. Local attendance can be erased from Settings.'
