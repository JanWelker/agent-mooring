#!/usr/bin/env bats
# modules/github: configure.sh and background.sh, with the real git on a
# temporary HOME and the gh stub (`gh api user` prints $STUB_GH_OUT_api).
#
# configure.sh:
#   token mounted                                credential helper for github.com and gist.github.com: an empty entry, then `!/usr/local/bin/gh auth git-credential`
#   run twice                                    exactly two entries per host
#   token removed                                exit 1 "no token for github", helper entries removed
#   other credential config                      other hosts untouched
# background.sh:
#   identity unset, token, gh answers            user.name and user.email = <id>+<login>@users.noreply.github.com
#   the user has no name                         login is the name
#   user.email already set                       nothing changed, gh not called
#   no token                                     exit 1, gh not called
#   gh api fails                                 exit 1, identity unset
#   answer without login or id                   exit 1

load helpers

setup() {
  setup_env
  use_real git
  mod="$REPO_ROOT/modules/github"
}

helpers_of() {
  rgit config --global --get-all "credential.$1.helper" || true
}

@test "configure: the credential helper goes through the gh wrapper" {
  token github tok
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(helpers_of https://github.com)" = $'\n!/usr/local/bin/gh auth git-credential' ]
  [ "$(helpers_of https://gist.github.com)" = $'\n!/usr/local/bin/gh auth git-credential' ]
}

@test "configure: repeating it does not add entries" {
  token github tok
  run "$mod/configure.sh"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(helpers_of https://github.com | wc -l)" -eq 2 ]
}

@test "configure: without a token the helper is removed and the step fails" {
  token github tok
  run "$mod/configure.sh"
  rgit config --global credential.https://example.com.helper keep
  rm "$MOORING_TOKEN_DIR/github/token"
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no token for github"* ]]
  [ -z "$(helpers_of https://github.com)" ]
  [ -z "$(helpers_of https://gist.github.com)" ]
  [ "$(helpers_of https://example.com)" = keep ]
}

@test "background: the git identity comes from gh api user" {
  token github tok
  export STUB_GH_OUT_api=$'octo\t42\tOcto Cat'
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [ "$(rgit config --global user.name)" = "Octo Cat" ]
  [ "$(rgit config --global user.email)" = "42+octo@users.noreply.github.com" ]
  logged_re '^gh api user --jq '
}

@test "background: a user without a name uses the login" {
  token github tok
  export STUB_GH_OUT_api=$'octo\t42\toctocat-login'
  run "$mod/background.sh"
  [ "$(rgit config --global user.name)" = octocat-login ]
}

@test "background: an identity that is set stays and gh is not called" {
  token github tok
  rgit config --global user.email mine@example.com
  run "$mod/background.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"git identity already set"* ]]
  [ "$(rgit config --global user.email)" = mine@example.com ]
  [ "$(call_count gh)" -eq 0 ]
}

@test "background: without a token it fails and calls nothing" {
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no token for github"* ]]
  [ "$(call_count gh)" -eq 0 ]
}

@test "background: a gh failure leaves the identity unset" {
  token github tok
  export STUB_GH_EXIT=1
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not read the GitHub user"* ]]
  [ -z "$(rgit config --global user.email || true)" ]
}

@test "background: an answer without login or id fails" {
  token github tok
  export STUB_GH_OUT_api=$'\t\tnobody'
  run "$mod/background.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unexpected answer from gh api user"* ]]
}
