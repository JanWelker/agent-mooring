#!/usr/bin/env bash
# Phase 3. For each MOORING_REPOS entry (`owner/name` or `owner/name@path`,
# one per line), `gh repo clone` into the path (default ~/<name>) when the
# path does not exist. Existing paths are never pulled, reset or replaced.
# Every entry is tried; exit 1 when any clone failed.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

entries="$(repo_entries)"
if [ -z "$entries" ]; then
  log "MOORING_REPOS is empty; nothing to clone"
  exit 0
fi
mooring-token github >/dev/null 2>&1 || fail "no GitHub token; no repository cloned"

failed=()
while IFS=$'\t' read -r repo dir; do
  if [ -e "$dir" ]; then
    log "$repo: $dir exists; left as it is"
    continue
  fi
  mkdir -p "${dir%/*}"
  log "$repo: cloning into $dir"
  if gh repo clone "$repo" "$dir" </dev/null; then
    log "$repo: cloned"
  else
    rm -rf "$dir"
    warn "$repo: clone failed"
    failed+=("$repo")
  fi
done <<<"$entries"
if [ "${#failed[@]}" -gt 0 ]; then
  fail "clone failed: ${failed[*]}"
fi
