#!/bin/bash
# shellcheck disable=SC2016 # jq programs
# Image test (`test` image, OpenCode baked in, uid 1000, read-only root, no
# network): phase 1 from the baked copy, configure.sh, then the real server:
# it starts as the background service on the configured loopback port, asks
# for the password it generated, and issues a pairing link.
set -euo pipefail

work="$(mktemp -d)"
export HOME="$work/home" MOORING_RUN_DIR="$work/run" XDG_RUNTIME_DIR="$work/xdg"
export MOORING_MODULES=opencode MOORING_OPENCODE_PORT=4196
# No network here: the model catalog is the one built into the binary.
export OPENCODE_DISABLE_MODELS_FETCH=1
server=""
cleanup() {
  if [ -n "$server" ]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

failures=0
check() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "ok    $what"; else
    echo "FAIL  $what"
    failures=$((failures + 1))
  fi
}
# http_code [curl options...]: the status of GET /api/info.
http_code() {
  curl -s -m 5 -o /dev/null -w '%{http_code}' "$@" "http://127.0.0.1:$MOORING_OPENCODE_PORT/api/info" || true
}

mooring-fetch
bash /opt/mooring/modules/opencode/configure.sh
oc="$HOME/.local/bin/opencode"
state="$HOME/.config/opencode/service.json"
pin="$(yq -r .version /opt/mooring/modules/opencode/module.yaml)"

check "the linked opencode is the pinned version" grep -qF "$pin" <("$oc" --version)
check "the service address is loopback and the port" \
  jq -e --argjson p "$MOORING_OPENCODE_PORT" '.hostname == "127.0.0.1" and .port == $p' "$state"
check "the service file is private" test "$(stat -c %a "$state")" = 600

cd "$HOME"
"$oc" serve --service >"$work/server.log" 2>&1 &
server=$!
for _ in $(seq 60); do
  [ "$(http_code)" = 401 ] && break
  kill -0 "$server" 2>/dev/null || break
  sleep 1
done
check "the server answers on the port and wants a password" test "$(http_code)" = 401
check "the server generated a password and kept the address" \
  jq -e --argjson p "$MOORING_OPENCODE_PORT" '(.password | length) >= 32 and .port == $p' "$state"
check "the password opens the API" test "$(http_code -u "opencode:$(jq -r '.password // ""' "$state")")" = 200
check "a wrong password does not" test "$(http_code -u opencode:wrong)" = 401
check "opencode in a shell finds the running service" \
  grep -qxF "http://127.0.0.1:$MOORING_OPENCODE_PORT" <("$oc" service status)
check "opencode pair issues a link for the forwarded port" \
  grep -qE "http://localhost:$MOORING_OPENCODE_PORT/auth/connect/[A-Za-z0-9_-]+" \
  <("$oc" pair --url "http://localhost:$MOORING_OPENCODE_PORT" 2>&1)
# The busy watcher's signal: the route exists in this release, and a server
# with no turn is idle.
active() {
  curl -fsS -m 5 -u "opencode:$(jq -r '.password // ""' "$state")" \
    "http://127.0.0.1:$MOORING_OPENCODE_PORT/api/session/active"
}
idle() {
  ! bash /opt/mooring/modules/opencode/busy.sh --once
}
check "the server lists its active sessions, none now" jq -e '.data == {}' <(active)
check "busy.sh reports an idle server as idle" idle

if [ "$failures" -ne 0 ]; then
  echo "--- server log"
  cat "$work/server.log" || true
fi
[ "$failures" -eq 0 ]
