#!/bin/bash
# Shared shell library of the agent image. Source it; do not run it.
#
#   # shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
#   . /usr/local/lib/mooring/lib.sh
#
# It sets no shell options and works under `set -euo pipefail`.
#
# Variables the caller sets:
#   MOORING_PHASE   phase name in the log prefix: fetch, configure,
#                   background or session
#   MOORING_MODULE  module name in the log prefix (may be empty)
#   MOORING_PREFIXED  1 inside run_step: log, warn and fail print no prefix,
#                   because run_step prefixes every output line
#   MOORING_MODULES enabled modules, space-separated (chart, contract C3)
# Variables with defaults, overridden by tests:
#   MOORING_RUN_DIR      /tmp/mooring (status dir, env file, ready marker,
#                        sshd config)
#   MOORING_STATUS_DIR   $MOORING_RUN_DIR/status
#   MOORING_MODULES_DIR  /opt/mooring/modules
#   MOORING_SYSTEM_PATH  /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Set by the library: MOORING_ENV_FILE, $MOORING_RUN_DIR/env, and PATH,
# which is $MOORING_SYSTEM_PATH. The home volume, ~/.local/bin included, is
# writable by the agent, so nothing that sources this library looks up a
# command there; `user_bin_path` adds ~/.local/bin after the system
# directories for the scripts that start fetched software (claude, rex).
#
# Status files: $MOORING_STATUS_DIR/<module>.json with the keys state
# (running, ok, failed, skipped), phase, started, finished, exit, message.
# Times are ISO 8601 UTC. finished and exit are null while running.

: "${MOORING_RUN_DIR:=/tmp/mooring}"
: "${MOORING_STATUS_DIR:=$MOORING_RUN_DIR/status}"
: "${MOORING_MODULES_DIR:=/opt/mooring/modules}"
: "${MOORING_SYSTEM_PATH:=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"
MOORING_ENV_FILE="$MOORING_RUN_DIR/env"
PATH="$MOORING_SYSTEM_PATH"
export PATH

# user_bin_path: PATH is the system directories, then ~/.local/bin, where
# mooring-fetch links the verified binaries (claude, rex) and the openappa
# module installs clappa. A file there cannot shadow a system command.
user_bin_path() {
  PATH="$MOORING_SYSTEM_PATH:$HOME/.local/bin"
  export PATH
}

# _prefix: "[phase] [module] " from MOORING_PHASE and MOORING_MODULE;
# empty inside run_step, which prefixes the lines itself.
_prefix() {
  local p=""
  [ "${MOORING_PREFIXED:-}" != 1 ] || return 0
  [ -z "${MOORING_PHASE:-}" ] || p="[${MOORING_PHASE}]"
  if [ -n "${MOORING_MODULE:-}" ]; then
    p="${p:+$p }[${MOORING_MODULE}]"
  fi
  printf '%s' "${p:+$p }"
}

# _now: the current time, ISO 8601 UTC.
_now() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

# log <message...>: to stdout.
log() {
  printf '%s%s\n' "$(_prefix)" "$*"
}

# warn <message...>: to stderr.
warn() {
  printf '%swarning: %s\n' "$(_prefix)" "$*" >&2
}

# fail <message...>: to stderr, then exit 1 (the shell that sourced the
# library, or its subshell).
fail() {
  printf '%serror: %s\n' "$(_prefix)" "$*" >&2
  exit 1
}

# _status_write <module> <json>: atomic replace of the status file.
_status_write() {
  local module="$1" json="$2" tmp
  mkdir -p "$MOORING_STATUS_DIR"
  tmp="$(mktemp "$MOORING_STATUS_DIR/.${module}.XXXXXX")"
  printf '%s\n' "$json" >"$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$MOORING_STATUS_DIR/${module}.json"
}

# status_start <module> <phase>: state running, started now.
status_start() {
  local module="$1" phase="$2" json
  json="$(jq -n --arg state running --arg phase "$phase" --arg started "$(_now)" \
    '{state: $state, phase: $phase, started: $started, finished: null, exit: null, message: ""}')"
  _status_write "$module" "$json"
}

