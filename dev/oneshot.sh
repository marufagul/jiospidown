#!/bin/sh
# Print what jiospidownd --oneshot writes for a replay fixture (no router, no OS access).
#   dev/oneshot.sh tests/fixtures/generic/jio-pppoe > state.json
# Runs inside a test image (cwd = repo root, Lua 5.1); dev/test.sh uses it to hand the generic
# fixtures' output to dev/check-schema.py. Same setup as tests/lib/golden.lua: the fixture's
# data/ and run/ seeds are copied to a temp dir, the clock is frozen, the zone is IST.
set -u
fx=${1:?usage: dev/oneshot.sh <fixture dir>}
root=$(cd "$(dirname "$0")/.." && pwd)
case "$fx" in /*) ;; *) fx="$root/$fx" ;; esac
t=$(mktemp -d)
mkdir -p "$t/base/data" "$t/run"
cp -R "$fx/data/." "$t/base/data/" 2>/dev/null
cp -R "$fx/run/." "$t/run/" 2>/dev/null
cd "$t" && env TZ=IST-5:30 JIOSPIDOWN_REPLAY="$fx" JIOSPIDOWN_BASE="$t/base" JIOSPIDOWN_RUN="$t/run" \
  JIOSPIDOWN_ONESHOT=1 lua "$root/router/jiospidownd.lua"
rc=$?
rm -rf "$t"
exit $rc
