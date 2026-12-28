#!/usr/bin/env bash
# Decides whether a release workflow run is a dry run: it builds, tests and
# scans, but pushes nothing to a registry, publishes nothing and opens no
# "Release failed" issue.
#
# Usage: dry-run.sh
#
# Prints `dry-run=true` or `dry-run=false` for $GITHUB_OUTPUT. A run
# publishes (false) only on refs/heads/main, for a push, the schedule, or a
# workflow_dispatch whose dry-run input is exactly `false`. Everything else,
# an unknown event or an empty or unexpected input included, is a dry run.
#
# Environment (set by GitHub Actions, except the last):
#   GITHUB_REF         the ref the run is for
#   GITHUB_EVENT_NAME  push, schedule or workflow_dispatch
#   DRY_RUN_INPUT      the workflow_dispatch input `dry-run` (true or false)
#
# Exit 2 on bad usage.
set -euo pipefail

decide() {
  [ "${GITHUB_REF:-}" = refs/heads/main ] || return 0
  case "${GITHUB_EVENT_NAME:-}" in
    push | schedule) return 1 ;;
    workflow_dispatch) [ "${DRY_RUN_INPUT:-}" != false ] ;;
    *) return 0 ;;
  esac
}

main() {
  if [ "$#" -ne 0 ]; then
    echo "usage: dry-run.sh" >&2
    exit 2
  fi
  if decide; then
    echo "dry-run=true"
  else
    echo "dry-run=false"
  fi
}

main "$@"