# status_end <module> <state> <exit> <message>: keeps phase and started of
# the status_start record; without one, started is now and phase is
# $MOORING_PHASE.
status_end() {
  local module="$1" state="$2" code="$3" message="${4:-}" file json now
  file="$MOORING_STATUS_DIR/${module}.json"
  now="$(_now)"
  json="$(jq -n \
    --argjson old "$(jq -c . "$file" 2>/dev/null || echo '{}')" \
    --arg state "$state" --arg code "$code" --arg message "$message" \
    --arg now "$now" --arg phase "${MOORING_PHASE:-}" \
    '{state: $state,
      phase: ($old.phase // $phase),
      started: ($old.started // $now),
      finished: $now,
      exit: (try ($code | tonumber) catch null),
      message: $message}')"
  _status_write "$module" "$json"
}

# enabled_modules: one name per line, in the order of MOORING_MODULES.
enabled_modules() {
  local m
  for m in ${MOORING_MODULES:-}; do
    printf '%s\n' "$m"
  done
}

# module_enabled <module>: true when the module is in MOORING_MODULES.
module_enabled() {
  case " ${MOORING_MODULES:-} " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# The Rex session mooring-session started is found by its ID, kept in
# $MOORING_RUN_DIR/session.rex-id, because its label "main" may be changed
# (the Rex skill names the session after the work).
#
# rex_session_ref: the recorded session ID, or "main" when none is recorded.
rex_session_ref() {
  local id=""
  id="$(cat "$MOORING_RUN_DIR/session.rex-id" 2>/dev/null || true)"
  printf '%s\n' "${id:-main}"
}

# rex_session_alive: true when the recorded session, or a session labelled
# "main", exists on the running Rex server.
rex_session_alive() {
  local ref
  ref="$(rex_session_ref)"
  rex --autostart=false session inspect "$ref" >/dev/null 2>&1 && return 0
  [ "$ref" != main ] || return 1
  rex --autostart=false session inspect main >/dev/null 2>&1
}

# rex_session_record: writes the ID of the session labelled "main" to the
# ID file. Called right after the session is created or found by its label.
rex_session_record() {
  local id=""
  id="$(rex --autostart=false session inspect main --json 2>/dev/null | jq -r '.session_id // empty' 2>/dev/null || true)"
  [ -n "$id" ] || return 0
  mkdir -p "$MOORING_RUN_DIR"
  printf '%s\n' "$id" >"$MOORING_RUN_DIR/session.rex-id"
}

# harness_module: the first enabled module of kind harness; nothing (and
# status 1) when there is none.
harness_module() {
  local m
  for m in ${MOORING_MODULES:-}; do
    [ -f "$MOORING_MODULES_DIR/$m/module.yaml" ] || continue
    if [ "$(module_field "$m" kind)" = harness ]; then
      printf '%s\n' "$m"
      return 0
    fi
  done
  return 1
}

# env_quote <value>: the value in single quotes, safe for `.` in bash,
# newlines included.
env_quote() {
  local q="'\\''"
  printf "'%s'" "${1//\'/$q}"
}

# env_set <name> <value>: appends `export NAME='value'` to the env file
# ($MOORING_ENV_FILE), which logins and the background sidecar source. A
# later line for the same name wins. Never pass tokens.
env_set() {
  mkdir -p "${MOORING_ENV_FILE%/*}"
  printf 'export %s=%s\n' "$1" "$(env_quote "$2")" >>"$MOORING_ENV_FILE"
}

# export_mcp_secrets: exports one variable per file under
# $MOORING_TOKEN_DIR/mcp/ (modules.mcp.secretEnv; the file name is the
# variable name, the value the file's content without the final newline), for
# the harness to expand placeholders in the MCP servers. Call it in the process
# that starts the harness, never for the env file. Files whose name is not a valid
# variable name, and dot files (the kubelet's ..data), are skipped.
export_mcp_secrets() {
  local dir="${MOORING_TOKEN_DIR:-/var/run/secrets/mooring}/mcp" f name value
  [ -d "$dir" ] || return 0
  for f in "$dir"/*; do
    [ -f "$f" ] || continue
    name="${f##*/}"
    [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    value="$(cat "$f")" || continue
    export "$name=$value"
  done
}

# module_field <module> <path>: the value at <path> (for example
# fetch.timeout) of $MOORING_MODULES_DIR/<module>/module.yaml; nothing
# when the key is absent. Fails when the file is missing.
module_field() {
  local module="$1" path="${2#.}"
  yq -r ".${path} | select(. != null)" "$MOORING_MODULES_DIR/${module}/module.yaml"
}

# expand_home <path>: the path with a leading `~` or `~/` replaced by $HOME;
# a relative path is taken relative to $HOME.
expand_home() {
  local p="$1"
  case "$p" in
    \~) p="$HOME" ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    /*) ;;
    *) p="$HOME/$p" ;;
  esac
  printf '%s\n' "$p"
}

# skills_dir: all phases must update and report the same checkout. Reuse a
# pre-upgrade clone on the home volume to avoid two copies of each skill.
skills_dir() {
  local shared="$HOME/.agents/skills" native="$HOME/.claude/skills"
  if [ -n "${MOORING_SKILLS_PATH:-}" ]; then
    expand_home "$MOORING_SKILLS_PATH"
  elif module_enabled claude-code || { [ -e "$native/.git" ] && [ ! -e "$shared/.git" ]; }; then
    printf '%s\n' "$native"
  else
    printf '%s\n' "$shared"
  fi
}

# repo_entries: one line `<owner/name><TAB><directory>` per entry of
# MOORING_REPOS (one `owner/name` or `owner/name@path` per line, contract
# C3; blank lines and spaces ignored). The directory defaults to ~/<name>.
repo_entries() {
  local line repo path
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line//[[:space:]]/}"
    [ -n "$line" ] || continue
    repo="${line%%@*}"
    path="$HOME/${repo##*/}"
    [ "$repo" = "$line" ] || path="${line#*@}"
    printf '%s\t%s\n' "$repo" "$(expand_home "$path")"
  done <<<"${MOORING_REPOS:-}"
}

