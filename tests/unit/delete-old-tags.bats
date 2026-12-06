#!/usr/bin/env bats
# scripts/release/delete-old-tags.sh with the git stub (`git ls-remote`
# prints $STUB_GIT_OUT_ls_remote) and the gh stub (rules in STUB_GH_MAP).
#
#   no argument (dry run)                        lists chart-* and v* tags, counts per form, hint to pass --apply; no gh call
#   tags of other forms (1.0.0, main-x)          not listed
#   no old tags                                  "no chart-* or v* tags left", exit 0
#   --apply                                      per tag: delete the release if there is one, then the ref if it exists
#   what is gone already                         skipped (release absent, ref absent)
#   REPO                                         used in the remote URL and the gh calls; default JanWelker/agent-mooring
#   --bogus, two arguments                       exit 2

load helpers

setup() {
  setup_env
  dot="$REPO_ROOT/scripts/release/delete-old-tags.sh"
  export REPO=example/app
  export STUB_GH_MAP="$BATS_TEST_TMPDIR/gh.map"
  : >"$STUB_GH_MAP"
  STUB_GIT_OUT_ls_remote="$(printf '%s\trefs/tags/%s\n' \
    aaaa chart-1.0.0 bbbb v1.0.0 cccc v1.0.1-3 dddd v1.x eeee 1.0.0 ffff main-x)"
  export STUB_GIT_OUT_ls_remote
}

@test "the dry run lists the old tags and counts them by form" {
  run "$dot"
  [ "$status" -eq 0 ]
  [[ "$output" == *"chart-1.0.0"* ]]
  [[ "$output" == *"v1.0.1-3"* ]]
  [[ "$output" == *"chart-N.N.N: 1"* ]]
  [[ "$output" == *"vN.N.N: 1"* ]]
  [[ "$output" == *"vN.N.N-N: 1"* ]]
  [[ "$output" == *"other: 1"* ]]
  [[ "$output" == *"total: 4"* ]]
  [[ "$output" == *"dry run: pass --apply"* ]]
  [[ "$output" != *"main-x"* ]]
  logged 'git ls-remote --tags --refs https://github.com/example/app.git'
  [ "$(call_count gh)" -eq 0 ]
}

@test "without old tags nothing is left to do" {
  STUB_GIT_OUT_ls_remote="$(printf 'aaaa\trefs/tags/1.0.0\n')"
  export STUB_GIT_OUT_ls_remote
  run "$dot" --apply
  [ "$status" -eq 0 ]
  [ "$output" = "no chart-* or v* tags left" ]
  [ "$(call_count gh)" -eq 0 ]
}

@test "--apply deletes each release and tag" {
  STUB_GIT_OUT_ls_remote="$(printf 'aaaa\trefs/tags/v1.0.0\nbbbb\trefs/tags/chart-1.0.0\n')"
  export STUB_GIT_OUT_ls_remote
  run "$dot" --apply
  [ "$status" -eq 0 ]
  logged 'gh release delete v1.0.0 --repo example/app --yes'
  logged 'gh release delete chart-1.0.0 --repo example/app --yes'
  logged 'gh api --method DELETE repos/example/app/git/refs/tags/v1.0.0'
  logged 'gh api --method DELETE repos/example/app/git/refs/tags/chart-1.0.0'
  [[ "$output" == *"deleted release v1.0.0"* ]]
  [[ "$output" == *"deleted tag chart-1.0.0"* ]]
}

@test "a release or tag that is gone already is skipped" {
  STUB_GIT_OUT_ls_remote="$(printf 'aaaa\trefs/tags/v1.0.0\nbbbb\trefs/tags/v2.0.0\n')"
  export STUB_GIT_OUT_ls_remote
  cat >"$STUB_GH_MAP" <<'MAP'
release view v1.0.0|-|1
git/ref/tags/v2.0.0|-|1
MAP
  run "$dot" --apply
  [ "$status" -eq 0 ]
  not_logged_re '^gh release delete v1\.0\.0'
  logged 'gh api --method DELETE repos/example/app/git/refs/tags/v1.0.0'
  logged 'gh release delete v2.0.0 --repo example/app --yes'
  not_logged_re 'DELETE .*v2\.0\.0'
}

@test "REPO defaults to the project repository" {
  unset REPO
  run "$dot"
  logged 'git ls-remote --tags --refs https://github.com/JanWelker/agent-mooring.git'
}

@test "usage errors exit 2" {
  run "$dot" --bogus
  [ "$status" -eq 2 ]
  run "$dot" --apply extra
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: delete-old-tags.sh [--apply]"* ]]
}
