#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# mooring-background (phase 3), run with --once against fixture modules.
#
#   ready marker missing                         waits MOORING_READY_TIMEOUT (1 s here), exit 1, each step failed "phase 2 did not finish", no step ran
#   ready marker appears while waiting           steps run, exit 0
#   steps of enabled modules with background.sh  all run, status ok, phase background, exit 0
#   output                                       prefixed `[background] [<module>]`
#   one step fails                               status failed with exit and last line, the others still run, exit 1
#   env file                                     sourced before the steps run
#   module without background.sh, disabled one   not run
#   background.timeout from module.yaml          step killed, status failed "timed out after 1s"
#   no steps                                     exit 0
#   state version newer or not a number          no step runs, exit 1, mooring.json failed in phase background, earlier background records removed
#   a failed configure, then a passing step      both phases kept; mooring-status --failed still shows the configure failure
#   a configure retry that passes                mooring-status --failed prints nothing
#   SIGTERM without --once                       the sidecar idles after the steps and exits 143 on TERM
#   unknown argument                             exit 1

load helpers

setup() {
  setup_env
  bg="$REPO_ROOT/rootfs/usr/local/bin/mooring-background"
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  mkdir -p "$MOORING_MODULES_DIR" "$MOORING_RUN_DIR"
}

# step <name> <script body> [<background.timeout>]
step() {
  mkdir -p "$MOORING_MODULES_DIR/$1"
  {
    printf 'name: %s\ndescription: test\nkind: integration\n' "$1"
    [ -z "${3:-}" ] || printf 'background:\n  timeout: %s\n' "$3"
  } >"$MOORING_MODULES_DIR/$1/module.yaml"
  printf '#!/usr/bin/env bash\nset -euo pipefail\n. "$MOORING_LIB"\n%s\n' "$2" >"$MOORING_MODULES_DIR/$1/background.sh"
  chmod +x "$MOORING_MODULES_DIR/$1/background.sh"
}

@test "without the ready marker no step runs and every step is failed" {
  step a 'touch "$HOME/ran-a"'
  step b 'touch "$HOME/ran-b"'
  enable a b
  MOORING_READY_TIMEOUT=1 run "$bg" --once
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/ran-a" ]
  [ ! -e "$HOME/ran-b" ]
  [ "$(status_of a)" = failed ]
  [ "$(jqf "$MOORING_STATUS_DIR/b.json" .message)" = "phase 2 did not finish" ]
  [[ "$output" == *"phase 2 did not finish within 1s"* ]]
}

@test "a ready marker that appears while waiting starts the steps" {
  step a 'touch "$HOME/ran-a"'
  enable a
  (
    sleep 0.3
    touch "$MOORING_RUN_DIR/ready"
  ) &
  MOORING_READY_TIMEOUT=5 run "$bg" --once
  wait
  [ "$status" -eq 0 ]
  [ -e "$HOME/ran-a" ]
  [ "$(status_of a)" = ok ]
}

@test "every step of an enabled module runs with prefixed output and status" {
  step a 'log "hello from a"'
  step b 'log "hello from b"'
  step c 'touch "$HOME/ran-c"'
  mkdir -p "$MOORING_MODULES_DIR/nostep"
  printf 'name: nostep\ndescription: t\nkind: integration\n' >"$MOORING_MODULES_DIR/nostep/module.yaml"
  touch "$MOORING_RUN_DIR/ready"
  enable a b nostep
  run "$bg" --once
  [ "$status" -eq 0 ]
  [[ "$output" == *"[background] [a] hello from a"* ]]
  [[ "$output" == *"[background] [b] hello from b"* ]]
  [ "$(status_of a)" = ok ]
  [ "$(jqf "$MOORING_STATUS_DIR/b.json" .phase)" = background ]
  [ "$(jqf "$MOORING_STATUS_DIR/a.json" .exit)" = 0 ]
  [ ! -e "$MOORING_STATUS_DIR/nostep.json" ]
  [ ! -e "$MOORING_STATUS_DIR/c.json" ]
  [ ! -e "$HOME/ran-c" ]
}

@test "a failing step is recorded and the others still run" {
  step bad 'echo "first"; echo "boom" >&2; exit 4'
  step good 'touch "$HOME/ran-good"'
  touch "$MOORING_RUN_DIR/ready"
  enable bad good
  run "$bg" --once
  [ "$status" -eq 1 ]
  [ "$(status_of bad)" = failed ]
  [ "$(jqf "$MOORING_STATUS_DIR/bad.json" .exit)" = 4 ]
  [ "$(jqf "$MOORING_STATUS_DIR/bad.json" .message)" = boom ]
  [ "$(status_of good)" = ok ]
  [ -e "$HOME/ran-good" ]
  [[ "$output" == *"1 step(s) failed"* ]]
}

