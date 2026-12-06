#!/usr/bin/env bash
# Phase 2, offline. Merges the chart's MCP servers
# ($MOORING_ETC_DIR/mcp/servers.json, {"mcpServers": {...}}) into
# ~/.claude.json as user-scope servers, before Claude Code starts. The names
# the chart set last time are kept in ~/.claude/mooring-mcp-servers.json, so
# a server dropped from the chart is removed; servers added by hand stay.
# On a jq failure ~/.claude.json is left unchanged.
set -euo pipefail

: "${HOME:=/home/agent}"
: "${MOORING_ETC_DIR:=/etc/mooring}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

src="$MOORING_ETC_DIR/mcp/servers.json"
if [ ! -r "$src" ]; then
  log "no $src; nothing to merge"
  exit 0
fi
state="$HOME/.claude.json"
managed="$HOME/.claude/mooring-mcp-servers.json"
mkdir -p "$HOME/.claude"
[ -s "$state" ] || echo '{}' >"$state"
[ -s "$managed" ] || echo '[]' >"$managed"
if jq --slurpfile m "$src" --slurpfile prev "$managed" '
    ($m[0].mcpServers // {}) as $new
    | .mcpServers = (((.mcpServers // {})
        | with_entries(select(.key as $k | ($prev[0] | index($k)) == null)))
      + $new)' "$state" >"$state.tmp" &&
  jq '.mcpServers // {} | keys' "$src" >"$managed.tmp"; then
  mv "$state.tmp" "$state"
  mv "$managed.tmp" "$managed"
  log "MCP servers: $(jq -r 'join(", ") | if . == "" then "none" else . end' "$managed")"
else
  rm -f "$state.tmp" "$managed.tmp"
  fail "could not merge MCP servers from $src; ~/.claude.json left unchanged"
fi
