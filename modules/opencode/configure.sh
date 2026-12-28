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
: "${MOORING_PLUGINS_DIR:=/opt/mooring/plugins}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

# On a container restart the pod's emptyDir can still have the last config.
config="$MOORING_RUN_DIR/opencode.json"
rm -f "$config"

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

# Start from the mounted config on each boot. Keep the composed file in
# emptyDir, so disabling a module removes its contributions without editing
# any of the user's JSON or JSONC files on the home volume.
mkdir -p "$MOORING_RUN_DIR"
base="$MOORING_ETC_DIR/opencode/opencode.json"
fragments=()
for m in $(enabled_modules); do
  fragment="$MOORING_PLUGINS_DIR/$m/opencode.json"
  [ ! -f "$fragment" ] || fragments+=("$fragment")
done
# The operator's settings take precedence over plugin defaults.
[ ! -f "$base" ] || fragments+=("$base")
skills=""
if module_enabled skills; then
  skills="$(skills_dir)"
  # OpenCode discovers both the new default and a pre-upgrade checkout.
  case "$skills" in
    "$HOME/.agents/skills" | "$HOME/.claude/skills") skills="" ;;
  esac
fi
if ! jq -es --arg hook "$MOORING_MODULES_DIR/opencode/session-start" --arg skills "$skills" '
    reduce .[] as $f ({plugins: [$hook], skills: []};
      (.plugins + ($f.plugins // [])) as $plugins |
      (.skills + ($f.skills // [])) as $sources |
      . * $f | .plugins = $plugins | .skills = $sources)
    | if $skills != "" then .skills += [$skills] else . end
  ' "${fragments[@]}" </dev/null >"$config.tmp"; then
  rm -f "$config.tmp"
  fail "could not assemble OpenCode config"
fi
mv "$config.tmp" "$config"
