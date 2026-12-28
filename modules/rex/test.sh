#!/bin/bash
# Image test (`test` image, Rex and Claude Code baked in, uid 1000, no
# network): rex runs, mooring-session starts session "main" in Rex and
# --stop ends it, and configure.sh sets up the skill and hook with session
# naming on.
set -euo pipefail

work="$(mktemp -d)"
export HOME="$work/home" MOORING_RUN_DIR="$work/run" XDG_RUNTIME_DIR="$work/xdg"
export MOORING_MODULES="claude-code rex" MOORING_SESSION=test
export PATH="$HOME/.local/bin:$PATH"
trap 'mooring-session --stop >/dev/null 2>&1 || true; rm -rf "$work"' EXIT
mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"
# Holding keeps session.sh from starting Claude in the pane.
touch "$HOME/.mooring-hold"

mooring-fetch >/dev/null
rex version

bash /opt/mooring/modules/rex/configure.sh
rex --autostart=false skill status --json >"$work/status.json"
jq -e '.harnesses[] | select(.id == "claude") | .session_naming == true and all(.items[]; .state == "current")' \
  "$work/status.json" >/dev/null
MOORING_MODULES="opencode rex" bash /opt/mooring/modules/rex/configure.sh
test -s "$HOME/.agents/skills/rex/SKILL.md"

mooring-session
rex --autostart=false session inspect main >/dev/null
mooring-session --stop
if rex --autostart=false session inspect main >/dev/null 2>&1; then
  echo "FAIL  session main survived --stop" >&2
  exit 1
fi
echo "ok    rex session, skill and hook"
