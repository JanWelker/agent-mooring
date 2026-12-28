# shellcheck shell=bash
# Lookups of release artifacts that tell a confirmed absence from a failed
# lookup. Sourced by next-version.sh, publish.sh and vuln-report.sh.
#
# Every lookup returns:
#   0  the artifact exists (and, for a signature, verifies)
#   1  the registry answered that it does not exist (or carries no signature
#      or attestation of the workflow's identity)
#   3  the lookup failed (network, authentication, rate limit, a verification
#      error other than "none found"): the caller stops
#
# Environment: CERT_IDENTITY_REGEXP, CERT_OIDC_ISSUER for the cosign checks.
# The caller sets `set -euo pipefail`.

REGISTRY_ABSENT_RE='MANIFEST_UNKNOWN|NAME_UNKNOWN|manifest unknown|: not found$'
# Cosign includes verification failures in "no matching ...: <reason>".
# Only the empty result and the absence of the requested type are conclusive.
COSIGN_NONE_RE=': no signatures found$|: no matching (signatures|attestations):[[:space:]]*$|: none of the attestations matched the predicate type: '
DIGEST_RE='^sha256:[a-f0-9]{64}$'

# registry_err <file> <what>: prints a failed lookup's output, indented.
registry_err() {
  echo "lookup failed: $2" >&2
  sed 's/^/  /' "$1" >&2
}

# registry_tmp: a temporary file the caller removes.
registry_tmp() {
  mktemp "${TMPDIR:-/tmp}/registry.XXXXXX"
}

# image_digest <image:tag>: prints the digest the tag points at.
image_digest() {
  local ref="$1" err out rc=0 digest
  err="$(registry_tmp)"
  out="$(docker buildx imagetools inspect "$ref" --format '{{json .Manifest}}' 2>"$err")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if grep -qE "$REGISTRY_ABSENT_RE" "$err"; then
      rm -f "$err"
      return 1
    fi
    registry_err "$err" "$ref"
    rm -f "$err"
    return 3
  fi
  rm -f "$err"
  digest="$(jq -r '.digest // empty' <<<"$out" 2>/dev/null || true)"
  if [[ ! "$digest" =~ $DIGEST_RE ]]; then
    echo "lookup failed: ${ref}: no digest in the registry's answer" >&2
    return 3
  fi
  echo "$digest"
}

# signed <ref> [<attestation type>]: whether <ref> carries a signature (or
# an attestation of that type) of the release workflow. Prints verified
# attestation envelopes so the caller can also check the predicate.
signed() {
  local ref="$1" type="${2:-}" err rc=0
  local args=(--certificate-identity-regexp "$CERT_IDENTITY_REGEXP"
    --certificate-oidc-issuer "$CERT_OIDC_ISSUER")
  err="$(registry_tmp)"
  if [ -n "$type" ]; then
    cosign verify-attestation --type "$type" "${args[@]}" "$ref" 2>"$err" || rc=$?
  else
    cosign verify "${args[@]}" "$ref" >/dev/null 2>"$err" || rc=$?
  fi
  if [ "$rc" -eq 0 ]; then
    rm -f "$err"
    return 0
  fi
  if grep -qE "$COSIGN_NONE_RE|MANIFEST_UNKNOWN|NAME_UNKNOWN|image tag not found:" "$err"; then
    rm -f "$err"
    return 1
  fi
  registry_err "$err" "cosign ${type:+attestation $type of }${ref}"
  rm -f "$err"
  return 3
}
