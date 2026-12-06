#!/usr/bin/env bash
# Decides whether the release workflow releases, and which version.
#
# Usage: next-version.sh push|schedule
#
# Prints lines for $GITHUB_OUTPUT:
#   version=<semver> or version=skip
#   last=<latest semver tag>, empty when there is none
#
# push:     skip unless a commit since the latest semver tag changed a
#           shipped path; otherwise the version from `git-cliff
#           --bumped-version` (at least the next patch).
# schedule: the next patch of the latest semver tag; skip without one, as
#           there is no release to rebuild.
# With no semver tag, push prints 1.0.0.
#
# Runs in a full clone with tags (`fetch-depth: 0`). Exit 2 on bad usage.
set -euo pipefail

INITIAL_VERSION=1.0.0
SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+$'

usage() {
  echo "usage: next-version.sh push|schedule" >&2
  exit 2
}

# The highest plain semver tag, or nothing.
latest_tag() {
  git tag --list --sort=-v:refname | grep -E "$SEMVER_RE" | head -n 1 || true
}

# Whether a path ends up in the image or the chart. Documentation, module
# tests and chart tests do not.
is_shipped() {
  case "$1" in
    *.md | test.sh | */test.sh | chart/agent-mooring/tests/*) return 1 ;;
  esac
  case "$1" in
    Dockerfile | .dockerignore | go.mod | go.sum | LICENSE | NOTICE) return 0 ;;
    cmd/* | rootfs/* | modules/* | tools/* | chart/agent-mooring/*) return 0 ;;
  esac
  return 1
}

# Whether any commit in <tag>..HEAD touched a shipped path. Each commit is
# looked at, so a change that a later commit reverts still counts.
shipped_changed() {
  local path
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    if is_shipped "$path"; then
      return 0
    fi
  done < <(git log --format= --name-only --no-renames "$1..HEAD")
  return 1
}

next_patch() {
  local major minor patch
  IFS=. read -r major minor patch <<<"$1"
  echo "${major}.${minor}.$((patch + 1))"
}

# git-cliff's version from the conventional commits, never below the next
# patch: commits that git-cliff ignores (not conventional) still ship.
bumped_version() {
  local last="$1" bumped
  bumped="$(git-cliff --bumped-version 2>/dev/null)"
  bumped="${bumped#v}"
  if [[ ! "$bumped" =~ $SEMVER_RE ]] || [ "$bumped" = "$last" ]; then
    next_patch "$last"
    return
  fi
  echo "$bumped"
}

next_version() {
  local mode="$1" last
  last="$(latest_tag)"
  case "$mode" in
    push)
      if [ -z "$last" ]; then
        echo "$INITIAL_VERSION"
      elif shipped_changed "$last"; then
        bumped_version "$last"
      else
        echo skip
      fi
      ;;
    schedule)
      if [ -z "$last" ]; then
        echo skip
      else
        next_patch "$last"
      fi
      ;;
    *) usage ;;
  esac
}

main() {
  [ "$#" -eq 1 ] || usage
  case "$1" in
    push | schedule) ;;
    *) usage ;;
  esac
  local version
  version="$(next_version "$1")"
  echo "version=${version}"
  echo "last=$(latest_tag)"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
