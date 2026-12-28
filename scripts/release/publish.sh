#!/usr/bin/env bash
# The publish steps of the release workflow, each safe to re-run: what
# exists and matches is kept, what is confirmed absent is created and then
# checked, and anything else (a mismatch, a failed lookup) stops with exit 1
# without touching the existing artifact.
#
# Usage:
#   publish.sh sign <ref>
#       Signs <ref> unless it carries a signature of the workflow.
#   publish.sh attest <ref> <type> <predicate-file> [<trivy-report>]
#       Attests <ref> with the predicate unless an attestation of <type>
#       verifies. For vuln, check the payload and compare new attestations
#       with the supplied Trivy report.
#   publish.sh tag-image <image> <version> <digest>
#       Points <image>:<version> at <digest>. An existing tag must already
#       point there.
#   publish.sh chart <chart-dir> <version> <agent-digest> <tls-digest> <work-dir>
#       Packages the chart with both digests pinned and the version set, and
#       pushes it to $CHART_REGISTRY unless that version exists. An existing
#       chart is reused only when its contents equal the package (file
#       contents compared, tar timestamps ignored) and its version and both
#       pins are the expected ones. Prints the chart's digest.
#   publish.sh git-tag <version> <commit>
#       Creates and pushes the git tag <version> on <commit> unless the
#       remote has it. An existing tag must point at <commit>.
#   publish.sh gh-release <version> <notes-file>
#       Creates the GitHub release of the existing tag unless it exists.
#
# Environment:
#   CERT_IDENTITY_REGEXP, CERT_OIDC_ISSUER   identity of the release workflow
#   CHART_REGISTRY                           oci:// registry of the chart
#   GIT_REMOTE                               remote for git-tag (default origin)
#
# Exit 2 on bad usage.
set -euo pipefail

# shellcheck source=scripts/release/registry.sh
. "$(dirname "${BASH_SOURCE[0]}")/registry.sh"

CERT_IDENTITY_REGEXP="${CERT_IDENTITY_REGEXP:-^https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main$}"
CERT_OIDC_ISSUER="${CERT_OIDC_ISSUER:-https://token.actions.githubusercontent.com}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
CHART_NAME="agent-mooring"

usage() {
  sed -n '/^# Usage:/,/^# Environment:/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
  exit 2
}

die() {
  echo "publish: $*" >&2
  exit 1
}

# found <rc> <what>: true for 0 (exists), false for 1 (confirmed absent);
# stops on any other status of a lookup (registry.sh). Runs in the main
# shell, never in $(...), so the stop is not mistaken for an absence.
found() {
  case "$1" in
    0 | 1) return "$1" ;;
    *) die "cannot tell whether ${2} exists; re-run the job when it can be looked up" ;;
  esac
}

cmd_sign() {
  [ "$#" -eq 1 ] || usage
  local ref="$1" rc=0
  signed "$ref" || rc=$?
  if found "$rc" "a signature of ${ref}"; then
    echo "skip: ${ref} is signed"
    return
  fi
  cosign sign --yes "$ref"
  rc=0
  signed "$ref" || rc=$?
  found "$rc" "a signature of ${ref}" || die "${ref}: no verifiable signature after signing"
  echo "signed: ${ref}"
}

check_attestation() {
  if [ "$2" = vuln ]; then
    "$(dirname "${BASH_SOURCE[0]}")/vuln-report.sh" verify "$1" ${3:+"$3"}
  else
    signed "$1" "$2" >/dev/null
  fi
}

