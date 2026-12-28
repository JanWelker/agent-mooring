#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# mooring-entrypoint (phase 2), with the ssh-keygen, sshd and mooring-session
# stubs and fixture modules in $BATS_TEST_TMPDIR/modules.
#
# Start-up steps:
#   empty PVC                                    exit 0; state-version 1 written; host keys, env, sshd_config, ready; sshd -D -e started
#   host keys exist                              not generated again
#   host keys Secret mounted                     keys copied 0600 to $MOORING_HOST_KEYS_DIR, none generated, none on the PVC, sshd_config points there;
#                                                a missing key: exit 1
#   authorized_keys                              sshd reads the ConfigMap file; PermitUserRC no; an old ~/.ssh/authorized_keys removed
#   authorized_keys source missing               warning; sshd still starts
#   env file                                     exports with quoting; no HOME, tokens or MOORING_PHASE; mode 0600
#   MOORING_SSHD_LISTEN                          host and port in sshd_config; a value without a port: exit 1
#   source penalties                             loopback exempt on any listen address, nothing else
#   stale ready marker                           removed before the modules run
#   commands planted in ~/.local/bin, first on PATH  none runs; the env file's PATH is the system PATH
# State version:
#   missing                                      written (1), modules configured
#   older                                        upgraded, modules configured
#   newer, or not a number                       mooring.json failed, no module configured, no session, ready and sshd still there, file untouched
#   a directory instead of the file              the same; sshd still starts
#   good again                                   an old mooring.json is removed; a failure fetch recorded stays
#   container restart, newer version             configure records of the earlier start removed, fetch and background ones kept
# Container restart (same emptyDir):
#   configure passes on the retry                its failed record is replaced; the module's background record stays
# Modules:
#   configure failure                            status failed with the last output line, loop continues, ready written, exit 0
#   configure success                            status ok, env_set lines in the env file
#   module without configure.sh                  skipped
# Session:
#   harness module enabled                       mooring-session started
#   no harness                                   not started
# check:
#   `check`                                      configure runs, `sshd -t -f <config>`, no session, no -D
# Workers:
#   MOORING_WORKERS, MOORING_ACTIVATOR and the key  ssh_config with a Host block per worker (ProxyCommand through the activator); key copied 0600 to $XDG_RUNTIME_DIR/worker-key
#   no key file                                  no ssh_config, a log line, exit 0
#   no MOORING_WORKERS or no MOORING_ACTIVATOR   no ssh_config; an old one is removed
#   MOORING_WORKER and MOORING_ACTIVATOR         mooring-keepalive started (run mode only)
#   no MOORING_WORKER / no MOORING_ACTIVATOR     mooring-keepalive not started
# Usage:
#   unknown argument                             exit 1

load helpers

setup() {
  setup_env
  entry="$REPO_ROOT/rootfs/usr/local/bin/mooring-entrypoint"
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  mkdir -p "$MOORING_MODULES_DIR" "$MOORING_ETC_DIR/ssh"
  echo 'ssh-ed25519 AAAA test@example' >"$MOORING_ETC_DIR/ssh/authorized_keys"
  export MOORING_SESSION=demo
}

# module <name> <kind> [<configure.sh body>]
module() {
  mkdir -p "$MOORING_MODULES_DIR/$1"
  printf 'name: %s\ndescription: test\nkind: %s\n' "$1" "$2" >"$MOORING_MODULES_DIR/$1/module.yaml"
  if [ -n "${3:-}" ]; then
    printf '#!/usr/bin/env bash\nset -euo pipefail\n. "$MOORING_LIB"\n%s\n' "$3" >"$MOORING_MODULES_DIR/$1/configure.sh"
    chmod +x "$MOORING_MODULES_DIR/$1/configure.sh"
  fi
}

# wait_for_log <regex>: the backgrounded mooring-session logs after the
# entrypoint has exec'd sshd.
wait_for_log() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    logged_re "$1" && return 0
    sleep 0.1
  done
  return 1
}

@test "a command planted in ~/.local/bin is not run" {
  mkdir -p "$HOME/.local/bin"
  for c in bash ssh-keygen jq install mktemp sshd mooring-session; do
    printf '#!/bin/sh\necho %s >>"%s"\nexit 1\n' "$c" "$BATS_TEST_TMPDIR/planted" >"$HOME/.local/bin/$c"
    chmod +x "$HOME/.local/bin/$c"
  done
  module h harness
  enable h
  PATH="$HOME/.local/bin:$PATH" run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/planted" ]
  logged_re '^sshd -D '
  # Logins and panes get the system PATH from the env file, not ~/.local/bin first.
  [ "$(bash -c '. "$1"; printf %s "$PATH"' _ "$MOORING_RUN_DIR/env")" = "$MOORING_SYSTEM_PATH" ]
}

