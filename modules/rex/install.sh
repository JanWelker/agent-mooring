#!/bin/bash
# Build time: Rex is proprietary and publishes no redistribution terms, so
# the image holds only the pinned build's URLs and checksums; mooring-fetch
# downloads the binary into the PVC. Writes
# $DESTDIR/opt/mooring/modules/rex/fetch.env with VERSION, URL_AMD64,
# SHA256_AMD64, URL_ARM64 and SHA256_ARM64 (glibc builds, as Wolfi is glibc).
# The checksums come from the SHA256SUMS of the pinned build commit, so the
# build does not depend on which release is stable now. Fails when that file
# or one of its entries is missing.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/modules/rex"
version="$(yq -r '.version' "$here/module.yaml")"
digest="$(yq -r '.digest' "$here/module.yaml")"
url="$(yq -r '.url' "$here/module.yaml")"
sums="$(yq -r '.checksums' "$here/module.yaml")"

fail() {
  echo "rex install.sh: $*" >&2
  exit 1
}
[[ "$digest" =~ ^[0-9a-f]{40}$ ]] || fail "digest '$digest' is not a full commit id"
url="${url//\{digest\}/$digest}"
sums="${sums//\{digest\}/$digest}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/SHA256SUMS" "$sums" ||
  fail "no checksums for Rex $version at $sums"
{
  printf 'VERSION=%s\n' "$version"
  for a in amd64 arm64; do
    file="rex-linux-$a.tar.gz"
    sum="$(awk -v f="$file" '$2 == f || $2 == "*" f {print $1}' "$work/SHA256SUMS")"
    [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || fail "$sums has no single checksum for $file"
    printf 'URL_%s=%s\n' "${a^^}" "${url//\{arch\}/$a}"
    printf 'SHA256_%s=%s\n' "${a^^}" "$sum"
  done
} >"$work/fetch.env"
mkdir -p "$out"
install -m 0644 "$work/fetch.env" "$out/fetch.env"
echo "rex install.sh: pinned Rex $version ($digest) in $out/fetch.env"
