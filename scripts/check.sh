#!/bin/zsh
# Gate: warning-free builds (app + papyr-mcp) + headless self-test of the core logic + MCP end-to-end test. Prints RESULT: GREEN/RED.
set -uo pipefail
cd "${0:A:h}/.."
trap '"$PWD"/scripts/unregister-build.sh' EXIT   # keep build copies out of Launchpad
B="${PAPYR_BUILD_DIR:-build/dd.noindex}"   # helpers use their own build dir so parallel runs do not collide
xcodegen generate >/dev/null || { print "RESULT: RED (xcodegen)"; exit 1 }
log=$(mktemp)
xcodebuild -project Papyr.xcodeproj -scheme Papyr -configuration Release -derivedDataPath "$B" build >"$log" 2>&1
if ! grep -q "BUILD SUCCEEDED" "$log"; then grep -E "error:" "$log" | head; print "RESULT: RED (build)"; exit 1; fi
warn=$(grep -c "\.swift:.*warning:" "$log" || true)
(( warn > 0 )) && { grep "\.swift:.*warning:" "$log" | sort -u | head; print "RESULT: RED ($warn warnings)"; exit 1 }
# MCP server target: same warning gate
xcodebuild -project Papyr.xcodeproj -scheme papyr-mcp -configuration Release -derivedDataPath "$B" build >"$log" 2>&1
if ! grep -q "BUILD SUCCEEDED" "$log"; then grep -E "error:" "$log" | head; print "RESULT: RED (papyr-mcp build)"; exit 1; fi
warn=$(grep -c "\.swift:.*warning:" "$log" || true)
(( warn > 0 )) && { grep "\.swift:.*warning:" "$log" | sort -u | head; print "RESULT: RED ($warn papyr-mcp warnings)"; exit 1 }
out=$(mktemp)
rm -rf ~/Library/Saved\ Application\ State/io.github.ape97.papyr.savedState
PAPYR_SELFTEST=1 "$B"/Build/Products/Release/Papyr.app/Contents/MacOS/Papyr -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO >"$out" 2>&1 &
pid=$!
for _ in {1..240}; do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill -0 $pid 2>/dev/null && { kill $pid; print "RESULT: RED (self-test timed out)"; exit 1 }
grep -E "^(ok|FAIL)" "$out" | grep FAIL
grep -q "RESULT: GREEN" "$out" || { tail -1 "$out"; exit 1 }
# MCP end-to-end test against the binary built above
mcp=$(mktemp)
PAPYR_MCP_BIN="${B:A}/Build/Products/Release/papyr-mcp" scripts/test-mcp.sh >"$mcp" 2>&1
grep -E "^FAIL|^corpus" "$mcp"
grep -q "RESULT: GREEN" "$mcp" || { print "RESULT: RED (MCP test)"; exit 1 }
tail -1 "$out"
