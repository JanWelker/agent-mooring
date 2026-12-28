#!/usr/bin/env bats
# scripts/check-licenses.sh with the docker stub: `docker buildx imagetools
# inspect` prints an SBOM from a file; the `docker run` probe for
# /opt/mooring/baked prints STUB_DOCKER_OUT_run (`absent` by default) and exits
# STUB_DOCKER_EXIT_run.
#
#   all licenses allowed                         exit 0, summary "0 finding(s)"
#   an allowed OR choice, AND of allowed ones    exit 0
#   one AND part not allowed                     exit 1, "not allowed: <pkg>"
#   no choice of an OR allowed                   exit 1
#   WITH exception                               counts as the base license
#   parentheses                                  `(MIT OR GPL-3.0-only) AND ISC` passes
#   licenseConcluded NOASSERTION                 licenseDeclared is used
#   no license at all                            listed, counted as without license, exit 0
#   SBOM with several documents                  all packages checked
#   no packages in the SBOM                      exit 1
#   image with /opt/mooring/baked                exit 1
#   probe fails (1, 2, 125-127) or says nothing  exit 1, "could not inspect"; no ls exit status counts
#   AND binds tighter than OR, nesting, bad syntax  evaluated as SPDX, fail closed
#   no argument, two arguments                   exit 2

load helpers

setup() {
  setup_env
  chk="$REPO_ROOT/scripts/check-licenses.sh"
  export STUB_DOCKER_OUT_run=absent
  export STUB_DOCKER_OUT_FILE_buildx="$BATS_TEST_TMPDIR/sbom.json"
}

# sbom <name=license>...: an SPDX document with these packages.
sbom() {
  local p
  for p in "$@"; do
    printf '%s\n' "$p"
  done | jq -R -s '
    {SPDX: {spdxVersion: "SPDX-2.3",
      packages: (split("\n") | map(select(. != "") | split("=")
        | {name: .[0], versionInfo: "1.0", licenseConcluded: .[1], licenseDeclared: (.[2] // "NOASSERTION")}))}}' \
    >"$BATS_TEST_TMPDIR/sbom.json"
}

@test "allowed licenses pass" {
  sbom 'a=MIT' 'b=Apache-2.0' 'c=GPL-2.0-only'
  run "$chk" img:1
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 packages, 0 without a license, 0 finding(s)"* ]]
  logged_re '^docker buildx imagetools inspect --format \{\{json \.SBOM\}\} img:1$'
}

@test "Wolfi standards markers require the reviewed name, version and full license" {
  jq -n '{spdxVersion: "SPDX-2.3", packages: [
    {name:"PQC-RFC-10024", versionInfo:"1-r0", licenseDeclared:"LicenseRef-scancode-ietf"},
    (["PQC-MLDSA","PQC-MLKEM","PQC-SLHDSA"][] | {name:., versionInfo:"1-r0", licenseDeclared:"NIST-PD"})
  ]}' >"$STUB_DOCKER_OUT_FILE_buildx"
  run "$chk" img:1
  [ "$status" -eq 0 ]
  [[ "$output" == *"4 packages, 0 without a license, 0 finding(s)"* ]]

  jq '.packages[0].name = "other" | .packages[1].versionInfo = "1-r1"
    | .packages[2].licenseDeclared = "NIST-PD AND SSPL-1.0"
    | .packages[3].name = "another"' "$STUB_DOCKER_OUT_FILE_buildx" >"$BATS_TEST_TMPDIR/changed.json"
  export STUB_DOCKER_OUT_FILE_buildx="$BATS_TEST_TMPDIR/changed.json"
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"4 finding(s)"* ]]
}

@test "OR needs one allowed choice, AND needs all" {
  sbom 'a=GPL-3.0-only OR MIT' 'b=MIT AND ISC' 'c=(MIT OR GPL-3.0-only) AND ISC'
  run "$chk" img:1
  [ "$status" -eq 0 ]
  sbom 'a=MIT AND AGPL-3.0-only'
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"not allowed: a 1.0 (MIT AND AGPL-3.0-only)"* ]]
  sbom 'a=AGPL-3.0-only OR SSPL-1.0'
  run "$chk" img:1
  [ "$status" -eq 1 ]
}

@test "SPDX grouping: AND binds tighter than OR" {
  # MIT OR (AGPL AND ISC): MIT alone satisfies it; (A AND B) OR C needs C or both.
  sbom 'a=MIT OR AGPL-3.0-only AND ISC'
  run "$chk" img:1
  [ "$status" -eq 0 ]
  sbom 'a=AGPL-3.0-only AND MIT OR SSPL-1.0'
  run "$chk" img:1
  [ "$status" -eq 1 ]
  sbom 'a=AGPL-3.0-only AND MIT OR ISC'
  run "$chk" img:1
  [ "$status" -eq 0 ]
}

