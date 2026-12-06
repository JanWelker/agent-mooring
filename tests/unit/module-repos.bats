#!/usr/bin/env bats
# modules/repos/background.sh with the gh stub, which clones the local
# repository $STUB_GH_CLONE_SRC with the real git for `gh repo clone`, and
# the real mooring-token.
#
#   MOORING_REPOS empty                          exit 0, "nothing to clone"
#   no GitHub token                              exit 1, no gh call
#   owner/name                                   `gh repo clone owner/name ~/name`; the directory is a clone
#   owner/name@path (~ and absolute paths)       cloned there, parent directories created
#   a path that exists                           left as it is (no pull, no replace), "left as it is"
#   one clone fails                              the others are cloned, exit 1 naming the failed one, no directory left for it
#   blank lines and spaces in MOORING_REPOS      ignored

load helpers

setup() {
  setup_env
  use_real git
  mod="$REPO_ROOT/modules/repos"
  new_repo "$BATS_TEST_TMPDIR/origin"
  export STUB_GH_CLONE_SRC="$BATS_TEST_TMPDIR/origin"
}

@test "no repositories configured" {
  token github tok
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"MOORING_REPOS is empty; nothing to clone"* ]]
  [ "$(call_count gh)" -eq 0 ]
}

@test "without a token nothing is cloned" {
  export MOORING_REPOS="acme/app"
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no GitHub token"* ]]
  [ "$(call_count gh)" -eq 0 ]
}

@test "a repository is cloned into ~/<name>" {
  token github tok
  export MOORING_REPOS="acme/app"
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  logged "gh repo clone acme/app $HOME/app"
  [ -f "$HOME/app/file" ]
  [ -d "$HOME/app/.git" ]
}

@test "paths are honoured, parents created, blank lines and spaces ignored" {
  token github tok
  export MOORING_REPOS=$'acme/one@~/work/one\n\n  acme/three @ code/three  \n'
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ -d "$HOME/work/one/.git" ]
  [ -d "$HOME/code/three/.git" ]
  logged "gh repo clone acme/one $HOME/work/one"
}

@test "an existing directory is neither pulled nor replaced" {
  token github tok
  export MOORING_REPOS="acme/app"
  mkdir -p "$HOME/app"
  echo mine >"$HOME/app/mine"
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$HOME/app exists; left as it is"* ]]
  [ "$(cat "$HOME/app/mine")" = mine ]
  [ "$(call_count gh)" -eq 0 ]
}

@test "a failed clone does not stop the others and fails the step" {
  token github tok
  export MOORING_REPOS=$'acme/bad\nacme/good'
  export STUB_GH_CLONE_FAIL=bad
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"clone failed: acme/bad"* ]]
  [ -d "$HOME/good/.git" ]
  [ ! -e "$HOME/bad" ]
}
