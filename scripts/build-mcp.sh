#!/bin/zsh
# Builds the papyr-mcp command-line tool (Release) and prints the absolute path of the binary.
set -uo pipefail
cd "${0:A:h}/.."
B="${PAPYR_BUILD_DIR:-build/dd.noindex}"
xcodegen generate >/dev/null || { print -u2 "xcodegen failed"; exit 1 }
log="$B/papyr-mcp-build.log"
mkdir -p "$B"
xcodebuild -project Papyr.xcodeproj -scheme papyr-mcp -configuration Release -derivedDataPath "$B" build >"$log" 2>&1
grep -q "BUILD SUCCEEDED" "$log" || { grep -E "error:" "$log" | head >&2; print -u2 "build failed (log: $log)"; exit 1 }
print "${B:A}/Build/Products/Release/papyr-mcp"
