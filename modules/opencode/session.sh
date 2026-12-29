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
# Run one exporter across server restarts, including on workers. A failed
# scrape or listener must never stop OpenCode.
usage=""
if [ "${MOORING_OPENCODE_USAGE_METRICS:-}" = true ] && [ -f "${0%/*}/usage.py" ]; then
  python3 -I "${0%/*}/usage.py" serve >/dev/null 2>&1 &
  usage=$!
fi
server=""
cleanup() {
  [ -z "$watcher" ] || kill "$watcher" 2>/dev/null || true
  [ -z "$usage" ] || kill "$usage" 2>/dev/null || true
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
}
trap cleanup EXIT
trap 'echo; cleanup; exec bash -l' INT
trap 'exit 1' HUP TERM

# service_url: the address of a running service, or nothing.
service_url() {
  local out
  out="$(opencode service status 2>/dev/null || true)"
  case "$out" in
    http://* | https://*) printf '%s\n' "${out%%$'\n'*}" ;;
  esac
}

while [ ! -e "$hold" ]; do
  start=$SECONDS
  hint
  # --service: the server registers itself, so `opencode` and `opencode pair`
  # in a shell of this pod use this server instead of starting their own.
  (
    export_mcp_secrets
    export OPENCODE_CONFIG="$MOORING_RUN_DIR/opencode.json"
    exec opencode serve --service
  ) &
  server=$!
  wait "$server"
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
