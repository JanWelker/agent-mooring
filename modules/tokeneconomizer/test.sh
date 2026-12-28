#!/bin/bash
# The built plugin must work without installing packages on the home volume.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work" PYTHONDONTWRITEBYTECODE=1
plugin="${MOORING_PLUGINS_DIR:-/opt/mooring/plugins}/tokeneconomizer"
cd "$work"
test -s "$plugin/hooks/hooks.json"
test -s "$plugin/opencode/index.ts"
for host in claude opencode; do
  "$plugin/scripts/te" --host "$host" status | grep -F "($host)"
done
echo "ok    TokenEconomizer status for Claude Code and OpenCode"
