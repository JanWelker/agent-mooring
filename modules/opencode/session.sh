#!/bin/bash
# The command of session "main": OpenCode's background service in the
# foreground, restarted whenever it exits, so remote clients find the server
# again. It listens on loopback at the address configure.sh wrote; clients
# come in through an SSH port forward, or, with MOORING_OPENCODE_HTTPS=true
# (modules.opencode.https.enabled), at https://<the pod's SSH host>, which the
# tls sidecar passes on. Ctrl-C during the pause, or the file ~/.mooring-hold,
# leaves a shell in the pane instead.
set -uo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"
# opencode lives in ~/.local/bin, after the system directories.
user_bin_path

port="${MOORING_OPENCODE_PORT:-4096}"
# How this pod is reached over SSH: its host in gateway mode, else the
# address of the Service or of a port forward.
target="agent@${MOORING_SSH_DOMAIN:-}"
[ -n "${MOORING_SSH_DOMAIN:-}" ] || target="-p 2222 agent@<address>"
# The URL the tls sidecar serves, when the chart turned it on.
url=""
if [ "${MOORING_OPENCODE_HTTPS:-}" = true ] && [ -n "${MOORING_SSH_DOMAIN:-}" ]; then
  url="https://$MOORING_SSH_DOMAIN"
fi
hold="$HOME/.mooring-hold"
delay=5

# hint: how a client reaches the server.
hint() {
  if [ -n "$url" ]; then
    cat <<HINT
OpenCode server at $url (loopback port $port behind the tls sidecar).
A one-time link for a browser or the desktop app:
  ssh $target opencode pair --url $url
The terminal client:
  OPENCODE_PASSWORD="\$(ssh $target opencode service get password)" opencode --server $url
HINT
    return
  fi
  cat <<HINT
OpenCode server on 127.0.0.1:$port, reached through an SSH port forward.
Forward the port:
  ssh -N -L $port:127.0.0.1:$port $target
A one-time link for a browser or the desktop app:
  ssh $target opencode pair --url http://localhost:$port
The terminal client:
  OPENCODE_PASSWORD="\$(ssh $target opencode service get password)" opencode --server http://localhost:$port
HINT
}

# The watcher that tells mooring-busy whether an agent works (busy.sh). It
# runs beside the server for as long as this script does, and only on a
# worker: mooring-keepalive, started under the same condition, is the only
# reader of the marker.
watcher=""
if [ -n "${MOORING_WORKER:-}" ] && [ -n "${MOORING_ACTIVATOR:-}" ]; then
  bash "${0%/*}/busy.sh" >/dev/null 2>&1 &
  watcher=$!
fi
runtime=""
server=""
plugin_dir="${MOORING_PLUGINS_DIR:-/opt/mooring/plugins}/openappa"
sandbox_bin="$plugin_dir/sandbox/node_modules/.bin"
cleanup() {
  [ -z "$watcher" ] || kill "$watcher" 2>/dev/null || true
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  [ -z "$runtime" ] || kill "$runtime" 2>/dev/null || true
}
trap cleanup EXIT
trap 'echo; cleanup; exec bash -l' INT
trap 'exit 1' HUP TERM

# The adapter checks tools against a local runtime. Do not start the
# service if the policy or adapter failed to configure. Never expose this
# listener through the chart's Service or tls-proxy.
start_appa() {
  local market="$plugin_dir/marketplace"
  local deployment="$HOME/.config/appa/opencode"
  local origin
  # configure.sh of this boot rejected the policy; the last valid one stays.
  if [ -e "$MOORING_RUN_DIR/openappa.rejected" ]; then
    fail "OpenAPPA rejected the policy: $(cat "$MOORING_RUN_DIR/openappa.rejected" 2>/dev/null); fix modules.openappa.policy and restart the pod"
  fi
  if ! jq -e --arg plugin "$market/plugins/opencode" \
    '(.plugins | index($plugin) != null) and .mcp.servers.appa.url == "http://127.0.0.1:8789/mcp"' \
    "$MOORING_RUN_DIR/opencode.json" >/dev/null; then
    fail "OpenAPPA is enabled but AppenCode is missing; see mooring-status"
  fi
  # Match the origin printed by this process, even on a container restart
  # where an old emptyDir file or another listener might still be present.
  origin="$(mktemp "$MOORING_RUN_DIR/appa.XXXXXX")" || fail "could not create runtime status file"
  PATH="$sandbox_bin:$PATH" appa runtime --adapter opencode --config "$deployment/appa.toml" \
    --db "$deployment/appa.db" --batteries-dir "$market/batteries" --listen 127.0.0.1:8789 >"$origin" &
  runtime=$!
  for _ in {1..50}; do
    kill -0 "$runtime" 2>/dev/null || break
    if grep -qxF http://127.0.0.1:8789 "$origin" &&
      curl -fsS --noproxy '*' --max-time 1 http://127.0.0.1:8789/health >/dev/null 2>&1; then
      rm -f "$origin"
      return 0
    fi
    sleep 0.1
  done
  rm -f "$origin"
  fail "OpenAPPA could not start on 127.0.0.1:8789"
}

if [ ! -e "$hold" ] && module_enabled openappa; then
  start_appa
fi

# service_url: the address of a running service, or nothing.
service_url() {
  local out
  out="$(opencode service status 2>/dev/null || true)"
  case "$out" in
    http://* | https://*) printf '%s\n' "${out%%$'\n'*}" ;;
  esac
}

while [ ! -e "$hold" ]; do
  # Also catch a runtime that exited during the restart backoff.
  if [ -n "$runtime" ] && ! kill -0 "$runtime" 2>/dev/null; then
    fail "OpenAPPA stopped; refusing to restart OpenCode"
  fi
  start=$SECONDS
  hint
  # --service: the server registers itself, so `opencode` and `opencode pair`
  # in a shell of this pod use this server instead of starting their own.
  (
    export_mcp_secrets
    export OPENCODE_CONFIG="$MOORING_RUN_DIR/opencode.json"
    if [ -n "$runtime" ]; then
      # The adapter and appa file-tracker both resolve srt on PATH.
      export PATH="$sandbox_bin:$PATH" APPA_OPENCODE_RUNTIME_URL=http://127.0.0.1:8789
    fi
    exec opencode serve --service
  ) &
  server=$!
  if [ -n "$runtime" ]; then
    wait -n "$runtime" "$server"
    kill -0 "$runtime" 2>/dev/null || fail "OpenAPPA stopped; stopping OpenCode"
  else
    wait "$server"
  fi
  server=""
  # It also returns at once when a service runs already, for example after
  # `opencode service restart` in a shell. Wait for it without starting a
  # second server. Only the managed service inherits the mounted secrets.
  while [ ! -e "$hold" ] && [ -n "$(service_url)" ]; do
    echo "An OpenCode service started elsewhere answers at $(service_url); waiting for it to end."
    sleep 30
  done
  # A server that keeps dying right away backs off to 5 minutes.
  if [ $((SECONDS - start)) -lt 60 ]; then
    delay=$((delay * 2 > 300 ? 300 : delay * 2))
  else
    delay=5
  fi
  [ -e "$hold" ] && break
  echo "OpenCode exited; restarting in ${delay}s. Ctrl-C for a shell."
  sleep "$delay"
done

echo "$hold exists; not restarting OpenCode. Remove it and run $0."
cleanup
exec bash -l
