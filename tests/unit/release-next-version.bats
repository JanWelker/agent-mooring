#!/usr/bin/env bats
# scripts/release/next-version.sh in a temporary git repository (the real git
# through the stub switch) and the git-cliff stub, whose output is the
# "bumped version", the cosign stub (a tag is a release when `cosign verify` of
# its image succeeds; exit 0 unless STUB_COSIGN_MAP says otherwise, and a
# failure counts as "unsigned" only with cosign's "no signatures found") and
# the docker stub (`buildx imagetools inspect` of an image tag fails with
# "not found", so no image tag exists, unless STUB_DOCKER_MAP says otherwise).
#
#   push, no semver tag                          version=1.0.0, last= (empty)
#   schedule, no semver tag                      version=skip
#   schedule, tag 1.2.3                          version=1.2.4, last=1.2.3
#   push, only docs, module tests, chart tests   version=skip
#   push, only chart ci/, tests/, README.md.gotmpl or *.tgz changed   skip (.helmignore keeps them out of the package)
#   push, a shipped path changed                 git-cliff's version (a leading v removed)
#   git-cliff answers with the tag itself, a lower version, garbage or nothing   next patch
#   a shipped change that a later commit reverts still counts
#   latest tag                                   the highest semver (1.10.0 over 1.9.0); chart-*, v* and 1.0.0-rc tags ignored
#   shipped paths                                Dockerfile, rootfs/, modules/<m>/configure.sh, tools/, cmd/, go.mod, chart/agent-mooring/values.yaml
#   not shipped                                  *.md, modules/<m>/test.sh, chart/agent-mooring/tests/*, docs/, .github/
#   semver tag without a verified image            ignored as the last release, also by git-cliff
#   version whose git tag or image tag exists     the next free patch, never that version
#   tag whose image the registry reports missing  a stray tag
#   cosign or the registry failing otherwise      exit 1, no version printed
#   VERIFY_RELEASE_TAGS=0                          no cosign, no image lookup
#   usage                                        no argument, unknown mode, extra argument: exit 2

bats_require_minimum_version 1.5.0
load helpers

setup() {
  setup_env
  use_real git
  nv="$REPO_ROOT/scripts/release/next-version.sh"
  repo="$BATS_TEST_TMPDIR/repo"
  new_repo "$repo"
  export STUB_DOCKER_EXIT_buildx_imagetools=1
  export STUB_DOCKER_ERR="ERROR: ghcr.io/x/y:1: not found"
  cd "$repo"
}

# unsigned <tag>: `cosign verify` of the agent image with this tag fails.
unsigned() {
  echo "mooring:$1|-|1" >>"$BATS_TEST_TMPDIR/cosign.map"
  export STUB_COSIGN_MAP="$BATS_TEST_TMPDIR/cosign.map"
  export STUB_COSIGN_ERR="Error: no signatures found"
}

# image_exists <image-suffix>: `imagetools inspect` finds the image whose
# reference contains it (mooring:1.4.1 is the agent image, proxy:1.4.1 the
# tls-proxy image).
image_exists() {
  local m="$BATS_TEST_TMPDIR/manifest.json"
  printf '{"digest":"sha256:%064d"}\n' 1 >"$m"
  echo "$1|$m|0" >>"$BATS_TEST_TMPDIR/docker.map"
  export STUB_DOCKER_MAP="$BATS_TEST_TMPDIR/docker.map"
}

# commit <path> [<subject>]: a commit that changes <path>.
commit() {
  mkdir -p "$(dirname "$1")"
  echo "$RANDOM" >>"$1"
  rgit add "$1"
  rgit commit -q -m "${2:-feat: change $1}"
}

@test "push without a tag releases 1.0.0" {
  run "$nv" push
  [ "$status" -eq 0 ]
  [ "$output" = $'version=1.0.0\nlast=' ]
}

@test "schedule without a tag skips" {
  run "$nv" schedule
  [ "$status" -eq 0 ]
  [ "$output" = $'version=skip\nlast=' ]
}

@test "schedule rebuilds the next patch of the latest tag" {
  rgit tag 1.2.3
  run "$nv" schedule
  [ "$output" = $'version=1.2.4\nlast=1.2.3' ]
}

@test "push skips when only unshipped paths changed" {
  rgit tag 1.0.0
  commit README.md
  commit docs/guide.md
  commit modules/rex/test.sh
  commit modules/rex/README.md
  commit chart/agent-mooring/tests/x_test.yaml
  commit .github/workflows/ci.yml
  commit docs/designs/plan.txt
  run "$nv" push
  [ "$output" = $'version=skip\nlast=1.0.0' ]
}

@test "push skips when only chart inputs kept out of the package changed" {
  rgit tag 1.0.0
  commit chart/agent-mooring/ci/new-values.yaml
  commit chart/agent-mooring/README.md.gotmpl
  commit chart/agent-mooring/tests/fixtures/second-harness.yaml
  commit chart/agent-mooring/old.tgz
  run "$nv" push
  [ "$output" = $'version=skip\nlast=1.0.0' ]
}

