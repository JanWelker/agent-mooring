#!/usr/bin/env bats
# modules/opencode: configure.sh, session.sh (opencode stub) and install.sh
# (curl stub).
#
# configure.sh:
#   fetched binary                               ~/.local/bin/opencode links to current/opencode; none: logged, rest still done
#   service address                              ~/.config/opencode/service.json: hostname 127.0.0.1, port MOORING_OPENCODE_PORT (default 4096), mode 0600
#   existing service.json                        password and other keys kept; repeatable
#   broken service.json                          exit 1, file unchanged, no .tmp left
#   port not a number or outside 1024-65535      exit 1, nothing written
# session.sh:
#   start                                        opencode serve --service, after the hint with the port and the SSH host
#   no MOORING_SSH_DOMAIN                        the hint names -p 2222 agent@<address>
#   MOORING_OPENCODE_HTTPS=true and a host       the hint names https://<host>, no port forward; without a host: the port forward
#   hold file ~/.mooring-hold                    opencode not started, message
# install.sh (DESTDIR set, version pinned in module.yaml):
#   SHA256SUMS lists both archives               $DESTDIR/opt/mooring/modules/opencode/fetch.env with VERSION, URL_AMD64, SHA256_AMD64, URL_ARM64, SHA256_ARM64 (glibc builds)
#   an archive missing from SHA256SUMS           exit 1, no fetch.env
#   download fails                               exit 1

load helpers

setup() {
  setup_env
  mod="$REPO_ROOT/modules/opencode"
  enable opencode
  state="$HOME/.config/opencode/service.json"
}

@test "configure: links the fetched binary" {
  local cur="$HOME/.local/share/mooring/fetch/opencode/current"
  mkdir -p "$cur"
  printf '#!/bin/sh\n' >"$cur/opencode"
  chmod +x "$cur/opencode"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.local/bin/opencode")" = "$cur/opencode" ]
}

@test "configure: without a fetched binary the address is still written" {
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"binary not fetched"* ]]
  [ ! -e "$HOME/.local/bin/opencode" ]
  [ "$(jqf "$state" '.hostname')" = 127.0.0.1 ]
  [ "$(jqf "$state" '.port')" = 4096 ]
  [ "$(stat -c %a "$state")" = 600 ]
}

@test "configure: the port comes from the chart" {
  MOORING_OPENCODE_PORT=4500 run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$state" '.port')" = 4500 ]
  [[ "$output" == *"127.0.0.1:4500"* ]]
}

@test "configure: the password and other keys of the service file stay" {
  mkdir -p "${state%/*}"
  echo '{"password": "s3cret", "hostname": "0.0.0.0", "port": 1, "cors": ["https://x"]}' >"$state"
  chmod 0644 "$state"
  run "$mod/configure.sh"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$state" '.password')" = s3cret ]
  [ "$(jqf "$state" '.cors[0]')" = https://x ]
  [ "$(jqf "$state" '.hostname')" = 127.0.0.1 ]
  [ "$(jqf "$state" '.port')" = 4096 ]
  [ "$(stat -c %a "$state")" = 600 ]
}

@test "configure: a service file that is not JSON is left alone and the step fails" {
  mkdir -p "${state%/*}"
  echo 'not json' >"$state"
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not write the service address"* ]]
  [ "$(cat "$state")" = 'not json' ]
  [ ! -e "$state.tmp" ]
}

@test "configure: a port that is not one fails" {
  for p in abc 80 70000 ''; do
    MOORING_OPENCODE_PORT="$p" run "$mod/configure.sh"
    if [ -z "$p" ]; then
      # Empty is unset: the default.
      [ "$status" -eq 0 ]
      continue
    fi
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a port from 1024 to 65535"* ]]
  done
}

@test "session: starts the background service in the foreground and says how to reach it" {
  export STUB_OPENCODE_TOUCH="$HOME/.mooring-hold"
  MOORING_SSH_DOMAIN=demo.ssh.example.com MOORING_OPENCODE_PORT=4500 run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged 'opencode serve --service'
  [ "$(call_count 'opencode serve')" -eq 1 ]
  [[ "$output" == *"ssh -N -L 4500:127.0.0.1:4500 agent@demo.ssh.example.com"* ]]
  [[ "$output" == *"ssh agent@demo.ssh.example.com opencode pair --url http://localhost:4500"* ]]
  [[ "$output" == *"opencode --server http://localhost:4500"* ]]
  [[ "$output" == *"not restarting OpenCode"* ]]
}

