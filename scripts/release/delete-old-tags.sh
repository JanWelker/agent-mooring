#!/usr/bin/env bash
# Deletes the 0.x tags (`chart-*` and `v*`) and their GitHub releases, once,
# before the first 1.0 release. GHCR images are not touched.
#
# Usage: delete-old-tags.sh [--apply]
#
# Without --apply it lists the tags and counts them by form. With --apply it
# deletes each tag's GitHub release, then the tag. Run it before the
# release-tags ruleset exists: that ruleset blocks tag deletion. Re-running
# skips what is already gone.
#
# Environment: REPO (owner/name, default JanWelker/agent-mooring); gh takes
# the token from GH_TOKEN or its login. Exit 2 on bad usage.
set -euo pipefail

REPO="${REPO:-JanWelker/agent-mooring}"

usage() {
  echo "usage: delete-old-tags.sh [--apply]" >&2
  exit 2
}

# Every remote tag matching chart-* or v*, one per line.
old_tags() {
  git ls-remote --tags --refs "https://github.com/${REPO}.git" |
    sed -n 's|^[0-9a-f]*[[:space:]]*refs/tags/||p' |
    grep -E '^(chart-|v)' || true
}

# Counts per form: chart-N.N.N, vN.N.N, vN.N.N-N, anything else.
summary() {
  awk '
    /^chart-[0-9]+\.[0-9]+\.[0-9]+$/ { chart++; next }
    /^v[0-9]+\.[0-9]+\.[0-9]+$/ { v++; next }
    /^v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$/ { vbuild++; next }
    { other++ }
    END {
      printf "chart-N.N.N: %d\nvN.N.N: %d\nvN.N.N-N: %d\nother: %d\ntotal: %d\n",
        chart, v, vbuild, other, chart + v + vbuild + other
    }'
}

delete_tag() {
  local tag="$1"
  if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
    gh release delete "$tag" --repo "$REPO" --yes
    echo "deleted release ${tag}"
  fi
  if gh api "repos/${REPO}/git/ref/tags/${tag}" >/dev/null 2>&1; then
    gh api --method DELETE "repos/${REPO}/git/refs/tags/${tag}" >/dev/null
    echo "deleted tag ${tag}"
  fi
}

main() {
  local apply=false tags tag
  case "${1:-}" in
    "") ;;
    --apply) apply=true ;;
    *) usage ;;
  esac
  [ "$#" -le 1 ] || usage
  tags="$(old_tags)"
  if [ -z "$tags" ]; then
    echo "no chart-* or v* tags left"
    return
  fi
  if [ "$apply" = false ]; then
    echo "$tags"
    summary <<<"$tags"
    echo "dry run: pass --apply to delete these tags and their releases"
    return
  fi
  while IFS= read -r tag; do
    delete_tag "$tag"
  done <<<"$tags"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
