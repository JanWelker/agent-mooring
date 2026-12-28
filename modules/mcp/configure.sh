#!/bin/bash
# Phase 2, offline. Merges the chart's MCP servers
# ($MOORING_ETC_DIR/mcp/servers.json, {"mcpServers": {...}}) into
# the selected harness. OpenCode starts with a freshly composed config, so a
# dropped server or a disabled module leaves nothing behind. For Claude Code,
# claude-code.sh keeps them as user-scope servers in ~/.claude.json.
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
if module_enabled opencode; then
  config="$MOORING_RUN_DIR/opencode.json"
  if ! jq -e --slurpfile servers "$src" -f "$MOORING_MODULES_DIR/mcp/opencode.jq" \
    "$config" >"$config.tmp"; then
    rm -f "$config.tmp"
    fail "could not merge MCP servers into the OpenCode config"
  fi
  mv "$config.tmp" "$config"
  log "MCP servers: $(jq -r '.mcpServers | keys | join(", ")' "$src")"
  exit 0
fi
exec "$MOORING_MODULES_DIR/mcp/claude-code.sh" "$src"
