#!/bin/bash
# Phase 3. Clones MOORING_SKILLS_REPO at MOORING_SKILLS_REF into
# the directory selected by skills_dir, or, when the clone exists,
# follows a changed ref (only on a clean checkout) and fast-forwards. It
# never resets or merges, and never touches a checkout whose origin is
# another repository. A first clone goes aside first, so a failed one
# does not displace what is there; an existing directory that is not a clone
# is moved to <path>.local-<timestamp>.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

repo="${MOORING_SKILLS_REPO:-}"
ref="${MOORING_SKILLS_REF:-main}"
dir="$(skills_dir)"
if [ -z "$repo" ]; then
  log "MOORING_SKILLS_REPO is empty; nothing to clone"
  exit 0
fi
mooring-token github >/dev/null 2>&1 || fail "no GitHub token; $repo not cloned"

if [ -e "$dir/.git" ]; then
  if [ "$(checkout_state "$dir" "$repo")" = origin ]; then
    warn "$dir is a checkout of $(checkout_origin_name "$dir"), not $repo; it is not updated. Keep it by setting modules.skills.repo to that repository, or move it aside (mv $dir $dir.old) and the next start clones $repo. Local changes in it are kept either way"
    exit 1
  fi
  rc=0
  if [ "$(git -C "$dir" symbolic-ref -q --short HEAD || true)" != "$ref" ]; then
    if [ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]; then
      warn "the skills checkout has local changes; not switching to $ref"
      rc=1
    elif timeout 120 git -C "$dir" fetch -q origin "$ref" &&
      git -C "$dir" checkout -q "$ref"; then
      log "switched to $ref"
    else
      warn "could not switch to $ref; the checkout stays as it is"
      rc=1
    fi
  fi
  # Only follow the configured ref: a pull on another branch would merge
  # something the operator did not ask for.
  if [ "$(git -C "$dir" symbolic-ref -q --short HEAD || true)" != "$ref" ]; then
    warn "the skills checkout is not on $ref; not updated"
    rc=1
  elif timeout 120 git -C "$dir" pull --ff-only -q origin "$ref"; then
    log "$repo fast-forwarded to $(git -C "$dir" rev-parse --short HEAD)"
  else
    warn "$repo did not fast-forward; the checkout stays as it is"
    rc=1
  fi
  link_native_skills "$dir"
  exit "$rc"
fi

mkdir -p "${dir%/*}"
tmp="$dir.clone-$$"
rm -rf "$tmp"
trap 'rm -rf "$tmp"' EXIT
log "cloning $repo ($ref) into $dir"
timeout 300 gh repo clone "$repo" "$tmp" -- --branch "$ref" -q || fail "clone of $repo failed"
# Phase 2 may already have installed harness skills at this path. Keep
# those available on the first boot too, without replacing tracked skills
# or moving anything out of the user's backup.
keep_skill() {
  local name="$1"
  if [ -f "$dir/$name/SKILL.md" ] && [ ! -e "$tmp/$name" ] && [ ! -L "$tmp/$name" ]; then
    cp -a "$dir/$name" "$tmp/"
    mkdir -p "$tmp/.git/info"
    echo "/$name/" >>"$tmp/.git/info/exclude"
  fi
}
if [ "$dir" = "$HOME/.claude/skills" ] && module_enabled claude-code; then
  if module_enabled rex; then keep_skill rex; fi
  if module_enabled openappa; then keep_skill appa-guide; fi
elif [ "$dir" = "$HOME/.agents/skills" ] && module_enabled opencode && module_enabled rex; then
  keep_skill rex
fi
if [ -e "$dir" ] || [ -L "$dir" ]; then
  aside="$dir.local-$(date +%Y%m%d-%H%M%S)"
  log "moving the existing $dir to $aside"
  mv "$dir" "$aside" || fail "could not move $dir aside"
fi
mv "$tmp" "$dir"
link_native_skills "$dir"
log "$repo cloned at $(git -C "$dir" rev-parse --short HEAD)"
