#!/usr/bin/env bash
# Image test (`test` image, uid 1000, no network): Claude Code lists the
# plugin from the image as egm@inline.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run"
mkdir -p "$HOME"
test -f /opt/mooring/plugins/egm/.claude-plugin/plugin.json
MOORING_MODULES=claude-code mooring-fetch >/dev/null
"$HOME/.local/bin/claude" --plugin-dir /opt/mooring/plugins/egm plugin list --json |
  jq -e 'any(.[]; .id == "egm@inline")' >/dev/null
echo "ok    egm@inline listed"
