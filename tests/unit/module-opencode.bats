#!/usr/bin/env bats
# modules/opencode: configure.sh, session.sh (opencode stub), busy.sh and
# install.sh (curl stub).
#
# configure.sh:
#   fetched binary                               ~/.local/bin/opencode links to current/opencode; none: logged, rest still done
#   service address                              ~/.config/opencode/service.json: hostname 127.0.0.1, port MOORING_OPENCODE_PORT (default 4096), mode 0600
#   existing service.json                        password and other keys kept; repeatable
#   broken service.json                          exit 1, file unchanged, no .tmp left
#   port not a number or outside 1024-65535      exit 1, nothing written
#   global instructions                         link the mounted guide without replacing user files or links
# session.sh:
#   start                                        opencode serve --service, after the hint with the port and the SSH host
#   mcp secret rotated, service stopped          the restarted server gets the new value, the env file none
#   no MOORING_SSH_DOMAIN                        the hint names -p 2222 agent@<address>
#   MOORING_OPENCODE_HTTPS=true and a host       the hint names https://<host>, no port forward; without a host: the port forward
#   hold file ~/.mooring-hold                    opencode not started, message
#   MOORING_WORKER and MOORING_ACTIVATOR set     busy.sh runs beside the server; with either unset it does not
# busy.sh --once (the server's answers from the curl stub, the real mooring-busy):
#   an active session that waits for nothing     exit 0, marker `opencode`, mooring-busy check 0; the password is not an argument
#   no active session                            exit 1, marker removed
#   every active session waits (permission/form) exit 1, no marker; one of two waits: exit 0
#   a pending list that cannot be read           exit 0 (counts as working)
#   server down, or no service.json              exit 1, marker removed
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
  config="$MOORING_RUN_DIR/opencode.json"
}

@test "configure: combines enabled plugins and chart settings anew without editing global config" {
  mkdir -p "$MOORING_ETC_DIR/opencode" "$MOORING_PLUGINS_DIR/egm" "$MOORING_PLUGINS_DIR/impeccable" "$HOME/.config/opencode"
  echo '// mine' >"$HOME/.config/opencode/opencode.jsonc"
  echo '{"model":"acme/example","skills":["/shared"],"plugins":["/mine"],"commands":{"local":{"template":"local"}}}' \
    >"$MOORING_ETC_DIR/opencode/opencode.json"
  echo '{"skills":["/egm"],"commands":{"egm-review":{"template":"review"}}}' >"$MOORING_PLUGINS_DIR/egm/opencode.json"
  echo '{"skills":["/impeccable"]}' >"$MOORING_PLUGINS_DIR/impeccable/opencode.json"
  enable opencode egm skills
  # shellcheck disable=SC2088 # literal tilde from the chart
  export MOORING_SKILLS_PATH='~/team skills'
  "$mod/configure.sh"
  "$mod/configure.sh"
  jq -e --arg custom "$HOME/team skills" --arg hook "$mod/session-start" '
    .model == "acme/example" and .plugins == [$hook, "/mine"]
    and .skills == ["/egm", "/shared", $custom]
    and (.commands | keys) == ["egm-review", "local"]' "$config"
  enable opencode
  "$mod/configure.sh"
  jq -e '.skills == ["/shared"] and (.commands | keys) == ["local"]' "$config"
  [ "$(cat "$HOME/.config/opencode/opencode.jsonc")" = '// mine' ]
}

@test "configure: neither the shared default nor a legacy clone needs a duplicate skill source" {
  enable opencode skills
  export MOORING_SKILLS_PATH=''
  "$mod/configure.sh"
  jq -e '.skills == []' "$config"
  mkdir -p "$HOME/.claude/skills/.git"
  "$mod/configure.sh"
  jq -e '.skills == []' "$config"
}

