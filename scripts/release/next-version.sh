#!/usr/bin/env bash
# Decides whether the release workflow releases, and which version.
#
# Usage: next-version.sh push|schedule
#
# Prints lines for $GITHUB_OUTPUT:
#   version=<semver> or version=skip
#   last=<latest verified release tag>, empty when there is none
#
# push:     skip unless a commit since the latest semver tag changed a
#           shipped path; otherwise the version from `git-cliff
#           --bumped-version` (at least the next patch).
# schedule: the next patch of the latest semver tag; skip without one, as
#           there is no release to rebuild.
# With no release tag, push prints 1.0.0.
#
# A git tag counts as a release only when the image <IMAGE>:<tag> carries a
# cosign signature of the release workflow, which the publish job creates
# before the git tag. Semver tags without one (a mistaken tag) are ignored,
# also by git-cliff. The version is never one that has a git tag or an image
# tag already: a publish that stopped after tagging the images leaves a
# version behind, and the next release takes the next free patch instead of
# retagging.
#
# A tag whose image the registry reports as missing, or whose image has no
# signature of the workflow, is a stray tag. Any other failed lookup (network,
# authentication, a verification error) stops with exit 1 instead of
# guessing: a stray guess would release a version again, a taken guess would
# skip one.
#
# Environment:
#   IMAGE                  repository of the agent image
#   TLS_IMAGE              repository of the tls-proxy image
#   CERT_IDENTITY_REGEXP   signer identity of the release workflow
#   CERT_OIDC_ISSUER       OIDC issuer of that identity
#   VERIFY_RELEASE_TAGS=0  trust every semver tag and look for no image tag
#                          (a local run without cosign or network)
#
# Runs in a full clone with tags (`fetch-depth: 0`) and needs cosign and
# docker with buildx. Exit 2 on bad usage, 1 when a lookup fails.
set -euo pipefail

# shellcheck source=scripts/release/registry.sh
. "$(dirname "${BASH_SOURCE[0]}")/registry.sh"

INITIAL_VERSION=1.0.0
SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+$'
IMAGE="${IMAGE:-ghcr.io/janwelker/agent-mooring}"
TLS_IMAGE="${TLS_IMAGE:-ghcr.io/janwelker/agent-mooring-tls-proxy}"
CERT_IDENTITY_REGEXP="${CERT_IDENTITY_REGEXP:-^https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main$}"
CERT_OIDC_ISSUER="${CERT_OIDC_ISSUER:-https://token.actions.githubusercontent.com}"
VERIFY_RELEASE_TAGS="${VERIFY_RELEASE_TAGS:-1}"

# The semver tags that are not a verified release, set by find_last.
LAST=""
STRAY_TAGS=()

usage() {
  echo "usage: next-version.sh push|schedule" >&2
  exit 2
}

die() {
  echo "next-version: $*" >&2
  exit 1
}

# Whether <tag> is a release: its agent image is signed by the workflow.
# Stops when the lookup fails.
verified() {
  [ "$VERIFY_RELEASE_TAGS" = 0 ] && return 0
  local rc=0
  signed "${IMAGE}:$1" || rc=$?
  case "$rc" in
    0 | 1) return "$rc" ;;
    *) die "cannot tell whether ${IMAGE}:$1 is a release; re-run when the registry answers" ;;
  esac
}

# Sets LAST to the highest semver tag that is a verified release (empty when
# there is none) and STRAY_TAGS to the higher semver tags that are not.
find_last() {
  local tag
  LAST=""
  STRAY_TAGS=()
  while IFS= read -r tag; do
    [ -n "$tag" ] || continue
    if verified "$tag"; then
      LAST="$tag"
      return
    fi
    echo "next-version: ignoring tag ${tag}: no verified image ${IMAGE}:${tag}" >&2
    STRAY_TAGS+=("$tag")
  done < <(git tag --list --sort=-v:refname | grep -E "$SEMVER_RE" || true)
}

