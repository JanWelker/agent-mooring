#!/bin/bash
# Run by mooring-session-start when a harness session starts: a quiet
# fast-forward of the skills clone, at most 10 s. Only a checkout of the
# configured repository on the configured ref is touched. Never fails.
set -uo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}" || exit 0

dir="$(skills_dir)"
ref="${MOORING_SKILLS_REF:-main}"
if [ -n "${MOORING_SKILLS_REPO:-}" ] && [ "$(checkout_state "$dir" "$MOORING_SKILLS_REPO" "$ref")" = ok ]; then
  timeout -k 1 10 git -C "$dir" pull --ff-only -q origin "$ref" >/dev/null 2>&1 || true
  link_native_skills "$dir" >/dev/null 2>&1 || true
fi
exit 0
