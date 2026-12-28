#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# rootfs/usr/local/lib/mooring/lib.sh, each function run in a fresh bash that
# sources it under `set -euo pipefail`.
#
#   log, warn, fail                              prefix `[phase] [module] `, stdout / stderr; fail exits 1; no prefix when MOORING_PREFIXED=1
#   status_start, status_end                     JSON with state, phase, started, finished, exit, message; end keeps phase and started
#   status_end without start                     started now, phase from MOORING_PHASE
#   two phases of one module                     both kept under `phases`; the summary is the failed one; a retry that passes replaces it
#   status_clear                                 drops one phase, the file when none is left; a file without `phases` too
#   status_failed                                any failed phase, or an unreadable file
#   state_check                                  missing, empty, older, equal: 0; newer, not a number, too long, a directory,
#                                                an image version that is not a number: 1 with a message; nothing written
#   state_write                                  writes the image's version when missing or older; never lowers a newer one
#   enabled_modules, module_enabled              order of MOORING_MODULES; whole-word match
#   harness_module                               first enabled module of kind harness; status 1 without one
#   module_field                                 value of a yaml path, nothing when absent
#   env_quote, env_set                           values with quotes and newlines survive sourcing; later line wins; creates the directory
#   export_mcp_secrets                           one variable per file of $MOORING_TOKEN_DIR/mcp, value without the final newline; bad names and dot files skipped; no directory: nothing
#   expand_home                                  ~, ~/x, absolute and relative paths
#   repo_entries                                 `owner/name<TAB>dir`, @path, ~ paths, blank lines and spaces ignored; paths normalized; a duplicate destination left out
#   repo_conflicts                               `repo<TAB>dir<TAB>first repo` per duplicate destination (equal basenames, `..`, `//`, trailing `/`)
#   normalize_path, repo_slug_of_url             lexical path cleanup; github.com remotes (https, ssh, scp, .git) as lower-case owner/name
#   run_step                                     ok: status ok, exit 0, output prefixed; failure: status failed with exit and last line;
#                                                timeout: failed, exit 124 or 137 and "timed out after 1s"; never aborts the caller;
#                                                non-executable script runs under bash; extra arguments; MOORING_PHASE and MOORING_MODULE set

bats_require_minimum_version 1.5.0
load helpers

setup() {
  setup_env
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  mkdir -p "$MOORING_MODULES_DIR"
}

# L <function> [args]: runs a library function in a fresh shell.
L() {
  bash -c 'set -euo pipefail; . "$MOORING_LIB"; "$@"' _ "$@"
}

# S <code>: runs code in a fresh shell that sourced the library.
S() {
  bash -c 'set -euo pipefail; . "$MOORING_LIB"; eval "$1"' _ "$1"
}

fixture() {
  mkdir -p "$MOORING_MODULES_DIR/$1"
  printf 'name: %s\ndescription: test\nkind: %s\nfetch:\n  timeout: 12\n  bin: [a, b]\n' "$1" "$2" >"$MOORING_MODULES_DIR/$1/module.yaml"
}

@test "log prints the phase and module prefix" {
  MOORING_PHASE=configure MOORING_MODULE=rex run L log hello world
  [ "$output" = "[configure] [rex] hello world" ]
  MOORING_PHASE=fetch MOORING_MODULE='' run L log hi
  [ "$output" = "[fetch] hi" ]
  MOORING_PHASE='' MOORING_MODULE='' run L log bare
  [ "$output" = "bare" ]
}

@test "warn goes to stderr, fail exits 1 with an error line" {
  MOORING_PHASE=fetch MOORING_MODULE=x run --separate-stderr L warn careful
  [ -z "$output" ]
  [ "$stderr" = "[fetch] [x] warning: careful" ]
  MOORING_PHASE=fetch MOORING_MODULE=x run --separate-stderr L fail broken
  [ "$status" -eq 1 ]
  [ "$stderr" = "[fetch] [x] error: broken" ]
}