@test "session: exports MCP credentials only to the OpenCode service" {
  enable opencode mcp
  mkdir -p "$MOORING_TOKEN_DIR/mcp"
  echo 'Bearer test-secret' >"$MOORING_TOKEN_DIR/mcp/DOCS_AUTH"
  export STUB_OPENCODE_TOUCH="$HOME/.mooring-hold" STUB_ENV_VARS=DOCS_AUTH
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged 'env DOCS_AUTH=Bearer test-secret'
  [ ! -e "$MOORING_RUN_DIR/env" ]
}

@test "session: a rotated MCP secret reaches the restarted service, not the env file" {
  enable opencode mcp
  mkdir -p "$MOORING_TOKEN_DIR/mcp" "$BATS_TEST_TMPDIR/bin"
  printf 'Bearer old\n' >"$MOORING_TOKEN_DIR/mcp/DOCS_AUTH"
  # `opencode service stop` after the rotation: the first server sees the
  # old value and exits, the second sees the new one. `service status`
  # answers nothing (no other service runs); the restart pause is skipped.
  cat >"$BATS_TEST_TMPDIR/bin/opencode" <<'SH'
#!/bin/bash
[ "$1" = serve ] || exit 0
echo "DOCS_AUTH=$DOCS_AUTH" >>"$HOME/seen"
if [ "$(wc -l <"$HOME/seen")" -eq 1 ]; then
  printf 'Bearer new\n' >"$MOORING_TOKEN_DIR/mcp/DOCS_AUTH"
else
  touch "$HOME/.mooring-hold"
fi
SH
  # shellcheck disable=SC2016 # the stub's own arguments
  printf '#!/bin/sh\n[ "$1" = 10 ] || exec %s "$@"\n' "$(command -v sleep)" >"$BATS_TEST_TMPDIR/bin/sleep"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  MOORING_SYSTEM_PATH="$BATS_TEST_TMPDIR/bin:$MOORING_SYSTEM_PATH" run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/seen")" = $'DOCS_AUTH=Bearer old\nDOCS_AUTH=Bearer new' ]
  [ ! -e "$MOORING_RUN_DIR/env" ] || ! grep -q Bearer "$MOORING_RUN_DIR/env"
}

@test "session: no OpenCode without the selected OpenAPPA adapter or its runtime" {
  enable opencode openappa
  export STUB_OPENCODE_TOUCH="$HOME/.mooring-hold"
  "$mod/configure.sh"
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"AppenCode is missing"* ]]
  not_logged_re '^opencode serve'
  jq -n --arg dir "$MOORING_PLUGINS_DIR/openappa/marketplace/plugins/opencode" \
    '{plugins:[$dir], mcp:{servers:{appa:{url:"http://127.0.0.1:8789/mcp"}}}}' >"$config"
  export STUB_APPA_EXIT_runtime=1
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenAPPA could not start"* ]]
  logged_re '^appa runtime --adapter opencode .*--listen 127.0.0.1:8789'
  not_logged_re '^opencode serve'
}

@test "session: a rejected OpenAPPA policy keeps OpenCode and the runtime from starting" {
  enable opencode openappa
  mkdir -p "$MOORING_RUN_DIR"
  jq -n --arg dir "$MOORING_PLUGINS_DIR/openappa/marketplace/plugins/opencode" \
    '{plugins:[$dir], mcp:{servers:{appa:{url:"http://127.0.0.1:8789/mcp"}}}}' >"$config"
  echo "OpenCode policy does not load" >"$MOORING_RUN_DIR/openappa.rejected"
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenAPPA rejected the policy: OpenCode policy does not load"* ]]
  not_logged_re '^appa runtime'
  not_logged_re '^opencode serve'
}

