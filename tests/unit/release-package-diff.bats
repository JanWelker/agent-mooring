#!/usr/bin/env bats
# scripts/release/package-diff.sh <new-image> <last-version> with the cosign
# stub, which returns a different SBOM attestation per image reference.
#
#   empty last version                           `Initial release.`, no cosign call
#   packages added, removed, changed             Markdown table rows `| name | added|removed|changed | old | new |`, sorted by name
#   several versions of one package              compared as a list ("1.0, 1.1")
#   no differences                               `No package changes since <last>.`
#   cosign arguments                             --type spdxjson, identity regexp and issuer from the environment, both references
#   attestation missing for the last release     exit 1, message names the reference
#   attestation missing for the new image        exit 1
#   wrong number of arguments, empty image       exit 2

bats_require_minimum_version 1.5.0
load helpers

setup() {
  setup_env
  pd="$REPO_ROOT/scripts/release/package-diff.sh"
  export IMAGE=ghcr.io/example/app
  export CERT_IDENTITY_REGEXP='^https://example/wf@main$' CERT_OIDC_ISSUER=https://issuer.example
  export STUB_COSIGN_MAP="$BATS_TEST_TMPDIR/cosign.map"
  : >"$STUB_COSIGN_MAP"
}

# sbom_for <ref substring> <name=version>...: the attestation for the ref.
sbom_for() {
  local ref="$1" f="$BATS_TEST_TMPDIR/att-${1//[^a-z0-9]/_}" p pred payload
  shift
  pred="$(
    for p in "$@"; do printf '%s\n' "$p"; done | jq -R -s -c \
      '{packages: (split("\n") | map(select(. != "") | split("=") | {name: .[0], versionInfo: .[1]}))}'
  )"
  payload="$(jq -c -n --argjson p "$pred" '{predicate: $p}' | base64 -w0)"
  jq -c -n --arg p "$payload" '{payload: $p}' >"$f"
  echo "$ref|$f" >>"$STUB_COSIGN_MAP"
}

@test "no previous release" {
  run "$pd" img:new ""
  [ "$status" -eq 0 ]
  [ "$output" = "Initial release." ]
  [ "$(call_count cosign)" -eq 0 ]
}

@test "added, removed and changed packages are listed in a table" {
  sbom_for app:1.0.0 curl=8.0 bash=5.2 zlib=1.2
  sbom_for img:new curl=8.1 bash=5.2 jq=1.7
  run "$pd" img:new 1.0.0
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "| Package | Change | 1.0.0 | New |" ]
  [ "${lines[1]}" = "| --- | --- | --- | --- |" ]
  [ "${lines[2]}" = "| curl | changed | 8.0 | 8.1 |" ]
  [ "${lines[3]}" = "| jq | added |  | 1.7 |" ]
  [ "${lines[4]}" = "| zlib | removed | 1.2 |  |" ]
  [ "${#lines[@]}" -eq 5 ]
}

@test "several versions of a package are compared as a set" {
  sbom_for app:1.0.0 libx=1.0 libx=1.1
  sbom_for img:new libx=1.1 libx=1.0
  run "$pd" img:new 1.0.0
  [ "$output" = "No package changes since 1.0.0." ]
  : >"$STUB_COSIGN_MAP"
  sbom_for app:1.0.0 libx=1.0 libx=1.1
  sbom_for img:new libx=1.1
  run "$pd" img:new 1.0.0
  [ "${lines[2]}" = "| libx | changed | 1.0, 1.1 | 1.1 |" ]
}

@test "cosign verifies both references against the workflow identity" {
  sbom_for app:1.0.0 a=1
  sbom_for img:new a=1
  run "$pd" img:new 1.0.0
  logged "cosign verify-attestation --type spdxjson --certificate-identity-regexp ^https://example/wf@main\$ --certificate-oidc-issuer https://issuer.example ghcr.io/example/app:1.0.0"
  logged "cosign verify-attestation --type spdxjson --certificate-identity-regexp ^https://example/wf@main\$ --certificate-oidc-issuer https://issuer.example img:new"
}

@test "a missing attestation fails" {
  sbom_for img:new a=1
  run --separate-stderr "$pd" img:new 1.0.0
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no verified spdxjson attestation on ghcr.io/example/app:1.0.0"* ]]
  : >"$STUB_COSIGN_MAP"
  sbom_for app:1.0.0 a=1
  run --separate-stderr "$pd" img:new 1.0.0
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no verified spdxjson attestation on img:new"* ]]
}

@test "usage errors exit 2" {
  run "$pd"
  [ "$status" -eq 2 ]
  run "$pd" "" 1.0.0
  [ "$status" -eq 2 ]
  run "$pd" a b c
  [ "$status" -eq 2 ]
}
