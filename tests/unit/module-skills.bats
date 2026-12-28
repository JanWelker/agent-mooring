#!/usr/bin/env bats
# modules/skills: background.sh and session-start.sh, with the real git (stub
# switch) and the gh stub, which clones the local repository
# $STUB_GH_CLONE_SRC for `gh repo clone`.
#
# background.sh:
#   MOORING_SKILLS_REPO empty                    exit 0, "nothing to clone"
#   no GitHub token                              exit 1
#   first clone                                  ~/.agents/skills by default; preserve Claude Code discovery, previous clones and overrides
#   existing directory that is no clone          moved to <path>.local-<timestamp>, the clone takes its place
#   clone fails                                  exit 1, the existing directory untouched
#   existing clone                               fast-forwarded to new upstream commits
#   existing clone, history diverged             exit 1, the checkout stays
#   ref changed, clean checkout                  switched (fetch + checkout), then fast-forwarded
#   ref changed, local changes                   warning, not switched, exit 1
# session-start.sh:
#   clone present                                git -C <dir> pull --ff-only -q, exit 0
#   no clone                                     git not called
#   pull fails                                   exit 0

load helpers

setup() {
  setup_env
  use_real git
  mod="$REPO_ROOT/modules/skills"
  origin="$BATS_TEST_TMPDIR/origin"
  new_repo "$origin"
  rgit -C "$origin" branch other
  export STUB_GH_CLONE_SRC="$origin"
  export MOORING_SKILLS_REPO=acme/skills
  token github tok
  dir="$HOME/.agents/skills"
}

# upstream <file>: a new commit in the origin.
upstream() {
  echo "$RANDOM" >>"$origin/$1"
  rgit -C "$origin" add "$1"
  rgit -C "$origin" commit -q -m "feat: $1"
}

@test "background: without a repository nothing happens" {
  unset MOORING_SKILLS_REPO
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"MOORING_SKILLS_REPO is empty; nothing to clone"* ]]
}

@test "background: without a token it fails" {
  rm "$MOORING_TOKEN_DIR/github/token"
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no GitHub token"* ]]
  [ "$(call_count gh)" -eq 0 ]
}

@test "background: the first clone lands in ~/.agents/skills" {
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -d "$dir/.git" ]
  [ -f "$dir/file" ]
  logged_re "^gh repo clone acme/skills $dir\\.clone-[0-9]+ -- --branch main -q\$"
  [ -z "$(ls -d "$dir".clone-* 2>/dev/null || true)" ]
}

@test "background: an empty chart path selects the shared directory for OpenCode" {
  enable github opencode skills
  MOORING_SKILLS_PATH='' run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -d "$dir/.git" ]
  [ ! -e "$HOME/.claude/skills" ]
}

@test "background: Claude Code uses its native discovery path" {
  enable claude-code github skills
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.claude/skills/.git" ]
  [ ! -e "$dir" ]
}

@test "an upgraded volume reuses its checkout for both background and session pulls" {
  enable github opencode skills
  old="$HOME/.claude/skills"
  MOORING_SKILLS_PATH="$old" run "$mod/background.sh"
  [ "$status" -eq 0 ]
  echo mine >"$old/local"
  upstream new-skill
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -f "$old/new-skill" ]
  upstream another-skill
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
  [ -f "$old/another-skill" ]
  [ "$(cat "$old/local")" = mine ]
  [ ! -e "$dir" ]
}

@test "background: MOORING_SKILLS_PATH and MOORING_SKILLS_REF are honoured" {
  # shellcheck disable=SC2088 # the tilde is the input
  export MOORING_SKILLS_PATH='~/s/skills' MOORING_SKILLS_REF=other
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ "$(rgit -C "$HOME/s/skills" symbolic-ref --short HEAD)" = other ]
}

@test "background: a directory that is no clone is moved aside" {
  mkdir -p "$dir"
  echo mine >"$dir/mine"
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -d "$dir/.git" ]
  aside="$(ls -d "$dir".local-*)"
  [ "$(cat "$aside/mine")" = mine ]
}

@test "background: an initial shared clone keeps the harness skills installed by phase 2" {
  local target harness
  for harness in claude-code opencode; do
    enable "$harness" github openappa rex skills
    target="$HOME/.claude/skills"
    if [ "$harness" = opencode ]; then target="$HOME/.agents/skills"; fi
    export MOORING_SKILLS_PATH="$target"
    mkdir -p "$target/rex" "$target/appa-guide"
    echo rex >"$target/rex/SKILL.md"
    echo appa >"$target/appa-guide/SKILL.md"
    "$mod/background.sh"
    [ -e "$target/rex/SKILL.md" ]
    if [ "$harness" = claude-code ]; then
      [ -e "$target/appa-guide/SKILL.md" ]
    else
      [ ! -e "$target/appa-guide" ]
    fi
    [ -z "$(rgit -C "$target" status --porcelain)" ]
  done
}

@test "background: a failed first clone leaves the existing directory alone" {
  mkdir -p "$dir"
  echo mine >"$dir/mine"
  export STUB_GH_CLONE_FAIL=skills
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"clone of acme/skills failed"* ]]
  [ "$(cat "$dir/mine")" = mine ]
  [ -z "$(ls -d "$dir".clone-* 2>/dev/null || true)" ]
}

@test "background: an existing clone is fast-forwarded" {
  run "$mod/background.sh"
  upstream new-skill
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -f "$dir/new-skill" ]
  [[ "$output" == *"fast-forwarded to"* ]]
}

@test "background: a diverged clone stays as it is and the step fails" {
  run "$mod/background.sh"
  echo local >"$dir/local"
  rgit -C "$dir" add local
  rgit -C "$dir" commit -q -m "feat: local"
  upstream upstream-change
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not fast-forward"* ]]
  [ -f "$dir/local" ]
  [ ! -e "$dir/upstream-change" ]
}

@test "background: a changed ref switches a clean checkout" {
  run "$mod/background.sh"
  upstream on-other-only
  rgit -C "$origin" checkout -q other
  upstream other-change
  rgit -C "$origin" checkout -q main
  MOORING_SKILLS_REF=other run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ "$(rgit -C "$dir" symbolic-ref --short HEAD)" = other ]
  [ -f "$dir/other-change" ]
}

@test "background: a changed ref does not switch a checkout with local changes" {
  run "$mod/background.sh"
  echo dirty >>"$dir/file"
  MOORING_SKILLS_REF=other run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"has local changes; not switching to other"* ]]
  [ "$(rgit -C "$dir" symbolic-ref --short HEAD)" = main ]
}

@test "session-start: pulls a present clone quietly" {
  mkdir -p "$dir/.git"
  unset STUB_GIT_REAL
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  logged "git -C $dir pull --ff-only -q"
}

@test "session-start: without a clone git is not called" {
  unset STUB_GIT_REAL
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
  [ "$(call_count git)" -eq 0 ]
}

@test "session-start: a failing pull is ignored" {
  mkdir -p "$dir/.git"
  unset STUB_GIT_REAL
  export STUB_GIT_EXIT=1
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
}

@test "session-start: brings in new upstream commits" {
  run "$mod/background.sh"
  upstream late-skill
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
  [ -f "$dir/late-skill" ]
}
