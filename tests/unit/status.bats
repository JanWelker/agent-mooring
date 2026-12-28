#!/usr/bin/env bats
# mooring-status.
#
#   no status files                              prints "No start-up status recorded", exit 0; --failed prints nothing
#   every step ok                                table with MODULE PHASE STATE TIME MESSAGE, one row per file, exit 0
#   duration                                     finished - started in seconds
#   a failed step                                exit 1, row with the message, `kubectl logs mooring-<session>-0 -c <container>` per phase (fetch, agent, background)
#   --failed                                     only the failed rows; nothing and exit 0 when none failed
#   running step (finished null)                 state running, exit 0
#   unreadable status file                       state unreadable, exit 1
#   tabs and newlines in a message               flattened to spaces
#   unknown option                               exit 2, usage
#   several phases of one module                 one row per phase, in the order fetch, configure, background
#   a failed phase, a later phase ok             --failed prints the failed phase only and its container, exit 1

load helpers

setup() {
  setup_env
  st="$REPO_ROOT/rootfs/usr/local/bin/mooring-status"
}

@test "no status files" {
  run "$st"
  [ "$status" -eq 0 ]
  [[ "$output" == "No start-up status recorded in $MOORING_STATUS_DIR." ]]
  run "$st" --failed
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "ok steps are listed in a table and exit 0" {
  write_status alpha ok fetch
  write_status beta ok background
  run "$st"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" =~ ^MODULE[[:space:]]+PHASE[[:space:]]+STATE[[:space:]]+TIME[[:space:]]+MESSAGE$ ]]
  [[ "${lines[1]}" =~ ^alpha[[:space:]]+fetch[[:space:]]+ok[[:space:]]+5s ]]
  [[ "${lines[2]}" =~ ^beta[[:space:]]+background[[:space:]]+ok ]]
  [[ "$output" != *kubectl* ]]
}

@test "a failed step sets exit 1 and points to the container logs" {
  export MOORING_SESSION=demo
  write_status alpha ok configure
  write_status f failed fetch "sha256 mismatch for x"
  write_status c failed configure "no token"
  write_status b failed background "clone failed"
  run "$st"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 mismatch for x"* ]]
  [[ "$output" == *"kubectl logs mooring-demo-0 -c fetch"* ]]
  [[ "$output" == *"kubectl logs mooring-demo-0 -c agent"* ]]
  [[ "$output" == *"kubectl logs mooring-demo-0 -c background"* ]]
}

@test "--failed lists only failed steps" {
  write_status alpha ok configure
  write_status broken failed configure "it broke"
  run "$st" --failed
  [ "$status" -eq 1 ]
  [[ "$output" == "Start-up steps failed:"* ]]
  [[ "$output" == *broken* ]]
  [[ "$output" != *alpha* ]]
}

@test "--failed with nothing failed prints nothing" {
  write_status alpha ok configure
  run "$st" --failed
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a running step is not a failure" {
  write_status alpha running background
  run "$st"
  [ "$status" -eq 0 ]
  [[ "$output" =~ alpha[[:space:]]+background[[:space:]]+running ]]
}

@test "an unreadable status file counts as failed" {
  mkdir -p "$MOORING_STATUS_DIR"
  echo 'not json' >"$MOORING_STATUS_DIR/broken.json"
  run "$st"
  [ "$status" -eq 1 ]
  [[ "$output" =~ broken[[:space:]]+\?[[:space:]]+unreadable ]]
}

@test "tabs and newlines in a message are flattened" {
  write_status alpha failed configure $'line one\ttabbed\nline two'
  run "$st"
  [[ "$output" == *"line one tabbed line two"* ]]
}

@test "an unknown option exits 2" {
  run "$st" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: mooring-status [--failed]"* ]]
}

@test "one row per phase, in phase order" {
  bash -c '. "$MOORING_LIB"
    MOORING_PHASE=background status_end m ok 0 ""
    MOORING_PHASE=configure status_end m failed 2 "configure broke"
    MOORING_PHASE=fetch status_end m ok 0 ""'
  run "$st"
  [ "$status" -eq 1 ]
  [[ "${lines[1]}" =~ ^m[[:space:]]+fetch[[:space:]]+ok ]]
  [[ "${lines[2]}" =~ ^m[[:space:]]+configure[[:space:]]+failed[[:space:]]+[0-9]+s[[:space:]]+configure\ broke$ ]]
  [[ "${lines[3]}" =~ ^m[[:space:]]+background[[:space:]]+ok ]]
}

@test "--failed keeps a failed phase that a later phase did not repeat" {
  export MOORING_SESSION=demo
  bash -c '. "$MOORING_LIB"
    MOORING_PHASE=configure status_end m failed 2 "configure broke"
    MOORING_PHASE=background status_end m ok 0 ""'
  run "$st" --failed
  [ "$status" -eq 1 ]
  [[ "$output" =~ m[[:space:]]+configure[[:space:]]+failed ]]
  [[ "$output" != *background* ]]
  [[ "$output" == *"kubectl logs mooring-demo-0 -c agent"* ]]
}
