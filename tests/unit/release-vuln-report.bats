#!/usr/bin/env bats
# scripts/release/vuln-report.sh check|count|predicate|verify with the trivy
# stub (`trivy version --format json`) and the cosign stub (the verified
# attestations, from a file through STUB_COSIGN_MAP).
#
#   check: a report with findings, without Results, with empty Results    exit 0
#   check: null, {}, an array, no JSON, an empty file, two documents,
#          a finding without VulnerabilityID                              exit 1
#   count                          distinct fixable HIGH and CRITICAL (two-finding fixture: 2)
#   predicate                      keys of Cosign's vuln predicate, scanner.result is the raw report,
#                                  Trivy and database versions, CreatedAt, run as invocation
#   predicate through cosign       survives Cosign's decoding; a raw report does not (result null)
#   predicate, bad input           malformed report or no CreatedAt: exit 1, trivy not run;
#                                  trivy version fails: exit 1
#   verify, round trip             attested predicate verifies, equals the report it came from
#   verify, other report           exit 1 "matches"
#   verify, empty report           valid, 0 fixable
#   verify, older releases         only a malformed attestation: exit 1 "malformed";
#                                  with a valid one beside it: exit 0
#   verify, nested bundle          dsseEnvelope.payload is read
#   verify, nothing verified       exit 1 "no verified vuln attestation"
#   verify, cosign arguments       --type vuln, identity regexp and issuer from the environment
#   usage                          exit 2

bats_require_minimum_version 1.5.0
load helpers

setup() {
  setup_env
  vr="$REPO_ROOT/scripts/release/vuln-report.sh"
  export CERT_IDENTITY_REGEXP='^https://example/wf@main$' CERT_OIDC_ISSUER=https://issuer.example
  export STUB_COSIGN_MAP="$BATS_TEST_TMPDIR/cosign.map"
  export STUB_TRIVY_MAP="$BATS_TEST_TMPDIR/trivy.map"
  jq -n '{Version: "0.77.0", VulnerabilityDB: {Version: 2, UpdatedAt: "2026-12-28T00:00:00Z"}}' >"$BATS_TEST_TMPDIR/version.json"
  echo "version --format json|$BATS_TEST_TMPDIR/version.json" >"$STUB_TRIVY_MAP"
  : >"$STUB_COSIGN_MAP"
}

# report <severity:fixed:id>...: a Trivy JSON report; no argument, no Results.
report() {
  local v out='[]'
  for v in "$@"; do
    IFS=: read -r sev fixed id <<<"$v"
    out="$(jq -c --arg s "$sev" --arg f "$fixed" --arg i "$id" \
      '. + [{VulnerabilityID: $i, PkgName: "pkg", InstalledVersion: "1", Severity: $s, FixedVersion: $f}]' <<<"$out")"
  done
  jq -c '{SchemaVersion: 2, CreatedAt: "2026-12-28T05:37:01.5Z", ArtifactName: "img", ArtifactType: "container_image",
    Metadata: {ImageConfig: {os: "linux", architecture: "amd64"}}}
    + (if length == 0 then {} else {Results: [{Target: "img (wolfi)", Class: "os-pkgs", Vulnerabilities: .}]} end)' <<<"$out"
}

two_findings() {
  report HIGH:2:CVE-1 CRITICAL:3:CVE-2
}