@test "sourcing sets PATH to the system directories; user_bin_path appends ~/.local/bin" {
  run env -u MOORING_SYSTEM_PATH PATH="$HOME/.local/bin:/usr/bin:/bin" /bin/bash -c '. "$MOORING_LIB"; echo "$PATH"; user_bin_path; echo "$PATH"'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin ]
  [ "${lines[1]}" = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$HOME/.local/bin" ]
  MOORING_SYSTEM_PATH=/a:/b run /bin/bash -c '. "$MOORING_LIB"; echo "$PATH"'
  [ "$output" = /a:/b ]
}

@test "MOORING_PREFIXED removes the prefix" {
  MOORING_PREFIXED=1 MOORING_PHASE=fetch MOORING_MODULE=x run L log plain
  [ "$output" = plain ]
}

@test "status_start and status_end write the status file" {
  MOORING_PHASE=ignored run L status_start m fetch
  [ "$status" -eq 0 ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .state)" = running ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .phase)" = fetch ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .finished)" = null ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .exit)" = null ]
  started="$(jqf "$MOORING_STATUS_DIR/m.json" .started)"
  [[ "$started" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]
  run L status_end m failed 3 "went wrong"
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .state)" = failed ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .phase)" = fetch ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .started)" = "$started" ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .exit)" = 3 ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .message)" = "went wrong" ]
  [[ "$(jqf "$MOORING_STATUS_DIR/m.json" .finished)" == 20* ]]
  [ -z "$(find "$MOORING_STATUS_DIR" -name '.*' -type f)" ]
}

@test "status_end without a start takes the phase from MOORING_PHASE" {
  MOORING_PHASE=background run L status_end n ok 0 ""
  [ "$(jqf "$MOORING_STATUS_DIR/n.json" .phase)" = background ]
  [ "$(jqf "$MOORING_STATUS_DIR/n.json" .exit)" = 0 ]
  [ "$(jqf "$MOORING_STATUS_DIR/n.json" .started)" != null ]
}

@test "a later phase keeps the failure of an earlier one; a retry that passes replaces it" {
  f="$MOORING_STATUS_DIR/m.json"
  L status_start m configure
  MOORING_PHASE=configure L status_end m failed 3 "no token"
  L status_start m background
  [ "$(jqf "$f" .state)" = running ]
  [ "$(jqf "$f" .phase)" = background ]
  MOORING_PHASE=background L status_end m ok 0 ""
  [ "$(jqf "$f" .state)" = failed ]
  [ "$(jqf "$f" .phase)" = configure ]
  [ "$(jqf "$f" .message)" = "no token" ]
  [ "$(jqf "$f" .phases.configure.state)" = failed ]
  [ "$(jqf "$f" .phases.configure.exit)" = 3 ]
  [ "$(jqf "$f" .phases.background.state)" = ok ]
  run L status_failed "$f"
  [ "$status" -eq 0 ]
  L status_start m configure
  MOORING_PHASE=configure L status_end m ok 0 ""
  [ "$(jqf "$f" .state)" = ok ]
  [ "$(jqf "$f" .phases.configure.message)" = "" ]
  run L status_failed "$f"
  [ "$status" -eq 1 ]
}

@test "status_end of another phase does not take over the earlier phase's name" {
  L status_start m fetch
  MOORING_PHASE=fetch L status_end m ok 0 ""
  MOORING_PHASE=configure L status_end m failed 1 "boom"
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .phases.fetch.state)" = ok ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .phases.configure.state)" = failed ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .phase)" = configure ]
}

