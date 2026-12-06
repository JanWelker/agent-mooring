#!/usr/bin/env bash
# The package changes between the last release and a new image, for the
# release notes.
#
# Usage: package-diff.sh <new-image> <last-version>
#
# Reads the SPDX SBOMs attested with `cosign attest --type spdxjson` on
# <new-image> and on the last release, checking both signatures against the
# release workflow's identity, and prints the added, removed and changed
# packages as a Markdown table. An empty <last-version> prints
# `Initial release.`
#
# Environment:
#   IMAGE                  repository of the released agent image
#   CERT_IDENTITY_REGEXP   signer identity of the release workflow
#   CERT_OIDC_ISSUER       OIDC issuer of that identity
#
# Exit 2 on bad usage, 1 when an attestation cannot be read.
set -euo pipefail

IMAGE="${IMAGE:-ghcr.io/janwelker/agent-mooring}"
CERT_IDENTITY_REGEXP="${CERT_IDENTITY_REGEXP:-^https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main$}"
CERT_OIDC_ISSUER="${CERT_OIDC_ISSUER:-https://token.actions.githubusercontent.com}"

usage() {
  echo "usage: package-diff.sh <new-image> <last-version>" >&2
  exit 2
}

# The SPDX document of the newest verified spdxjson attestation on <ref>.
sbom() {
  local ref="$1" payload
  payload="$(
    cosign verify-attestation --type spdxjson \
      --certificate-identity-regexp "$CERT_IDENTITY_REGEXP" \
      --certificate-oidc-issuer "$CERT_OIDC_ISSUER" \
      "$ref" 2>/dev/null |
      jq -r '.payload // .dsseEnvelope.payload // empty' | tail -n 1
  )" || payload=""
  if [ -z "$payload" ]; then
    echo "package-diff: no verified spdxjson attestation on ${ref}" >&2
    return 1
  fi
  base64 -d <<<"$payload" | jq -c '.predicate'
}

# A Markdown table of the differences between two SPDX documents, given as
# files (an image's SBOM is too large for an argument). A package is keyed by
# name; several versions of one name are listed together.
diff_table() {
  local old="$1" new="$2" last_version="$3"
  jq -rn --slurpfile old "$old" --slurpfile new "$new" --arg last "$last_version" '
    def packages:
      [.packages[]? | select(.name != null and .name != "")
        | {key: .name, value: (.versionInfo // "")}]
      | group_by(.key)
      | map({key: .[0].key, value: (map(.value) | unique | join(", "))})
      | from_entries;
    ($old[0] | packages) as $o
    | ($new[0] | packages) as $n
    | [($o + $n) | keys[] as $k
        | select($o[$k] != $n[$k])
        | {name: $k,
           change: (if ($o | has($k) | not) then "added"
                    elif ($n | has($k) | not) then "removed"
                    else "changed" end),
           old: ($o[$k] // ""), new: ($n[$k] // "")}]
    | if length == 0 then "No package changes since \($last)."
      else
        "| Package | Change | \($last) | New |",
        "| --- | --- | --- | --- |",
        (.[] | "| \(.name) | \(.change) | \(.old) | \(.new) |")
      end'
}

main() {
  [ "$#" -eq 2 ] || usage
  local new_image="$1" last_version="$2"
  [ -n "$new_image" ] || usage
  if [ -z "$last_version" ]; then
    echo "Initial release."
    return
  fi
  WORK_DIR="$(mktemp -d)"
  trap 'rm -rf "$WORK_DIR"' EXIT
  sbom "${IMAGE}:${last_version}" >"$WORK_DIR/old.json"
  sbom "$new_image" >"$WORK_DIR/new.json"
  diff_table "$WORK_DIR/old.json" "$WORK_DIR/new.json" "$last_version"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
