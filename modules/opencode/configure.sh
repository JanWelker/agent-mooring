#!/bin/bash
# Phase 2, offline. Links ~/.local/bin/opencode to the fetched binary and
# writes the address of OpenCode's background service, 127.0.0.1 and
# MOORING_OPENCODE_PORT (default 4096), into ~/.config/opencode/service.json.
# The other keys of that file stay, the server's password among them, so a
# paired client keeps working after a restart. session.sh starts the service;
# an `opencode` run in a shell finds it, or starts it at the same address.
set -euo pipefail

: "${HOME:=/home/agent}"
: "${MOORING_ETC_DIR:=/etc/mooring}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

# The binary. mooring-fetch links it too; this keeps the link right when the
# fetch ran with another HOME layout. Without it, the rest still applies.
current="$HOME/.local/share/mooring/fetch/opencode/current"
if [ -x "$current/opencode" ]; then
  mkdir -p "$HOME/.local/bin"
  ln -sfn "$current/opencode" "$HOME/.local/bin/opencode"
else
  log "binary not fetched; ~/.local/bin/opencode not linked"
fi

port="${MOORING_OPENCODE_PORT:-4096}"
[[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] ||
  fail "MOORING_OPENCODE_PORT '$port' is not a port from 1024 to 65535"

# The service file holds the password: 0600, like OpenCode writes it.
state="$HOME/.config/opencode/service.json"
mkdir -p "${state%/*}"
[ -s "$state" ] || echo '{}' >"$state"
old_umask="$(umask)"
umask 077
if jq --argjson port "$port" '.hostname = "127.0.0.1" | .port = $port' \
  "$state" </dev/null >"$state.tmp"; then
  mv "$state.tmp" "$state"
else
  rm -f "$state.tmp"
  fail "could not write the service address to $state"
fi
umask "$old_umask"
chmod 0600 "$state"
log "the OpenCode service listens on 127.0.0.1:$port"

# A global AGENTS.md takes precedence over OpenCode's ~/.claude/CLAUDE.md
# fallback on a reused volume. Only manage our own link, never a user's file.
src="$MOORING_ETC_DIR/opencode/AGENTS.md"
dest="$HOME/.config/opencode/AGENTS.md"
if [ -s "$src" ]; then
  if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
    ln -s "$src" "$dest"
  fi
elif [ -L "$dest" ] && [ "$(readlink "$dest")" = "$src" ]; then
  rm "$dest"
fi
