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
# install.sh (DESTDIR set, version and build commit pinned in module.yaml):
#   SHA256SUMS of the pinned commit              $DESTDIR/opt/mooring/modules/rex/fetch.env with VERSION, URL_AMD64, SHA256_AMD64, URL_ARM64, SHA256_ARM64; no release API call
#   glibc archive missing or listed twice        exit 1, no fetch.env
#   SHA256SUMS download fails                    exit 1 "no checksums", no fetch.env
#   digest not a commit id                       exit 1, nothing downloaded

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

# sums: a copy of modules/ and the SHA256SUMS of the pinned build, with
# musl and zip entries that must not be picked.
sums() {
  local a
  copy_modules
  mod="$MOORING_MODULES_DIR/rex"
  digest="$(yq -r .digest "$mod/module.yaml")"
  for a in amd64 arm64; do
    printf '%s  rex-linux-%s-musl.tar.gz\n' "$(printf 'f%.0s' {1..64})" "$a"
    printf '%s  rex-linux-%s.zip\n' "$(printf 'e%.0s' {1..64})" "$a"
    printf '%s  rex-linux-%s.tar.gz\n' "$(printf 'a%.0s' {1..64})" "$a"
  done >"$BATS_TEST_TMPDIR/SHA256SUMS"
  export STUB_CURL_MAP="$BATS_TEST_TMPDIR/map"
  echo "/releases/rex/stable/$digest/SHA256SUMS|$BATS_TEST_TMPDIR/SHA256SUMS" >"$STUB_CURL_MAP"
  export DESTDIR="$BATS_TEST_TMPDIR/root"
}

@test "install: fetch.env pins the build of the pinned commit" {
  sums
  run "$mod/install.sh"
  [ "$status" -eq 0 ]
  env="$DESTDIR/opt/mooring/modules/rex/fetch.env"
  grep -qx "VERSION=$(yq -r .version "$mod/module.yaml")" "$env"
  grep -qx "URL_AMD64=https://blob.superlogical.com/download/rex/stable/$digest/rex-linux-amd64.tar.gz" "$env"
  grep -qx "URL_ARM64=https://blob.superlogical.com/download/rex/stable/$digest/rex-linux-arm64.tar.gz" "$env"
  grep -qx "SHA256_AMD64=$(printf 'a%.0s' {1..64})" "$env"
  grep -qx "SHA256_ARM64=$(printf 'a%.0s' {1..64})" "$env"
  # No release API: a newer stable release does not matter.
  [ "$(call_count curl)" -eq 1 ]
  not_logged_re '/api/releases/'
}

@test "install: a build without the glibc archive fails" {
  sums
  sed -i '/rex-linux-arm64.tar.gz$/d' "$BATS_TEST_TMPDIR/SHA256SUMS"
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no single checksum for rex-linux-arm64.tar.gz"* ]]
  [ ! -e "$DESTDIR/opt/mooring/modules/rex/fetch.env" ]
}

@test "install: two checksums for one archive fail" {
  sums
  printf '%s  rex-linux-amd64.tar.gz\n' "$(printf 'b%.0s' {1..64})" >>"$BATS_TEST_TMPDIR/SHA256SUMS"
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [ ! -e "$DESTDIR/opt/mooring/modules/rex/fetch.env" ]
}

@test "install: missing checksums fail" {
  sums
  : >"$STUB_CURL_MAP"
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no checksums for Rex"* ]]
  [ ! -e "$DESTDIR/opt/mooring/modules/rex/fetch.env" ]
}

@test "install: a digest that is not a commit id fails before any download" {
  sums
  sed -i 's/^digest:.*/digest: stable/' "$mod/module.yaml"
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a full commit id"* ]]
  [ "$(call_count curl)" -eq 0 ]
}