@test "every .helmignore pattern of the chart is outside the shipped paths" {
  # shellcheck source=scripts/release/next-version.sh
  source "$nv"
  local pattern path p n=0
  while IFS= read -r pattern; do
    case "$pattern" in "" | "#"*) continue ;; esac
    # A concrete path the pattern matches, at the top and one level down.
    path="${pattern%/}"
    [ "$path" = "$pattern" ] || path="$path/file.yaml"
    path="${path//\*/x}"
    for p in "chart/agent-mooring/$path" "chart/agent-mooring/modules/$path"; do
      n=$((n + 1))
      if is_shipped "$p"; then
        echo "shipped although .helmignore keeps it out: $p" >&2
        return 1
      fi
    done
  done <"$REPO_ROOT/chart/agent-mooring/.helmignore"
  [ "$n" -gt 0 ]
  # What the package does hold still ships.
  is_shipped chart/agent-mooring/.helmignore
  is_shipped chart/agent-mooring/modules/rex.yaml
  is_shipped chart/agent-mooring/templates/ci.yaml
}

@test "push releases the version git-cliff computes when a shipped path changed" {
  rgit tag 1.0.0
  commit rootfs/usr/local/bin/mooring-fetch
  export STUB_GIT_CLIFF_OUT=1.1.0
  run "$nv" push
  [ "$output" = $'version=1.1.0\nlast=1.0.0' ]
  logged 'git-cliff --bumped-version'
  export STUB_GIT_CLIFF_OUT=v2.0.0
  run "$nv" push
  [ "$output" = $'version=2.0.0\nlast=1.0.0' ]
}

@test "a version of git-cliff that is not above the tag becomes the next patch" {
  rgit tag 1.4.0
  commit Dockerfile
  local out
  for out in 1.4.0 v1.4.0 garbage ""; do
    STUB_GIT_CLIFF_OUT="$out" run "$nv" push
    [ "$output" = $'version=1.4.1\nlast=1.4.0' ]
  done
  STUB_GIT_CLIFF_EXIT=1 run "$nv" push
  [ "$output" = $'version=1.4.1\nlast=1.4.0' ]
}

@test "a well-formed git-cliff version below the last release becomes the next patch" {
  rgit tag 1.4.0
  commit Dockerfile
  local out
  for out in 1.3.9 0.9.0 1.3.10; do
    STUB_GIT_CLIFF_OUT="$out" run "$nv" push
    [ "$output" = $'version=1.4.1\nlast=1.4.0' ] || {
      echo "git-cliff ${out}: ${output}" >&2
      return 1
    }
  done
  # Compared as numbers, not as strings.
  STUB_GIT_CLIFF_OUT=1.10.0 run "$nv" push
  [ "$output" = $'version=1.10.0\nlast=1.4.0' ]
}

@test "a shipped change reverted by a later commit still releases" {
  rgit tag 1.0.0
  commit tools/foo.yaml
  rgit revert --no-edit HEAD >/dev/null
  run "$nv" push
  [[ "$output" == "version=1."* ]]
  [[ "$output" != *skip* ]]
}

@test "each kind of shipped path counts" {
  rgit tag 1.0.0
  local p
  for p in Dockerfile .dockerignore go.mod go.sum LICENSE NOTICE cmd/tls-proxy/main.go \
    rootfs/etc/x modules/rex/configure.sh tools/kubectl.yaml chart/agent-mooring/values.yaml; do
    rgit reset -q --hard 1.0.0
    commit "$p"
    STUB_GIT_CLIFF_OUT=1.0.1 run "$nv" push
    [ "$output" = $'version=1.0.1\nlast=1.0.0' ] || {
      echo "not shipped: $p ($output)" >&2
      return 1
    }
  done
}

@test "the latest tag is the highest plain semver tag" {
  rgit tag 1.9.0
  commit rootfs/x
  rgit tag 1.10.0
  rgit tag chart-9.9.9
  rgit tag v9.9.9
  rgit tag 9.9.9-rc1
  run "$nv" schedule
  [ "$output" = $'version=1.10.1\nlast=1.10.0' ]
}

@test "usage errors exit 2" {
  run "$nv"
  [ "$status" -eq 2 ]
  run "$nv" bogus
  [ "$status" -eq 2 ]
  run "$nv" push extra
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: next-version.sh push|schedule"* ]]
}

@test "a semver tag without a verified image is not the last release" {
  rgit tag 1.4.0
  commit rootfs/a
  rgit tag 9.0.0
  commit rootfs/b
  unsigned 9.0.0
  run --separate-stderr "$nv" schedule
  [ "$output" = $'version=1.4.1\nlast=1.4.0' ]
  STUB_GIT_CLIFF_OUT=1.5.0 run --separate-stderr "$nv" push
  [ "$output" = $'version=1.5.0\nlast=1.4.0' ]
  # git-cliff must not bump from the stray tag.
  logged_re 'git-cliff --bumped-version --ignore-tags \^\(9\\\.0\\\.0\)\$'
}

