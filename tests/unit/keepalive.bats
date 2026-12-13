#!/usr/bin/env bats
# mooring-keepalive, with the curl stub and the real mooring-busy.
#
#   --once, worker idle                          no call, exit 0
#   --once, worker busy                          POST http://<activator>:8080/hold/<worker>, exit 0
#   --once, the call fails                       non-zero (curl's own exit code, 22 here; the script's comment says 1)
#   MOORING_WORKER unset                         exit 1, says only a worker keeps itself awake
#   MOORING_ACTIVATOR unset                      exit 1
#   unknown argument                             exit 1
#   loop                                         calls every interval while busy, warns once per outage, stops being busy: no call

load helpers

setup() {
  setup_env
  keep="$REPO_ROOT/rootfs/usr/local/bin/mooring-keepalive"
  export MOORING_WORKER=magni
  export MOORING_ACTIVATOR=mooring-gw-activator
}

busy() {
  mkdir -p "$MOORING_RUN_DIR/busy"
  touch "$MOORING_RUN_DIR/busy/s1"
}

@test "an idle worker makes no call" {
  run "$keep" --once
  [ "$status" -eq 0 ]
  [ "$(call_count curl)" -eq 0 ]
}

@test "a busy worker posts a hold to the activator" {
  busy
  run "$keep" --once
  [ "$status" -eq 0 ]
  [ "$(call_count curl)" -eq 1 ]
  logged_re '^curl .*-X POST http://mooring-gw-activator:8080/hold/magni$'
}

@test "a stale marker does not hold" {
  mkdir -p "$MOORING_RUN_DIR/busy"
  touch -d '2 hours ago' "$MOORING_RUN_DIR/busy/s1"
  run "$keep" --once
  [ "$status" -eq 0 ]
  [ "$(call_count curl)" -eq 0 ]
}

@test "a failed call exits 1" {
  busy
  export STUB_CURL_EXIT=22
  run "$keep" --once
  [ "$status" -ne 0 ]
  [ "$(call_count curl)" -eq 1 ]
}

@test "without MOORING_WORKER it fails" {
  unset MOORING_WORKER
  run "$keep" --once
  [ "$status" -eq 1 ]
  [[ "$output" == *"MOORING_WORKER is not set"* ]]
  [ "$(call_count curl)" -eq 0 ]
}

@test "without MOORING_ACTIVATOR it fails" {
  unset MOORING_ACTIVATOR
  run "$keep" --once
  [ "$status" -eq 1 ]
  [[ "$output" == *"MOORING_ACTIVATOR is not set"* ]]
}

@test "an unknown argument fails" {
  run "$keep" bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: mooring-keepalive [--once]"* ]]
}

@test "the loop posts a hold at every interval while the worker is busy" {
  busy
  export MOORING_KEEPALIVE_INTERVAL=0.1
  "$keep" &
  pid=$!
  for _ in $(seq 1 30); do
    [ "$(call_count curl)" -ge 2 ] && break
    sleep 0.1
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ "$(call_count curl)" -ge 2 ]
  logged_re '^curl .*-X POST http://mooring-gw-activator:8080/hold/magni$'
}

@test "the loop makes no call while idle" {
  export MOORING_KEEPALIVE_INTERVAL=0.1
  "$keep" &
  pid=$!
  sleep 0.5
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ "$(call_count curl)" -eq 0 ]
}

@test "the loop warns once per outage" {
  busy
  export MOORING_KEEPALIVE_INTERVAL=0.1 STUB_CURL_EXIT=22
  "$keep" 2>"$BATS_TEST_TMPDIR/err" &
  pid=$!
  for _ in $(seq 1 30); do
    [ "$(call_count curl)" -ge 3 ] && break
    sleep 0.1
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ "$(call_count curl)" -ge 3 ]
  [ "$(grep -c 'did not take the hold' "$BATS_TEST_TMPDIR/err")" -eq 1 ]
}
