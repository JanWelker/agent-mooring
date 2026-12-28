#!/bin/bash
# Build helper for GitHub plugins: plugin-source.sh <module.yaml> <work>.
# Fetch the pinned commit with git into a fresh work directory, check that
# the pinned ref names it, and export its tree to <work>/src. Git computes
# every object id from the content it receives, so the tree is the one the
# reviewed digest names, whatever archive the host would build.
set -euo pipefail

manifest="$1"
work="$2"
name="$(yq -r '.name' "$manifest")"
version="$(yq -r '.version' "$manifest")"
digest="$(yq -r '.digest' "$manifest")"
repo="$(yq -r '.source' "$manifest")"
ref="$(yq -r '.ref' "$manifest")"
ref="${ref//\{version\}/$version}"

fail() {
  echo "$name install.sh: $*" >&2
  exit 1
}
[[ "$digest" =~ ^[0-9a-f]{40}$ ]] || fail "digest '$digest' is not a full commit id"
case "$ref" in
  refs/tags/?* | refs/heads/?*) ;;
  *) fail "ref '$ref' is neither refs/tags/... nor refs/heads/..." ;;
esac

# No lazy fetches: everything used below must come from the two fetches.
export GIT_NO_LAZY_FETCH=1
g() {
  git -C "$work/git" -c transfer.fsckObjects=true -c core.hooksPath=/dev/null "$@"
}
git init -q "$work/git"
g remote add origin "$repo"
# The pinned commit with its tree, and nothing older.
g fetch -q --no-tags --depth 1 origin "$digest" ||
  fail "cannot fetch commit $digest from $repo"
# The ref's history without trees: enough to compare commits.
g fetch -q --no-tags --filter=tree:0 origin "+$ref:refs/pin" ||
  fail "cannot fetch $ref from $repo"
case "$ref" in
  refs/tags/*)
    got="$(g rev-parse --verify -q 'refs/pin^{commit}' || true)"
    [ "$got" = "$digest" ] || fail "$ref is commit '${got:-unknown}', not $digest"
    ;;
  refs/heads/*)
    g merge-base --is-ancestor "$digest" refs/pin ||
      fail "$ref does not contain commit $digest"
    ;;
esac
mkdir "$work/src"
g archive --format=tar "$digest" | tar -xf - -C "$work/src"
echo "$name install.sh: $version ($digest)"
