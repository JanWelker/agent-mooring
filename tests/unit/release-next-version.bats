#!/usr/bin/env bats
# scripts/release/next-version.sh in a temporary git repository (the real git
# through the stub switch) and the git-cliff stub, whose output is the
# "bumped version".
#
#   push, no semver tag                          version=1.0.0, last= (empty)
#   schedule, no semver tag                      version=skip
#   schedule, tag 1.2.3                          version=1.2.4, last=1.2.3
#   push, only docs, module tests, chart tests   version=skip
#   push, a shipped path changed                 git-cliff's version (a leading v removed)
#   git-cliff answers with the tag itself, garbage or nothing   next patch
#   a shipped change that a later commit reverts still counts
#   latest tag                                   the highest semver (1.10.0 over 1.9.0); chart-*, v* and 1.0.0-rc tags ignored
#   shipped paths                                Dockerfile, rootfs/, modules/<m>/configure.sh, tools/, cmd/, go.mod, chart/agent-mooring/values.yaml
#   not shipped                                  *.md, modules/<m>/test.sh, chart/agent-mooring/tests/*, docs/, .github/
#   usage                                        no argument, unknown mode, extra argument: exit 2

load helpers

setup() {
  setup_env
  use_real git
  nv="$REPO_ROOT/scripts/release/next-version.sh"
  repo="$BATS_TEST_TMPDIR/repo"
  new_repo "$repo"
  cd "$repo"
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
