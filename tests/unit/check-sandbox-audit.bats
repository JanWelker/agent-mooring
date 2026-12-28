#!/usr/bin/env bats
# scripts/check-sandbox-audit.sh against a fixture lockfile and saved
# `npm audit --json` reports (no registry access).
#
#   no advisory                                  exit 0
#   new advisory without exception               exit 1, names id, package, version and the fix
#   advisory with an unexpired exception         exit 0, "excepted until"
#   exception expires today                      exit 0; the day after it fails, exit 1
#   exception for another version                exit 1 (scope is the exact locked version)
#   exception that matches no finding            exit 1, "matches no finding"
#   package flagged only through a dependency    not a finding of its own
#   no report from npm (offline)                 exit 1, "did not return a report"
#   malformed exceptions file, no lockfile       exit 2
#   the shipped lockfile and exceptions          every exception entry is complete, none expired at the audit date

load helpers

setup() {
  setup_env
  chk="$REPO_ROOT/scripts/check-sandbox-audit.sh"
  d="$BATS_TEST_TMPDIR/sbx"
  mkdir -p "$d"
  cat >"$d/package-lock.json" <<'JSON'
{"lockfileVersion": 3, "packages": {
  "": {"name": "fixture"},
  "node_modules/libfoo": {"version": "1.0.0"},
  "node_modules/libbar": {"version": "2.0.0"}}}
JSON
  export TODAY=2026-12-28
}

# report <package> <ghsa>...: an npm audit report with one advisory per id on
# <package>, plus an "app" entry that is vulnerable only through it.
report() {
  local pkg="$1" id via=""
  shift
  for id in "$@"; do
    via+="{\"name\":\"$pkg\",\"severity\":\"high\",\"title\":\"Fixture flaw\",\"url\":\"https://github.com/advisories/$id\"},"
  done
  cat >"$BATS_TEST_TMPDIR/audit.json" <<JSON
{"vulnerabilities": {
  "$pkg": {"name": "$pkg", "via": [${via%,}], "nodes": ["node_modules/$pkg"]},
  "app": {"name": "app", "via": ["$pkg"], "nodes": ["node_modules/app"]}}}
JSON
}

except() { # <advisory> <package> <version> <expires>
  cat >"$d/audit-exceptions.json" <<JSON
[{"advisory": "$1", "package": "$2", "version": "$3", "reason": "fixture", "expires": "$4"}]
JSON
}

run_check() { run "$chk" --report "$BATS_TEST_TMPDIR/audit.json" "$d"; }

@test "no advisory passes" {
  echo '{"vulnerabilities": {}}' >"$BATS_TEST_TMPDIR/audit.json"
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"check-sandbox-audit: ok"* ]]
}

@test "a new advisory fails and names what to do" {
  report libfoo GHSA-aaaa-bbbb-cccc
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: GHSA-aaaa-bbbb-cccc libfoo@1.0.0 (high): Fixture flaw"* ]]
  [[ "$output" == *"npm update libfoo --package-lock-only"* ]]
}

@test "one exception does not cover a second advisory of the package" {
  report libfoo GHSA-aaaa-bbbb-cccc GHSA-dddd-eeee-ffff
  except GHSA-aaaa-bbbb-cccc libfoo 1.0.0 2027-01-31
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"excepted until 2027-01-31: GHSA-aaaa-bbbb-cccc"* ]]
  [[ "$output" == *"FAIL: GHSA-dddd-eeee-ffff libfoo@1.0.0"* ]]
}

@test "an unexpired exception passes" {
  report libfoo GHSA-aaaa-bbbb-cccc
  except GHSA-aaaa-bbbb-cccc libfoo 1.0.0 2027-01-31
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"excepted until 2027-01-31: GHSA-aaaa-bbbb-cccc libfoo@1.0.0"* ]]
}

