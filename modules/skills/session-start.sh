#!/usr/bin/env bash
# Run by mooring-session-start when a Claude Code session starts: a quiet
# fast-forward of the skills clone, at most 10 s. Never fails.
set -uo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}" || exit 0

dir="$(expand_home "${MOORING_SKILLS_PATH:-~/.claude/skills}")"
if [ -e "$dir/.git" ]; then
  timeout -k 1 10 git -C "$dir" pull --ff-only -q >/dev/null 2>&1 || true
fi
exit 0
