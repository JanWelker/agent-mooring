#!/bin/bash
# Build helper for GitHub plugins. Download the pinned source into a fresh
# work directory and check the git archive's pax commit before unpacking.
set -euo pipefail

manifest="$1"
work="$2"
name="$(yq -r '.name' "$manifest")"
version="$(yq -r '.version' "$manifest")"
digest="$(yq -r '.digest' "$manifest")"
url="$(yq -r '.source' "$manifest")"
url="${url//\{version\}/$version}"
url="${url//\{digest\}/$digest}"
curl -fsSL --retry 3 -o "$work/src.tar.gz" "$url"
commit="$(gzip -dc "$work/src.tar.gz" | git get-tar-commit-id || true)"
if ! [[ "$digest" =~ ^[0-9a-f]{40}$ ]] || [ "$commit" != "$digest" ]; then
  echo "$name install.sh: $url is commit '${commit:-unknown}', not $digest" >&2
  exit 1
fi
mkdir "$work/src"
tar -xzf "$work/src.tar.gz" -C "$work/src" --strip-components=1
echo "$name install.sh: $version ($digest)"