# as_cosign: the predicate on stdin as `cosign attest --type vuln` stores it
# (Go's json.Unmarshal into CosignVulnPredicate: unknown keys dropped).
as_cosign() {
  jq -c '{
    invocation: {parameters: .invocation.parameters, uri: (.invocation.uri // ""),
      event_id: (.invocation.event_id // ""), "builder.id": (.invocation["builder.id"] // "")},
    scanner: {uri: (.scanner.uri // ""), version: (.scanner.version // ""),
      db: {uri: (.scanner.db.uri // ""), version: (.scanner.db.version // "")}, result: .scanner.result},
    metadata: {scanStartedOn: (.metadata.scanStartedOn // "0001-01-01T00:00:00Z"),
      scanFinishedOn: (.metadata.scanFinishedOn // "0001-01-01T00:00:00Z")}}'
}

# envelope <predicate json> [nested]: one line of `cosign verify-attestation`.
envelope() {
  local payload
  payload="$(jq -c -n --argjson p "$1" '{_type: "https://in-toto.io/Statement/v0.1",
    predicateType: "https://cosign.sigstore.dev/attestation/vuln/v1",
    subject: [{name: "img", digest: {sha256: "abc"}}], predicate: $p}' | base64 -w0)"
  if [ "${2:-}" = nested ]; then
    jq -c -n --arg p "$payload" '{dsseEnvelope: {payload: $p}}'
  else
    jq -c -n --arg p "$payload" '{payloadType: "application/vnd.in-toto+json", payload: $p}'
  fi
}

# attested <report json>: the predicate the workflow attests, as cosign stores it.
attested() {
  printf '%s\n' "$1" >"$BATS_TEST_TMPDIR/r.json"
  "$vr" predicate "$BATS_TEST_TMPDIR/r.json" | as_cosign
}

# attestations <envelope line>...: what cosign verifies on img@sha256:abc.
attestations() {
  printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/att"
  echo "img@sha256:abc|$BATS_TEST_TMPDIR/att" >"$STUB_COSIGN_MAP"
}

@test "check accepts reports with and without findings" {
  two_findings >"$BATS_TEST_TMPDIR/a.json"
  run "$vr" check "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 0 ]
  report >"$BATS_TEST_TMPDIR/b.json"
  run "$vr" check "$BATS_TEST_TMPDIR/b.json"
  [ "$status" -eq 0 ]
  jq -c '. + {Results: [{Target: "t"}]}' "$BATS_TEST_TMPDIR/b.json" >"$BATS_TEST_TMPDIR/c.json"
  run "$vr" check "$BATS_TEST_TMPDIR/c.json"
  [ "$status" -eq 0 ]
  jq -c '. + {Results: []}' "$BATS_TEST_TMPDIR/b.json" >"$BATS_TEST_TMPDIR/d.json"
  run "$vr" check "$BATS_TEST_TMPDIR/d.json"
  [ "$status" -eq 0 ]
}

@test "check rejects what is not a Trivy report" {
  local f="$BATS_TEST_TMPDIR/bad.json" bad
  for bad in null '{}' '[]' 'not json' '' '{"SchemaVersion": 2}'; do
    printf '%s' "$bad" >"$f"
    run --separate-stderr "$vr" check "$f"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"is not a Trivy JSON report"* ]]
  done
  { two_findings && two_findings; } >"$f"
  run "$vr" check "$f"
  [ "$status" -eq 1 ]
  two_findings | jq -c 'del(.Results[0].Vulnerabilities[0].VulnerabilityID)' >"$f"
  run "$vr" check "$f"
  [ "$status" -eq 1 ]
  for bad in '.Results = false' '.Results = null' '.Results[0].Vulnerabilities = false'; do
    two_findings | jq -c "$bad" >"$f"
    run "$vr" check "$f"
    [ "$status" -eq 1 ]
  done
  run "$vr" check "$BATS_TEST_TMPDIR/missing.json"
  [ "$status" -eq 1 ]
}

@test "count is the distinct fixable HIGH and CRITICAL findings" {
  two_findings >"$BATS_TEST_TMPDIR/a.json"
  run --separate-stderr "$vr" count "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 0 ]
  [ "$output" = 2 ]
  report HIGH:2:CVE-1 HIGH:2:CVE-1 MEDIUM:1:CVE-3 LOW:1:CVE-4 CRITICAL::CVE-5 >"$BATS_TEST_TMPDIR/b.json"
  run --separate-stderr "$vr" count "$BATS_TEST_TMPDIR/b.json"
  [ "$output" = 1 ]
  report >"$BATS_TEST_TMPDIR/c.json"
  run --separate-stderr "$vr" count "$BATS_TEST_TMPDIR/c.json"
  [ "$output" = 0 ]
  echo null >"$BATS_TEST_TMPDIR/d.json"
  run --separate-stderr "$vr" count "$BATS_TEST_TMPDIR/d.json"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "predicate is Cosign's vuln predicate around the raw report" {
  two_findings >"$BATS_TEST_TMPDIR/a.json"
  export GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=42
  export GITHUB_WORKFLOW_REF=o/r/.github/workflows/release.yml@refs/heads/main
  run --separate-stderr "$vr" predicate "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/p.json"
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" 'keys | join(",")')" = invocation,metadata,scanner ]
  jq -e --slurpfile r "$BATS_TEST_TMPDIR/a.json" '.scanner.result == $r[0]' "$BATS_TEST_TMPDIR/p.json"
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .scanner.uri)" = pkg:github/aquasecurity/trivy@0.77.0 ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .scanner.version)" = 0.77.0 ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .scanner.db.version)" = 2026-12-28T00:00:00Z ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .metadata.scanStartedOn)" = 2026-12-28T05:37:01.5Z ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .metadata.scanFinishedOn)" = 2026-12-28T05:37:01.5Z ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .invocation.uri)" = https://github.com/o/r/actions/runs/42 ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" .invocation.event_id)" = 42 ]
  [ "$(jqf "$BATS_TEST_TMPDIR/p.json" '.invocation["builder.id"]')" = https://github.com/o/r/.github/workflows/release.yml@refs/heads/main ]
  logged "trivy version --format json"
}

@test "the predicate survives cosign's decoding, a raw report does not" {
  two_findings >"$BATS_TEST_TMPDIR/a.json"
  "$vr" predicate "$BATS_TEST_TMPDIR/a.json" | as_cosign >"$BATS_TEST_TMPDIR/p.json"
  jq -e --slurpfile r "$BATS_TEST_TMPDIR/a.json" '.scanner.result == $r[0]' "$BATS_TEST_TMPDIR/p.json"
  as_cosign <"$BATS_TEST_TMPDIR/a.json" >"$BATS_TEST_TMPDIR/old.json"
  [ "$(jqf "$BATS_TEST_TMPDIR/old.json" .scanner.result)" = null ]
}

@test "predicate refuses a malformed report and a failed trivy" {
  echo null >"$BATS_TEST_TMPDIR/a.json"
  run --separate-stderr "$vr" predicate "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  two_findings | jq -c 'del(.CreatedAt)' >"$BATS_TEST_TMPDIR/b.json"
  run --separate-stderr "$vr" predicate "$BATS_TEST_TMPDIR/b.json"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"has no CreatedAt"* ]]
  [ "$(call_count trivy)" -eq 0 ]
  two_findings >"$BATS_TEST_TMPDIR/c.json"
  echo "version|-|1" >"$STUB_TRIVY_MAP"
  run --separate-stderr "$vr" predicate "$BATS_TEST_TMPDIR/c.json"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "verify round-trips the attested report" {
  attestations "$(envelope "$(attested "$(two_findings)")")"
  two_findings >"$BATS_TEST_TMPDIR/a.json"
  run --separate-stderr "$vr" verify img@sha256:abc "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"img@sha256:abc has a valid vuln report, 2 fixable HIGH and CRITICAL"* ]]
  run --separate-stderr "$vr" verify img@sha256:abc
  [ "$status" -eq 0 ]
  logged "cosign verify-attestation --type vuln --certificate-identity-regexp ^https://example/wf@main\$ --certificate-oidc-issuer https://issuer.example img@sha256:abc"
}

@test "verify compares a report larger than the single-argument limit" {
  local file="$BATS_TEST_TMPDIR/large.json"
  two_findings | jq '.Results[0].Vulnerabilities[0].Description = ("a" * 200000)' >"$file"
  "$vr" predicate "$file" | jq -c '{predicate: ., predicateType: "https://cosign.sigstore.dev/attestation/vuln/v1"} | {payload: (. | @base64)}' >"$BATS_TEST_TMPDIR/att"
  echo "img@sha256:abc|$BATS_TEST_TMPDIR/att" >"$STUB_COSIGN_MAP"
  run "$vr" verify img@sha256:abc "$file"
  [ "$status" -eq 0 ]
}

@test "verify with another report fails" {
  attestations "$(envelope "$(attested "$(two_findings)")")"
  report HIGH:2:CVE-1 >"$BATS_TEST_TMPDIR/a.json"
  run --separate-stderr "$vr" verify img@sha256:abc "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no vuln attestation on img@sha256:abc matches"* ]]
}

@test "verify accepts an empty report" {
  attestations "$(envelope "$(attested "$(report)")")"
  report >"$BATS_TEST_TMPDIR/a.json"
  run --separate-stderr "$vr" verify img@sha256:abc "$BATS_TEST_TMPDIR/a.json"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"0 fixable HIGH and CRITICAL"* ]]
}

