#!/usr/bin/env bash
# Build time: Rex is proprietary and publishes no redistribution terms, so
# the image holds only the pinned build's URLs and checksums; mooring-fetch
# downloads the binary into the PVC. Writes
# $DESTDIR/opt/mooring/modules/rex/fetch.env with VERSION, URL_AMD64,
# SHA256_AMD64, URL_ARM64 and SHA256_ARM64 (glibc builds, as Wolfi is glibc).
# Fails when the stable release is not the pinned version.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/modules/rex"
version="$(yq -r '.version' "$here/module.yaml")"
api="$(yq -r '.release' "$here/module.yaml")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/release.json" "$api"
stable="$(jq -er .version "$work/release.json")"
if [ "$stable" != "$version" ]; then
  echo "rex install.sh: the stable release is $stable, the pin $version" >&2
  exit 1
fi

{
  printf 'VERSION=%s\n' "$version"
  for a in amd64 arm64; do
    pick=".artifacts[] | select(.os == \"linux\" and .arch == \"$a\" and (.libc // \"\") == \"\" and .filename == \"rex-linux-$a.tar.gz\")"
    printf 'URL_%s=%s\n' "${a^^}" "$(jq -er "[$pick][0].downloadUrl" "$work/release.json")"
    printf 'SHA256_%s=%s\n' "${a^^}" "$(jq -er "[$pick][0].sha256" "$work/release.json")"
  done
} >"$work/fetch.env"
grep -qE '^SHA256_AMD64=[0-9a-f]{64}$' "$work/fetch.env"
grep -qE '^SHA256_ARM64=[0-9a-f]{64}$' "$work/fetch.env"
mkdir -p "$out"
install -m 0644 "$work/fetch.env" "$out/fetch.env"
echo "rex install.sh: pinned Rex $version in $out/fetch.env"
