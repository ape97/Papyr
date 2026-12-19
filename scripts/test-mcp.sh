#!/bin/zsh
# End-to-end test of the MCP server: spawns papyr-mcp, drives it over stdio JSON-RPC, prints RESULT: GREEN/RED.
# Uses an already built binary when PAPYR_MCP_BIN is set; build/corpus/*.pdf (if present) adds a real-world pass.
set -uo pipefail
cd "${0:A:h}/.."
bin="${PAPYR_MCP_BIN:-$(scripts/build-mcp.sh)}" || { print "RESULT: RED (build)"; exit 1 }
work=$(mktemp -d -t papyr-mcp-test)
[[ -n "${PAPYR_MCP_KEEP:-}" ]] && print "work dir: $work" || trap 'rm -rf "$work"' EXIT
python3 -I scripts/mcp_driver.py "$bin" "$work" "${PAPYR_CORPUS:-$PWD/build/corpus}"
