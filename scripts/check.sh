#!/bin/zsh
# Gate: warning-free build + headless self-test of the core logic. Prints RESULT: GREEN/RED.
set -uo pipefail
cd "${0:A:h}/.."
B="${PAPYR_BUILD_DIR:-build}"   # helpers use their own build dir so parallel runs do not collide
xcodegen generate >/dev/null || { print "RESULT: RED (xcodegen)"; exit 1 }
log=$(mktemp)
xcodebuild -project Papyr.xcodeproj -scheme Papyr -configuration Release -derivedDataPath "$B" build >"$log" 2>&1
if ! grep -q "BUILD SUCCEEDED" "$log"; then grep -E "error:" "$log" | head; print "RESULT: RED (build)"; exit 1; fi
warn=$(grep -c "\.swift:.*warning:" "$log" || true)
(( warn > 0 )) && { grep "\.swift:.*warning:" "$log" | sort -u | head; print "RESULT: RED ($warn warnings)"; exit 1 }
out=$(mktemp)
rm -rf ~/Library/Saved\ Application\ State/io.github.ape97.papyr.savedState
PAPYR_SELFTEST=1 "$B"/Build/Products/Release/Papyr.app/Contents/MacOS/Papyr -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO >"$out" 2>&1 &
pid=$!
for _ in {1..90}; do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill -0 $pid 2>/dev/null && { kill $pid; print "RESULT: RED (self-test timed out)"; exit 1 }
grep -E "^(ok|FAIL)" "$out" | grep FAIL
tail -1 "$out"
grep -q "RESULT: GREEN" "$out"
