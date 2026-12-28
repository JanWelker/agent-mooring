#!/bin/bash
# Image test (uid 1000, no network): a server from the chart is merged, a
# hand-added one is kept, a dropped one is removed, invalid input leaves
# ~/.claude.json unchanged, and with the module off the chart's servers go.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_ETC_DIR="$work/etc" MOORING_RUN_DIR="$work/run"
mkdir -p "$HOME" "$MOORING_ETC_DIR/mcp"
script=/opt/mooring/modules/mcp/configure.sh

echo '{"mcpServers": {"own": {"command": "x"}}}' >"$HOME/.claude.json"
echo '{"mcpServers": {"a": {"command": "a"}, "b": {"command": "b"}}}' >"$MOORING_ETC_DIR/mcp/servers.json"
bash "$script"
jq -e '.mcpServers | keys == ["a", "b", "own"]' "$HOME/.claude.json" >/dev/null

echo '{"mcpServers": {"b": {"command": "b2"}}}' >"$MOORING_ETC_DIR/mcp/servers.json"
bash "$script"
jq -e '.mcpServers | keys == ["b", "own"] and .b.command == "b2"' "$HOME/.claude.json" >/dev/null

cp "$HOME/.claude.json" "$work/before"
echo 'not json' >"$MOORING_ETC_DIR/mcp/servers.json"
if bash "$script"; then
  echo "FAIL  invalid input was accepted" >&2
  exit 1
fi
cmp "$work/before" "$HOME/.claude.json"

bash /opt/mooring/modules/mcp/claude-code.sh
jq -e '.mcpServers | keys == ["own"]' "$HOME/.claude.json" >/dev/null
test ! -e "$HOME/.claude/mooring-mcp-servers.json"
echo "ok    MCP merge"
