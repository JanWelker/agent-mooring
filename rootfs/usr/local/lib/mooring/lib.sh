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
#   MOORING_STATE_VERSION  1, the highest home volume state version this
#                        image supports (the Dockerfile sets it)
#
# Status files: $MOORING_STATUS_DIR/<module>.json with the keys state
# (running, ok, failed, skipped), phase, started, finished, exit, message.
# Times are ISO 8601 UTC. finished and exit are null while running.
# `phases` holds one such record per phase (fetch, configure, background),
# so a later phase does not hide an earlier failure. The top-level keys
# summarise them: a running phase, else the latest failed phase, else the
# latest phase that started.

: "${MOORING_RUN_DIR:=/tmp/mooring}"
: "${MOORING_STATE_VERSION:=1}"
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

# jq definitions for the status files. phases: the per-phase records of a
# file, also of one written without `phases` (a single record). summary: the
# top-level record of a phases object, see the header.
# shellcheck disable=SC2016 # jq code, not shell
_STATUS_JQ='
def phases:
  if type != "object" then {}
  elif (.phases | type) == "object" then .phases
  elif (.phase | type) == "string" and .phase != "" then {(.phase): del(.phases)}
  else {} end;
def rank: {fetch: 0, configure: 1, background: 2}[.phase] // 3;
def summary:
  [to_entries[] | .value + {phase: .key}] as $r
  | ([$r[] | select(.state == "running")] | sort_by([.started // "", rank]) | last)
    // ([$r[] | select(.state == "failed")] | sort_by([.finished // .started // "", rank]) | last)
    // ($r | sort_by([.started // "", rank]) | last);
def record: . as $ph | ($ph | summary) + {phases: $ph};
'

# _status_old <module>: the status file as one JSON value; null when it is
# missing or not a single JSON object.
_status_old() {
  local file="$MOORING_STATUS_DIR/$1.json" out=""
  if [ -f "$file" ] &&
    out="$(jq -cs 'if length == 1 and (.[0] | type) == "object" then .[0] else null end' "$file" 2>/dev/null)" &&
    [ -n "$out" ]; then
    printf '%s\n' "$out"
  else
    echo null
  fi
}

# _status_put <module> <phase> <record>: sets the record of one phase and
# rewrites the summary; the other phases are kept.
_status_put() {
  local module="$1" phase="$2" rec="$3" json
  json="$(jq -n --argjson old "$(_status_old "$module")" --arg p "$phase" \
    --argjson rec "$rec" "$_STATUS_JQ"'
    ($old | phases) + {($p): ($rec + {phase: $p})} | record')" || return 1
  _status_write "$module" "$json"
}

# status_start <module> <phase>: state running, started now. Replaces the
# record of that phase only.
status_start() {
  local module="$1" phase="$2" rec
  rec="$(jq -n --arg started "$(_now)" \
    '{state: "running", started: $started, finished: null, exit: null, message: ""}')"
  _status_put "$module" "$phase" "$rec"
}

# status_end <module> <state> <exit> <message>: ends the record of the phase
# $MOORING_PHASE (without it, the phase of the file's summary). started is
# kept from a running record of that phase, else it is now.
status_end() {
  local module="$1" state="$2" code="$3" message="${4:-}" old phase rec now
  old="$(_status_old "$module")"
  phase="${MOORING_PHASE:-}"
  if [ -z "$phase" ]; then
    phase="$(jq -r '.phase // empty' <<<"$old")"
  fi
  phase="${phase:-unknown}"
  now="$(_now)"
  rec="$(jq -n --argjson old "$old" --arg p "$phase" \
    --arg state "$state" --arg code "$code" --arg message "$message" \
    --arg now "$now" "$_STATUS_JQ"'
    ($old | phases | .[$p] // {}) as $was
    | {state: $state,
       started: (if $was.state == "running" then ($was.started // $now) else $now end),
       finished: $now,
       exit: (try ($code | tonumber) catch null),
       message: $message}')"
  _status_put "$module" "$phase" "$rec"
}

# status_clear <module> <phase>: removes the record of one phase, and the
# file when no phase is left. A missing file is fine.
status_clear() {
  local module="$1" phase="$2" file old json
  file="$MOORING_STATUS_DIR/${module}.json"
  [ -e "$file" ] || return 0
  old="$(_status_old "$module")"
  json="$(jq -c --arg p "$phase" "$_STATUS_JQ"'phases | del(.[$p]) | if length == 0 then empty else record end' <<<"$old")"
  if [ -z "$json" ]; then
    rm -f "$file"
  else
    _status_write "$module" "$json"
  fi
}

# status_failed <file>: true when any phase recorded in a status file
# failed, or the file is not a single JSON object.
status_failed() {
  local rc=0
  [ -e "$1" ] || return 1
  jq -es "$_STATUS_JQ"'if length == 1 and (.[0] | type) == "object"
    then ([.[0].state] + [.[0] | phases[] | .state] | index("failed")) != null
    else true end' "$1" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 1 ]
}

# state_check: compares the home volume's ~/.mooring/state-version with
# MOORING_STATE_VERSION, read only. Sets MOORING_STATE_HAVE (the stored
# version, empty when the file is missing or empty) and, when the volume is
# not supported, MOORING_STATE_MESSAGE. Returns 0 when supported (missing,
# empty, or a number up to the image's), 1 otherwise: a newer version, one
# that is not a number, a file that cannot be read, or an image version that
# is not a number. Every phase calls it before it touches the volume.
# shellcheck disable=SC2034 # MOORING_STATE_HAVE and _MESSAGE are for the caller
state_check() {
  local file="$HOME/.mooring/state-version" have=""
  MOORING_STATE_HAVE=""
  MOORING_STATE_MESSAGE=""
  if ! [[ "$MOORING_STATE_VERSION" =~ ^[0-9]{1,9}$ ]]; then
    MOORING_STATE_MESSAGE="the image's state version '$MOORING_STATE_VERSION' is not a number"
    return 1
  fi
  if [ -e "$file" ] || [ -L "$file" ]; then
    if ! [ -f "$file" ] || ! have="$(cat "$file" 2>/dev/null)"; then
      MOORING_STATE_HAVE="?"
      MOORING_STATE_MESSAGE="PVC state version file $file cannot be read; this image supports state version $MOORING_STATE_VERSION"
      return 1
    fi
  fi
  have="${have#"${have%%[![:space:]]*}"}"
  have="${have%"${have##*[![:space:]]}"}"
  MOORING_STATE_HAVE="$have"
  [ -n "$have" ] || return 0
  if ! [[ "$have" =~ ^[0-9]{1,9}$ ]] || [ "$((10#$have))" -gt "$MOORING_STATE_VERSION" ]; then
    MOORING_STATE_MESSAGE="PVC state version ${have:0:40} is not supported by this image (state version $MOORING_STATE_VERSION)"
    return 1
  fi
  return 0
}

# state_write: records MOORING_STATE_VERSION when the stored version is
# missing or older (after state_check returned 0); never lowers it. Atomic.
# Returns 1 when the file cannot be written.
state_write() {
  local file="$HOME/.mooring/state-version" tmp
  if [ -n "${MOORING_STATE_HAVE:-}" ] && [ "$((10#$MOORING_STATE_HAVE))" -ge "$MOORING_STATE_VERSION" ]; then
    return 0
  fi
  mkdir -p "${file%/*}" 2>/dev/null || return 1
  tmp="$(mktemp "${file%/*}/.state-version.XXXXXX" 2>/dev/null)" || return 1
  if printf '%s\n' "$MOORING_STATE_VERSION" >"$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$file"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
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

# normalize_path <absolute path>: slashes collapsed, `.` and `..` resolved
# lexically, no trailing slash. Nothing on disk is consulted.
normalize_path() {
  local part out="" IFS=/
  local -a parts=() stack=()
  read -ra parts <<<"$1"
  for part in "${parts[@]}"; do
    case "$part" in
      "" | .) ;;
      ..) [ "${#stack[@]}" -eq 0 ] || unset 'stack[${#stack[@]}-1]' ;;
      *) stack+=("$part") ;;
    esac
  done
  for part in "${stack[@]}"; do out+="/$part"; done
  printf '%s\n' "${out:-/}"
}

# repo_slug_of_url <url>: the lower-case `owner/name` of a github.com remote
# (https, ssh or scp form; credentials, `.git` and a final slash dropped).
# Nothing and exit 1 for any other host.
repo_slug_of_url() {
  local u="${1%/}"
  local github='^(https://([^/@[:space:]]+@)?github\.com/|ssh://(git@)?github\.com/|git@github\.com:)([a-z0-9-]+/[a-z0-9_.-]+)$'
  u="${u,,}"
  u="${u%.git}"
  [[ "$u" =~ $github ]] || return 1
  printf '%s\n' "${BASH_REMATCH[4]}"
}

# checkout_state <dir> <owner/name> [ref]: what the directory holds.
#   missing  no git checkout there
#   origin   its origin is another repository (or has none)
#   ref      the origin matches but another branch than <ref> is checked out
#   ok       the configured repository (on <ref> when given)
checkout_state() {
  local dir="$1" repo="$2" ref="${3:-}" slug
  if [ ! -e "$dir/.git" ]; then
    echo missing
    return 0
  fi
  slug="$(repo_slug_of_url "$(git -C "$dir" config --get remote.origin.url 2>/dev/null)" || true)"
  if [ -z "$slug" ] || [ "$slug" != "${repo,,}" ]; then
    echo origin
  elif [ -n "$ref" ] && [ "$(git -C "$dir" symbolic-ref -q --short HEAD 2>/dev/null || true)" != "$ref" ]; then
    echo ref
  else
    echo ok
  fi
}

# checkout_origin_name <dir>: `owner/name` of the origin of a checkout, or
# "another origin". Never prints the URL, which may hold credentials.
checkout_origin_name() {
  repo_slug_of_url "$(git -C "$1" config --get remote.origin.url 2>/dev/null)" 2>/dev/null ||
    echo "another origin"
}

# skills_dir: all phases must update and report the same checkout. An
# explicit path wins. Otherwise the client's own directory is used, but an
# existing checkout on the home volume is reused rather than cloning a second
# copy of each skill into the other location.
skills_dir() {
  local shared="$HOME/.agents/skills" native="$HOME/.claude/skills" want other
  if [ -n "${MOORING_SKILLS_PATH:-}" ]; then
    normalize_path "$(expand_home "$MOORING_SKILLS_PATH")"
    return 0
  fi
  want="$shared" other="$native"
  if module_enabled claude-code; then
    want="$native" other="$shared"
  fi
  if [ ! -e "$want/.git" ] && [ -e "$other/.git" ]; then
    printf '%s\n' "$other"
  else
    printf '%s\n' "$want"
  fi
}

# link_native_skills <skills dir>: Claude Code only discovers
# ~/.claude/skills. When the managed checkout lives elsewhere (it was cloned
# by another client), link each of its skills there. Only missing names are
# linked and only links this function made (into <skills dir>) are removed
# again; files and directories of the user stay as they are.
link_native_skills() {
  local dir="$1" native="$HOME/.claude/skills" entry name target
  module_enabled claude-code || return 0
  [ "$dir" != "$native" ] && [ -d "$dir/.git" ] || return 0
  [ ! -L "$native" ] || return 0
  mkdir -p "$native"
  for entry in "$native"/*; do
    [ -L "$entry" ] || continue
    target="$(readlink "$entry")"
    case "$target" in
      "$dir"/*) [ -e "$entry" ] || rm -f "$entry" ;;
    esac
  done
  for entry in "$dir"/*/; do
    [ -f "${entry}SKILL.md" ] || continue
    name="$(basename "$entry")"
    [ ! -e "$native/$name" ] && [ ! -L "$native/$name" ] || continue
    ln -s "$dir/$name" "$native/$name"
  done
}

# repo_entries: one line `<owner/name><TAB><directory>` per entry of
# MOORING_REPOS (one `owner/name` or `owner/name@path` per line, contract
# C3; blank lines and spaces ignored). The directory defaults to ~/<name>
# and is normalized. An entry whose directory an earlier entry already has is
# left out; repo_conflicts names those.
repo_entries() {
  local repo dir
  local -A seen=()
  while IFS=$'\t' read -r repo dir; do
    [ -z "${seen[$dir]:-}" ] || continue
    seen[$dir]=1
    printf '%s\t%s\n' "$repo" "$dir"
  done < <(_repo_lines)
}

# repo_conflicts: one line per entry of MOORING_REPOS that wants a directory
# an earlier entry already has: `<repo> <TAB> <directory> <TAB> <first repo>`.
repo_conflicts() {
  local repo dir
  local -A seen=()
  while IFS=$'\t' read -r repo dir; do
    if [ -n "${seen[$dir]:-}" ]; then
      printf '%s\t%s\t%s\n' "$repo" "$dir" "${seen[$dir]}"
    else
      seen[$dir]="$repo"
    fi
  done < <(_repo_lines)
}

_repo_lines() {
  local line repo path
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line//[[:space:]]/}"
    [ -n "$line" ] || continue
    repo="${line%%@*}"
    path="$HOME/${repo##*/}"
    [ "$repo" = "$line" ] || path="${line#*@}"
    printf '%s\t%s\n' "$repo" "$(normalize_path "$(expand_home "$path")")"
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