# run_step <module> <phase> <seconds> <script> [args...]: runs the script under
# `timeout -k 5 <seconds>`, prints its output (stderr included) line by
# line with the log prefix, and records the status: ok, or failed with the
# exit code and the last output line as message. A timeout is failed with
# exit 124 (or 137 when the kill was needed). Returns the script's exit
# code and never aborts the caller. The script runs directly when it is
# executable, else under bash, with the extra arguments; it gets
# MOORING_PHASE and MOORING_MODULE.
run_step() {
  local module="$1" phase="$2" secs="$3" script="$4"
  shift 4
  local work out rcf rc line msg state t0
  local -a cmd
  work="$(mktemp -d)"
  out="$work/out"
  rcf="$work/rc"
  echo 0 >"$rcf"
  : >"$out"
  if [ -x "$script" ]; then cmd=("$script" "$@"); else cmd=(bash "$script" "$@"); fi

  status_start "$module" "$phase"
  t0="$(date +%s)"
  (
    MOORING_PHASE="$phase" MOORING_MODULE="$module" MOORING_PREFIXED=1 \
      timeout -k 5 "$secs" "${cmd[@]}" || echo "$?" >"$rcf"
  ) 2>&1 | while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" >>"$out"
    printf '[%s] [%s] %s\n' "$phase" "$module" "$line"
  done || true
  rc="$(cat "$rcf")"

  msg="$(grep -v '^[[:space:]]*$' "$out" | tail -n 1 || true)"
  if [ "$rc" -eq 0 ]; then
    state=ok
    msg=""
  else
    state=failed
    # GNU timeout exits 124, or 137 after the kill; other implementations
    # pass on the signal (143), which counts as a timeout once the time is up.
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ] ||
      { [ "$rc" -eq 143 ] && [ $(($(date +%s) - t0)) -ge "$secs" ]; }; then
      msg="timed out after ${secs}s${msg:+: $msg}"
    fi
  fi
  MOORING_PHASE="$phase" status_end "$module" "$state" "$rc" "$msg"
  rm -rf "$work"
  return "$rc"
}