@test "session: if the policy runtime exits, the managed OpenCode service stops too" {
  enable opencode openappa
  mkdir -p "$MOORING_RUN_DIR" "$BATS_TEST_TMPDIR/bin"
  export MOORING_SYSTEM_PATH="$BATS_TEST_TMPDIR/bin:$MOORING_SYSTEM_PATH"
  jq -n --arg dir "$MOORING_PLUGINS_DIR/openappa/marketplace/plugins/opencode" \
    '{plugins:[$dir], mcp:{servers:{appa:{url:"http://127.0.0.1:8789/mcp"}}}}' >"$config"
  cat >"$BATS_TEST_TMPDIR/bin/appa" <<'SH'
#!/bin/bash
echo http://127.0.0.1:8789
until [ -s "$HOME/server" ]; do sleep 0.05; done
exit 1
SH
  cat >"$BATS_TEST_TMPDIR/bin/opencode" <<'SH'
#!/bin/bash
trap 'touch "$HOME/stopped"; exit 0' TERM
echo "$PATH" >"$HOME/server"
while true; do sleep 0.05; done
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  run timeout 8 "$mod/session.sh" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenAPPA stopped"* ]]
  grep -qF "$MOORING_PLUGINS_DIR/openappa/sandbox/node_modules/.bin:" "$HOME/server"
  [ -e "$HOME/stopped" ]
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

@test "configure: starts without a test override for the config directory" {
  unset MOORING_ETC_DIR
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$state" '.port')" = 4096 ]
}

@test "configure: the shared guide takes precedence over a legacy fallback; opt-out removes only the managed link" {
  local src="$MOORING_ETC_DIR/opencode/AGENTS.md" dest="${state%/*}/AGENTS.md"
  mkdir -p "${src%/*}" "$HOME/.claude"
  echo legacy >"$HOME/.claude/CLAUDE.md"
  echo shared >"$src"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$dest")" = "$src" ]
  echo updated >"$src"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$dest")" = updated ]
  rm "$src"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ ! -L "$dest" ]
  [ "$(cat "$HOME/.claude/CLAUDE.md")" = legacy ]
}

@test "configure: existing global instructions and user symlinks survive enabling and disabling the guide" {
  local src="$MOORING_ETC_DIR/opencode/AGENTS.md" dest="${state%/*}/AGENTS.md"
  mkdir -p "${src%/*}" "${dest%/*}"
  echo mine >"$dest"
  echo shared >"$src"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$dest")" = mine ]
  rm "$dest"
  ln -s "$HOME/custom.md" "$dest"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$dest")" = "$HOME/custom.md" ]
  rm "$src"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$dest")" = "$HOME/custom.md" ]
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

# watcher_setup: session.sh in a copy of the module whose busy.sh only
# leaves the file $watched, and an opencode whose server waits up to
# $1 seconds for that file before it ends the loop with the hold file.
watcher_setup() {
  local copy="$BATS_TEST_TMPDIR/module" fake="$BATS_TEST_TMPDIR/fake"
  watched="$BATS_TEST_TMPDIR/watcher-ran"
  mkdir -p "$copy" "$fake"
  cp "$mod/session.sh" "$copy/"
  printf '#!/bin/bash\n: >"%s"\nexec sleep 60\n' "$watched" >"$copy/busy.sh"
  cat >"$fake/opencode" <<EOF
#!/bin/bash
[ "\$1" = serve ] || exit 0
for _ in \$(seq $(($1 * 20))); do
  [ -e "$watched" ] && break
  sleep 0.05
done
: >"$HOME/.mooring-hold"
EOF
  chmod +x "$fake/opencode"
  export STUB_OPENCODE_REAL=1 STUB_REAL_PATH="$fake:$STUB_REAL_PATH"
  session="$copy/session.sh"
}

@test "session: the busy watcher runs only on a worker" {
  watcher_setup 1
  MOORING_ACTIVATOR=mooring-demo-activator run "$session" </dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$watched" ]
  rm "$HOME/.mooring-hold"
  MOORING_WORKER=magni run "$session" </dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$watched" ]
}

