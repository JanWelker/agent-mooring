#!/bin/bash
# Phase 2, offline. Links ~/.local/bin/claude to the fetched binary, marks
# $HOME and every MOORING_REPOS directory trusted in ~/.claude.json, writes
# ~/.claude/CLAUDE.md from the chart, and links each enabled Claude Code
# plugin into $MOORING_PLUGIN_LINK_DIR, which CLAUDE_CODE_PLUGIN_DIRS names.
# With the mcp module off, it removes the MCP servers that module registered.
set -euo pipefail

: "${HOME:=/home/agent}"
: "${MOORING_ETC_DIR:=/etc/mooring}"
: "${MOORING_PLUGINS_DIR:=/opt/mooring/plugins}"
: "${MOORING_PLUGIN_LINK_DIR:=/run/mooring/plugins}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

# The binary. mooring-fetch links it too; this keeps the link right when the
# fetch ran with another HOME layout. Without it, the rest still applies.
current="$HOME/.local/share/mooring/fetch/claude-code/current"
if [ -x "$current/claude" ]; then
  mkdir -p "$HOME/.local/bin"
  ln -sfn "$current/claude" "$HOME/.local/bin/claude"
else
  log "binary not fetched; ~/.local/bin/claude not linked"
fi

# Trust: Claude Code does not ask on every start in the session's own
# folders, whether they exist yet or not. $HOME is where the session starts
# with several repositories.
mkdir -p "$HOME/.claude"
state="$HOME/.claude.json"
[ -s "$state" ] || echo '{}' >"$state"
dirs=("$HOME")
while IFS=$'\t' read -r _ dir; do
  [ -z "$dir" ] || dirs+=("$dir")
done < <(repo_entries)
# The file goes before --args, which turns every later word into an argument.
if jq '.projects = reduce $ARGS.positional[] as $d
    ((.projects // {}); .[$d].hasTrustDialogAccepted = true)' \
  "$state" --args "${dirs[@]}" </dev/null >"$state.tmp"; then
  mv "$state.tmp" "$state"
else
  rm -f "$state.tmp"
  fail "could not mark the session's folders trusted in $state"
fi

# CLAUDE.md: only when the chart sets one; otherwise the file is left alone.
claude_md="$MOORING_ETC_DIR/claude-code/CLAUDE.md"
if [ -r "$claude_md" ]; then
  if ! cmp -s "$claude_md" "$HOME/.claude/CLAUDE.md"; then
    install -m 0644 "$claude_md" "$HOME/.claude/CLAUDE.md"
    log "wrote ~/.claude/CLAUDE.md"
  fi
fi

# Plugins: one link per enabled plugin module for Claude Code that has a
# plugin directory in the image. Claude Code loads them as <name>@inline.
mkdir -p "$MOORING_PLUGIN_LINK_DIR"
find "$MOORING_PLUGIN_LINK_DIR" -mindepth 1 -maxdepth 1 -type l -delete
plugins=()
for m in $(enabled_modules); do
  [ -f "$MOORING_MODULES_DIR/$m/module.yaml" ] || continue
  [ "$(module_field "$m" kind)" = plugin ] || continue
  [ -f "$MOORING_PLUGINS_DIR/$m/.claude-plugin/plugin.json" ] || continue
  ln -sfn "$MOORING_PLUGINS_DIR/$m" "$MOORING_PLUGIN_LINK_DIR/$m"
  plugins+=("$m")
done
env_set CLAUDE_CODE_PLUGIN_DIRS "$MOORING_PLUGIN_LINK_DIR"
log "plugins: ${plugins[*]:-none}"

# MCP servers, last, so a failure leaves the rest done. With the mcp module
# off, the servers it registered on an earlier start are removed and the
# definitions it set aside come back. While it is on, it does this itself.
if ! module_enabled mcp && [ -e "$HOME/.claude/mooring-mcp-servers.json" ]; then
  "$MOORING_MODULES_DIR/mcp/claude-code.sh"
fi
