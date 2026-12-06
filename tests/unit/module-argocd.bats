#!/usr/bin/env bats
# modules/argocd/configure.sh (the token wrapper is covered by token.bats).
#
#   server set                                   env file: ARGOCD_SERVER=<server>:443, ARGOCD_OPTS=--grpc-web, GRPC_ENFORCE_ALPN_ENABLED=false; exit 0
#   token mounted / not mounted                  no warning / warning "no token for argocd yet", exit 0 either way
#   server empty or unset                        exit 1 "MOORING_ARGOCD_SERVER is empty"; env file not written
#   the token                                    never written to the env file

load helpers

setup() {
  setup_env
  cfg="$REPO_ROOT/modules/argocd/configure.sh"
}

env_of() {
  bash -c '. "$1"; printf %s "${!2}"' _ "$MOORING_RUN_DIR/env" "$1"
}

@test "writes the CLI settings to the env file" {
  token argocd s3cr3t
  MOORING_ARGOCD_SERVER=argocd.example.com run "$cfg"
  [ "$status" -eq 0 ]
  [ "$(env_of ARGOCD_SERVER)" = argocd.example.com:443 ]
  [ "$(env_of ARGOCD_OPTS)" = --grpc-web ]
  [ "$(env_of GRPC_ENFORCE_ALPN_ENABLED)" = false ]
  [[ "$output" != *"no token"* ]]
  run grep -q s3cr3t "$MOORING_RUN_DIR/env"
  [ "$status" -eq 1 ]
}

@test "a missing token is a warning, not a failure" {
  MOORING_ARGOCD_SERVER=argocd.example.com run "$cfg"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no token for argocd yet"* ]]
}

@test "an empty or unset server fails" {
  MOORING_ARGOCD_SERVER="" run "$cfg"
  [ "$status" -eq 1 ]
  [[ "$output" == *"MOORING_ARGOCD_SERVER is empty"* ]]
  run "$cfg"
  [ "$status" -eq 1 ]
  [ ! -e "$MOORING_RUN_DIR/env" ]
}
