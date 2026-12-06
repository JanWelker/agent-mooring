#!/usr/bin/env bash
# Build time: stores Anthropic's release signing key and its primary-key
# fingerprint in $DESTDIR/opt/mooring/modules/claude-code/ (key.asc,
# fingerprint) for mooring-fetch's manifest check, after checking that the
# downloaded key has that fingerprint. Also records the current stable
# version in default-version, which mooring-fetch uses only when
# MOORING_CLAUDE_CODE_VERSION is empty (the image's verify and bake stages).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/modules/claude-code"
key_url="$(yq -r '.fetch.key' "$here/module.yaml")"
fpr="$(yq -r '.fetch.fingerprint' "$here/module.yaml")"
stable_url="$(yq -r '.fetch.defaultVersion' "$here/module.yaml")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/key.asc" "$key_url"
mkdir -m 0700 "$work/gnupg"
GNUPGHOME="$work/gnupg" gpg --batch --quiet --import "$work/key.asc"
got="$(GNUPGHOME="$work/gnupg" gpg --batch --with-colons --fingerprint |
  awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; exit }')"
if [ "$got" != "$fpr" ]; then
  echo "claude-code install.sh: $key_url has fingerprint '$got', not $fpr" >&2
  exit 1
fi

version="$(curl -fsSL --retry 3 "$stable_url" | tr -d '[:space:]')"
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "claude-code install.sh: unexpected stable version '$version'" >&2
  exit 1
fi

mkdir -p "$out"
install -m 0644 "$work/key.asc" "$out/key.asc"
printf '%s\n' "$fpr" >"$out/fingerprint"
printf '%s\n' "$version" >"$out/default-version"
chmod 0644 "$out/fingerprint" "$out/default-version"
echo "claude-code install.sh: key $fpr, default version $version"
