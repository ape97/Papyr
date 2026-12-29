#!/bin/zsh
# Runs one demo scene or the benchmark in an isolated home: scripts/demo-run.sh <scene|bench:mode> <out-dir> [light|dark]
set -uo pipefail
cd "${0:A:h}/.."
B="${PAPYR_BUILD_DIR:-build/dd.noindex}"
app="$B/Build/Products/Release/Papyr.app/Contents/MacOS/Papyr"
home="${PAPYR_DEMO_HOME:-build/media/home}"
mkdir -p "$home" "$2"
rm -rf "$home/Library/Application Support/Papyr"/draft*(N)
envs=(CFFIXED_USER_HOME="${home:A}" PAPYR_PROFILE_DIR="${home:A}/profile" PAPYR_DEMO_OUT="${2:A}" PAPYR_APPEARANCE="${3:-light}")
if [[ "$1" == bench:* ]]; then envs+=(PAPYR_BENCH="${1#bench:}"); else envs+=(PAPYR_DEMO="$1"); fi
env "${envs[@]}" "$app" -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO -AppleLanguages "(en-US)" -AppleLocale en_US >"${2:A}/run-${1//:/-}.log" 2>&1 &
pid=$!
limit=$(( ${PAPYR_DEMO_TIMEOUT:-120} * 2 ))
for (( i = 0; i < limit; i++ )); do kill -0 $pid 2>/dev/null || break; sleep 0.5; done
if kill -0 $pid 2>/dev/null; then kill $pid; print "demo-run: $1 timed out"; exit 1; fi
wait $pid; rc=$?
grep -E "^(demo|bench):" "${2:A}/run-${1//:/-}.log" | tail -40
exit $rc
