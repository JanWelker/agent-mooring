#!/usr/bin/env bats
# modules/rex: configure.sh with the rex stub (`rex skill status --json`
# prints $STUB_REX_OUT_skill_status) and install.sh with the curl stub.
#
# configure.sh:
#   no harness enabled                           exit 0, "no Rex skill set up", rex not called
#   rex version fails                            exit 0, skipped, no setup
#   skill missing (first setup in this HOME)     rex --autostart=false skill setup --agent claude --session-naming
#   skill present, or status unreadable          the same without --session-naming
#   setup fails                                  exit 1 "rex skill setup failed"
#   skills enabled with a clone                  /rex/ appended once to .git/info/exclude; no clone: nothing written
# install.sh (DESTDIR set, version pinned in module.yaml):
#   stable release is the pin                    $DESTDIR/opt/mooring/modules/rex/fetch.env with VERSION, URL_AMD64, SHA256_AMD64, URL_ARM64, SHA256_ARM64
#   stable release differs from the pin          exit 1 "the stable release is"
#   artifact or checksum missing                 exit 1
#   download fails                               exit 1

load helpers

setup() {
  setup_env
  mod="$REPO_ROOT/modules/rex"
  enable claude-code rex
}

skill_status() {
  export STUB_REX_OUT_skill_status="{\"harnesses\": [{\"id\": \"claude\", \"items\": [{\"kind\": \"skill\", \"state\": \"$1\"}]}]}"
}

@test "configure: nothing happens without a harness" {
  enable rex
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no harness enabled"* ]]
  [ "$(call_count rex)" -eq 0 ]
}

@test "configure: OpenCode uses its own skill status and setup" {
  enable opencode rex
  export STUB_REX_OUT_skill_status='{"harnesses":[{"id":"claude","items":[{"kind":"skill","state":"ok"}]},{"id":"opencode","items":[{"kind":"skill","state":"missing"}]}]}'
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false skill setup --agent opencode --session-naming'
}

@test "configure: a rex that does not run is skipped" {
  export STUB_REX_EXIT_version=1
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rex is not fetched or does not run"* ]]
  not_logged_re 'skill setup'
}

@test "configure: the first setup turns session naming on" {
  skill_status missing
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false skill setup --agent claude --session-naming'
  [[ "$output" == *"(skill was missing)"* ]]
}

@test "configure: later setups keep the installed choice" {
  skill_status ok
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false skill setup --agent claude'
  not_logged_re 'session-naming'
}

@test "configure: an unreadable status counts as not first" {
  export STUB_REX_OUT_skill_status='not json'
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false skill setup --agent claude'
}

@test "configure: a failing setup fails the step" {
  skill_status ok
  export STUB_REX_EXIT_skill=1 STUB_REX_OUT_skill_setup='setup exploded'
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"rex skill setup failed"* ]]
}

@test "configure: the skill is kept out of the skills clone's git status" {
  enable claude-code rex skills
  skill_status ok
  mkdir -p "$HOME/.claude/skills/.git" "$HOME/.claude/skills/rex"
  run "$mod/configure.sh"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(grep -cxF /rex/ "$HOME/.claude/skills/.git/info/exclude")" -eq 1 ]
}

@test "configure: without a skills clone no exclude file is written" {
  enable claude-code rex skills
  skill_status ok
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/skills" ]
}

# release_json <version>: the release API answer.
release_json() {
  local a
  {
    printf '{"version": "%s", "artifacts": [' "$1"
    for a in amd64 arm64; do
      printf '{"os": "linux", "arch": "%s", "libc": "musl", "filename": "rex-linux-%s.tar.gz", "downloadUrl": "https://x/musl-%s", "sha256": "%s"},' "$a" "$a" "$a" "$(printf 'f%.0s' {1..64})"
      printf '{"os": "linux", "arch": "%s", "filename": "rex-linux-%s.tar.gz", "downloadUrl": "https://x/%s.tgz", "sha256": "%s"},' "$a" "$a" "$a" "$(printf 'a%.0s' {1..64})"
    done
    printf '{"os": "darwin", "arch": "arm64", "filename": "x", "downloadUrl": "y", "sha256": "z"}]}'
  } >"$BATS_TEST_TMPDIR/release.json"
  export STUB_CURL_MAP="$BATS_TEST_TMPDIR/map"
  echo "/api/releases/rex/stable|$BATS_TEST_TMPDIR/release.json" >"$STUB_CURL_MAP"
  export DESTDIR="$BATS_TEST_TMPDIR/root"
}

@test "install: fetch.env pins the stable release" {
  release_json "$(yq -r .version "$mod/module.yaml")"
  run "$mod/install.sh"
  [ "$status" -eq 0 ]
  env="$DESTDIR/opt/mooring/modules/rex/fetch.env"
  grep -qx "VERSION=$(yq -r .version "$mod/module.yaml")" "$env"
  grep -qx 'URL_AMD64=https://x/amd64.tgz' "$env"
  grep -qx 'URL_ARM64=https://x/arm64.tgz' "$env"
  grep -qx "SHA256_AMD64=$(printf 'a%.0s' {1..64})" "$env"
  grep -qx "SHA256_ARM64=$(printf 'a%.0s' {1..64})" "$env"
}

@test "install: a stable release other than the pin fails" {
  release_json 99.0.0
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the stable release is 99.0.0"* ]]
  [ ! -e "$DESTDIR/opt/mooring/modules/rex/fetch.env" ]
}

@test "install: a release without the glibc artifact fails" {
  release_json "$(yq -r .version "$mod/module.yaml")"
  jq 'del(.artifacts[] | select(.arch == "arm64" and (.libc // "") == ""))' "$BATS_TEST_TMPDIR/release.json" >"$BATS_TEST_TMPDIR/r2"
  mv "$BATS_TEST_TMPDIR/r2" "$BATS_TEST_TMPDIR/release.json"
  run "$mod/install.sh"
  [ "$status" -ne 0 ]
  [ ! -e "$DESTDIR/opt/mooring/modules/rex/fetch.env" ]
}

@test "install: a failed download fails" {
  release_json x
  : >"$STUB_CURL_MAP"
  run "$mod/install.sh"
  [ "$status" -ne 0 ]
}
