#!/usr/bin/env bats
# mooring-session, with the tmux and rex stubs (stateful: new creates the
# session, has-session and `session inspect` report it) and a fixture harness
# module `h` whose session.sh is the pane command.
#
#   no harness module enabled                    exit 0, nothing started
#   tmux only                                    tmux new-session -d -s main -c $HOME <session.sh>; lock removed afterwards
#   session already in tmux                      nothing started
#   Rex enabled and `rex version` works          rex server start --restore=false, rex new main --cwd $HOME -- <session.sh>; no tmux
#   Rex, workers and the ssh config              `rex hosts add <name> ssh://agent@<host>` per worker; a label that is listed already is left alone
#   Rex, workers, no ssh config                  no host added
#   Rex, no workers                              no host added
#   tmux, workers                                no hosts call
#   session already in Rex                       nothing started
#   Rex failure (server start fails)             falls back to tmux, warning
#   Rex failure (rex version fails)              tmux without touching the Rex server
#   one repository cloned                        session starts in that directory
#   one repository, not cloned / two repositories session starts in $HOME
#   repos status running                         waits (MOORING_SESSION_WAIT=1 here), then starts
#   repos status ok                              no wait
#   stale lock of a dead process                 removed, session starts
#   session.sh not executable                    exit 1
#   --stop with Rex                              rex server stop and tmux kill-server, exit 0 even when both fail
#   --stop without Rex                           tmux kill-server only
#   unknown argument                             exit 1
#   PATH of the session                          system directories, then ~/.local/bin
#   state version newer or not a number          exit 1 with the reason, nothing started; --stop still works

load helpers

setup() {
  setup_env
  sess="$REPO_ROOT/rootfs/usr/local/bin/mooring-session"
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  mkdir -p "$MOORING_MODULES_DIR/h" "$MOORING_RUN_DIR"
  printf 'name: h\ndescription: test\nkind: harness\n' >"$MOORING_MODULES_DIR/h/module.yaml"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$MOORING_MODULES_DIR/h/session.sh"
  chmod +x "$MOORING_MODULES_DIR/h/session.sh"
  pane="$MOORING_MODULES_DIR/h/session.sh"
}

@test "without a harness module nothing starts" {
  enable github
  run "$sess"
  [ "$status" -eq 0 ]
  [ "$(call_count tmux)" -eq 0 ]
  [ "$(call_count rex)" -eq 0 ]
}

@test "tmux: the session starts in HOME and the lock is released" {
  enable h
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
  [ "$(call_count rex)" -eq 0 ]
  [ ! -e "$MOORING_RUN_DIR/session.lock" ]
}

@test "the session gets ~/.local/bin after the system directories" {
  enable h
  export STUB_ENV_VARS=PATH
  PATH="$HOME/.local/bin:$PATH" run "$sess"
  [ "$status" -eq 0 ]
  logged "env PATH=$MOORING_SYSTEM_PATH:$HOME/.local/bin"
}

@test "tmux: a running session is left alone" {
  enable h
  touch "$STUB_STATE/tmux-session"
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^tmux new-session'
}

@test "rex: the session starts in Rex, not in tmux" {
  enable h rex
  run "$sess"
  [ "$status" -eq 0 ]
  logged_re '^rex version'
  logged 'rex server start --restore=false'
  logged "rex new main --cwd $HOME -- $pane"
  not_logged_re '^tmux new-session'
  [[ "$output" == *"session main runs in Rex"* ]]
}

@test "rex: a session that runs in Rex is left alone" {
  enable h rex
  touch "$STUB_STATE/rex-session"
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^rex new'
  not_logged_re '^tmux new-session'
}

@test "rex: the session's ID is recorded after it is created" {
  enable h rex
  export STUB_REX_OUT_session_inspect='{"session_id":"session:abc","label":"main"}'
  run "$sess"
  [ "$status" -eq 0 ]
  logged "rex new main --cwd $HOME -- $pane"
  [ "$(cat "$MOORING_RUN_DIR/session.rex-id")" = session:abc ]
}

@test "rex: a renamed session is found by its recorded ID and left alone" {
  enable h rex
  mkdir -p "$MOORING_RUN_DIR"
  echo session:abc >"$MOORING_RUN_DIR/session.rex-id"
  echo session:abc >"$STUB_STATE/rex-session"
  run "$sess"
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false session inspect session:abc'
  not_logged_re '^rex new'
  not_logged_re '^tmux new-session'
}

@test "rex: a recorded ID of a session that is gone starts a new session" {
  enable h rex
  mkdir -p "$MOORING_RUN_DIR"
  echo session:old >"$MOORING_RUN_DIR/session.rex-id"
  export STUB_REX_OUT_session_inspect='{"session_id":"session:new","label":"main"}'
  run "$sess"
  [ "$status" -eq 0 ]
  logged "rex new main --cwd $HOME -- $pane"
  [ "$(cat "$MOORING_RUN_DIR/session.rex-id")" = session:new ]
}

@test "rex failure falls back to tmux" {
  enable h rex
  export STUB_REX_EXIT_server_start=1
  run "$sess"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Rex failed; starting the session in tmux"* ]]
  logged "tmux new-session -d -s main -c $HOME $pane"
  not_logged_re '^rex new'
}

@test "rex that does not run falls back to tmux without starting a server" {
  enable h rex
  export STUB_REX_EXIT_version=1
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
  not_logged_re '^rex (server|new)'
}

@test "rex failure on the session itself falls back to tmux" {
  enable h rex
  export STUB_REX_EXIT_new=1
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
}