@test "an empty PVC gets state version, host keys, env, sshd config and ready" {
  export GH_TOKEN=secret-token FOO="a'b c"
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.mooring/state-version")" = 1 ]
  [ -s "$HOME/.ssh/host/ssh_host_ed25519_key" ]
  [ -s "$HOME/.ssh/host/ssh_host_ecdsa_key.pub" ]
  [ -f "$MOORING_RUN_DIR/ready" ]
  logged_re "^sshd -D -e -f $MOORING_RUN_DIR/sshd_config\$"
  grep -qx 'Port 2222' "$MOORING_RUN_DIR/sshd_config"
  grep -qx 'ListenAddress 0.0.0.0' "$MOORING_RUN_DIR/sshd_config"
  grep -qx 'ForceCommand /usr/local/bin/mooring-shell' "$MOORING_RUN_DIR/sshd_config"
  grep -qx "HostKey $HOME/.ssh/host/ssh_host_ed25519_key" "$MOORING_RUN_DIR/sshd_config"
  logged_re '^ssh-keygen -q -t ed25519 -N  -C mooring-demo -f '
}

@test "the env file quotes values and leaves out HOME, tokens and phase variables" {
  export GH_TOKEN=secret-token GITHUB_TOKEN=secret-token2 GH_ENTERPRISE_TOKEN=secret-token3 \
    GITHUB_ENTERPRISE_TOKEN=secret-token4 ARGOCD_AUTH_TOKEN=argo-secret FOO="a'b c" MOORING_MODULES=""
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$MOORING_RUN_DIR/env")" = 600 ]
  run grep -q 'secret-token\|argo-secret\|^export HOME=\|MOORING_PHASE' "$MOORING_RUN_DIR/env"
  [ "$status" -eq 1 ]
  grep -q '^export MOORING_SESSION=' "$MOORING_RUN_DIR/env"
  [ "$(bash -c '. "$1"; printf %s "$FOO"' _ "$MOORING_RUN_DIR/env")" = "a'b c" ]
  [ "$(bash -c '. "$1"; printf %s "$XDG_RUNTIME_DIR"' _ "$MOORING_RUN_DIR/env")" = "$XDG_RUNTIME_DIR" ]
}

