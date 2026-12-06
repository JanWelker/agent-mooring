#!/usr/bin/env bash
# Build-time installer: downloads, verifies and installs every tool of
# tools/*.yaml (format: C5 in docs/designs/agent-mooring-1.0.md).
#
# Usage: tools/install.sh [name ...]     default: every tools/*.yaml
#
# Environment:
#   TARGETARCH  Docker architecture, amd64 or arm64 (default: from uname -m)
#   TOOLS_DIR   directory with the *.yaml files (default: this script's)
#   DESTDIR     install root; the target path is appended (default: empty)
#
# Any download, checksum or signature failure exits non-zero.
set -euo pipefail

TOOLS_DIR="${TOOLS_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
DESTDIR="${DESTDIR:-}"

if [ -z "${TARGETARCH:-}" ]; then
  case "$(uname -m)" in
    x86_64) TARGETARCH=amd64 ;;
    aarch64) TARGETARCH=arm64 ;;
    *)
      echo "install.sh: unsupported machine $(uname -m)" >&2
      exit 1
      ;;
  esac
fi

die() {
  echo "install.sh: $*" >&2
  exit 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# field <file> <yq path>: the value, or empty when absent.
field() {
  yq -r "$2 // \"\"" "$1"
}

# expand <template> <version> <arch>
expand() {
  local s="$1"
  s="${s//\{version\}/$2}"
  s="${s//\{arch\}/$3}"
  printf '%s' "$s"
}

# verify_sum_file <sha256|sha512> <file> <checksum file>: the first field of
# the checksum file equals the file's hash.
verify_sum_file() {
  local algo="$1" file="$2" sumfile="$3" want got
  want="$(awk 'NF { print $1; exit }' "$sumfile")"
  got="$("${algo}sum" "$file" | awk '{ print $1 }')"
  [ -n "$want" ] || die "empty checksum file for $(basename "$file")"
  [ "$want" = "$got" ] || die "$algo mismatch for $(basename "$file"): want $want, got $got"
}

verify_checksums_txt() {
  local file="$1" sumfile="$2" name="$3" want got
  want="$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1; exit }' "$sumfile")"
  [ -n "$want" ] || die "$name is not listed in the checksum file"
  got="$(sha256sum "$file" | awk '{ print $1 }')"
  [ "$want" = "$got" ] || die "sha256 mismatch for $name: want $want, got $got"
}

# verify_gpg <file> <signature> <key url> <fingerprint>: the signature must
# be valid and made by the primary key with this fingerprint.
verify_gpg() {
  local file="$1" sig="$2" keyurl="$3" fpr="$4" gnupg
  gnupg="$(mktemp -d "$work/gnupg.XXXXXX")"
  curl -fsSL "$keyurl" | GNUPGHOME="$gnupg" gpg --batch -q --import
  GNUPGHOME="$gnupg" gpg --batch --status-fd 1 --verify "$sig" "$file" 2>/dev/null |
    grep -E "^\[GNUPG:\] VALIDSIG .* ${fpr}\$" >/dev/null ||
    die "signature of $(basename "$file") is invalid or not from $fpr"
}

install_tool() {
  local yaml="$1" name version url arch method vurl vfile extract target
  local dl src sum
  name="$(basename "$yaml" .yaml)"
  version="$(field "$yaml" .version)"
  [ -n "$version" ] || die "$name: no version"
  arch="$(A="$TARGETARCH" yq -r '.arch[strenv(A)] // ""' "$yaml")"
  [ -n "$arch" ] || die "$name: no arch entry for $TARGETARCH"
  url="$(expand "$(field "$yaml" .url)" "$version" "$arch")"
  method="$(field "$yaml" .verify.method)"
  vurl="$(expand "$(field "$yaml" .verify.url)" "$version" "$arch")"
  extract="$(expand "$(field "$yaml" .extract)" "$version" "$arch")"
  target="$(field "$yaml" .install)"
  target="${target:-/usr/local/bin/$name}"
  [ -n "$url" ] || die "$name: no url"

  dl="$work/$name"
  mkdir -p "$dl"
  src="$dl/$(basename "$url")"
  echo "install.sh: $name $version ($arch)"
  curl -fsSL -o "$src" "$url"

  case "$method" in
    sha256-file | sha512-file)
      sum="$dl/checksum"
      curl -fsSL -o "$sum" "$vurl"
      verify_sum_file "${method%-file}" "$src" "$sum"
      ;;
    checksums-txt)
      sum="$dl/checksums"
      vfile="$(expand "$(field "$yaml" .verify.file)" "$version" "$arch")"
      curl -fsSL -o "$sum" "$vurl"
      verify_checksums_txt "$src" "$sum" "${vfile:-$(basename "$url")}"
      ;;
    gpg)
      sum="$dl/signature"
      curl -fsSL -o "$sum" "$vurl"
      verify_gpg "$src" "$sum" \
        "$(field "$yaml" .verify.key)" "$(field "$yaml" .verify.fingerprint)"
      ;;
    *) die "$name: unknown verify method '$method'" ;;
  esac

  if [ -n "$extract" ]; then
    case "$src" in
      *.tar.gz | *.tgz) tar -xzf "$src" -C "$dl" "$extract" ;;
      *) die "$name: cannot extract $(basename "$src")" ;;
    esac
    src="$dl/$extract"
  fi

  install -D -m 0755 "$src" "$DESTDIR$target"
  echo "install.sh: $name -> $DESTDIR$target"
}

if [ "$#" -gt 0 ]; then
  for n in "$@"; do
    [ -f "$TOOLS_DIR/$n.yaml" ] || die "no $TOOLS_DIR/$n.yaml"
    install_tool "$TOOLS_DIR/$n.yaml"
  done
else
  shopt -s nullglob
  files=("$TOOLS_DIR"/*.yaml)
  [ "${#files[@]}" -gt 0 ] || die "no tools in $TOOLS_DIR"
  for f in "${files[@]}"; do
    install_tool "$f"
  done
fi
