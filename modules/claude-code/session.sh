#!/bin/bash
# The command of session "main": Claude Code with Remote Control, restarted
# whenever it exits, so the session never silently drops out of the Claude
# apps. Ctrl-C during the pause, or the file ~/.mooring-hold, leaves a shell
# in the pane instead.
set -uo pipefail

: "${HOME:=/home/agent}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"
# claude and clappa live in ~/.local/bin, after the system directories.
user_bin_path

name="mooring-${MOORING_SESSION:-agent}"
hold="$HOME/.mooring-hold"
delay=5

trap 'echo; exec bash -l' INT

# With OpenAPPA on, the session runs under clappa, which turns its hooks on.
# Without clappa it does not start unprotected.
claude=claude
module_enabled openappa && claude="$HOME/.local/bin/clappa"

while [ ! -e "$hold" ]; do
  start=$SECONDS
  if [ "$claude" != claude ] && [ ! -x "$claude" ]; then
    echo "OpenAPPA is on but $claude is missing; see mooring-status."
  else
    # Keep the MCP credentials out of the login shell on hold or Ctrl-C.
    (
      export_mcp_secrets
      # --continue fails on the first start, before there is a conversation.
      "$claude" --remote-control "$name" --name "$name" --continue ||
        exec "$claude" --remote-control "$name" --name "$name"
    )
  fi
  # A Claude that keeps dying right away backs off to 5 minutes.
  if [ $((SECONDS - start)) -lt 60 ]; then
    delay=$((delay * 2 > 300 ? 300 : delay * 2))
  else
    delay=5
  fi
  [ -e "$hold" ] && break
  echo "Claude exited; restarting in ${delay}s. Ctrl-C for a shell."
  sleep "$delay"
done

echo "$hold exists; not restarting Claude. Remove it and run $0."
exec bash -l
