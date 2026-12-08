#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
source_bundle="${CLOCKOUT_APP_BUNDLE:-$root/build/ClockOut Guard.app}"
test -d "$source_bundle"
probe_directory="${CLOCKOUT_PROBE_DIR:-$root/build/probes}"
mkdir -p "$probe_directory"

for mode in regular lsui; do
    target="$probe_directory/ClockOut Guard probe $mode.app"
    /usr/bin/ditto "$source_bundle" "$target"
    plist="$target/Contents/Info.plist"
    /usr/bin/plutil -replace CFBundleIdentifier -string "vn.clockoutguard.probe.$mode" "$plist"
    /usr/bin/plutil -replace CFBundleDisplayName -string "ClockOut Guard probe $mode" "$plist"
    if [[ "$mode" == regular ]]; then
        /usr/bin/plutil -replace LSUIElement -bool NO "$plist"
    fi
    /usr/bin/codesign --force --sign - "$target"
    /usr/bin/codesign --verify --strict "$target"
    printf '%s\n' "$target"
done
