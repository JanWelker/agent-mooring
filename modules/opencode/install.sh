#!/bin/bash
# Build time: OpenCode's binary is about 270 MB, so the image holds only the
# pinned release's URLs and checksums; mooring-fetch downloads the binary into
# the PVC. Writes $DESTDIR/opt/mooring/modules/opencode/fetch.env with
# VERSION, URL_AMD64, SHA256_AMD64, URL_ARM64 and SHA256_ARM64 (glibc builds,
# as Wolfi is glibc), the sums taken from the release's SHA256SUMS.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/modules/opencode"
version="$(yq -r '.version' "$here/module.yaml")"

# sub <template> <arch>: the template with {version} and {arch} filled in.
sub() {
  local s="$1"
  s="${s//\{version\}/$version}"
  printf '%s' "${s//\{arch\}/${2:-}}"
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/SHA256SUMS" "$(sub "$(yq -r '.verify.url' "$here/module.yaml")")"

{
  printf 'VERSION=%s\n' "$version"
  for a in amd64 arm64; do
    arch="$(A="$a" yq -r '.arch[strenv(A)] // ""' "$here/module.yaml")"
    [ -n "$arch" ] || {
      echo "opencode install.sh: no arch entry for $a" >&2
      exit 1
    }
    url="$(sub "$(yq -r '.url' "$here/module.yaml")" "$arch")"
    sum="$(awk -v n="${url##*/}" '$2 == n || $2 == "*" n { print $1; exit }' "$work/SHA256SUMS")"
    [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || {
      echo "opencode install.sh: SHA256SUMS of $version lists no sha256 for ${url##*/}" >&2
      exit 1
    }
    printf 'URL_%s=%s\n' "${a^^}" "$url"
    printf 'SHA256_%s=%s\n' "${a^^}" "$sum"
  done
} >"$work/fetch.env"
mkdir -p "$out"
install -m 0644 "$work/fetch.env" "$out/fetch.env"
echo "opencode install.sh: pinned OpenCode $version in $out/fetch.env"