# Whether the version is unused: no git tag and no image tag of either image.
free() {
  local v="$1" image
  if git rev-parse -q --verify "refs/tags/${v}" >/dev/null; then
    return 1
  fi
  [ "$VERIFY_RELEASE_TAGS" = 0 ] && return 0
  local rc
  for image in "$IMAGE" "$TLS_IMAGE"; do
    rc=0
    image_digest "${image}:${v}" >/dev/null || rc=$?
    case "$rc" in
      0) return 1 ;;
      1) ;;
      *) die "cannot tell whether ${image}:${v} exists; re-run when the registry answers" ;;
    esac
  done
}

# The first free version from <v> on, by patch.
first_free() {
  local v="$1"
  while ! free "$v"; do
    echo "next-version: ${v} is taken (a tag or an image exists), trying the next patch" >&2
    v="$(next_patch "$v")"
  done
  echo "$v"
}

# Whether a path ends up in the image or the chart. Documentation, module
# tests and what chart/agent-mooring/.helmignore keeps out of the chart
# package (ci/, tests/, README.md.gotmpl, *.tgz, .DS_Store) do not.
is_shipped() {
  case "$1" in
    *.md | test.sh | */test.sh) return 1 ;;
    chart/agent-mooring/ci/* | chart/agent-mooring/*/ci/*) return 1 ;;
    chart/agent-mooring/tests/* | chart/agent-mooring/*/tests/*) return 1 ;;
    chart/agent-mooring/README.md.gotmpl | chart/agent-mooring/*/README.md.gotmpl) return 1 ;;
    chart/agent-mooring/*.tgz | chart/agent-mooring/.DS_Store | chart/agent-mooring/*/.DS_Store) return 1 ;;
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

# Whether semver <a> is higher than semver <b>.
version_gt() {
  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 <<<"$1"
  IFS=. read -r b1 b2 b3 <<<"$2"
  if ((10#$a1 != 10#$b1)); then
    ((10#$a1 > 10#$b1))
  elif ((10#$a2 != 10#$b2)); then
    ((10#$a2 > 10#$b2))
  else
    ((10#$a3 > 10#$b3))
  fi
}

next_patch() {
  local major minor patch
  IFS=. read -r major minor patch <<<"$1"
  echo "${major}.${minor}.$((patch + 1))"
}

# git-cliff's version from the conventional commits, never below the next
# patch: commits that git-cliff ignores (not conventional) still ship. A
# version that is not above <last> (the tag itself, or a lower one when
# git-cliff bumped from another tag) becomes the next patch as well.
bumped_version() {
  local last="$1" bumped
  local ignore=()
  if [ "${#STRAY_TAGS[@]}" -gt 0 ]; then
    # git-cliff would bump from the highest tag, stray or not.
    local re
    re="$(printf '%s|' "${STRAY_TAGS[@]}")"
    re="^(${re%|})$"
    ignore=(--ignore-tags "${re//./\\.}")
  fi
  bumped="$(git-cliff --bumped-version ${ignore[@]+"${ignore[@]}"} 2>/dev/null)"
  bumped="${bumped#v}"
  if [[ ! "$bumped" =~ $SEMVER_RE ]] || ! version_gt "$bumped" "$last"; then
    next_patch "$last"
    return
  fi
  echo "$bumped"
}

next_version() {
  local mode="$1" last="$LAST"
  case "$mode" in
    push)
      if [ -z "$last" ]; then
        first_free "$INITIAL_VERSION"
      elif shipped_changed "$last"; then
        first_free "$(bumped_version "$last")"
      else
        echo skip
      fi
      ;;
    schedule)
      if [ -z "$last" ]; then
        echo skip
      else
        first_free "$(next_patch "$last")"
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
  find_last
  version="$(next_version "$1")"
  echo "version=${version}"
  echo "last=${LAST}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
