#!/usr/bin/env bash
# Phase 3. Sets git's user.name and user.email from `gh api user` (the
# noreply address) when user.email is not set yet.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

if [ -n "$(git config --global user.email || true)" ]; then
  log "git identity already set"
  exit 0
fi
mooring-token github >/dev/null 2>&1 || fail "no token for github; git identity left unset"
user="$(gh api user --jq '[.login, (.id|tostring), (.name // .login)] | @tsv')" ||
  fail "could not read the GitHub user; git identity left unset"
IFS=$'\t' read -r login id name <<<"$user"
[ -n "$login" ] && [ -n "$id" ] || fail "unexpected answer from gh api user"
git config --global user.name "${name:-$login}"
git config --global user.email "${id}+${login}@users.noreply.github.com"
log "git identity set to ${name:-$login} <${id}+${login}@users.noreply.github.com>"
