#!/bin/bash
# Says whether OpenCode is working, for mooring-busy: on a worker, a working
# harness keeps the pod from being stopped as idle. OpenCode has no hooks
# that run a command, so this asks the server, every
# $MOORING_OPENCODE_BUSY_INTERVAL seconds (default 30):
#
#   GET /api/session/active                  the sessions whose agent runs now,
#                                            in every project of the server
#   GET /api/session/<id>/permission, /form  what such a session waits for
#
# OpenCode works when a session is active and waits for no permission and no
# answer. Then the marker `opencode` is refreshed (mooring-busy start), else
# removed (mooring-busy stop). A long tool call counts for as long as it runs,
# with no client connected. A server that does not answer runs no agent.
#
#   busy.sh          loop until killed; session.sh starts it
#   busy.sh --once   one turn: exit 0 when OpenCode works, else 1
set -uo pipefail

: "${HOME:=/home/agent}"
state="$HOME/.config/opencode/service.json"
interval="${MOORING_OPENCODE_BUSY_INTERVAL:-30}"
port=""
password=""

# api <path>: the body of a GET to the server. The password goes to curl on
# stdin, so it is in no process list.
api() {
  local quoted="${password//\\/\\\\}"
  printf 'user = "opencode:%s"\n' "${quoted//\"/\\\"}" |
    curl -fsS -m 5 -K - "http://127.0.0.1:$port$1"
}

# pending <id> <permission|form>: how many requests of that kind the session
# waits for; nothing when the server did not say.
pending() {
  api "/api/session/$1/$2" 2>/dev/null | jq -er '.data | length' 2>/dev/null
}

# working: exit 0 when an agent runs and does not wait for the user.
working() {
  local active id permissions forms
  port="$(jq -er '.port' "$state" 2>/dev/null)" || return 1
  password="$(jq -er '.password' "$state" 2>/dev/null)" || return 1
  active="$(api /api/session/active 2>/dev/null)" || return 1
  while IFS= read -r id; do
    [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || continue
    # An answer that cannot be read counts as working: stopping a pod that
    # works costs more than holding one that waits.
    permissions="$(pending "$id" permission)" || return 0
    forms="$(pending "$id" form)" || return 0
    [ "$permissions" -eq 0 ] && [ "$forms" -eq 0 ] && return 0
  done < <(jq -r '.data // {} | keys[]' <<<"$active" 2>/dev/null)
  return 1
}

turn() {
  if working; then
    mooring-busy start <<<'{"session_id":"opencode"}'
    return 0
  fi
  mooring-busy stop <<<'{"session_id":"opencode"}'
  return 1
}

case "${1:-}" in
  --once) turn ;;
  "")
    while true; do
      turn || true
      sleep "$interval"
    done
    ;;
  *)
    echo "usage: busy.sh [--once]" >&2
    exit 2
    ;;
esac
