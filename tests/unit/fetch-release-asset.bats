#!/usr/bin/env bats
# scripts/fetch-release-asset.sh with a gh stub. `gh release download`
# creates an empty file (STUB_GH_TOUCH), so the right digest is that of the
# empty file.
#
#   recorded digest matches                      exit 0, path printed, file kept
#   digest differs                               exit 1, file removed
#   no digest, a digest of another algorithm, the asset not in the release   exit 1, nothing downloaded
#   gh api fails                                 exit 1, nothing downloaded
#   directory: argument, else $RUNNER_TEMP
#   usage: too few or too many arguments, an asset name with a slash    exit 2

load helpers

EMPTY=sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855

setup() {
  setup_env
  fra="$REPO_ROOT/scripts/fetch-release-asset.sh"
  dir="$BATS_TEST_TMPDIR/dl"
  export STUB_GH_TOUCH="$dir/tool.tar.gz"
}

@test "an asset that matches the recorded digest is kept and its path printed" {
  export STUB_GH_OUT_api="$EMPTY"
  run "$fra" owner/tool v1.2.3 tool.tar.gz "$dir"
  [ "$status" -eq 0 ]
  [ "$output" = "$dir/tool.tar.gz" ]
  [ -f "$dir/tool.tar.gz" ]
  logged 'gh api repos/owner/tool/releases/tags/v1.2.3 --jq .assets[] | select(.name == "tool.tar.gz") | .digest'
  logged "gh release download v1.2.3 -R owner/tool -p tool.tar.gz -D $dir --clobber"
}

@test "a digest mismatch fails and removes the download" {
  STUB_GH_OUT_api="sha256:$(printf '0%.0s' {1..64})"
  export STUB_GH_OUT_api
  run "$fra" owner/tool v1.2.3 tool.tar.gz "$dir"
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not match"* ]]
  [ ! -e "$dir/tool.tar.gz" ]
}

@test "no usable digest fails before downloading" {
  local d
  for d in "" "md5:abc" "sha256:short"; do
    STUB_GH_OUT_api="$d" run "$fra" owner/tool v1.2.3 tool.tar.gz "$dir"
    [ "$status" -eq 1 ]
    [[ "$output" == *"has no sha256 digest for tool.tar.gz"* ]]
  done
  not_logged_re '^gh release download'
}

@test "a failing release lookup fails before downloading" {
  export STUB_GH_EXIT_api=1
  run "$fra" owner/tool v1.2.3 tool.tar.gz "$dir"
  [ "$status" -eq 1 ]
  not_logged_re '^gh release download'
}

@test "the directory defaults to RUNNER_TEMP" {
  export STUB_GH_OUT_api="$EMPTY" RUNNER_TEMP="$dir"
  run "$fra" owner/tool v1.2.3 tool.tar.gz
  [ "$status" -eq 0 ]
  [ "$output" = "$dir/tool.tar.gz" ]
}

@test "usage errors exit 2 without calling gh" {
  run "$fra" owner/tool v1.2.3
  [ "$status" -eq 2 ]
  run "$fra" owner/tool v1.2.3 a b c
  [ "$status" -eq 2 ]
  run "$fra" owner/tool v1.2.3 ../evil "$dir"
  [ "$status" -eq 2 ]
  [ ! -s "$STUB_LOG" ]
}
