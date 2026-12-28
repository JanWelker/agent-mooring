#!/usr/bin/env bash
# The vulnerability report of a release: a Trivy JSON report wrapped in the
# Cosign `vuln` predicate, and the checks that tell a valid report from an
# absent or malformed one.
#
# Usage:
#   vuln-report.sh check <report.json>       exit 0 when the file is a Trivy JSON report
#   vuln-report.sh count <report.json>       distinct fixable HIGH and CRITICAL findings
#   vuln-report.sh predicate <report.json>   the Cosign vuln predicate for `cosign attest --type vuln`
#   vuln-report.sh verify <ref> [<report.json>]
#                                            exit 0 when <ref> has a verified vuln attestation
#                                            whose scanner.result is a Trivy JSON report (and,
#                                            with <report.json>, equals that report)
#
# `cosign attest --type vuln` decodes the predicate file into Cosign's
# vulnerability predicate (invocation, scanner, metadata) and drops every
# other key, so a raw Trivy report becomes an empty predicate with
# `scanner.result: null`. `predicate` writes the documented shape instead:
# the raw report in `scanner.result`, the Trivy and database versions from
# `trivy version --format json`, and the report's CreatedAt as the scan
# time. A report without findings is valid (no or empty Results); null, a
# non-object or a report without SchemaVersion 2 and ArtifactName is not.
#
# Environment:
#   CERT_IDENTITY_REGEXP   signer identity of the release workflow
#   CERT_OIDC_ISSUER       OIDC issuer of that identity
#   GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID, GITHUB_WORKFLOW_REF
#                          recorded as the predicate's invocation when set
#
# Exit 2 on bad usage, 1 on an absent, malformed or mismatched report,
# 3 when verification failed for another reason.
set -euo pipefail

# shellcheck source=scripts/release/registry.sh
. "$(dirname "${BASH_SOURCE[0]}")/registry.sh"

CERT_IDENTITY_REGEXP="${CERT_IDENTITY_REGEXP:-^https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main$}"
CERT_OIDC_ISSUER="${CERT_OIDC_ISSUER:-https://token.actions.githubusercontent.com}"
VULN_PREDICATE_TYPE=https://cosign.sigstore.dev/attestation/vuln/v1

