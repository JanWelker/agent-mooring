#!/bin/bash
# Phase 3. For each MOORING_REPOS entry (`owner/name` or `owner/name@path`,
# one per line), `gh repo clone` into the path (default ~/<name>) when the
# path does not exist. Existing paths are never pulled, reset or replaced,
# but one that is not a checkout of the entry's repository is reported and
# fails the step. Entries that share a destination are refused before
# anything is cloned. Every entry is tried; exit 1 when any failed.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

entries="$(repo_entries)"
if [ -z "$entries" ]; then
  log "MOORING_REPOS is empty; nothing to clone"
  exit 0
fi
conflicts="$(repo_conflicts)"
if [ -n "$conflicts" ]; then
  while IFS=$'\t' read -r repo dir first; do
    warn "$repo: the directory $dir is already the destination of $first; give one of them its own path (owner/name@path)"
  done <<<"$conflicts"
  fail "duplicate repository destinations; no repository cloned"
fi
mooring-token github >/dev/null 2>&1 || fail "no GitHub token; no repository cloned"

failed=()
blocked=()
while IFS=$'\t' read -r repo dir; do
  if [ -e "$dir" ] || [ -L "$dir" ]; then
    case "$(checkout_state "$dir" "$repo")" in
      ok | ref)
        log "$repo: $dir exists; left as it is"
        ;;
      origin)
        warn "$repo: $dir is a checkout of $(checkout_origin_name "$dir"), not $repo; left as it is. Move it away or give the entry another path (owner/name@path)"
        blocked+=("$repo")
        ;;
      *)
        warn "$repo: $dir exists but is not a git checkout; left as it is. Move it away or give the entry another path (owner/name@path)"
        blocked+=("$repo")
        ;;
    esac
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
msg=""
if [ "${#failed[@]}" -gt 0 ]; then msg="clone failed: ${failed[*]}"; fi
if [ "${#blocked[@]}" -gt 0 ]; then msg="${msg:+$msg; }not the configured repository: ${blocked[*]}"; fi
[ -z "$msg" ] || fail "$msg"
