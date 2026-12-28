# shellcheck shell=bash
# Shared setup of the unit suites. Each suite has `load helpers` and calls
# `setup_env` from its `setup`.
#
# Per test, under $BATS_TEST_TMPDIR (no test touches the real home, the
# network or a running tmux or Rex server):
#   HOME, XDG_RUNTIME_DIR, TMUX_TMPDIR, MOORING_RUN_DIR, MOORING_STATUS_DIR,
#   MOORING_ETC_DIR, MOORING_TOKEN_DIR, MOORING_BAKED_DIR,
#   MOORING_PLUGINS_DIR, MOORING_PLUGIN_LINK_DIR, MOORING_SERVICEACCOUNT_DIR
# PATH starts with tests/unit/stubs, then rootfs/usr/local/bin (the mooring-*
# commands), then the original PATH; MOORING_SYSTEM_PATH is the same, because
# lib.sh resets PATH to it. MOORING_SSHD is the sshd stub. STUB_LOG is the
# call log of the stubs.
# MOORING_MODULES_DIR is the source tree's modules/ and MOORING_LIB the
# source tree's lib.sh. Every other MOORING_* variable, GH_TOKEN,
# ARGOCD_AUTH_TOKEN, CLAUDE_CONFIG_DIR and REX_SERVER are unset. The
# timeouts are short: MOORING_READY_TIMEOUT=2, MOORING_SESSION_WAIT=2.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
STUBS_DIR="$REPO_ROOT/tests/unit/stubs"

setup_env() {
  local v t="$BATS_TEST_TMPDIR"
  for v in $(compgen -e); do
    case "$v" in
      MOORING_* | STUB_* | GH_* | GITHUB_* | ARGOCD_* | CLAUDE_* | REX_* | TMUX | TMUX_* | XDG_* | SSH_* | GIT_* | GNUPGHOME | TARGETARCH | DESTDIR | TOOLS_DIR | IMAGE | REPO | CERT_* | ROOT)
        unset "$v"
        ;;
    esac
  done
  export STUB_REAL_PATH="$PATH"
  export PATH="$STUBS_DIR:$REPO_ROOT/rootfs/usr/local/bin:$PATH"
  export MOORING_SYSTEM_PATH="$PATH"
  export MOORING_SSHD="$STUBS_DIR/sshd"
  export HOME="$t/home"
  export XDG_RUNTIME_DIR="$t/xdg"
  export TMUX_TMPDIR="$t/tmux"
  export MOORING_RUN_DIR="$t/run"
  export MOORING_STATUS_DIR="$t/run/status"
  export MOORING_ETC_DIR="$t/etc"
  export MOORING_TOKEN_DIR="$t/tokens"
  export MOORING_BAKED_DIR="$t/baked"
  export MOORING_PLUGINS_DIR="$t/plugins"
  export MOORING_PLUGIN_LINK_DIR="$t/run/plugins"
  export MOORING_SERVICEACCOUNT_DIR="$t/serviceaccount"
  export MOORING_MODULES_DIR="$REPO_ROOT/modules"
  export MOORING_LIB="$REPO_ROOT/rootfs/usr/local/lib/mooring/lib.sh"
  export MOORING_READY_TIMEOUT=2
  export MOORING_SESSION_WAIT=2
  export STUB_LOG="$t/stub/calls.log"
  export STUB_STATE="$t/stub"
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
  export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
  mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR" "$MOORING_TOKEN_DIR" "$t/stub"
  : >"$STUB_LOG"
}

# use_real <stub...>: the named stubs run the real binary (logged first).
use_real() {
  local n u
  for n in "$@"; do
    u="${n^^}"
    export "STUB_${u//-/_}_REAL=1"
  done
}

# enable <module...>: sets MOORING_MODULES.
enable() {
  MOORING_MODULES="$*"
  export MOORING_MODULES
}

# token <module> <content>: writes the mounted token file of a module.
token() {
  mkdir -p "$MOORING_TOKEN_DIR/$1"
  printf '%s' "$2" >"$MOORING_TOKEN_DIR/$1/token"
}

# copy_modules: a writable copy of modules/ in $BATS_TEST_TMPDIR/modules,
# used as MOORING_MODULES_DIR (fetch.env, key.asc and so on land there).
copy_modules() {
  rm -rf "$BATS_TEST_TMPDIR/modules"
  cp -R "$REPO_ROOT/modules" "$BATS_TEST_TMPDIR/modules"
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
}

# logged <line>: the stub log has this exact line.
logged() {
  grep -qxF -- "$1" "$STUB_LOG"
}

# logged_re <regex>: some line of the stub log matches.
logged_re() {
  grep -qE -- "$1" "$STUB_LOG"
}

# not_logged_re <regex>: no line of the stub log matches (use this, not
# `! logged_re`, which bats does not treat as a failure).
not_logged_re() {
  ! grep -qE -- "$1" "$STUB_LOG"
}

# call_count <name>: how many calls of the stub <name> the log holds.
call_count() {
  grep -c -E -- "^$1( |\$)" "$STUB_LOG" || true
}

# jqf <file> <jq filter>: raw output of jq on a file.
jqf() {
  jq -r "$2" "$1"
}

# status_of <module>: the state in the module's status file.
status_of() {
  jq -r '.state' "$MOORING_STATUS_DIR/$1.json"
}

# write_status <module> <state> [phase] [message]: a status file.
write_status() {
  mkdir -p "$MOORING_STATUS_DIR"
  jq -n --arg s "$2" --arg p "${3:-configure}" --arg m "${4:-}" \
    '{state: $s, phase: $p, started: "2026-01-01T00:00:00Z",
      finished: (if $s == "running" then null else "2026-01-01T00:00:05Z" end),
      exit: (if $s == "failed" then 1 else null end), message: $m}' \
    >"$MOORING_STATUS_DIR/$1.json"
}

# new_repo <dir>: a git repository (real git) with one commit on `main`.
new_repo() {
  mkdir -p "$1"
  PATH="$STUB_REAL_PATH" git -C "$1" init -q -b main
  echo one >"$1/file"
  PATH="$STUB_REAL_PATH" git -C "$1" add file
  PATH="$STUB_REAL_PATH" git -C "$1" commit -q -m "chore: first"
}

# rgit <args>: the real git.
rgit() {
  PATH="$STUB_REAL_PATH" git "$@"
}

# pin_source <module> <dir>: the copied module.yaml of a plugin fetches the
# local repository <dir> and pins its HEAD as `digest`. A tag `ref` is
# created there for `version`. Prints the commit.
pin_source() {
  local m="$MOORING_MODULES_DIR/$1/module.yaml" ref commit
  ref="$(yq -r .ref "$m")"
  ref="${ref//\{version\}/$(yq -r .version "$m")}"
  rgit -C "$2" config uploadpack.allowFilter true
  case "$ref" in
    refs/tags/*) rgit -C "$2" tag -f "${ref#refs/tags/}" >/dev/null ;;
  esac
  commit="$(rgit -C "$2" rev-parse HEAD)"
  sed -i "s|^source:.*|source: $2|; s/^digest:.*/digest: $commit/" "$m"
  echo "$commit"
}
