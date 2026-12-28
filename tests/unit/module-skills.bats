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
#   origin is another repository                 exit 1 with migration guidance, nothing fetched, pulled or moved
#   ssh and .git forms of the origin             accepted as the configured repository
#   shared checkout, Claude Code enabled         reused (no second clone); its skills are linked into ~/.claude/skills, user entries kept
#   native checkout, Claude Code disabled        reused
# session-start.sh:
#   clone present                                git -C <dir> pull --ff-only -q origin <ref>, exit 0
#   other origin or ref                          nothing pulled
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
  export STUB_GIT_OUT_config=https://github.com/acme/skills.git STUB_GIT_OUT_symbolic_ref=main
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  logged "git -C $dir pull --ff-only -q origin main"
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
  export STUB_GIT_OUT_config=https://github.com/acme/skills.git STUB_GIT_OUT_symbolic_ref=main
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

@test "background: a checkout of another repository is left alone with guidance" {
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  echo mine >"$dir/mine"
  rgit -C "$dir" remote set-url origin https://github.com/someone/else.git
  upstream new-skill
  before="$(rgit -C "$dir" rev-parse HEAD)"
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is a checkout of someone/else, not acme/skills"* ]]
  [[ "$output" == *"mv $dir $dir.old"* ]]
  [ "$(rgit -C "$dir" rev-parse HEAD)" = "$before" ]
  [ "$(cat "$dir/mine")" = mine ]
  [ -z "$(ls -d "$dir".local-* 2>/dev/null || true)" ]
  [ "$(call_count gh)" -eq 1 ]
}

@test "background: a changed repository does not leak credentials of the origin" {
  run "$mod/background.sh"
  rgit -C "$dir" remote set-url origin https://x:secret@example.org/other/repo.git
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"another origin"* ]]
  [[ "$output" != *secret* ]]
}

@test "background: other spellings of the origin match, case-insensitively" {
  run "$mod/background.sh"
  for url in git@github.com:Acme/Skills.git ssh://git@github.com/acme/skills https://github.com/acme/skills/; do
    rgit -C "$dir" remote set-url origin "$url"
    run bash -c ". '$REPO_ROOT/rootfs/usr/local/lib/mooring/lib.sh'; checkout_state '$dir' acme/skills main"
    [ "$output" = ok ]
  done
}

@test "background: a checkout on another branch than the ref is not pulled" {
  run "$mod/background.sh"
  rgit -C "$dir" checkout -q -b feature
  echo wip >"$dir/wip"
  rgit -C "$dir" add wip
  rgit -C "$dir" commit -q -m wip
  echo dirty >>"$dir/wip"
  upstream new-skill
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not on main; not updated"* ]]
  [ ! -e "$dir/new-skill" ]
  [ -f "$dir/wip" ]
}

@test "session-start: a checkout of another repository or on another branch is not pulled" {
  run "$mod/background.sh"
  rgit -C "$dir" checkout -q -b feature
  upstream new-skill
  run "$mod/session-start.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$dir/new-skill" ]
  rgit -C "$dir" checkout -q main
  rgit -C "$dir" remote set-url origin https://github.com/someone/else.git
  run "$mod/session-start.sh"
  [ ! -e "$dir/new-skill" ]
  rgit -C "$dir" remote set-url origin https://github.com/acme/skills.git
  run "$mod/session-start.sh"
  [ -f "$dir/new-skill" ]
}

@test "a shared checkout is reused when Claude Code is enabled and its skills are linked" {
  mkdir -p "$origin/alpha" "$origin/rex"
  echo a >"$origin/alpha/SKILL.md"
  echo r2 >"$origin/rex/SKILL.md"
  rgit -C "$origin" add alpha rex
  rgit -C "$origin" commit -q -m skills
  enable github opencode skills
  run "$mod/background.sh"
  [ -d "$dir/.git" ]
  mkdir -p "$HOME/.claude/skills/rex" "$HOME/.claude/skills/mine"
  echo r >"$HOME/.claude/skills/rex/SKILL.md"
  echo m >"$HOME/.claude/skills/mine/SKILL.md"
  enable github claude-code skills
  [ "$(bash -c ". '$REPO_ROOT/rootfs/usr/local/lib/mooring/lib.sh'; skills_dir")" = "$dir" ]
  upstream late
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -f "$dir/late" ]
  [ ! -e "$HOME/.claude/skills/.git" ]
  [ "$(readlink "$HOME/.claude/skills/alpha")" = "$dir/alpha" ]
  # The user's and the harness's own skills are not replaced.
  [ ! -L "$HOME/.claude/skills/rex" ]
  [ "$(cat "$HOME/.claude/skills/mine/SKILL.md")" = m ]
  # A skill that is gone upstream loses its link, and only that one.
  rgit -C "$origin" rm -q -r alpha
  rgit -C "$origin" commit -q -m "remove alpha"
  run "$mod/session-start.sh"
  [ ! -e "$HOME/.claude/skills/alpha" ] && [ ! -L "$HOME/.claude/skills/alpha" ]
  [ -d "$HOME/.claude/skills/mine" ]
  [ "$(call_count gh)" -eq 1 ]
}

@test "a native checkout is reused when Claude Code is disabled" {
  enable github claude-code skills
  run "$mod/background.sh"
  [ -d "$HOME/.claude/skills/.git" ]
  enable github opencode skills
  upstream second
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -f "$HOME/.claude/skills/second" ]
  [ ! -e "$dir" ]
  [ "$(call_count gh)" -eq 1 ]
}

@test "an explicit path is normalized and wins over existing checkouts" {
  mkdir -p "$HOME/.claude/skills/.git"
  # shellcheck disable=SC2088 # the tilde is the input
  MOORING_SKILLS_PATH="~/custom//skills/./" run bash -c ". '$REPO_ROOT/rootfs/usr/local/lib/mooring/lib.sh'; skills_dir"
  [ "$output" = "$HOME/custom/skills" ]
}
