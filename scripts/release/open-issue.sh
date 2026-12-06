#!/usr/bin/env bash
# Reports a failed release: opens the issue titled "Release failed", or
# comments on it when one is open already, so repeated failures stay in one
# place.
#
# Usage: open-issue.sh <run-url> <trigger> <failed-jobs>
#
# gh takes the repository from GH_REPO and the token from GH_TOKEN.
# Prints the issue URL. Exit 2 on bad usage.
set -euo pipefail

TITLE="Release failed"

usage() {
  echo "usage: open-issue.sh <run-url> <trigger> <failed-jobs>" >&2
  exit 2
}

body() {
  cat <<BODY
The release workflow failed.

- Run: $1
- Trigger: $2
- Failed jobs: $3

Re-running the failed jobs finishes the release: every publish step skips
what already exists. Close this issue once a release passes.
BODY
}

# The number of the open issue with exactly this title, or nothing.
open_issue() {
  gh issue list --state open --search "\"${TITLE}\" in:title" \
    --json number,title --jq ".[] | select(.title == \"${TITLE}\") | .number" |
    head -n 1
}

main() {
  [ "$#" -eq 3 ] || usage
  local number
  number="$(open_issue)"
  if [ -n "$number" ]; then
    gh issue comment "$number" --body "$(body "$@")"
  else
    gh issue create --title "$TITLE" --body "$(body "$@")"
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
