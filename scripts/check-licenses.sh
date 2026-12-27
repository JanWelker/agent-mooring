#!/usr/bin/env bash
# CI check: every license in the image's SPDX SBOM is on the allow list, and
# the image holds no baked files.
#
# Usage: scripts/check-licenses.sh <image>
#
# The image must be in a registry with its SBOM attestation (docker buildx
# build --sbom=true --push). A package passes when its license expression
# (licenseConcluded, else licenseDeclared) is satisfied by the allow list in
# scripts/licenses-allowed.txt: in every AND part at least one OR choice is
# allowed; `X WITH exception` counts as X. A package-specific entry must
# match the exact name, version and full expression. Packages without a license
# (NOASSERTION, NONE, empty) are listed but do not fail the check.
# Public builds never set MOORING_BAKE, so /opt/mooring/baked must not exist.
#
# Exit 0 when the check passes, 1 on a finding, 2 on a usage error.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: scripts/check-licenses.sh <image>" >&2
  exit 2
fi
image="$1"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
allowed="$(grep -vE '^[[:space:]]*(#|$)' "$here/licenses-allowed.txt")"

sbom="$(docker buildx imagetools inspect --format '{{json .SBOM}}' "$image")"
# One SBOM, or one per platform; take the packages of all.
packages="$(jq -c '[.. | objects | select(has("packages") and has("spdxVersion")) | .packages[]]
  | map({name: (.name // "?"), version: (.versionInfo // ""),
         license: ((.licenseConcluded // "") as $c
           | if $c == "" or $c == "NOASSERTION" or $c == "NONE" then (.licenseDeclared // "") else $c end)})
  | unique' <<<"$sbom")"
total="$(jq length <<<"$packages")"
if [ "$total" -eq 0 ]; then
  echo "check-licenses: no SPDX packages in the SBOM of $image" >&2
  exit 1
fi

is_allowed() {
  grep -qxF -- "$1" <<<"$allowed"
}

# satisfied <expression>
satisfied() {
  local expr part choice ok
  expr="${1//(/ }"
  expr="${expr//)/ }"
  expr="$(sed -E 's/[[:space:]]+WITH[[:space:]]+[^[:space:]]+//g' <<<"$expr")"
  while IFS= read -r part; do
    ok=false
    while IFS= read -r choice; do
      choice="${choice//[[:space:]]/}"
      [ -n "$choice" ] || continue
      if is_allowed "$choice"; then
        ok=true
        break
      fi
    done <<<"${part// OR /$'\n'}"
    [ "$ok" = true ] || return 1
  done <<<"${expr// AND /$'\n'}"
  return 0
}

failed=0
unknown=0
while IFS=$'\t' read -r name version license; do
  case "$license" in
    "" | NOASSERTION | NONE)
      unknown=$((unknown + 1))
      echo "check-licenses: no license recorded: $name $version"
      continue
      ;;
  esac
  if ! satisfied "$license" && ! is_allowed "$name $version $license"; then
    echo "check-licenses: not allowed: $name $version ($license)" >&2
    failed=$((failed + 1))
  fi
done < <(jq -r '.[] | [.name, (if .version == "" then "-" else .version end), .license] | @tsv' <<<"$packages")

if docker run --rm --entrypoint ls "$image" /opt/mooring/baked >/dev/null 2>&1; then
  echo "check-licenses: $image contains /opt/mooring/baked; public images bake nothing" >&2
  failed=$((failed + 1))
fi

echo "check-licenses: $total packages, $unknown without a license, $failed finding(s)"
[ "$failed" -eq 0 ]
