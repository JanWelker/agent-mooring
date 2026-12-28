#!/usr/bin/env bats
# The Makefile's input checks, run with `make -C <repo>` and nothing built.
#
#   claude-code-version                          the chart's pin; a missing, empty or non-X.Y.Z pin fails
#   image                                        fails on a bad pin before calling docker
#   a target whose program is not on PATH       fails with "<target>: <program> is not on PATH"

load helpers

setup() {
  setup_env
  chart="$BATS_TEST_TMPDIR/chart"
  mkdir -p "$chart"
}

# pin <yaml>: the fixture chart's values.yaml.
pin() {
  printf '%s\n' "$1" >"$chart/values.yaml"
}

@test "claude-code-version prints the chart's pin" {
  run make -s -C "$REPO_ROOT" claude-code-version
  [ "$status" -eq 0 ]
  [ "$output" = "$(yq -r '.modules["claude-code"].version' "$REPO_ROOT/chart/agent-mooring/values.yaml")" ]
  [[ "$output" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  pin 'modules: {claude-code: {version: "1.2.3"}}'
  run make -s -C "$REPO_ROOT" claude-code-version CHART="$chart"
  [ "$status" -eq 0 ]
  [ "$output" = 1.2.3 ]
}

@test "claude-code-version fails without a usable pin" {
  local v
  for v in 'modules: {claude-code: {enabled: true}}' 'modules: {claude-code: {version: ""}}' \
    'modules: {claude-code: {version: latest}}' 'modules: {claude-code: {version: "1.2"}}' 'modules: {}'; do
    pin "$v"
    run make -s -C "$REPO_ROOT" claude-code-version CHART="$chart"
    [ "$status" -ne 0 ] || {
      echo "accepted: $v" >&2
      return 1
    }
    [[ "$output" == *"modules.claude-code.version in $chart/values.yaml is"* ]]
  done
}

@test "image stops at a bad pin before it builds anything" {
  pin 'modules: {claude-code: {version: latest}}'
  # docker and trivy are the stubs: any call would be logged.
  run make -s -C "$REPO_ROOT" image CHART="$chart"
  [ "$status" -ne 0 ]
  [[ "$output" == *"image: modules.claude-code.version"* ]]
  not_logged_re '^docker'
}

@test "a target fails when a program it calls is not on PATH" {
  local bin="$BATS_TEST_TMPDIR/bin" p
  mkdir -p "$bin"
  for p in bash make git sed; do
    ln -s "$(command -v "$p")" "$bin/$p"
  done
  PATH="$bin" run make -s -C "$REPO_ROOT" unit
  [ "$status" -ne 0 ]
  [[ "$output" == *"unit: bats is not on PATH"* ]]
  PATH="$bin" run make -s -C "$REPO_ROOT" modules
  [[ "$output" == *"modules: helm is not on PATH"* ]]
  PATH="$bin" run make -s -C "$REPO_ROOT" e2e
  [[ "$output" == *"e2e: docker is not on PATH"* ]]
}
