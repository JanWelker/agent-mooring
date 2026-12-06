#!/usr/bin/env bash
# The fake Claude Code download server's content for the end-to-end test:
# a throwaway GPG key, a stub `claude` per version and platform, each
# version's manifest.json and its detached signature, in the URL layout
# mooring-fetch requests (modules/claude-code/module.yaml):
#
#   /claude-code-releases/<version>/manifest.json
#   /claude-code-releases/<version>/manifest.json.sig
#   /claude-code-releases/<version>/<platform>/claude
#
#   make-fake-downloads.sh <out-dir> <version>...
#   make-fake-downloads.sh --replace-binary <out-dir> <version>
#
# The first form writes into <out-dir>:
#   files/<version>_manifest.json, files/<version>_manifest.json.sig,
#   files/<version>_<platform>_claude   the served files; fake-downloads.yaml
#                                       maps the URL paths onto these names
#   key.asc, fingerprint                the public key and its fingerprint
#   downloads.json                      ConfigMap fake-downloads (files/)
#   key.json                            ConfigMap fake-downloads-key (key.asc)
# The private key exists only in a temporary GNUPGHOME, deleted on exit.
#
# The second form replaces the served binaries of <version> with other
# content and rewrites downloads.json, leaving the manifest alone: what a
# tampered mirror serves.
#
# Needs gpg, jq and sha256sum. Exit 2 on bad usage.
set -euo pipefail

PLATFORMS=(linux-x64 linux-arm64)

usage() {
  echo "usage: make-fake-downloads.sh <out-dir> <version>... | --replace-binary <out-dir> <version>" >&2
  exit 2
}

# stub <version> [note]: a shell script standing in for Claude Code.
# configure.sh only links it; session.sh runs
# `claude --remote-control <name> --name <name> [--continue]` in a restart
# loop, so anything but --version sleeps instead of exiting.
stub() {
  cat <<SH
#!/bin/sh
# Claude Code stand-in of the agent-mooring end-to-end test, version $1.${2:+ $2}
case "\${1:-}" in
  --version | -v)
    echo "$1 (Claude Code e2e stub)"
    exit 0
    ;;
esac
echo "claude e2e stub $1: \$*"
exec sleep infinity
SH
}

# configmap <name> <dir>: a ConfigMap (as JSON, which kubectl applies) with
# one key per file in <dir>.
configmap() {
  local name="$1" dir="$2" f json
  json="$(jq -n --arg name "$name" \
    '{apiVersion: "v1", kind: "ConfigMap",
      metadata: {name: $name, labels: {"app.kubernetes.io/name": "fake-downloads"}},
      data: {}}')"
  for f in "$dir"/*; do
    json="$(jq --arg k "${f##*/}" --rawfile v "$f" '.data[$k] = $v' <<<"$json")"
  done
  printf '%s\n' "$json"
}

# manifest <version> <files-dir>: manifest.json in the shape mooring-fetch
# reads: .version and .platforms[<platform>].{binary, checksum, size}.
manifest() {
  local version="$1" files="$2" p f json
  json="$(jq -n --arg v "$version" '{version: $v, buildDate: "2026-01-01T00:00:00Z", platforms: {}}')"
  for p in "${PLATFORMS[@]}"; do
    f="$files/${version}_${p}_claude"
    json="$(jq --arg p "$p" --arg sum "$(sha256sum "$f" | awk '{ print $1 }')" \
      --argjson size "$(wc -c <"$f" | tr -d ' ')" \
      '.platforms[$p] = {binary: "claude", checksum: $sum, size: $size}' <<<"$json")"
  done
  printf '%s\n' "$json"
}

check_version() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || {
    echo "make-fake-downloads.sh: invalid version '$1'" >&2
    exit 2
  }
}

replace_binary() {
  local out="$1" version="$2" p f
  check_version "$version"
  for p in "${PLATFORMS[@]}"; do
    f="$out/files/${version}_${p}_claude"
    [ -f "$f" ] || {
      echo "make-fake-downloads.sh: no $f; generate the files first" >&2
      exit 1
    }
    stub "$version" "Replaced after the manifest was signed." >"$f"
  done
  configmap fake-downloads "$out/files" >"$out/downloads.json"
  echo "replaced the $version binaries; the manifest still names the old checksums"
}

generate() {
  local out="$1" version p fpr gnupg
  shift
  for version in "$@"; do check_version "$version"; done
  mkdir -p "$out/files" "$out/key"
  gnupg="$(mktemp -d)"
  # The agent and its sockets go with the directory.
  trap 'GNUPGHOME="'"$gnupg"'" gpgconf --kill all >/dev/null 2>&1 || true; rm -rf "'"$gnupg"'"' EXIT
  chmod 0700 "$gnupg"
  GNUPGHOME="$gnupg" gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
    --quick-generate-key 'agent-mooring e2e (throwaway) <e2e@invalid>' ed25519 sign 1d
  fpr="$(GNUPGHOME="$gnupg" gpg --batch --with-colons --fingerprint |
    awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; exit }')"
  [[ "$fpr" =~ ^[0-9A-F]{40}$ ]] || {
    echo "make-fake-downloads.sh: no fingerprint for the generated key (got '$fpr')" >&2
    exit 1
  }
  GNUPGHOME="$gnupg" gpg --batch --armor --export "$fpr" >"$out/key.asc"
  printf '%s\n' "$fpr" >"$out/fingerprint"

  for version in "$@"; do
    for p in "${PLATFORMS[@]}"; do
      stub "$version" >"$out/files/${version}_${p}_claude"
    done
    manifest "$version" "$out/files" >"$out/files/${version}_manifest.json"
    # Armoured: the files travel in a ConfigMap's text data, which would
    # corrupt a binary signature.
    GNUPGHOME="$gnupg" gpg --batch --yes --quiet --pinentry-mode loopback --passphrase '' \
      --local-user "$fpr" --armor --detach-sign \
      --output "$out/files/${version}_manifest.json.sig" "$out/files/${version}_manifest.json"
  done

  cp "$out/key.asc" "$out/key/key.asc"
  configmap fake-downloads "$out/files" >"$out/downloads.json"
  configmap fake-downloads-key "$out/key" >"$out/key.json"
  echo "fake downloads for $* signed by $fpr in $out"
}

main() {
  case "${1:-}" in
    --replace-binary)
      [ "$#" -eq 3 ] || usage
      replace_binary "$2" "$3"
      ;;
    "" | -*) usage ;;
    *)
      [ "$#" -ge 2 ] || usage
      generate "$@"
      ;;
  esac
}

main "$@"
