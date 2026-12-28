#!/bin/bash
# Phase 2, offline. Install the skill for the selected harness. Rex writes
# ~/.agents/skills/rex for OpenCode, ~/.claude/skills/rex and a hook for Claude.
# The first setup in this HOME turns session naming on; later runs keep the
# installed choice, so a user who turned it off keeps it off. With skills
# enabled, /rex/ goes into the skills clone's .git/info/exclude.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"
# rex, verified by mooring-fetch, is linked into ~/.local/bin.
user_bin_path

if module_enabled claude-code; then
  agent=claude
elif module_enabled opencode; then
  agent=opencode
else
  log "no harness enabled; no Rex skill set up"
  exit 0
fi
if ! rex version >/dev/null 2>&1; then
  log "rex is not fetched or does not run; no Rex skill set up"
  exit 0
fi

skill_state="$(rex --autostart=false skill status --json 2>/dev/null |
  jq -r --arg agent "$agent" '.harnesses[] | select(.id == $agent) | .items[] | select(.kind == "skill") | .state' 2>/dev/null || true)"
args=(--autostart=false skill setup --agent "$agent")
if [ "$skill_state" = missing ]; then
  args+=(--session-naming)
fi
out="$(rex "${args[@]}" 2>&1)" || {
  printf '%s\n' "$out" >&2
  fail "rex skill setup failed"
}
log "Rex skill set up for $agent${skill_state:+ (skill was $skill_state)}"

if module_enabled skills; then
  skills="$(skills_dir)"
  exclude="$skills/.git/info/exclude"
  if [ -d "$skills/.git" ] && [ -d "$skills/rex" ] && ! grep -qxF /rex/ "$exclude" 2>/dev/null; then
    mkdir -p "${exclude%/*}"
    echo /rex/ >>"$exclude"
  fi
fi