@test "session: a worker runs the busy watcher beside the server" {
  watcher_setup 5
  MOORING_WORKER=magni MOORING_ACTIVATOR=mooring-demo-activator run "$session" </dev/null
  [ "$status" -eq 0 ]
  [ -e "$watched" ]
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

# serve <path-substring> <json>: one answer of the curl stub.
serve() {
  local map="$BATS_TEST_TMPDIR/curl.map" f
  f="$BATS_TEST_TMPDIR/answer.$(cat "$map" 2>/dev/null | wc -l)"
  printf '%s\n' "$2" >"$f"
  printf '%s|%s|0\n' "$1" "$f" >>"$map"
  export STUB_CURL_MAP="$map"
}

busy_setup() {
  export MOORING_RUN_DIR="$BATS_TEST_TMPDIR/run"
  mkdir -p "${state%/*}"
  printf '{"hostname": "127.0.0.1", "port": 4096, "password": "s3cret"}\n' >"$state"
}

@test "busy: an active session that waits for nothing counts as working" {
  busy_setup
  serve /api/session/active '{"data":{"ses_a":{"type":"running"}}}'
  serve /api/session/ses_a/permission '{"data":[]}'
  serve /api/session/ses_a/form '{"data":[]}'
  run "$mod/busy.sh" --once
  [ "$status" -eq 0 ]
  [ -f "$MOORING_RUN_DIR/busy/opencode" ]
  run mooring-busy check
  [ "$status" -eq 0 ]
  logged_re 'http://127\.0\.0\.1:4096/api/session/active$'
  not_logged_re s3cret
}

@test "busy: no active session removes the marker" {
  busy_setup
  mkdir -p "$MOORING_RUN_DIR/busy" && touch "$MOORING_RUN_DIR/busy/opencode"
  serve /api/session/active '{"data":{}}'
  run "$mod/busy.sh" --once
  [ "$status" -eq 1 ]
  [ ! -e "$MOORING_RUN_DIR/busy/opencode" ]
  run mooring-busy check
  [ "$status" -eq 1 ]
}

@test "busy: a session that waits for a permission or an answer does not count" {
  busy_setup
  serve /api/session/active '{"data":{"ses_a":{"type":"running"},"ses_b":{"type":"running"}}}'
  serve /api/session/ses_a/permission '{"data":[{"id":"per_1"}]}'
  serve /api/session/ses_a/form '{"data":[]}'
  serve /api/session/ses_b/permission '{"data":[]}'
  serve /api/session/ses_b/form '{"data":[{"id":"frm_1"}]}'
  run "$mod/busy.sh" --once
  [ "$status" -eq 1 ]
  [ ! -e "$MOORING_RUN_DIR/busy/opencode" ]
}

@test "busy: one session that works is enough" {
  busy_setup
  serve /api/session/active '{"data":{"ses_a":{"type":"running"},"ses_b":{"type":"running"}}}'
  serve /api/session/ses_a/permission '{"data":[{"id":"per_1"}]}'
  serve /api/session/ses_a/form '{"data":[]}'
  serve /api/session/ses_b/permission '{"data":[]}'
  serve /api/session/ses_b/form '{"data":[]}'
  run "$mod/busy.sh" --once
  [ "$status" -eq 0 ]
  [ -f "$MOORING_RUN_DIR/busy/opencode" ]
}

@test "busy: a pending list that cannot be read counts as working" {
  busy_setup
  serve /api/session/active '{"data":{"ses_a":{"type":"running"}}}'
  run "$mod/busy.sh" --once
  [ "$status" -eq 0 ]
  [ -f "$MOORING_RUN_DIR/busy/opencode" ]
}

@test "busy: a server that does not answer, or no service.json, is idle" {
  busy_setup
  mkdir -p "$MOORING_RUN_DIR/busy" && touch "$MOORING_RUN_DIR/busy/opencode"
  run "$mod/busy.sh" --once
  [ "$status" -eq 1 ]
  [ ! -e "$MOORING_RUN_DIR/busy/opencode" ]
  rm -f "$state"
  run "$mod/busy.sh" --once
  [ "$status" -eq 1 ]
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
