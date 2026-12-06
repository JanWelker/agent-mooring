# shellcheck shell=bash
# The container environment does not reach ssh logins. Phase 2
# (mooring-entrypoint) writes it, with what the modules add, to
# /tmp/mooring/env; this file sources it once per shell tree. Login shells
# read it from /etc/profile.d, tmux and Rex panes through /etc/bash.bashrc.
# The env file holds no tokens: gh, git and argocd read them per call.
if [ -n "${BASH_VERSION:-}" ] && [ -z "${MOORING_ENV_LOADED:-}" ] &&
  [ -r "${MOORING_RUN_DIR:-/tmp/mooring}/env" ]; then
  # shellcheck source=/dev/null
  . "${MOORING_RUN_DIR:-/tmp/mooring}/env"
  export MOORING_ENV_LOADED=1
fi
