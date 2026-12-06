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
# Environment:
#   IMAGE                  repository of the agent image
#   TLS_IMAGE              repository of the tls-proxy image
#   CERT_IDENTITY_REGEXP   signer identity of the release workflow
#   CERT_OIDC_ISSUER       OIDC issuer of that identity
#   VERIFY_RELEASE_TAGS=0  trust every semver tag and look for no image tag
#                          (a local run without cosign or network)
#
# Runs in a full clone with tags (`fetch-depth: 0`) and needs cosign and
# docker with buildx. Exit 2 on bad usage.
set -euo pipefail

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

# Whether <tag> is a release: its agent image is signed by the workflow.
verified() {
  [ "$VERIFY_RELEASE_TAGS" = 0 ] && return 0
  cosign verify --certificate-identity-regexp "$CERT_IDENTITY_REGEXP" \
    --certificate-oidc-issuer "$CERT_OIDC_ISSUER" "${IMAGE}:$1" >/dev/null 2>&1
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
  for image in "$IMAGE" "$TLS_IMAGE"; do
    if docker buildx imagetools inspect "${image}:${v}" >/dev/null 2>&1; then
      return 1
    fi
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
  if [[ ! "$bumped" =~ $SEMVER_RE ]] || [ "$bumped" = "$last" ]; then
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
