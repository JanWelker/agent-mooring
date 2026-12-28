#!/usr/bin/env bats
# scripts/release/dry-run.sh: which runs of the release workflow may publish.
#
#   main: push, schedule, workflow_dispatch with dry-run false     dry-run=false
#   main: workflow_dispatch with dry-run true, empty or garbage    dry-run=true
#   main: any other or no event                                    dry-run=true
#   another branch, a tag or no ref, for every event                dry-run=true
#   an argument                                                     exit 2

load helpers

setup() {
  setup_env
  dr="$REPO_ROOT/scripts/release/dry-run.sh"
  unset DRY_RUN_INPUT
}

# decision <ref> <event> [<input>]: the script's output.
decision() {
  GITHUB_REF="$1" GITHUB_EVENT_NAME="$2" DRY_RUN_INPUT="${3-}" run "$dr"
  [ "$status" -eq 0 ]
}

@test "main publishes on push, schedule and a dispatch with dry-run off" {
  decision refs/heads/main push
  [ "$output" = dry-run=false ]
  decision refs/heads/main schedule
  [ "$output" = dry-run=false ]
  decision refs/heads/main workflow_dispatch false
  [ "$output" = dry-run=false ]
}

@test "a dispatch on main is a dry run unless the input is exactly false" {
  local input
  for input in true "" False no 0; do
    decision refs/heads/main workflow_dispatch "$input"
    [ "$output" = dry-run=true ] || {
      echo "input '$input' published" >&2
      return 1
    }
  done
}

@test "an unknown or missing event on main is a dry run" {
  decision refs/heads/main pull_request
  [ "$output" = dry-run=true ]
  decision refs/heads/main ""
  [ "$output" = dry-run=true ]
}

@test "every run outside main is a dry run" {
  local ref event
  for ref in refs/heads/feature refs/heads/main2 refs/tags/1.0.0 ""; do
    for event in push schedule workflow_dispatch; do
      decision "$ref" "$event" false
      [ "$output" = dry-run=true ] || {
        echo "$ref $event published" >&2
        return 1
      }
    done
  done
}

@test "an argument exits 2" {
  run "$dr" --publish
  [ "$status" -eq 2 ]
}