@test "SPDX grouping: nested choices are evaluated as written" {
  sbom 'a=MIT AND (ISC OR (AGPL-3.0-only AND SSPL-1.0))' 'b=(MIT OR AGPL-3.0-only) AND (ISC OR SSPL-1.0)'
  run "$chk" img:1
  [ "$status" -eq 0 ]
  sbom 'a=MIT AND (AGPL-3.0-only OR (ISC AND SSPL-1.0))'
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"not allowed: a 1.0"* ]]
  sbom 'a=(AGPL-3.0-only OR SSPL-1.0) AND (MIT OR ISC)'
  run "$chk" img:1
  [ "$status" -eq 1 ]
  sbom 'a=((MIT))' 'b=(GPL-2.0-or-later WITH Classpath-exception-2.0 OR AGPL-3.0-only) AND ISC'
  run "$chk" img:1
  [ "$status" -eq 0 ]
}

@test "SPDX expressions that do not parse are not allowed" {
  local e
  for e in '(MIT' 'MIT)' 'MIT AND' 'OR MIT' 'MIT OR OR ISC' 'MIT WITH' '()' 'MIT ISC' \
    'MIT WITH AND' '(MIT OR ISC) WITH Classpath-exception-2.0'; do
    sbom "a=$e"
    run "$chk" img:1
    [ "$status" -eq 1 ]
    [[ "$output" == *"not allowed: a 1.0"* ]]
  done
}

@test "an exception counts as its base license" {
  sbom 'a=GPL-2.0-or-later WITH Classpath-exception-2.0'
  run "$chk" img:1
  [ "$status" -eq 0 ]
}

@test "a missing concluded license falls back to the declared one" {
  sbom 'a=NOASSERTION=MIT' 'b=NOASSERTION=AGPL-3.0-only'
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"not allowed: b"* ]]
  [[ "$output" != *"not allowed: a"* ]]
}

@test "packages without a license are listed but do not fail" {
  sbom 'a=NOASSERTION' 'b=MIT'
  run "$chk" img:1
  [ "$status" -eq 0 ]
  [[ "$output" == *"no license recorded: a 1.0"* ]]
  [[ "$output" == *"1 without a license"* ]]
}

@test "the packages of every document of a multi-platform SBOM are checked" {
  jq -n '{"linux/amd64": {SPDX: {spdxVersion: "SPDX-2.3", packages: [{name: "a", licenseConcluded: "MIT"}]}},
          "linux/arm64": {SPDX: {spdxVersion: "SPDX-2.3", packages: [{name: "b", licenseConcluded: "AGPL-3.0-only"}]}}}' \
    >"$BATS_TEST_TMPDIR/sbom.json"
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"not allowed: b"* ]]
}

@test "an SBOM without packages fails" {
  echo '{}' >"$BATS_TEST_TMPDIR/sbom.json"
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"no SPDX packages"* ]]
}

@test "an image that holds /opt/mooring/baked fails" {
  sbom 'a=MIT'
  export STUB_DOCKER_OUT_run=present
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"contains /opt/mooring/baked"* ]]
  logged_re '^docker run --rm --network none --entrypoint /bin/sh img:1 -c .*/opt/mooring/baked'
}

@test "a failed inspection of the image is a finding, not an absence" {
  sbom 'a=MIT'
  local rc
  # 1 and 2 are what BusyBox and GNU ls exit for a missing path; neither
  # counts, nor do docker's own errors.
  for rc in 1 2 125 126 127; do
    export STUB_DOCKER_EXIT_run=$rc
    run "$chk" img:1
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not inspect img:1"*"(exit $rc)"* ]]
    [[ "$output" == *"1 finding(s)"* ]]
  done
  export STUB_DOCKER_EXIT_run=0 STUB_DOCKER_OUT_run=""
  run "$chk" img:1
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not inspect img:1 for /opt/mooring/baked (exit 0)"* ]]
  export STUB_DOCKER_OUT_run=absent
  run "$chk" img:1
  [ "$status" -eq 0 ]
  [[ "$output" != *"could not inspect"* ]]
}

@test "usage: exactly one image" {
  run "$chk"
  [ "$status" -eq 2 ]
  run "$chk" a b
  [ "$status" -eq 2 ]
}
