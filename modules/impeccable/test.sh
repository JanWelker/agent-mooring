#!/bin/bash
# Both launchers must resolve the verified engine with the network off.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work" IMPECCABLE_OFFLINE=1
plugin="${MOORING_PLUGINS_DIR:-/opt/mooring/plugins}/impeccable"
for skills in skills opencode-skills; do
  scripts="$plugin/$skills/impeccable/scripts"
  test -s "$scripts/../SKILL.md"
  test "$("$scripts/impeccable" engine-probe)" = "impeccable-engine $(cat "$scripts/VERSION")"
done
echo "ok    Impeccable engine for Claude Code and OpenCode"