@test "one cloned repository is the working directory" {
  enable h repos
  export MOORING_REPOS="acme/app"
  mkdir -p "$HOME/app/.git"
  write_status repos ok background
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME/app $pane"
}

@test "a repository with a path is the working directory" {
  enable h repos
  export MOORING_REPOS="acme/app@~/work/app"
  mkdir -p "$HOME/work/app/.git"
  write_status repos ok background
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME/work/app $pane"
}

@test "a repository that is not cloned, or two repositories, start in HOME" {
  enable h repos
  export MOORING_REPOS="acme/app"
  write_status repos failed background "clone failed"
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
  rm "$STUB_STATE/tmux-session"
  : >"$STUB_LOG"
  export MOORING_REPOS=$'acme/app\nacme/other'
  mkdir -p "$HOME/app/.git" "$HOME/other/.git"
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
}

@test "a running clone delays the start, then the session starts anyway" {
  enable h repos
  export MOORING_REPOS="acme/app" MOORING_SESSION_WAIT=1
  write_status repos running background
  run "$sess"
  [ "$status" -eq 0 ]
  [[ "$output" == *"waiting for the repository clones (at most 1s)"* ]]
  logged "tmux new-session -d -s main -c $HOME $pane"
}

@test "a finished clone does not delay the start" {
  enable h repos
  export MOORING_REPOS="acme/app"
  write_status repos ok background
  run "$sess"
  [ "$status" -eq 0 ]
  [[ "$output" != *"waiting for the repository clones"* ]]
}

@test "a stale lock of a dead process is removed" {
  enable h
  mkdir -p "$MOORING_RUN_DIR/session.lock"
  echo 999999 >"$MOORING_RUN_DIR/session.lock/pid"
  run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
  [ ! -e "$MOORING_RUN_DIR/session.lock" ]
}

@test "a session.sh that is not executable fails" {
  enable h
  chmod -x "$pane"
  run "$sess"
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing or not executable"* ]]
}

@test "--stop stops Rex and tmux and ignores their errors" {
  enable h rex
  export STUB_REX_EXIT=1 STUB_TMUX_EXIT=1
  run "$sess" --stop
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false server stop'
  logged 'tmux kill-server'
}

@test "--stop without the rex module leaves Rex alone" {
  enable h
  run "$sess" --stop
  [ "$status" -eq 0 ]
  [ "$(call_count rex)" -eq 0 ]
  logged 'tmux kill-server'
}

@test "an unknown argument fails" {
  run "$sess" --bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: mooring-session"* ]]
}

# workers_cfg: the entrypoint's ssh config and two workers.
workers_cfg() {
  echo '# ssh config' >"$MOORING_RUN_DIR/ssh_config"
  export MOORING_WORKERS="magni.ssh.example.com modi.ssh.example.com"
}

@test "rex: each worker is added as a Rex host" {
  enable h rex
  workers_cfg
  run "$sess"
  [ "$status" -eq 0 ]
  logged 'rex --autostart=false hosts list --json'
  logged 'rex --autostart=false hosts add magni ssh://agent@magni.ssh.example.com'
  logged 'rex --autostart=false hosts add modi ssh://agent@modi.ssh.example.com'
}

@test "rex: a worker that is a Rex host already is not added again" {
  enable h rex
  workers_cfg
  export STUB_REX_OUT_hosts_list='{"hosts":[{"label":"magni"}]}'
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^rex .*hosts add magni '
  logged 'rex --autostart=false hosts add modi ssh://agent@modi.ssh.example.com'
}

@test "rex: a failing hosts add warns and the session still runs" {
  enable h rex
  workers_cfg
  export STUB_REX_EXIT_hosts_add=1
  run "$sess"
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not add the worker magni as a Rex host"* ]]
  [[ "$output" == *"could not add the worker modi as a Rex host"* ]]
  [[ "$output" == *"session main runs in Rex"* ]]
}

@test "rex: no worker is added without the ssh config" {
  enable h rex
  export MOORING_WORKERS="magni.ssh.example.com"
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^rex .*hosts '
}

@test "rex: no host is added without workers" {
  enable h rex
  echo '# ssh config' >"$MOORING_RUN_DIR/ssh_config"
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^rex .*hosts add '
}

@test "tmux: workers are not added anywhere" {
  enable h
  workers_cfg
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^rex '
}

@test "rex: a session that runs in Rex already does not add the workers" {
  enable h rex
  workers_cfg
  touch "$STUB_STATE/rex-session"
  run "$sess"
  [ "$status" -eq 0 ]
  not_logged_re '^rex .*hosts '
}

@test "an unsupported state version starts no session" {
  enable h rex
  mkdir -p "$HOME/.mooring"
  for v in 7 garbage; do
    echo "$v" >"$HOME/.mooring/state-version"
    run "$sess"
    [ "$status" -eq 1 ]
    [[ "$output" == *"PVC state version $v is not supported"*"the session is not started"* ]]
    [ "$(call_count tmux)" -eq 0 ]
    [ "$(call_count rex)" -eq 0 ]
    [ "$(cat "$HOME/.mooring/state-version")" = "$v" ]
  done
  run "$sess" --stop
  [ "$status" -eq 0 ]
  logged 'tmux kill-server'
}

@test "a supported older state version starts the session" {
  enable h
  mkdir -p "$HOME/.mooring"
  echo 1 >"$HOME/.mooring/state-version"
  MOORING_STATE_VERSION=2 run "$sess"
  [ "$status" -eq 0 ]
  logged "tmux new-session -d -s main -c $HOME $pane"
}
