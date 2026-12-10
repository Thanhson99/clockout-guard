#!/bin/bash
set -euo pipefail

scratch="$(mktemp -d)"
profile="$(uuidgen)"
app="$scratch/ClockOut WebKit Test.app"
binary="$app/Contents/MacOS/ClockOutGuard"
server=''
cleanup() {
    if [[ -n "$server" ]]; then
        kill "$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    if [[ -x "$binary" ]]; then "$binary" disconnect "$profile" || true; fi
    rm -rf "$scratch"
}
trap cleanup EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp app/ClockOutGuard/Resources/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string "vn.clockoutguard.probe.webkit.$profile" "$app/Contents/Info.plist"
scripts/build-native-calendar.sh "$app/Contents/Resources/BaseCalendar-v1.js"
swiftc -target "$(uname -m)-apple-macosx14.0" -emit-module -emit-library -static -module-name GuardCore \
    -emit-module-path "$scratch/GuardCore.swiftmodule" -o "$scratch/libGuardCore.a" \
    app/ClockOutGuard/Core/*.swift app/ClockOutGuard/Infrastructure/*.swift
swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -I "$scratch" -L "$scratch" -lGuardCore \
    app/ClockOutGuard/Application/AttendanceSyncCoordinator.swift app/ClockOutGuard/Application/BaseWebViewProvider.swift \
    app/ClockOutGuard/Application/Model.swift \
    tests/Integration/base_webkit.swift -o "$binary"
codesign --force --sign - "$app"
python3 tests/Integration/base_webkit_server.py "$scratch/port" &
server=$!
for _ in {1..50}; do
    [[ ! -s "$scratch/port" ]] || break
    sleep 0.1
done
origin="http://127.0.0.1:$(cat "$scratch/port")"
if [[ "${1:-}" == "--production-only" ]]; then
    "$binary" production "$profile"
    exit
fi
"$binary" migration "$profile"
"$binary" correlation "$profile"
for mode in auth-wrong auth-hang auth-script auth-blocked auth-cancel auth-popup login me out empty loading invalid auth forbidden offline http-error slow cancel process; do
    "$binary" "$mode" "$profile" "$origin"
done
"$binary" onboarding "$profile" "$origin"
"$binary" disconnect "$profile"
"$binary" auth "$profile" "$origin"
if [[ "${1:-}" == "--production-login-page" ]]; then "$binary" production "$profile"; fi