@test "status_clear drops one phase, then the file" {
  f="$MOORING_STATUS_DIR/m.json"
  MOORING_PHASE=fetch L status_end m failed 1 "x"
  MOORING_PHASE=configure L status_end m failed 1 "y"
  L status_clear m configure
  [ "$(jqf "$f" '.phases | keys | join(",")')" = fetch ]
  [ "$(jqf "$f" .message)" = x ]
  L status_clear m fetch
  [ ! -e "$f" ]
  L status_clear m fetch
  write_status old failed configure "legacy"
  L status_clear old background
  [ "$(jqf "$MOORING_STATUS_DIR/old.json" .phases.configure.message)" = legacy ]
  L status_clear old configure
  [ ! -e "$MOORING_STATUS_DIR/old.json" ]
}

@test "status_failed: failed phases and unreadable files" {
  write_status a ok configure
  write_status b failed background
  echo 'not json' >"$MOORING_STATUS_DIR/c.json"
  run L status_failed "$MOORING_STATUS_DIR/a.json"
  [ "$status" -eq 1 ]
  run L status_failed "$MOORING_STATUS_DIR/b.json"
  [ "$status" -eq 0 ]
  run L status_failed "$MOORING_STATUS_DIR/c.json"
  [ "$status" -eq 0 ]
  run L status_failed "$MOORING_STATUS_DIR/missing.json"
  [ "$status" -eq 1 ]
}

# state <content>: writes ~/.mooring/state-version.
state() {
  mkdir -p "$HOME/.mooring"
  printf '%s' "$1" >"$HOME/.mooring/state-version"
}

# check: state_check, then HAVE=<MOORING_STATE_HAVE> and MSG=<message>.
check() {
  bash -c 'set -euo pipefail; . "$MOORING_LIB"; rc=0; state_check || rc=$?
    printf "HAVE=%s\nMSG=%s\n" "$MOORING_STATE_HAVE" "$MOORING_STATE_MESSAGE"; exit "$rc"'
}

@test "state_check: supported versions" {
  run check
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.mooring" ]
  state ""
  run check
  [ "$status" -eq 0 ]
  state $'0\n'
  MOORING_STATE_VERSION=2 run check
  [ "$status" -eq 0 ]
  [[ "$output" == *"HAVE=0"* ]]
  state $' 1 \r\n'
  run check
  [ "$status" -eq 0 ]
  [[ "$output" == *"HAVE=1"* ]]
  [ "$(cat "$HOME/.mooring/state-version")" = $' 1 \r' ]
}

@test "state_check: unsupported and malformed versions" {
  for v in 2 garbage "1 2" -1 99999999999999999999; do
    state "$v"
    run check
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not supported by this image (state version 1)"* ]]
    [ "$(cat "$HOME/.mooring/state-version")" = "$v" ]
  done
  state 1
  MOORING_STATE_VERSION=x run check
  [ "$status" -eq 1 ]
  [[ "$output" == *"state version 'x' is not a number"* ]]
  rm "$HOME/.mooring/state-version"
  mkdir "$HOME/.mooring/state-version"
  run check
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot be read"* ]]
}

@test "state_write writes a missing or older version and never lowers one" {
  S 'state_check && state_write'
  [ "$(cat "$HOME/.mooring/state-version")" = 1 ]
  state 1
  MOORING_STATE_VERSION=3 S 'state_check && state_write'
  [ "$(cat "$HOME/.mooring/state-version")" = 3 ]
  # After a failed check (3 is newer than 2) a write changes nothing.
  MOORING_STATE_VERSION=2 S 'state_check || state_write'
  [ "$(cat "$HOME/.mooring/state-version")" = 3 ]
  MOORING_STATE_HAVE=3 MOORING_STATE_VERSION=2 L state_write
  [ "$(cat "$HOME/.mooring/state-version")" = 3 ]
  [ -z "$(find "$HOME/.mooring" -name '.state-version.*')" ]
}

@test "enabled_modules and module_enabled" {
  MOORING_MODULES="b a  c" run L enabled_modules
  [ "$output" = $'b\na\nc' ]
  MOORING_MODULES="claude-code rex" run L module_enabled rex
  [ "$status" -eq 0 ]
  MOORING_MODULES="claude-code rex" run L module_enabled claude
  [ "$status" -eq 1 ]
  MOORING_MODULES="" run L module_enabled rex
  [ "$status" -eq 1 ]
}

