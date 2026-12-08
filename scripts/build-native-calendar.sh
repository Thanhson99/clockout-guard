#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [[ ! -x extension/node_modules/.bin/esbuild ]]; then
    printf '%s\n' 'Run npm ci in extension/ to install the shared calendar parser build tools.' >&2
    exit 1
fi
extension/node_modules/.bin/esbuild extension/src/native-calendar.ts --bundle --format=iife \
    --global-name=ClockOutCalendar --target=safari17 --outfile="$1"