@test "host keys from a Secret are copied 0600 off the PVC and nothing is generated" {
  src="$BATS_TEST_TMPDIR/hostkeys"
  mkdir -p "$src"
  echo ed >"$src/ssh_host_ed25519_key"
  echo ec >"$src/ssh_host_ecdsa_key"
  chmod 0440 "$src"/*
  export MOORING_HOST_KEYS_SRC="$src" MOORING_HOST_KEYS_DIR="$BATS_TEST_TMPDIR/shm/host-keys"
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(call_count ssh-keygen)" -eq 0 ]
  [ "$(stat -c %a "$MOORING_HOST_KEYS_DIR/ssh_host_ed25519_key")" = 600 ]
  [ "$(cat "$MOORING_HOST_KEYS_DIR/ssh_host_ecdsa_key")" = ec ]
  [ ! -e "$HOME/.ssh/host" ]
  grep -qx "HostKey $MOORING_HOST_KEYS_DIR/ssh_host_ed25519_key" "$MOORING_RUN_DIR/sshd_config"
  grep -qx "HostKey $MOORING_HOST_KEYS_DIR/ssh_host_ecdsa_key" "$MOORING_RUN_DIR/sshd_config"
}

@test "a host keys Secret without both keys fails the start" {
  src="$BATS_TEST_TMPDIR/hostkeys"
  mkdir -p "$src"
  echo ed >"$src/ssh_host_ed25519_key"
  export MOORING_HOST_KEYS_SRC="$src" MOORING_HOST_KEYS_DIR="$BATS_TEST_TMPDIR/shm/host-keys"
  run "$entry"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ssh_host_ecdsa_key is missing or empty"* ]]
}

@test "existing host keys are kept" {
  run "$entry"
  [ "$status" -eq 0 ]
  echo kept >"$HOME/.ssh/host/ssh_host_ed25519_key"
  : >"$STUB_LOG"
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(call_count ssh-keygen)" -eq 0 ]
  [ "$(cat "$HOME/.ssh/host/ssh_host_ed25519_key")" = kept ]
}

@test "sshd reads authorized_keys from the ConfigMap, not from the home volume" {
  mkdir -p "$HOME/.ssh"
  echo 'ssh-ed25519 BBBB added-by-hand' >"$HOME/.ssh/authorized_keys"
  run "$entry"
  [ "$status" -eq 0 ]
  grep -qx "AuthorizedKeysFile $MOORING_ETC_DIR/ssh/authorized_keys" "$MOORING_RUN_DIR/sshd_config"
  grep -qx 'PermitUserRC no' "$MOORING_RUN_DIR/sshd_config"
  [ "$(grep -c '^AuthorizedKeysFile' "$MOORING_RUN_DIR/sshd_config")" -eq 1 ]
  [ ! -e "$HOME/.ssh/authorized_keys" ]
}

@test "without an authorized_keys source nobody can log in" {
  rm "$MOORING_ETC_DIR/ssh/authorized_keys"
  run "$entry"
  [ "$status" -eq 0 ]
  [[ "$output" == *"nobody can log in"* ]]
  [ ! -e "$HOME/.ssh/authorized_keys" ]
  logged_re '^sshd -D '
}

@test "MOORING_SSHD_LISTEN sets host and port, and must have both" {
  MOORING_SSHD_LISTEN=127.0.0.1:2223 run "$entry"
  [ "$status" -eq 0 ]
  grep -qx 'Port 2223' "$MOORING_RUN_DIR/sshd_config"
  grep -qx 'ListenAddress 127.0.0.1' "$MOORING_RUN_DIR/sshd_config"
  MOORING_SSHD_LISTEN=2223 run "$entry"
  [ "$status" -eq 1 ]
  [[ "$output" == *"must be host:port"* ]]
}

@test "loopback is exempt from source penalties, and only loopback" {
  for listen in 127.0.0.1:2223 0.0.0.0:2222; do
    MOORING_SSHD_LISTEN=$listen run "$entry"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^PerSourcePenalt' "$MOORING_RUN_DIR/sshd_config")" -eq 1 ]
    grep -qx 'PerSourcePenaltyExemptList 127.0.0.1/32,::1/128' "$MOORING_RUN_DIR/sshd_config"
  done
}

@test "a stale ready marker is removed before the modules run" {
  mkdir -p "$MOORING_RUN_DIR"
  touch "$MOORING_RUN_DIR/ready"
  module probe integration '[ ! -e "$MOORING_RUN_DIR/ready" ] || exit 1'
  enable probe
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(status_of probe)" = ok ]
}

@test "state version: missing is written and the modules run" {
  module probe integration 'touch "$HOME/configured"'
  enable probe
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.mooring/state-version")" = 1 ]
  [ -e "$HOME/configured" ]
}

@test "state version: older is upgraded and the modules run" {
  module probe integration 'touch "$HOME/configured"'
  enable probe
  mkdir -p "$HOME/.mooring"
  echo 0 >"$HOME/.mooring/state-version"
  MOORING_STATE_VERSION=2 run "$entry"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.mooring/state-version")" = 2 ]
  [[ "$output" == *"upgraded from 0 to 2"* ]]
  [ -e "$HOME/configured" ]
}

@test "state version: newer starts sshd only and records why" {
  module probe integration 'touch "$HOME/configured"'
  module claude-code harness
  enable probe claude-code
  mkdir -p "$HOME/.mooring"
  echo 7 >"$HOME/.mooring/state-version"
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.mooring/state-version")" = 7 ]
  [ ! -e "$HOME/configured" ]
  [ "$(status_of mooring)" = failed ]
  [[ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .message)" == *"PVC state version 7 is not supported"* ]]
  [ ! -e "$MOORING_STATUS_DIR/probe.json" ]
  [ -f "$MOORING_RUN_DIR/ready" ]
  logged_re '^sshd -D '
  sleep 0.3
  [ "$(call_count mooring-session)" -eq 0 ]
}

@test "state version: a value that is not a number counts as newer" {
  module probe integration 'touch "$HOME/configured"'
  enable probe
  mkdir -p "$HOME/.mooring"
  echo garbage >"$HOME/.mooring/state-version"
  run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/configured" ]
  [ "$(status_of mooring)" = failed ]
}

@test "state version: the failure record goes away when the version fits again" {
  write_status mooring failed configure "old"
  run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_STATUS_DIR/mooring.json" ]
}

@test "state version: a directory instead of the file starts sshd only" {
  module probe integration 'touch "$HOME/configured"'
  enable probe
  mkdir -p "$HOME/.mooring/state-version"
  run "$entry"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.mooring/state-version" ]
  [ ! -e "$HOME/configured" ]
  [[ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .message)" == *"cannot be read"* ]]
  logged_re '^sshd -D '
}

@test "state version: fitting again clears only this phase's failure" {
  MOORING_PHASE=fetch bash -c '. "$MOORING_LIB"; status_end mooring failed 1 "from fetch"'
  MOORING_PHASE=configure bash -c '. "$MOORING_LIB"; status_end mooring failed 1 "old"'
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(jqf "$MOORING_STATUS_DIR/mooring.json" '.phases | keys | join(",")')" = fetch ]
  [ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .message)" = "from fetch" ]
}

@test "state version: a restart onto a newer version drops the earlier configure results" {
  module probe integration 'true'
  enable probe
  run "$entry"
  [ "$(status_of probe)" = ok ]
  MOORING_PHASE=background bash -c '. "$MOORING_LIB"; status_end probe ok 0 ""'
  echo 7 >"$HOME/.mooring/state-version"
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(jqf "$MOORING_STATUS_DIR/probe.json" '.phases | keys | join(",")')" = background ]
  [ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .phases.configure.state)" = failed ]
}

@test "a container restart replaces a failed configure record and keeps the background one" {
  module flaky integration '[ -e "$HOME/fixed" ] || { echo "not yet" >&2; exit 2; }'
  enable flaky
  run "$entry"
  [ "$(status_of flaky)" = failed ]
  MOORING_PHASE=background bash -c '. "$MOORING_LIB"; status_end flaky ok 0 ""'
  [ "$(status_of flaky)" = failed ]
  touch "$HOME/fixed"
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(status_of flaky)" = ok ]
  [ "$(jqf "$MOORING_STATUS_DIR/flaky.json" .phases.configure.state)" = ok ]
  [ "$(jqf "$MOORING_STATUS_DIR/flaky.json" .phases.background.state)" = ok ]
}

@test "a configure failure is recorded and the loop continues" {
  module bad integration 'echo "about to fail"; echo "the real reason" >&2; exit 3'
  module good integration 'env_set GOOD_VAR yes'
  module nofile integration
  enable bad nofile good
  run "$entry"
  [ "$status" -eq 0 ]
  [ "$(status_of bad)" = failed ]
  [ "$(jqf "$MOORING_STATUS_DIR/bad.json" .exit)" = 3 ]
  [ "$(jqf "$MOORING_STATUS_DIR/bad.json" .message)" = "the real reason" ]
  [ "$(jqf "$MOORING_STATUS_DIR/bad.json" .phase)" = configure ]
  [ "$(status_of good)" = ok ]
  [ ! -e "$MOORING_STATUS_DIR/nofile.json" ]
  grep -qx "export GOOD_VAR='yes'" "$MOORING_RUN_DIR/env"
  [ -f "$MOORING_RUN_DIR/ready" ]
  logged_re '^sshd -D '
  [[ "$output" == *"[configure] [bad] about to fail"* ]]
}

@test "a harness module starts mooring-session; without one it is not started" {
  module probe integration 'true'
  enable probe
  run "$entry"
  [ "$status" -eq 0 ]
  sleep 0.3
  [ "$(call_count mooring-session)" -eq 0 ]
  module h harness 'true'
  enable probe h
  rm -f "$MOORING_RUN_DIR/ready"
  run "$entry"
  [ "$status" -eq 0 ]
  wait_for_log '^mooring-session$'
}

@test "check configures, runs sshd -t and starts no session" {
  module h harness 'touch "$HOME/configured"'
  enable h
  run "$entry" check
  [ "$status" -eq 0 ]
  [ -e "$HOME/configured" ]
  [ -f "$MOORING_RUN_DIR/ready" ]
  logged "sshd -t -f $MOORING_RUN_DIR/sshd_config"
  not_logged_re '^sshd -D'
  sleep 0.3
  [ "$(call_count mooring-session)" -eq 0 ]
}

@test "an unknown argument fails" {
  run "$entry" bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: mooring-entrypoint"* ]]
}

# worker_key: a mounted worker key, MOORING_WORKER_KEY_SRC pointing at it.
worker_key() {
  export MOORING_WORKER_KEY_SRC="$BATS_TEST_TMPDIR/worker-key-src"
  mkdir -p "$MOORING_WORKER_KEY_SRC"
  printf 'PRIVATE KEY\n' >"$MOORING_WORKER_KEY_SRC/id_ed25519"
  chmod 0440 "$MOORING_WORKER_KEY_SRC/id_ed25519"
}

@test "workers: the ssh config has a Host block per worker and the key is copied 0600" {
  worker_key
  export MOORING_WORKERS="magni.ssh.example.com modi.ssh.example.com" MOORING_ACTIVATOR=mooring-gw-activator
  run "$entry"
  [ "$status" -eq 0 ]
  cfg="$MOORING_RUN_DIR/ssh_config"
  [ -f "$cfg" ]
  grep -qx 'Host magni magni.ssh.example.com' "$cfg"
  grep -qx 'Host modi modi.ssh.example.com' "$cfg"
  [ "$(grep -c '^Host ' "$cfg")" -eq 2 ]
  grep -qx '  HostName magni.ssh.example.com' "$cfg"
  grep -qx '  User agent' "$cfg"
  grep -qx "  IdentityFile $XDG_RUNTIME_DIR/worker-key" "$cfg"
  grep -qx '  IdentitiesOnly yes' "$cfg"
  grep -qx '  StrictHostKeyChecking accept-new' "$cfg"
  [ "$(grep -c 'ProxyCommand openssl s_client -quiet -servername %h -connect mooring-gw-activator:2222' "$cfg")" -eq 2 ]
  [ "$(cat "$XDG_RUNTIME_DIR/worker-key")" = "PRIVATE KEY" ]
  [ "$(stat -c %a "$XDG_RUNTIME_DIR/worker-key")" = 600 ]
  [[ "$output" == *"ssh config for the workers"* ]]
}

@test "workers: a missing key writes no ssh config" {
  export MOORING_WORKERS="magni.ssh.example.com" MOORING_ACTIVATOR=mooring-gw-activator
  MOORING_WORKER_KEY_SRC="$BATS_TEST_TMPDIR/none" run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_RUN_DIR/ssh_config" ]
  [ ! -e "$XDG_RUNTIME_DIR/worker-key" ]
  [[ "$output" == *"no key for the workers"* ]]
  logged_re '^sshd -D '
}

@test "workers: an empty key file writes no ssh config" {
  worker_key
  rm -f "$BATS_TEST_TMPDIR/worker-key-src/id_ed25519"
  : >"$BATS_TEST_TMPDIR/worker-key-src/id_ed25519"
  export MOORING_WORKERS="magni.ssh.example.com" MOORING_ACTIVATOR=mooring-gw-activator
  run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_RUN_DIR/ssh_config" ]
}

@test "workers: without MOORING_ACTIVATOR there is no ssh config" {
  worker_key
  export MOORING_WORKERS="magni.ssh.example.com"
  run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_RUN_DIR/ssh_config" ]
}

@test "workers: without MOORING_WORKERS there is no ssh config and an old one is removed" {
  worker_key
  mkdir -p "$MOORING_RUN_DIR"
  echo old >"$MOORING_RUN_DIR/ssh_config"
  export MOORING_ACTIVATOR=mooring-gw-activator
  run "$entry"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_RUN_DIR/ssh_config" ]
  [[ "$output" != *"no key for the workers"* ]]
}

@test "workers: a restart rewrites the ssh config" {
  worker_key
  export MOORING_WORKERS="magni.ssh.example.com" MOORING_ACTIVATOR=mooring-gw-activator
  run "$entry"
  MOORING_WORKERS="modi.ssh.example.com" run "$entry"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^Host ' "$MOORING_RUN_DIR/ssh_config")" -eq 1 ]
  grep -qx 'Host modi modi.ssh.example.com' "$MOORING_RUN_DIR/ssh_config"
}

@test "workers: a worker starts mooring-keepalive" {
  export MOORING_WORKER=magni MOORING_ACTIVATOR=mooring-gw-activator
  run "$entry"
  [ "$status" -eq 0 ]
  wait_for_log '^mooring-keepalive$'
}

@test "workers: no keepalive without MOORING_WORKER, without MOORING_ACTIVATOR or in check mode" {
  run "$entry"
  [ "$status" -eq 0 ]
  MOORING_ACTIVATOR=mooring-gw-activator MOORING_WORKERS=magni.ssh.example.com run "$entry"
  [ "$status" -eq 0 ]
  MOORING_WORKER=magni run "$entry"
  [ "$status" -eq 0 ]
  MOORING_WORKER=magni MOORING_ACTIVATOR=mooring-gw-activator run "$entry" check
  [ "$status" -eq 0 ]
  sleep 0.3
  [ "$(call_count mooring-keepalive)" -eq 0 ]
}