@test "harness_module is the first enabled harness" {
  fixture a integration
  fixture h1 harness
  fixture h2 harness
  MOORING_MODULES="a h2 h1" run L harness_module
  [ "$output" = h2 ]
  MOORING_MODULES="a" run L harness_module
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  MOORING_MODULES="unknown h1" run L harness_module
  [ "$output" = h1 ]
}

@test "module_field reads yaml paths" {
  fixture m harness
  run L module_field m kind
  [ "$output" = harness ]
  run L module_field m fetch.timeout
  [ "$output" = 12 ]
  run L module_field m 'fetch.bin[]'
  [ "$output" = $'a\nb' ]
  run L module_field m .fetch.bin[1]
  [ "$output" = b ]
  run L module_field m nothing.here
  [ -z "$output" ]
  run L module_field nosuch kind
  [ "$status" -ne 0 ]
}

@test "env_set writes lines that source back to the same value" {
  run L env_set PLAIN value
  run L env_set QUOTED "it's \"quoted\" \$HOME"
  run L env_set MULTI $'line1\nline2'
  run L env_set PLAIN second
  [ "$(bash -c '. "$1"; printf %s "$PLAIN"' _ "$MOORING_RUN_DIR/env")" = second ]
  [ "$(bash -c '. "$1"; printf %s "$QUOTED"' _ "$MOORING_RUN_DIR/env")" = "it's \"quoted\" \$HOME" ]
  [ "$(bash -c '. "$1"; printf %s "$MULTI"' _ "$MOORING_RUN_DIR/env")" = $'line1\nline2' ]
  [ "$(grep -c '^export PLAIN=' "$MOORING_RUN_DIR/env")" -eq 2 ]
}

@test "expand_home" {
  run L expand_home '~'
  [ "$output" = "$HOME" ]
  # shellcheck disable=SC2088 # the tilde is the input
  run L expand_home '~/a/b'
  [ "$output" = "$HOME/a/b" ]
  run L expand_home /abs/path
  [ "$output" = /abs/path ]
  run L expand_home rel/path
  [ "$output" = "$HOME/rel/path" ]
}

@test "repo_entries" {
  MOORING_REPOS=$'  acme/one \n\nacme/two@~/w/two\nacme/three@/srv/x\nacme/four@sub/dir' run L repo_entries
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$(printf 'acme/one\t%s' "$HOME/one")" ]
  [ "${lines[1]}" = "$(printf 'acme/two\t%s' "$HOME/w/two")" ]
  [ "${lines[2]}" = "$(printf 'acme/three\t/srv/x')" ]
  [ "${lines[3]}" = "$(printf 'acme/four\t%s' "$HOME/sub/dir")" ]
  [ "${#lines[@]}" -eq 4 ]
  MOORING_REPOS="" run L repo_entries
  [ -z "$output" ]
}

@test "repo_entries: a duplicate destination is left out and named by repo_conflicts" {
  MOORING_REPOS=$'a/app\nb/app\nc/x@~/q/../app/\nd/y@sub//y/.' run L repo_entries
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "$(printf 'a/app\t%s' "$HOME/app")" ]
  [ "${lines[1]}" = "$(printf 'd/y\t%s' "$HOME/sub/y")" ]
  MOORING_REPOS=$'a/app\nb/app\nc/x@~/q/../app/' run L repo_conflicts
  [ "${lines[0]}" = "$(printf 'b/app\t%s\ta/app' "$HOME/app")" ]
  [ "${lines[1]}" = "$(printf 'c/x\t%s\ta/app' "$HOME/app")" ]
}

