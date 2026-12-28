#!/usr/bin/env bash
# Downloads one asset of a GitHub release and checks it against the SHA-256
# digest GitHub recorded for the asset at upload. The CI and release
# workflows install their pinned tools with it.
#
# Usage: fetch-release-asset.sh <owner/repo> <tag> <asset> [<dir>]
#
# The asset is written to <dir>/<asset> (default: $RUNNER_TEMP, else the
# current directory), and that path is printed. A release without the asset,
# an asset without a recorded sha256 digest and a digest mismatch fail, and
# leave no file behind.
#
# gh takes the token from GH_TOKEN. Exit 1 on a failure, 2 on bad usage.
set -euo pipefail

usage() {
  echo "usage: fetch-release-asset.sh <owner/repo> <tag> <asset> [<dir>]" >&2
  exit 2
}

main() {
  [ "$#" -ge 3 ] && [ "$#" -le 4 ] || usage
  local repo="$1" tag="$2" asset="$3" dir="${4:-${RUNNER_TEMP:-.}}" want file
  [ -n "$repo" ] && [ -n "$tag" ] && [ -n "$asset" ] || usage
  case "$asset" in */* | . | ..) usage ;; esac
  file="$dir/$asset"
  want="$(gh api "repos/${repo}/releases/tags/${tag}" \
    --jq ".assets[] | select(.name == \"${asset}\") | .digest")"
  if [[ ! "$want" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "fetch-release-asset: ${repo} ${tag} has no sha256 digest for ${asset} (got '${want}')" >&2
    exit 1
  fi
  mkdir -p "$dir"
  rm -f "$file"
  gh release download "$tag" -R "$repo" -p "$asset" -D "$dir" --clobber
  if ! echo "${want#sha256:}  ${file}" | sha256sum -c --strict --quiet - >&2; then
    rm -f "$file"
    echo "fetch-release-asset: ${file} does not match ${want}" >&2
    exit 1
  fi
  echo "$file"
}

main "$@"