@test "session: without an SSH host the hint names the forwarded SSH port" {
  export STUB_OPENCODE_TOUCH="$HOME/.mooring-hold"
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"ssh -N -L 4096:127.0.0.1:4096 -p 2222 agent@<address>"* ]]
}

@test "session: with the HTTPS URL on, the hint names it and no port forward" {
  export STUB_OPENCODE_TOUCH="$HOME/.mooring-hold"
  MOORING_OPENCODE_HTTPS=true MOORING_SSH_DOMAIN=demo.ssh.example.com run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged 'opencode serve --service'
  [[ "$output" == *"OpenCode server at https://demo.ssh.example.com "* ]]
  [[ "$output" == *"ssh agent@demo.ssh.example.com opencode pair --url https://demo.ssh.example.com"* ]]
  [[ "$output" == *"opencode --server https://demo.ssh.example.com"* ]]
  [[ "$output" != *"ssh -N -L"* ]]
}

@test "session: the HTTPS URL needs a host and the chart's switch" {
  export STUB_OPENCODE_TOUCH="$HOME/.mooring-hold"
  MOORING_OPENCODE_HTTPS=true run "$mod/session.sh" </dev/null
  [[ "$output" == *"ssh -N -L 4096:127.0.0.1:4096 -p 2222 agent@<address>"* ]]
  rm -f "$HOME/.mooring-hold"
  MOORING_OPENCODE_HTTPS=false MOORING_SSH_DOMAIN=demo.ssh.example.com run "$mod/session.sh" </dev/null
  [[ "$output" == *"ssh -N -L 4096:127.0.0.1:4096 agent@demo.ssh.example.com"* ]]
  [[ "$output" != *"https://"* ]]
}

@test "session: the hold file keeps OpenCode from starting" {
  touch "$HOME/.mooring-hold"
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  [ "$(call_count opencode)" -eq 0 ]
  [[ "$output" == *"$HOME/.mooring-hold exists; not restarting OpenCode"* ]]
}

# sums <name...>: a SHA256SUMS that lists these files, served by the curl stub.
sums() {
  local n
  for n in "$@"; do
    printf '%s  %s\n' "$(printf '%s' "$n" | sha256sum | awk '{ print $1 }')" "$n"
  done >"$BATS_TEST_TMPDIR/SHA256SUMS"
  export STUB_CURL_MAP="$BATS_TEST_TMPDIR/map"
  echo "/SHA256SUMS|$BATS_TEST_TMPDIR/SHA256SUMS" >"$STUB_CURL_MAP"
  export DESTDIR="$BATS_TEST_TMPDIR/root"
}

@test "install: fetch.env pins the release's glibc archives" {
  local version env
  version="$(yq -r .version "$mod/module.yaml")"
  sums opencode-linux-x64.tar.gz opencode-linux-x64-musl.tar.gz opencode-linux-arm64.tar.gz opencode-darwin-arm64.zip
  run "$mod/install.sh"
  [ "$status" -eq 0 ]
  logged_re "^curl .*releases/download/v$version/SHA256SUMS\$"
  env="$DESTDIR/opt/mooring/modules/opencode/fetch.env"
  grep -qx "VERSION=$version" "$env"
  grep -qx "URL_AMD64=https://github.com/anomalyco/opencode/releases/download/v$version/opencode-linux-x64.tar.gz" "$env"
  grep -qx "URL_ARM64=https://github.com/anomalyco/opencode/releases/download/v$version/opencode-linux-arm64.tar.gz" "$env"
  grep -qx "SHA256_AMD64=$(printf '%s' opencode-linux-x64.tar.gz | sha256sum | awk '{ print $1 }')" "$env"
  grep -qx "SHA256_ARM64=$(printf '%s' opencode-linux-arm64.tar.gz | sha256sum | awk '{ print $1 }')" "$env"
}

@test "install: an archive that SHA256SUMS does not list fails" {
  sums opencode-linux-x64.tar.gz opencode-linux-arm64-musl.tar.gz
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"lists no sha256 for opencode-linux-arm64.tar.gz"* ]]
  [ ! -e "$DESTDIR/opt/mooring/modules/opencode/fetch.env" ]
}

@test "install: a failed download fails" {
  sums opencode-linux-x64.tar.gz
  : >"$STUB_CURL_MAP"
  run "$mod/install.sh"
  [ "$status" -ne 0 ]
  [ ! -e "$DESTDIR/opt/mooring/modules/opencode/fetch.env" ]
}
