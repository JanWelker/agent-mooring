#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# mooring-shell, the sshd ForceCommand, with the tmux, rex and
# mooring-session stubs and the real mooring-status.
#
#   command given (SSH_ORIGINAL_COMMAND)         run as given, nothing printed, no session started
#   env file                                     sourced once; not again when MOORING_ENV_LOADED is set
#   no command                                   failed steps printed, mooring-session called, login shell
#   tmux session main exists                     tmux new -A -s main
#   session in Rex (rex enabled)                 hint with `rex attach ssh://agent@<MOORING_SSH_DOMAIN> main`, login shell
#   rex enabled, no session in Rex               no hint
#   mooring-session fails                        message on stderr, login shell still opens
#   nothing failed                               nothing printed by mooring-status
#   PATH                                         the env file's, then ~/.local/bin
#   unsupported state version (real mooring-session)  failed `mooring` rows and the reason printed, no session, login shell opens

load helpers

setup() {
  setup_env
  msh="$REPO_ROOT/rootfs/usr/local/bin/mooring-shell"
  mkdir -p "$MOORING_RUN_DIR"
}

@test "a command runs as given and prints nothing else" {
  write_status broken failed configure "it broke"
  SSH_ORIGINAL_COMMAND='echo hi; echo there' run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [ "$output" = $'hi\nthere' ]
  [ "$(call_count mooring-session)" -eq 0 ]
}

@test "~/.local/bin comes after the env file's PATH" {
  printf "export PATH='%s'\n" "$MOORING_SYSTEM_PATH" >"$MOORING_RUN_DIR/env"
  PATH="$HOME/.local/bin:$PATH" SSH_ORIGINAL_COMMAND='echo "$PATH"' run "$msh" </dev/null
  [ "$output" = "$MOORING_SYSTEM_PATH:$HOME/.local/bin" ]
}

@test "the exit status of a command is passed on" {
  SSH_ORIGINAL_COMMAND='exit 7' run "$msh" </dev/null
  [ "$status" -eq 7 ]
}

@test "the env file is sourced once" {
  echo "export FROM_ENV=loaded" >"$MOORING_RUN_DIR/env"
  SSH_ORIGINAL_COMMAND='echo "$FROM_ENV $MOORING_ENV_LOADED"' run "$msh" </dev/null
  [ "$output" = "loaded 1" ]
  MOORING_ENV_LOADED=1 SSH_ORIGINAL_COMMAND='echo "[${FROM_ENV:-}]"' run "$msh" </dev/null
  [ "$output" = "[]" ]
}

@test "a login prints failed steps and starts the session before the shell" {
  write_status broken failed configure "it broke"
  write_status fine ok configure
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Start-up steps failed:"* ]]
  [[ "$output" == *"broken"*"it broke"* ]]
  [[ "$output" != *"fine"* ]]
  logged mooring-session
}

@test "a login without failures prints nothing from mooring-status" {
  write_status fine ok configure
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a login attaches the tmux session main" {
  touch "$STUB_STATE/tmux-session"
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  logged 'tmux new -A -s main'
}

@test "a session in Rex gets a hint and a login shell" {
  enable rex
  export MOORING_SSH_DOMAIN=demo.example.com
  touch "$STUB_STATE/rex-session"
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'The session "main" runs in Rex.'* ]]
  [[ "$output" == *"rex attach ssh://agent@demo.example.com main"* ]]
  not_logged_re '^tmux new'
}

@test "a renamed session in Rex is found by its ID and named in the hint" {
  enable rex
  export MOORING_SSH_DOMAIN=demo.example.com
  mkdir -p "$MOORING_RUN_DIR"
  echo session:abc >"$MOORING_RUN_DIR/session.rex-id"
  echo session:abc >"$STUB_STATE/rex-session"
  export STUB_REX_OUT_session_inspect='{"session_id":"session:abc","label":"fix-login"}'
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'The session "fix-login" runs in Rex.'* ]]
  [[ "$output" == *"rex attach ssh://agent@demo.example.com fix-login"* ]]
}

@test "Rex enabled without a session prints no hint" {
  enable rex
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"runs in Rex"* ]]
}

@test "a session that cannot start is reported and the shell still opens" {
  export STUB_MOORING_SESSION_EXIT=1
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not start the session; see mooring-status"* ]]
}

@test "a login on an unsupported volume reports why and opens a shell without a session" {
  # The real mooring-session ahead of its stub, with a fixture harness.
  mkdir -p "$BATS_TEST_TMPDIR/real" "$BATS_TEST_TMPDIR/modules/h" "$HOME/.mooring"
  ln -s "$REPO_ROOT/rootfs/usr/local/bin/mooring-session" "$BATS_TEST_TMPDIR/real/mooring-session"
  export PATH="$BATS_TEST_TMPDIR/real:$PATH"
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  printf 'name: h\ndescription: test\nkind: harness\n' >"$MOORING_MODULES_DIR/h/module.yaml"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$MOORING_MODULES_DIR/h/session.sh"
  chmod +x "$MOORING_MODULES_DIR/h/session.sh"
  enable h
  echo 7 >"$HOME/.mooring/state-version"
  MOORING_PHASE=configure bash -c '. "$MOORING_LIB"; status_end mooring failed 1 "PVC state version 7 is not supported by this image (state version 1); modules not configured, sshd only"'
  run "$msh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" =~ mooring[[:space:]]+configure[[:space:]]+failed ]]
  [[ "$output" == *"the session is not started"* ]]
  [[ "$output" == *"could not start the session; see mooring-status"* ]]
  [ "$(call_count tmux)" -le 1 ]
  not_logged_re '^tmux new'
}