@test "every tag unverified is no release at all" {
  rgit tag 1.0.0
  rgit tag 1.1.0
  unsigned 1.0.0
  unsigned 1.1.0
  run --separate-stderr "$nv" schedule
  [ "$output" = $'version=skip\nlast=' ]
  run --separate-stderr "$nv" push
  # 1.0.0 is a stray tag already: the first free version is 1.0.1.
  [ "$output" = $'version=1.0.1\nlast=' ]
}

@test "the stray tags above the last release are all passed to git-cliff" {
  rgit tag 1.0.0
  commit rootfs/a
  rgit tag 8.0.0
  rgit tag 9.1.0
  unsigned 8.0.0
  unsigned 9.1.0
  STUB_GIT_CLIFF_OUT=1.1.0 run --separate-stderr "$nv" push
  [ "$output" = $'version=1.1.0\nlast=1.0.0' ]
  logged_re '--ignore-tags \^\(9\\\.1\\\.0\|8\\\.0\\\.0\)\$'
}

@test "an image tag without a git tag moves the version to the next free patch" {
  rgit tag 1.4.0
  commit Dockerfile
  image_exists mooring:1.4.1
  run --separate-stderr "$nv" push
  [ "$output" = $'version=1.4.2\nlast=1.4.0' ]
  image_exists proxy:1.4.2
  run --separate-stderr "$nv" push
  [ "$output" = $'version=1.4.3\nlast=1.4.0' ]
  run --separate-stderr "$nv" schedule
  [ "$output" = $'version=1.4.3\nlast=1.4.0' ]
}

@test "a stray git tag on the computed version moves it on" {
  rgit tag 1.4.0
  commit Dockerfile
  rgit tag 1.4.1
  unsigned 1.4.1
  run --separate-stderr "$nv" push
  [ "$output" = $'version=1.4.2\nlast=1.4.0' ]
}

@test "the first release skips a taken 1.0.0" {
  image_exists mooring:1.0.0
  run --separate-stderr "$nv" push
  [ "$output" = $'version=1.0.1\nlast=' ]
}

@test "VERIFY_RELEASE_TAGS=0 trusts the tags and looks up no image" {
  rgit tag 1.4.0
  unsigned 1.4.0
  image_exists mooring:1.4.1
  VERIFY_RELEASE_TAGS=0 run --separate-stderr "$nv" schedule
  [ "$output" = $'version=1.4.1\nlast=1.4.0' ]
  not_logged_re '^(cosign|docker) '
}

@test "a tag whose image the registry reports missing is a stray tag" {
  rgit tag 1.4.0
  commit rootfs/a
  rgit tag 1.5.0
  echo "mooring:1.5.0|-|1" >"$BATS_TEST_TMPDIR/cosign.map"
  export STUB_COSIGN_MAP="$BATS_TEST_TMPDIR/cosign.map"
  export STUB_COSIGN_ERR="Error: GET https://ghcr.io/v2/x/manifests/1.5.0: MANIFEST_UNKNOWN: manifest unknown"
  run --separate-stderr "$nv" schedule
  [ "$status" -eq 0 ]
  [ "$output" = $'version=1.4.1\nlast=1.4.0' ]
}

@test "a failed signature lookup stops instead of guessing" {
  rgit tag 1.4.0
  commit rootfs/a
  rgit tag 1.5.0
  echo "mooring:1.5.0|-|1" >"$BATS_TEST_TMPDIR/cosign.map"
  export STUB_COSIGN_MAP="$BATS_TEST_TMPDIR/cosign.map"
  export STUB_COSIGN_ERR="Error: Get https://ghcr.io/v2/: dial tcp: i/o timeout"
  run --separate-stderr "$nv" push
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"cannot tell whether "*":1.5.0 is a release"* ]]
  [[ "$stderr" == *"i/o timeout"* ]]
  # A verification error is no "unsigned" either.
  export STUB_COSIGN_ERR="Error: verifying certificate chain: x509: certificate has expired"
  run --separate-stderr "$nv" schedule
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "a failed image tag lookup stops instead of taking or skipping the version" {
  rgit tag 1.4.0
  commit Dockerfile
  export STUB_DOCKER_ERR="ERROR: unexpected status from HEAD request: 429 Too Many Requests"
  run --separate-stderr "$nv" push
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"cannot tell whether "*":1.4.1 exists"* ]]
  [[ "$stderr" == *"429 Too Many Requests"* ]]
  # An image tag lookup that succeeds without a digest is no answer either.
  echo "mooring:1.4.1|-|0" >"$BATS_TEST_TMPDIR/docker.map"
  export STUB_DOCKER_MAP="$BATS_TEST_TMPDIR/docker.map"
  run --separate-stderr "$nv" push
  [ "$status" -eq 1 ]
}