@test "the env file is sourced before the steps" {
  step a 'echo "$FROM_ENV" >"$HOME/seen"'
  touch "$MOORING_RUN_DIR/ready"
  echo "export FROM_ENV='from the env file'" >"$MOORING_RUN_DIR/env"
  enable a
  run "$bg" --once
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/seen")" = "from the env file" ]
}

@test "a module that is not enabled does not run" {
  step a 'touch "$HOME/ran-a"'
  step b 'touch "$HOME/ran-b"'
  touch "$MOORING_RUN_DIR/ready"
  enable b
  run "$bg" --once
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/ran-a" ]
  [ -e "$HOME/ran-b" ]
}

@test "background.timeout ends a step that runs too long" {
  step slow 'exec sleep 5' 1
  touch "$MOORING_RUN_DIR/ready"
  enable slow
  run "$bg" --once
  [ "$status" -eq 1 ]
  [ "$(status_of slow)" = failed ]
  [[ "$(jqf "$MOORING_STATUS_DIR/slow.json" .message)" == "timed out after 1s"* ]]
}

@test "no steps is a success" {
  touch "$MOORING_RUN_DIR/ready"
  enable
  run "$bg" --once
  [ "$status" -eq 0 ]
  [[ "$output" == *"done"* ]]
}

@test "without --once it idles after the steps and exits on SIGTERM" {
  command -v setsid >/dev/null || skip "setsid is not available"
  step a 'touch "$HOME/ran-a"'
  touch "$MOORING_RUN_DIR/ready"
  enable a
  # Its own process group: the TERM handler signals the whole group.
  setsid "$bg" >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -e "$HOME/ran-a" ] && grep -q "done" "$BATS_TEST_TMPDIR/out" && break
    sleep 0.2
  done
  kill -0 "$pid"
  kill -TERM "$pid"
  rc=0
  wait "$pid" || rc=$?
  [ "$rc" -eq 143 ]
  grep -q stopping "$BATS_TEST_TMPDIR/out"
}

@test "an unknown argument fails" {
  run "$bg" --bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: mooring-background"* ]]
}

@test "an unsupported state version runs no step" {
  step a 'touch "$HOME/ran-a"'
  enable a
  touch "$MOORING_RUN_DIR/ready"
  MOORING_PHASE=background bash -c '. "$MOORING_LIB"; status_end a ok 0 ""'
  MOORING_PHASE=configure bash -c '. "$MOORING_LIB"; status_end mooring failed 1 "from configure"'
  mkdir -p "$HOME/.mooring"
  for v in 7 garbage; do
    echo "$v" >"$HOME/.mooring/state-version"
    run "$bg" --once
    [ "$status" -eq 1 ]
    [ ! -e "$HOME/ran-a" ]
    [ ! -e "$MOORING_STATUS_DIR/a.json" ]
    [ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .phases.background.state)" = failed ]
    [[ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .phases.background.message)" == *"no background step runs"* ]]
    [ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .phases.configure.message)" = "from configure" ]
    [ "$(cat "$HOME/.mooring/state-version")" = "$v" ]
  done
}

@test "a failed configure stays reported after the background step passes" {
  export MOORING_SESSION=demo
  step a 'true'
  enable a
  touch "$MOORING_RUN_DIR/ready"
  bash -c '. "$MOORING_LIB"; status_start a configure; MOORING_PHASE=configure status_end a failed 3 "no token"'
  run "$bg" --once
  [ "$status" -eq 0 ]
  [ "$(jqf "$MOORING_STATUS_DIR/a.json" .phases.background.state)" = ok ]
  run mooring-status --failed
  [ "$status" -eq 1 ]
  [[ "$output" =~ a[[:space:]]+configure[[:space:]]+failed[[:space:]]+[0-9]+s[[:space:]]+no\ token ]]
  [[ "$output" != *background*ok* ]]
  [[ "$output" == *"kubectl logs mooring-demo-0 -c agent"* ]]
  [[ "$output" != *"-c background"* ]]
  run mooring-status
  [ "$status" -eq 1 ]
  [[ "$output" =~ a[[:space:]]+configure[[:space:]]+failed ]]
  [[ "$output" =~ a[[:space:]]+background[[:space:]]+ok ]]
  bash -c '. "$MOORING_LIB"; status_start a configure; MOORING_PHASE=configure status_end a ok 0 ""'
  run mooring-status --failed
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