# jq definitions shared by every subcommand.
# shellcheck disable=SC2016 # jq variables, not shell ones
JQ_DEFS='
def strings($keys): . as $o | all($keys[]; ($o[.] | type) == "string");
def valid_report:
  type == "object"
  and .SchemaVersion == 2
  and (.ArtifactName | type == "string" and length > 0)
  and (has("Results") == false or (.Results | type) == "array")
  and all((.Results // [])[];
    type == "object"
    and (.Target | type) == "string"
    and (has("Vulnerabilities") == false or (.Vulnerabilities | type) == "array")
    and all((.Vulnerabilities // [])[];
      type == "object"
      and strings(["VulnerabilityID", "PkgName", "InstalledVersion", "Severity"])));
def fixable:
  [(.Results // [])[] | (.Vulnerabilities // [])[]
    | select(.Severity == "HIGH" or .Severity == "CRITICAL")
    | select((.FixedVersion // "") != "")
    | [.VulnerabilityID, .PkgName, .InstalledVersion]]
  | unique | length;
'

usage() {
  echo "usage: vuln-report.sh check|count|predicate <report.json> | verify <ref> [<report.json>]" >&2
  exit 2
}

# check <file>: the file is one Trivy JSON report.
check() {
  if ! jq -e -s "${JQ_DEFS} length == 1 and (.[0] | valid_report)" "$1" >/dev/null 2>&1; then
    echo "vuln-report: $1 is not a Trivy JSON report" >&2
    return 1
  fi
}

count() {
  check "$1"
  jq "${JQ_DEFS} fixable" "$1"
}

predicate() {
  local report="$1" version invocation
  check "$report"
  if ! jq -e '(.CreatedAt | type) == "string" and .CreatedAt != ""' "$report" >/dev/null; then
    echo "vuln-report: $report has no CreatedAt" >&2
    return 1
  fi
  version="$(trivy version --format json)"
  if ! jq -e '(.Version | type) == "string" and .Version != ""' <<<"$version" >/dev/null 2>&1; then
    echo "vuln-report: no version from trivy version --format json" >&2
    return 1
  fi
  invocation="$(jq -c -n \
    --arg server "${GITHUB_SERVER_URL:-}" --arg repo "${GITHUB_REPOSITORY:-}" \
    --arg run "${GITHUB_RUN_ID:-}" --arg wf "${GITHUB_WORKFLOW_REF:-}" \
    '{parameters: null,
      uri: (if $server != "" and $repo != "" and $run != "" then "\($server)/\($repo)/actions/runs/\($run)" else "" end),
      event_id: $run,
      "builder.id": (if $server != "" and $wf != "" then "\($server)/\($wf)" else "" end)}')"
  jq -c --argjson v "$version" --argjson inv "$invocation" '{
    invocation: $inv,
    scanner: {
      uri: "pkg:github/aquasecurity/trivy@\($v.Version)",
      version: $v.Version,
      db: {uri: "", version: ($v.VulnerabilityDB.UpdatedAt // "")},
      result: .
    },
    metadata: {scanStartedOn: .CreatedAt, scanFinishedOn: .CreatedAt}
  }' "$report"
}

# The in-toto statements of the verified vuln attestations of <ref>, one per
# line; empty when cosign verifies none. cosign prints one DSSE envelope per
# line; newer bundles nest it.
statements() {
  local out rc=0
  out="$(signed "$1" vuln)" || rc=$?
  case "$rc" in
    0) ;;
    1) return 0 ;;
    *) return 3 ;;
  esac
  # A line that is no envelope counts as a malformed attestation.
  jq -R -r 'try (fromjson | .payload // .dsseEnvelope.payload // "") catch ""
    | if type == "string" then . else "" end' <<<"$out" |
    while IFS= read -r payload; do
      [ -n "$payload" ] || {
        echo null
        continue
      }
      base64 -d <<<"$payload" 2>/dev/null | jq -c . 2>/dev/null || echo null
    done
}

verify() {
  local ref="$1" report="${2:-}" all valid
  if [ -n "$report" ]; then
    check "$report"
  fi
  all="$(statements "$ref")"
  if [ -z "$all" ]; then
    echo "vuln-report: no verified vuln attestation on ${ref}" >&2
    return 1
  fi
  valid="$(jq -c --arg t "$VULN_PREDICATE_TYPE" "${JQ_DEFS}"'
    select(type == "object" and .predicateType == $t
      and (.predicate.scanner.result | valid_report))
    | .predicate.scanner.result' <<<"$all")"
  if [ -z "$valid" ]; then
    echo "vuln-report: the vuln attestations on ${ref} hold no Trivy report (malformed)" >&2
    return 1
  fi
  # Real image reports can exceed the kernel's limit on a single argument.
  if [ -n "$report" ] && ! jq -e -n --slurpfile want "$report" 'any(inputs; . == $want[0])' <<<"$valid" >/dev/null; then
    echo "vuln-report: no vuln attestation on ${ref} matches ${report}" >&2
    return 1
  fi
  echo "vuln-report: ${ref} has a valid vuln report, $(head -n 1 <<<"$valid" | jq "${JQ_DEFS} fixable") fixable HIGH and CRITICAL" >&2
}

main() {
  case "${1:-}:$#" in
    check:2) check "$2" ;;
    count:2) count "$2" ;;
    predicate:2) predicate "$2" ;;
    verify:2 | verify:3)
      [ -n "$2" ] || usage
      verify "$2" "${3:-}"
      ;;
    *) usage ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
