#!/usr/bin/env bats
# mooring-busy: one marker per harness session in $MOORING_RUN_DIR/busy.
#
#   start                                        marker named by session_id from stdin JSON, created or refreshed
#   start without stdin JSON                     marker `default`
#   stop                                         removes that session's marker, others stay
#   session_id with unsafe characters            only [A-Za-z0-9_-] kept, so no path escapes the directory
#   check                                        exit 0 with a fresh marker, 1 with none
#   check, stale marker                          not counted after MOORING_BUSY_STALE seconds; one fresh marker is enough
#   start and stop                               print nothing, exit 0 even when the directory is not writable
#   unknown argument                             exit 2 with a usage line

load helpers

setup() {
  setup_env
  busy="$REPO_ROOT/rootfs/usr/local/bin/mooring-busy"
  dir="$MOORING_RUN_DIR/busy"
}

@test "start writes a marker named by the session_id" {
  run "$busy" start <<<'{"session_id":"abc-123","hook_event_name":"UserPromptSubmit"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -f "$dir/abc-123" ]
}

@test "start without JSON writes the default marker" {
  run "$busy" start </dev/null
  [ "$status" -eq 0 ]
  [ -f "$dir/default" ]
}

@test "start with JSON without a session_id writes the default marker" {
  run "$busy" start <<<'{"other":1}'
  [ "$status" -eq 0 ]
  [ -f "$dir/default" ]
}

@test "start with input that is not JSON writes the default marker and exits 0" {
  run "$busy" start <<<'not json'
  [ "$status" -eq 0 ]
  [ -f "$dir/default" ]
}

@test "start refreshes an old marker" {
  mkdir -p "$dir"
  touch -d '2 hours ago' "$dir/s1"
  run "$busy" start <<<'{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  [ $(($(date +%s) - $(stat -c %Y "$dir/s1"))) -lt 60 ]
}

@test "stop removes only that session's marker" {
  "$busy" start <<<'{"session_id":"one"}'
  "$busy" start <<<'{"session_id":"two"}'
  run "$busy" stop <<<'{"session_id":"one"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$dir/one" ]
  [ -f "$dir/two" ]
}

@test "stop with no marker and no directory exits 0" {
  run "$busy" stop <<<'{"session_id":"none"}'
  [ "$status" -eq 0 ]
}

@test "unsafe characters of the session_id are dropped" {
  run "$busy" start <<<'{"session_id":"../../etc/x y"}'
  [ "$status" -eq 0 ]
  [ -f "$dir/etcxy" ]
  [ ! -e "$MOORING_RUN_DIR/etc" ]
  [ "$(find "$MOORING_RUN_DIR" -type f | wc -l)" -eq 1 ]
}

@test "a session_id of only unsafe characters becomes default" {
  run "$busy" start <<<'{"session_id":"///"}'
  [ "$status" -eq 0 ]
  [ -f "$dir/default" ]
}

@test "check fails with no marker and no directory" {
  run "$busy" check
  [ "$status" -eq 1 ]
}

@test "check fails with an empty directory" {
  mkdir -p "$dir"
  run "$busy" check
  [ "$status" -eq 1 ]
}

@test "check succeeds with a fresh marker and fails again after stop" {
  "$busy" start <<<'{"session_id":"s1"}'
  run "$busy" check
  [ "$status" -eq 0 ]
  "$busy" stop <<<'{"session_id":"s1"}'
  run "$busy" check
  [ "$status" -eq 1 ]
}

@test "check does not count a stale marker" {
  mkdir -p "$dir"
  touch -d '2 hours ago' "$dir/old"
  run "$busy" check
  [ "$status" -eq 1 ]
}

@test "MOORING_BUSY_STALE sets the age" {
  mkdir -p "$dir"
  touch -d '100 seconds ago' "$dir/s1"
  MOORING_BUSY_STALE=50 run "$busy" check
  [ "$status" -eq 1 ]
  MOORING_BUSY_STALE=500 run "$busy" check
  [ "$status" -eq 0 ]
}

@test "a fresh marker counts next to a stale one" {
  mkdir -p "$dir"
  touch -d '2 hours ago' "$dir/old"
  touch "$dir/new"
  run "$busy" check
  [ "$status" -eq 0 ]
}

@test "start and stop exit 0 and print nothing when the directory cannot be written" {
  mkdir -p "$BATS_TEST_TMPDIR/ro"
  : >"$BATS_TEST_TMPDIR/ro/file"
  MOORING_RUN_DIR="$BATS_TEST_TMPDIR/ro/file" run "$busy" start <<<'{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  MOORING_RUN_DIR="$BATS_TEST_TMPDIR/ro/file" run "$busy" stop <<<'{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "an unknown argument prints the usage and exits 2" {
  run "$busy" bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: mooring-busy start|stop|check"* ]]
}

@test "no argument prints the usage and exits 2" {
  run "$busy"
  [ "$status" -eq 2 ]
}