@test "verify tells an older malformed report from a valid one" {
  local old
  old="$(envelope "$(two_findings | as_cosign)")"
  attestations "$old"
  run --separate-stderr "$vr" verify img@sha256:abc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hold no Trivy report (malformed)"* ]]
  attestations "$old" "$(envelope "$(attested "$(two_findings)")")"
  run --separate-stderr "$vr" verify img@sha256:abc
  [ "$status" -eq 0 ]
  attestations "not json" "$(envelope null)"
  run --separate-stderr "$vr" verify img@sha256:abc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"malformed"* ]]
}

@test "verify reads the nested bundle format" {
  attestations "$(envelope "$(attested "$(two_findings)")" nested)"
  run --separate-stderr "$vr" verify img@sha256:abc
  [ "$status" -eq 0 ]
}

@test "verify without a verified attestation fails" {
  echo "img@sha256:abc|-|1" >"$STUB_COSIGN_MAP"
  export STUB_COSIGN_ERR="Error: none of the attestations matched the predicate type: vuln, found: spdxjson"
  run --separate-stderr "$vr" verify img@sha256:abc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no verified vuln attestation on img@sha256:abc"* ]]
}

@test "a verification error is not evidence of an absent attestation" {
  echo "img@sha256:abc|-|1" >"$STUB_COSIGN_MAP"
  export STUB_COSIGN_ERR="Error: no matching attestations: certificate has expired"
  run "$vr" verify img@sha256:abc
  [ "$status" -eq 3 ]
  [[ "$output" == *"lookup failed"* ]]
}

@test "usage errors exit 2" {
  run "$vr"
  [ "$status" -eq 2 ]
  run "$vr" check
  [ "$status" -eq 2 ]
  run "$vr" count a b
  [ "$status" -eq 2 ]
  run "$vr" verify ""
  [ "$status" -eq 2 ]
  run "$vr" other x
  [ "$status" -eq 2 ]
}