@test "an exception lasts through its expiry day and fails the day after" {
  report libfoo GHSA-aaaa-bbbb-cccc
  except GHSA-aaaa-bbbb-cccc libfoo 1.0.0 2026-12-28
  run_check
  [ "$status" -eq 0 ]
  TODAY=2026-12-29 run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"exception for GHSA-aaaa-bbbb-cccc libfoo@1.0.0 expired on 2026-12-28"* ]]
}

@test "an exception for another locked version does not apply" {
  report libfoo GHSA-aaaa-bbbb-cccc
  except GHSA-aaaa-bbbb-cccc libfoo 0.9.0 2027-01-31
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: GHSA-aaaa-bbbb-cccc libfoo@1.0.0"* ]]
  [[ "$output" == *"exception for GHSA-aaaa-bbbb-cccc libfoo@0.9.0 matches no finding"* ]]
}

@test "an exception for a fixed advisory fails until it is removed" {
  echo '{"vulnerabilities": {}}' >"$BATS_TEST_TMPDIR/audit.json"
  except GHSA-aaaa-bbbb-cccc libfoo 1.0.0 2027-01-31
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"matches no finding; remove it"* ]]
}

@test "a package vulnerable only through a dependency is not a finding" {
  report libfoo GHSA-aaaa-bbbb-cccc
  except GHSA-aaaa-bbbb-cccc libfoo 1.0.0 2027-01-31
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" != *"app@"* ]]
}

@test "an audit without a report fails and says to rerun" {
  echo '{"error": {"summary": "request to the registry failed"}}' >"$BATS_TEST_TMPDIR/audit.json"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not return a report"* ]]
  [[ "$output" == *"request to the registry failed"* ]]
}

@test "without --report npm audit runs in the directory" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\npwd >"%s/npm.pwd"\necho "$*" >"%s/npm.args"\necho "{\\"vulnerabilities\\": {}}"\n' \
    "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" >"$BATS_TEST_TMPDIR/bin/npm"
  chmod +x "$BATS_TEST_TMPDIR/bin/npm"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$chk" "$d"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/npm.pwd")" = "$d" ]
  [[ "$(cat "$BATS_TEST_TMPDIR/npm.args")" == "audit --package-lock-only --json"* ]]
}

@test "an npm error cannot pass as a clean report" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/bin/bash' 'echo "{\"vulnerabilities\": {}}"' 'exit 1' >"$BATS_TEST_TMPDIR/bin/npm"
  chmod +x "$BATS_TEST_TMPDIR/bin/npm"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$chk" "$d"
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not return a report"* ]]
}

@test "a malformed exceptions file is a usage error" {
  echo '{"vulnerabilities": {}}' >"$BATS_TEST_TMPDIR/audit.json"
  echo '[{"advisory": "GHSA-aaaa-bbbb-cccc", "package": "libfoo"}]' >"$d/audit-exceptions.json"
  run_check
  [ "$status" -eq 2 ]
  echo '[{"advisory": "GHSA-aaaa-bbbb-cccc", "package": "libfoo", "version": "1.0.0", "reason": "x", "expires": "soon"}]' >"$d/audit-exceptions.json"
  run_check
  [ "$status" -eq 2 ]
}

@test "a missing lockfile or an unknown option is a usage error" {
  rm "$d/package-lock.json"
  run_check
  [ "$status" -eq 2 ]
  run "$chk" --nope
  [ "$status" -eq 2 ]
}

@test "the shipped exceptions are complete and name a locked version" {
  local ex="$REPO_ROOT/modules/openappa/sandbox/audit-exceptions.json"
  run jq -e 'all(.[]; .advisory and .package and .version and .reason and .expires)' "$ex"
  [ "$status" -eq 0 ]
  run jq -r --slurpfile l "$REPO_ROOT/modules/openappa/sandbox/package-lock.json" \
    '.[] | . as $e | select([$l[0].packages | to_entries[] | select(.key == "node_modules/\($e.package)" and .value.version == $e.version)] | length == 0) | .package' "$ex"
  [ -z "$output" ]
}
