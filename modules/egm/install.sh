#!/usr/bin/env bash
# Build time: downloads the source archive of the pinned tag, checks that the
# archive was made from the pinned commit (`digest`), and unpacks the plugin
# into $DESTDIR/opt/mooring/plugins/egm/, which must hold
# .claude-plugin/plugin.json.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/plugins/egm"
version="$(yq -r '.version' "$here/module.yaml")"
digest="$(yq -r '.digest' "$here/module.yaml")"
url="$(yq -r '.source' "$here/module.yaml")"
url="${url//\{version\}/$version}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/src.tar.gz" "$url"
# GitHub's archives carry the commit in the pax header, as `git archive` does.
commit="$(gzip -dc "$work/src.tar.gz" | git get-tar-commit-id || true)"
if [ "$commit" != "$digest" ]; then
  echo "egm install.sh: $url is commit '${commit:-unknown}', not $digest" >&2
  exit 1
fi
mkdir -p "$work/src"
tar -xzf "$work/src.tar.gz" -C "$work/src" --strip-components=1
if [ ! -f "$work/src/.claude-plugin/plugin.json" ]; then
  echo "egm install.sh: no .claude-plugin/plugin.json in $url" >&2
  exit 1
fi
rm -rf "$out"
mkdir -p "${out%/*}"
cp -a "$work/src" "$out"
chmod -R a+rX "$out"
echo "egm install.sh: EGM $version ($digest) in $out"
