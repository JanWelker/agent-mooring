#!/bin/bash
# Phase 2, offline. Claude Code's side of the chart's MCP servers:
#
#   claude-code.sh <servers.json>   the chart's servers are user-scope servers
#                                   in ~/.claude.json
#   claude-code.sh                  releases them (mcp is off): run by
#                                   claude-code/configure.sh
#
# ~/.claude/mooring-mcp-servers.json records the names the chart set and the
# definitions it set aside (claude-code.jq), so a dropped server is removed
# and a definition that held the name before comes back. Servers added by
# hand under other names are never touched. The record is written before
# ~/.claude.json, both 0600; on a jq failure neither changes.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

state="$HOME/.claude.json"
record="$HOME/.claude/mooring-mcp-servers.json"
servers=(--argjson servers '[{}]')
[ $# -eq 0 ] || servers=(--slurpfile servers "$1")

umask 077
mkdir -p "$HOME/.claude"
[ -s "$state" ] || echo '{}' >"$state"
prev=(--argjson prev '[[]]')
[ ! -s "$record" ] || prev=(--slurpfile prev "$record")
work="$(mktemp -d "$HOME/.claude/.mooring-mcp.XXXXXX")"
trap 'rm -rf "$work"' EXIT
out="$work/result"
if ! jq "${servers[@]}" "${prev[@]}" -f "$MOORING_MODULES_DIR/mcp/claude-code.jq" \
  "$state" >"$out" ||
  ! jq .record "$out" >"$work/record" || ! jq .state "$out" >"$work/state"; then
  fail "could not reconcile the chart's MCP servers; ~/.claude.json left unchanged"
fi
mv "$work/record" "$record"
mv "$work/state" "$state"
while IFS= read -r name; do
  log "MCP server $name: the chart's definition is used; the one in ~/.claude.json is kept aside and comes back when the chart drops it"
done < <(jq -r '.shadowed[]' "$out")
if [ $# -eq 0 ]; then
  rm -f "$record"
  log "MCP servers of the chart released"
else
  log "MCP servers: $(jq -r '.record.managed | join(", ") | if . == "" then "none" else . end' "$out")"
fi