cmd_attest() {
  [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || usage
  local ref="$1" type="$2" predicate="$3" rc=0
  if [ "$type" = vuln ]; then
    [ -s "${4:-}" ] || die "vuln attestation requires the original report"
  fi
  check_attestation "$ref" "$type" || rc=$?
  if found "$rc" "a ${type} attestation of ${ref}"; then
    echo "skip: ${ref} has a ${type} attestation"
    return
  fi
  [ -s "$predicate" ] || die "${predicate}: empty or missing"
  cosign attest --yes --type "$type" --predicate "$predicate" "$ref"
  rc=0
  check_attestation "$ref" "$type" "${4:-}" || rc=$?
  found "$rc" "a ${type} attestation of ${ref}" ||
    die "${ref}: no verifiable ${type} attestation after attesting"
  echo "attested: ${ref} (${type})"
}

cmd_tag_image() {
  [ "$#" -eq 3 ] || usage
  local image="$1" version="$2" digest="$3" current rc=0
  [[ "$digest" =~ $DIGEST_RE ]] || die "not a digest: ${digest}"
  current="$(image_digest "${image}:${version}")" || rc=$?
  if found "$rc" "${image}:${version}"; then
    [ "$current" = "$digest" ] || die "${image}:${version} exists as ${current}, not ${digest}; not retagging"
    echo "skip: ${image}:${version} is ${digest}"
    return
  fi
  docker buildx imagetools create -t "${image}:${version}" "${image}@${digest}"
  rc=0
  current="$(image_digest "${image}:${version}")" || rc=$?
  found "$rc" "${image}:${version}" || die "${image}:${version}: missing after tagging"
  [ "$current" = "$digest" ] || die "${image}:${version} is ${current} after tagging, not ${digest}"
  echo "tagged: ${image}:${version} = ${digest}"
}

# chart_pull <ref> <version> <dir>: pulls into an emptied <dir> and prints
# the digest. Returns 1 when the registry has no such version, 3 on failure.
chart_pull() {
  local ref="$1" version="$2" dir="$3" out rc=0 digest
  rm -rf "$dir" && mkdir -p "$dir" || return 3
  out="$dir.log"
  helm pull "$ref" --version "$version" -d "$dir" >"$out" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    grep -qE "$REGISTRY_ABSENT_RE" "$out" && return 1
    registry_err "$out" "${ref} ${version}"
    return 3
  fi
  digest="$(awk '/^Digest:/ {print $2}' "$out" | tail -n 1)"
  if [[ ! "$digest" =~ $DIGEST_RE ]] || [ ! -f "${dir}/${CHART_NAME}-${version}.tgz" ]; then
    registry_err "$out" "${ref} ${version}: no digest or no package in helm's output"
    return 3
  fi
  echo "$digest"
}

# chart_matches <expected.tgz> <existing.tgz> <version> <agent> <tls> <dir>:
# whether the packages hold the same files with the same contents, and the
# existing one has the version and both pins.
chart_matches() {
  local expected="$1" existing="$2" version="$3" agent="$4" tls="$5" dir="$6" c ok=0
  rm -rf "$dir" && mkdir -p "$dir/expected" "$dir/existing" || return 1
  tar -xzf "$expected" -C "$dir/expected" || return 1
  # Helm packages ordinary files only. Reject links and duplicate entries
  # before comparing a registry package to the one we built.
  tar -tvzf "$existing" | awk '$1 !~ /^[-d]/ {exit 1}' || return 1
  tar -xkozf "$existing" -C "$dir/existing" || return 1
  c="$dir/existing/${CHART_NAME}"
  if [ "$(yq '.version' "$c/Chart.yaml")" != "$version" ] ||
    [ "$(yq '.appVersion' "$c/Chart.yaml")" != "$version" ]; then
    echo "existing chart: version or appVersion is not ${version}" >&2
    ok=1
  fi
  if [ "$(yq '.image.digest' "$c/values.yaml")" != "$agent" ] ||
    [ "$(yq '.tls.image.digest' "$c/values.yaml")" != "$tls" ]; then
    echo "existing chart: image pins are not ${agent} and ${tls}" >&2
    ok=1
  fi
  if ! diff -qr "$dir/expected" "$dir/existing" >"$dir/diff.txt" 2>&1; then
    echo "existing chart: contents differ from the package of this run:" >&2
    head -n 40 "$dir/diff.txt" | sed 's/^/  /' >&2
    ok=1
  fi
  return "$ok"
}

cmd_chart() {
  [ "$#" -eq 5 ] || usage
  local src="$1" version="$2" agent="$3" tls="$4" work="$5"
  local ref="${CHART_REGISTRY:?CHART_REGISTRY is not set}/${CHART_NAME}" pkg digest pushed rc=0
  [[ "$agent" =~ $DIGEST_RE ]] || die "not a digest: ${agent}"
  [[ "$tls" =~ $DIGEST_RE ]] || die "not a digest: ${tls}"
  rm -rf "$work" && mkdir -p "$work/src" "$work/dist"
  cp -R "$src" "$work/src/${CHART_NAME}"
  yq -i ".image.digest = \"${agent}\" | .tls.image.digest = \"${tls}\"" "$work/src/${CHART_NAME}/values.yaml"
  helm package "$work/src/${CHART_NAME}" --version "$version" --app-version "$version" -d "$work/dist" >&2
  pkg="$work/dist/${CHART_NAME}-${version}.tgz"

  digest="$(chart_pull "$ref" "$version" "$work/pulled")" || rc=$?
  if found "$rc" "${ref} ${version}"; then
    chart_matches "$pkg" "$work/pulled/${CHART_NAME}-${version}.tgz" "$version" "$agent" "$tls" "$work/cmp" ||
      die "${ref} ${version} exists with other contents; not reusing it"
    echo "skip: ${ref} ${version} exists as ${digest} and matches" >&2
    echo "$digest"
    return
  fi

  helm push "$pkg" "$CHART_REGISTRY" >"$work/push.log" 2>&1 || {
    registry_err "$work/push.log" "helm push ${pkg}"
    die "pushing ${ref} ${version} failed"
  }
  cat "$work/push.log" >&2
  pushed="$(awk '/^Digest:/ {print $2}' "$work/push.log" | tail -n 1)"
  [[ "$pushed" =~ $DIGEST_RE ]] || die "no chart digest in helm push's output"
  # The version must now resolve to what was pushed, with these contents.
  rc=0
  digest="$(chart_pull "$ref" "$version" "$work/pulled")" || rc=$?
  found "$rc" "${ref} ${version}" || die "${ref} ${version}: missing after the push"
  [ "$digest" = "$pushed" ] || die "${ref} ${version} is ${digest} after the push, not ${pushed}"
  chart_matches "$pkg" "$work/pulled/${CHART_NAME}-${version}.tgz" "$version" "$agent" "$tls" "$work/cmp" ||
    die "${ref} ${version}: contents differ after the push"
  echo "pushed: ${ref} ${version} = ${digest}" >&2
  echo "$digest"
}

# remote_tag <version>: prints the commit the remote tag points at (peeled).
# Returns 1 when the remote has no such tag, 3 when ls-remote fails.
remote_tag() {
  local v="$1" out target
  out="$(git ls-remote --tags "$GIT_REMOTE" "refs/tags/${v}" "refs/tags/${v}^{}")" || {
    echo "lookup failed: git ls-remote ${GIT_REMOTE} refs/tags/${v}" >&2
    return 3
  }
  [ -n "$out" ] || return 1
  target="$(awk -v r="refs/tags/${v}^{}" '$2 == r {print $1}' <<<"$out")"
  [ -n "$target" ] || target="$(awk -v r="refs/tags/${v}" '$2 == r {print $1}' <<<"$out")"
  [ -n "$target" ] || return 1
  echo "$target"
}

cmd_git_tag() {
  [ "$#" -eq 2 ] || usage
  local v="$1" commit target rc=0
  commit="$(git rev-parse --verify "${2}^{commit}")" || die "not a commit: $2"
  target="$(remote_tag "$v")" || rc=$?
  if found "$rc" "tag ${v} on ${GIT_REMOTE}"; then
    [ "$target" = "$commit" ] || die "tag ${v} points at ${target}, not ${commit}"
    echo "skip: tag ${v} is ${commit}"
    return
  fi
  git tag -f "$v" "$commit" >/dev/null
  git push "$GIT_REMOTE" "refs/tags/${v}"
  rc=0
  target="$(remote_tag "$v")" || rc=$?
  found "$rc" "tag ${v} on ${GIT_REMOTE}" || die "tag ${v}: missing after the push"
  [ "$target" = "$commit" ] || die "tag ${v} points at ${target} after the push, not ${commit}"
  echo "tagged: ${v} = ${commit}"
}

# release_exists <version>: 0 exists, 1 not found, 3 failed.
release_exists() {
  local err rc=0
  err="$(registry_tmp)"
  gh release view "$1" --json tagName >/dev/null 2>"$err" || rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$err"
    return 0
  fi
  if grep -qE '^release not found$|HTTP 404' "$err"; then
    rm -f "$err"
    return 1
  fi
  registry_err "$err" "gh release view $1"
  rm -f "$err"
  return 3
}

cmd_gh_release() {
  [ "$#" -eq 2 ] || usage
  local v="$1" notes="$2" rc=0
  release_exists "$v" || rc=$?
  if found "$rc" "GitHub release ${v}"; then
    echo "skip: release ${v} exists"
    return
  fi
  gh release create "$v" --title "$v" --notes-file "$notes" --verify-tag
  rc=0
  release_exists "$v" || rc=$?
  found "$rc" "GitHub release ${v}" || die "release ${v}: missing after creating it"
  echo "released: ${v}"
}

main() {
  [ "$#" -ge 1 ] || usage
  local cmd="$1"
  shift
  case "$cmd" in
    sign) cmd_sign "$@" ;;
    attest) cmd_attest "$@" ;;
    tag-image) cmd_tag_image "$@" ;;
    chart) cmd_chart "$@" ;;
    git-tag) cmd_git_tag "$@" ;;
    gh-release) cmd_gh_release "$@" ;;
    *) usage ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
