#!/usr/bin/env bats
# modules/repos/background.sh with the gh stub, which clones the local
# repository $STUB_GH_CLONE_SRC with the real git for `gh repo clone`, and
# the real mooring-token.
#
#   MOORING_REPOS empty                          exit 0, "nothing to clone"
#   no GitHub token                              exit 1, no gh call
#   owner/name                                   `gh repo clone owner/name ~/name`; the directory is a clone
#   owner/name@path (~ and absolute paths)       cloned there, parent directories created
#   a path that exists                           a checkout of the repository: left as it is (no pull, no replace), "left as it is"
#   a path that holds another repository        left as it is, exit 1 naming both
#   a path that is no git checkout               left as it is, exit 1
#   two entries with one normalized destination  exit 1 before any clone, both named; also equal basenames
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

@test "an existing checkout of the repository is neither pulled nor replaced" {
  token github tok
  export MOORING_REPOS="acme/app"
  run "$mod/background.sh"
  echo mine >"$HOME/app/mine"
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$HOME/app exists; left as it is"* ]]
  [ "$(cat "$HOME/app/mine")" = mine ]
  [ "$(call_count gh)" -eq 1 ]
}

@test "an existing checkout of another repository fails the step and stays" {
  token github tok
  export MOORING_REPOS=$'acme/app\nacme/other'
  run "$mod/background.sh"
  git -C "$HOME/app" remote set-url origin https://github.com/someone/else.git
  echo mine >"$HOME/app/mine"
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"acme/app: $HOME/app is a checkout of someone/else, not acme/app"* ]]
  [[ "$output" == *"not the configured repository: acme/app"* ]]
  [ "$(cat "$HOME/app/mine")" = mine ]
  [ "$(call_count gh)" -eq 2 ]
}

@test "an existing directory that is no git checkout fails the step and stays" {
  token github tok
  export MOORING_REPOS="acme/app"
  mkdir -p "$HOME/app"
  echo mine >"$HOME/app/mine"
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$HOME/app exists but is not a git checkout"* ]]
  [ "$(cat "$HOME/app/mine")" = mine ]
  [ "$(call_count gh)" -eq 0 ]
}

@test "duplicate destinations are refused before anything is cloned" {
  token github tok
  export MOORING_REPOS=$'acme/app\nother/app\nacme/x@~/y/../z\nacme/z'
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"other/app: the directory $HOME/app is already the destination of acme/app"* ]]
  [[ "$output" == *"acme/z: the directory $HOME/z is already the destination of acme/x"* ]]
  [[ "$output" == *"duplicate repository destinations"* ]]
  [ "$(call_count gh)" -eq 0 ]
  [ ! -e "$HOME/app" ]
  MOORING_REPOS=$'acme/a@~/d/\nacme/b@d//./' run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"acme/b: the directory $HOME/d is already the destination of acme/a"* ]]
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
