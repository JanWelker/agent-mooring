#!/usr/bin/env bash
# Phase 2, offline. With a GitHub token mounted: git's credential helper for
# github.com and gist.github.com is the gh wrapper (what `gh auth setup-git`
# writes, but through /usr/local/bin/gh, which reads the token per call).
# Rewritten on every start; removed when there is no token.
set -euo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

has_token=false
mooring-token github >/dev/null 2>&1 && has_token=true
for host in https://github.com https://gist.github.com; do
  git config --global --unset-all "credential.$host.helper" || true
  if [ "$has_token" = true ]; then
    git config --global --add "credential.$host.helper" ""
    git config --global --add "credential.$host.helper" "!/usr/local/bin/gh auth git-credential"
  fi
done
if [ "$has_token" = true ]; then
  log "git uses the GitHub token for github.com"
else
  fail "no token for github; git credential helper removed"
fi
