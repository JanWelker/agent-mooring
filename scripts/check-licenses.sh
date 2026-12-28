#!/usr/bin/env bash
# CI check: every license in the image's SPDX SBOM is on the allow list, and
# the image holds no baked files.
#
# Usage: scripts/check-licenses.sh <image>
#
# The image must be in a registry with its SBOM attestation (docker buildx
# build --sbom=true --push). A package passes when its license expression
# (licenseConcluded, else licenseDeclared) is satisfied by the allow list in
# scripts/licenses-allowed.txt, evaluated as an SPDX expression (AND binds
# tighter than OR, parentheses group, nesting works); `X WITH exception`
# counts as X, and an expression that does not parse is not allowed. A package-specific entry must
# match the exact name, version and full expression. Packages without a license
# (NOASSERTION, NONE, empty) are listed but do not fail the check.
# Public builds never set MOORING_BAKE, so /opt/mooring/baked must not exist;
# a container that cannot be inspected is a finding, not an absence.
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

# SPDX license expressions: `OR` binds looser than `AND`, `WITH` binds
# tightest, and parentheses group. satisfied <expression> parses the whole
# expression and fails closed: an expression that does not parse is not
# satisfied. An id is satisfied when it is on the allow list; `X WITH
# exception` counts as X.
TOKS=()
POS=0
PARSE_ERR=0
VAL=0

parse_primary() {
  local t="${TOKS[POS]:-}"
  if [ "$t" = "(" ]; then
    POS=$((POS + 1))
    parse_or
    if [ "${TOKS[POS]:-}" != ")" ]; then
      PARSE_ERR=1
      return
    fi
    POS=$((POS + 1))
  elif [ -z "$t" ] || [ "$t" = ")" ] || [[ "${t^^}" =~ ^(AND|OR|WITH)$ ]]; then
    PARSE_ERR=1
    VAL=0
    return
  else
    POS=$((POS + 1))
    if is_allowed "$t"; then VAL=1; else VAL=0; fi
  fi
  if [[ "${TOKS[POS]:-}" =~ ^[Ww][Ii][Tt][Hh]$ ]]; then
    POS=$((POS + 1))
    t="${TOKS[POS]:-}"
    if [ -z "$t" ] || [ "$t" = "(" ] || [ "$t" = ")" ]; then
      PARSE_ERR=1
      return
    fi
    POS=$((POS + 1))
  fi
}

parse_and() {
  local v
  parse_primary
  v=$VAL
  while [[ "${TOKS[POS]:-}" =~ ^[Aa][Nn][Dd]$ ]]; do
    POS=$((POS + 1))
    parse_primary
    [ "$v" -eq 1 ] && [ "$VAL" -eq 1 ] && v=1 || v=0
  done
  VAL=$v
}

parse_or() {
  local v
  parse_and
  v=$VAL
  while [[ "${TOKS[POS]:-}" =~ ^[Oo][Rr]$ ]]; do
    POS=$((POS + 1))
    parse_and
    [ "$v" -eq 1 ] || [ "$VAL" -eq 1 ] && v=1 || v=0
  done
  VAL=$v
}

satisfied() {
  local expr="$1"
  expr="${expr//(/ ( }"
  expr="${expr//)/ ) }"
  read -r -a TOKS <<<"$expr"
  POS=0
  PARSE_ERR=0
  VAL=0
  parse_or
  [ "$PARSE_ERR" -eq 0 ] && [ "$POS" -eq "${#TOKS[@]}" ] && [ "$VAL" -eq 1 ]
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

# `ls` exits 0 when the directory exists and 2 when it does not; any other
# status (docker could not run the image, no ls, ...) is no verified absence.
baked_rc=0
docker run --rm --entrypoint ls "$image" /opt/mooring/baked >/dev/null 2>&1 || baked_rc=$?
case "$baked_rc" in
  0)
    echo "check-licenses: $image contains /opt/mooring/baked; public images bake nothing" >&2
    failed=$((failed + 1))
    ;;
  2) ;;
  *)
    echo "check-licenses: could not inspect $image for /opt/mooring/baked (exit $baked_rc)" >&2
    failed=$((failed + 1))
    ;;
esac

echo "check-licenses: $total packages, $unknown without a license, $failed finding(s)"
[ "$failed" -eq 0 ]
