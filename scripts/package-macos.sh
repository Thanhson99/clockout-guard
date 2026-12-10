#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
mode="${1:-release}"
architecture="${2:-universal}"
output="${CLOCKOUT_DIST_DIR:-$root/build/distribution}"
fail() { printf '%s\n' "$1" >&2; exit 1; }

case "$mode" in release|internal) ;; *) fail "Usage: $0 [release|internal] [universal|arm64|x86_64]" ;; esac
case "$architecture" in
    universal) slices=(arm64 x86_64) ;;
    arm64|x86_64) slices=("$architecture") ;;
    *) fail 'Unsupported architecture' ;;
esac

if [[ "$mode" == release ]]; then
    [[ -n "${CLOCKOUT_SIGN_IDENTITY:-}" && -n "${CLOCKOUT_NOTARY_PROFILE:-}" ]] ||
        fail 'Release gate: Developer ID Application identity and a notarytool profile are required.'
    signing_args=(--timestamp)
    notary_args=(--keychain-profile "$CLOCKOUT_NOTARY_PROFILE")
    identity_args=(find-identity -v -p codesigning)
    if [[ -n "${CLOCKOUT_SIGN_KEYCHAIN:-}" ]]; then
        signing_args+=(--keychain "$CLOCKOUT_SIGN_KEYCHAIN")
        notary_args+=(--keychain "$CLOCKOUT_SIGN_KEYCHAIN")
        identity_args+=("$CLOCKOUT_SIGN_KEYCHAIN")
    fi
    security "${identity_args[@]}" |
        awk -v identity="$CLOCKOUT_SIGN_IDENTITY" 'index($0, "Developer ID Application:") && index($0, identity) {found=1} END {exit !found}' ||
        fail 'Release gate: no matching valid Developer ID Application identity.'
    xcrun --find notarytool >/dev/null && xcrun --find stapler >/dev/null ||
        fail 'Release gate: install the Apple notarization tools.'
fi

work="$(mktemp -d)"
mount="$work/mount"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then hdiutil detach "$mount" >/dev/null; fi
    rm -rf "$work"
}
trap cleanup EXIT
stage="$work/stage"
app="$stage/ClockOut Guard.app"
mkdir -p "$stage" "$mount" "$output"

plist="$root/app/ClockOutGuard/Resources/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")"
variant=macOS
[[ "$architecture" == universal ]] || variant="$variant-$architecture"
[[ "$mode" == release ]] || variant="$variant-internal"
name="ClockOutGuard-$version-$variant.dmg"
[[ ! -e "$output/$name" && ! -e "$output/$name.sha256" ]] || fail 'Distribution already exists at the output path.'

# Compile each slice separately so the artifact does not depend on the builder CPU.
binaries=()
for slice in "${slices[@]}"; do
    slice_app="$work/$slice/ClockOut Guard.app"
    CLOCKOUT_APP_BUNDLE="$slice_app" CLOCKOUT_SIGN_IDENTITY=- CONFIGURATION=release \
        "$root/scripts/build-app.sh" --triple "$slice-apple-macosx14.0"
    binary="$slice_app/Contents/MacOS/ClockOutGuard"
    lipo "$binary" -verify_arch "$slice"
    binaries+=("$binary")
done
ditto "$work/${slices[0]}/ClockOut Guard.app" "$app"
if [[ "${#binaries[@]}" -gt 1 ]]; then
    lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/ClockOutGuard"
fi
lipo "$app/Contents/MacOS/ClockOutGuard" -verify_arch "${slices[@]}"
if [[ "$mode" == internal ]]; then
    codesign --force --sign - "$app"
else
    codesign --force --options runtime --sign "$CLOCKOUT_SIGN_IDENTITY" "${signing_args[@]}" "$app"
fi

verify_app() {
    local bundle="$1"
    codesign --verify --deep --strict "$bundle"
    lipo "$bundle/Contents/MacOS/ClockOutGuard" -verify_arch "${slices[@]}"
    test -s "$bundle/Contents/Resources/BaseCalendar-v1.js"
    test -s "$bundle/Contents/Resources/AppIcon.icns"
    test -s "$bundle/Contents/Resources/StatusMark.pdf"
    test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$bundle/Contents/Info.plist")" = vn.clockoutguard.app
    test "$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$bundle/Contents/Info.plist")" = 14.0
}

notarize() {
    xcrun notarytool submit "$1" "${notary_args[@]}" \
        --wait --output-format json > "$work/notary-result.json"
    local status
    status="$(plutil -extract status raw -o - "$work/notary-result.json")"
    [[ "$status" == Accepted ]] || fail "Release gate: Apple notarization status is $status."
}

verify_app "$app"
if [[ "$mode" == release ]]; then
    ditto -c -k --keepParent "$app" "$work/notarization.zip"
    notarize "$work/notarization.zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute "$app"
fi

ln -s /Applications "$stage/Applications"
image="$work/$name"
# Use a compressed image and verify the published bytes after stapling.
hdiutil create -quiet -fs HFS+ -format UDZO -volname "ClockOut Guard" -srcfolder "$stage" "$image"
if [[ "$mode" == release ]]; then
    codesign --sign "$CLOCKOUT_SIGN_IDENTITY" "${signing_args[@]}" "$image"
    notarize "$image"
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
    codesign --verify --strict "$image"
    spctl --assess --type open --context context:primary-signature "$image"
fi
hdiutil verify -quiet "$image"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$image"
mounted=true
verify_app "$mount/ClockOut Guard.app"
test "$(readlink "$mount/Applications")" = /Applications
hdiutil detach "$mount" >/dev/null
mounted=false

mv "$image" "$output/$name"
(cd "$output" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
if [[ "$mode" == internal ]]; then printf '%s\n' 'Internal ad hoc build. Not notarized or for public distribution.'; fi
printf '%s\n' "$output/$name"
