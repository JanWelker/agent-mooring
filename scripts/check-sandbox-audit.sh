#!/usr/bin/env bash
# CI check: the npm lockfile of the OpenAPPA sandbox runtime has no published
# advisory, except those listed, with scope and expiry, in audit-exceptions.json.
#
# Usage: scripts/check-sandbox-audit.sh [--report <audit.json>] [<dir>]
#
# <dir> holds package-lock.json and audit-exceptions.json (default:
# modules/openappa/sandbox). The advisories come from `npm audit
# --package-lock-only --json`, which needs the registry; --report reads a saved
# result instead (for tests). TODAY (YYYY-MM-DD) overrides the date.
#
# Each advisory is matched by id, package and the exact locked version. A
# finding fails the check unless an unexpired exception names all three. An
# exception that expired, or that matches no finding any more, also fails:
# delete it (see modules/openappa/README.md, "Sandbox advisories").
# Findings that only name another package as vulnerable through a dependency
# (npm's "via" chain) are not listed; the advisory itself is.
#
# Exit 0 when the check passes, 1 on a finding or an audit that did not run,
# 2 on a usage error or a malformed exceptions file.
set -euo pipefail

report=""
dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --report)
      [ "$#" -ge 2 ] || {
        echo "usage: scripts/check-sandbox-audit.sh [--report <audit.json>] [<dir>]" >&2
        exit 2
      }
      report="$2"
      shift 2
      ;;
    -*)
      echo "usage: scripts/check-sandbox-audit.sh [--report <audit.json>] [<dir>]" >&2
      exit 2
      ;;
    *)
      [ -z "$dir" ] || {
        echo "usage: scripts/check-sandbox-audit.sh [--report <audit.json>] [<dir>]" >&2
        exit 2
      }
      dir="$1"
      shift
      ;;
  esac
done
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dir="${dir:-$here/modules/openappa/sandbox}"
today="${TODAY:-$(date -u +%F)}"
exceptions="$dir/audit-exceptions.json"

[ -f "$dir/package-lock.json" ] || {
  echo "check-sandbox-audit: $dir/package-lock.json does not exist" >&2
  exit 2
}
if [ -f "$exceptions" ]; then
  # Every entry names the advisory, package, locked version, reason and expiry.
  jq -e 'type == "array" and all(.[];
      (.advisory // "" | test("^GHSA(-[a-z0-9]{4}){3}$"))
      and (.package // "" | length > 0)
      and (.version // "" | test("^[0-9]+\\.[0-9]+\\.[0-9]+"))
      and (.reason // "" | length > 0)
      and (.expires // "" | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")))' "$exceptions" >/dev/null 2>&1 || {
    echo "check-sandbox-audit: $exceptions must be an array of {advisory, package, version, reason, expires (YYYY-MM-DD)}" >&2
    exit 2
  }
else
  exceptions="$(mktemp)"
  trap 'rm -f "$exceptions"' EXIT
  echo '[]' >"$exceptions"
fi

rc=0
if [ -n "$report" ]; then
  audit="$(cat "$report")"
else
  # npm also returns 1 for a successful report with advisories.
  audit="$(cd "$dir" && npm audit --package-lock-only --json --no-fund)" || rc=$?
fi
if [ "$rc" -gt 1 ] || ! jq -e --argjson rc "$rc" '
    .error == null and (.vulnerabilities | type == "object")
    and ($rc == 0 or (.vulnerabilities | length > 0))
  ' >/dev/null 2>&1 <<<"$audit"; then
  echo "check-sandbox-audit: npm audit did not return a report (registry unreachable or rate limited?); rerun the job" >&2
  jq -r '.error.summary // empty' <<<"$audit" >&2 2>/dev/null || true
  exit 1
fi

# One finding per advisory, package and locked version: "id package version severity title".
findings="$(jq -r --slurpfile lock "$dir/package-lock.json" '
  [.vulnerabilities[] | . as $v
   | .via[] | select(type == "object")
   | . as $a | $v.nodes[]
   | {id: ($a.url | split("/") | last), package: $a.name,
      version: ($lock[0].packages[.].version // "unknown"),
      severity: $a.severity, title: $a.title}]
  | unique | .[] | [.id, .package, .version, .severity, .title] | @tsv' <<<"$audit")"

status=0
declare -A matched=()
while IFS=$'\t' read -r id pkg ver sev title; do
  [ -n "$id" ] || continue
  exp="$(jq -r --arg i "$id" --arg p "$pkg" --arg v "$ver" \
    '[.[] | select(.advisory == $i and .package == $p and .version == $v)][0].expires // empty' "$exceptions")"
  if [ -z "$exp" ]; then
    echo "FAIL: $id $pkg@$ver ($sev): $title" >&2
    echo "      update the lockfile (npm update $pkg --package-lock-only in $dir), or add an exception with reason and expiry" >&2
    status=1
  elif [[ "$exp" < "$today" ]]; then
    matched["$id $pkg $ver"]=1
    echo "FAIL: exception for $id $pkg@$ver expired on $exp: $title" >&2
    status=1
  else
    matched["$id $pkg $ver"]=1
    echo "excepted until $exp: $id $pkg@$ver ($sev): $title"
  fi
done <<<"$findings"

while IFS=$'\t' read -r id pkg ver; do
  [ -n "$id" ] || continue
  if [ -z "${matched["$id $pkg $ver"]:-}" ]; then
    echo "FAIL: exception for $id $pkg@$ver matches no finding; remove it from $exceptions" >&2
    status=1
  fi
done < <(jq -r '.[] | [.advisory, .package, .version] | @tsv' "$exceptions")

[ "$status" -eq 0 ] && echo "check-sandbox-audit: ok"
exit "$status"