@test "repo_slug_of_url" {
  for u in https://github.com/Ac/Me.git git@github.com:ac/me.git ssh://git@github.com/ac/me/ https://tok:x@github.com/ac/me; do
    run L repo_slug_of_url "$u"
    [ "$status" -eq 0 ]
    [ "$output" = ac/me ]
  done
  for u in https://example.org/ac/me.git https://notgithub.com/ac/me https://example.org/github.com/ac/me https://github.com/ac/me/other; do
    run L repo_slug_of_url "$u"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
  done
}

@test "run_step: success records ok and prefixes the output" {
  printf '#!/usr/bin/env bash\necho one\necho two >&2\n' >"$BATS_TEST_TMPDIR/s.sh"
  chmod +x "$BATS_TEST_TMPDIR/s.sh"
  run L run_step m configure 10 "$BATS_TEST_TMPDIR/s.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[configure] [m] one"* ]]
  [[ "$output" == *"[configure] [m] two"* ]]
  [ "$(status_of m)" = ok ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .exit)" = 0 ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .message)" = "" ]
}

@test "run_step: failure records the exit code and the last non-blank line, and returns it" {
  printf '#!/usr/bin/env bash\necho first\necho "the cause" >&2\necho\nexit 5\n' >"$BATS_TEST_TMPDIR/s.sh"
  chmod +x "$BATS_TEST_TMPDIR/s.sh"
  run L run_step m background 10 "$BATS_TEST_TMPDIR/s.sh"
  [ "$status" -eq 5 ]
  [ "$(status_of m)" = failed ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .exit)" = 5 ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .message)" = "the cause" ]
  [ "$(jqf "$MOORING_STATUS_DIR/m.json" .phase)" = background ]
}

@test "run_step: a timeout is a failure with a message" {
  printf '#!/usr/bin/env bash\necho started\nexec sleep 10\n' >"$BATS_TEST_TMPDIR/s.sh"
  chmod +x "$BATS_TEST_TMPDIR/s.sh"
  run L run_step m fetch 1 "$BATS_TEST_TMPDIR/s.sh"
  [ "$status" -ne 0 ]
  [ "$(status_of m)" = failed ]
  [[ "$(jqf "$MOORING_STATUS_DIR/m.json" .message)" == "timed out after 1s"* ]]
}

@test "run_step: a failing step does not abort a caller with set -e" {
  printf '#!/usr/bin/env bash\nexit 2\n' >"$BATS_TEST_TMPDIR/s.sh"
  run bash -c 'set -euo pipefail; . "$MOORING_LIB"; run_step m configure 5 "$1" || echo "continued $?"; echo after' _ "$BATS_TEST_TMPDIR/s.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"continued 2"* ]]
  [[ "$output" == *after ]]
}

@test "run_step: a script that is not executable runs under bash with its arguments and environment" {
  printf 'echo "args=$* phase=$MOORING_PHASE module=$MOORING_MODULE"\n' >"$BATS_TEST_TMPDIR/s.sh"
  run L run_step mod session 5 "$BATS_TEST_TMPDIR/s.sh" x "y z"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[session] [mod] args=x y z phase=session module=mod"* ]]
}

@test "export_mcp_secrets exports the files of the mcp token directory" {
  d="$MOORING_TOKEN_DIR/mcp"
  mkdir -p "$d"
  printf 'Bearer abc def\n' >"$d/DOCS_AUTH"
  printf 'x' >"$d/ok_1"
  printf 'bad' >"$d/1BAD"
  printf 'bad' >"$d/..data"
  run bash -c 'set -euo pipefail; . "$MOORING_LIB"; export_mcp_secrets; printf "%s|%s|%s|%s" "$DOCS_AUTH" "$ok_1" "$(env | grep -c "^1BAD=")" "$(env | grep -c "^\.\.")"'
  [ "$output" = "Bearer abc def|x|0|0" ]
}

@test "export_mcp_secrets without the directory does nothing" {
  run L export_mcp_secrets
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
