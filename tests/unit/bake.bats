#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold text searched for in the Dockerfile
# mooring-bake, the script the Dockerfile's `fetch` stage writes from a
# heredoc, run outside Docker with a mooring-fetch stub that creates a
# fetched version with a `current` link per module.
#
#   no module                                    <dest> only, mooring-fetch not called
#   modules                                      <dest>/mooring/baked/<name>/ holds the files of `current`, no .archive, read-only
#   a module that mooring-fetch did not fetch    exit 1
#   mooring-fetch fails                          exit 1
#   CLAUDE_CODE_VERSION                          passed as MOORING_CLAUDE_CODE_VERSION
#   Dockerfile                                   bake and bake-test both run mooring-bake into their own /out; final takes only
#                                                bake, test only bake-test; verify and bake-test require CLAUDE_CODE_VERSION

load helpers

setup() {
  setup_env
  bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  bake="$bin/mooring-bake"
  awk "/<<'BAKE'/ { f = 1; next } /^BAKE\$/ { f = 0 } f" "$REPO_ROOT/Dockerfile" >"$bake"
  chmod +x "$bake"
  [ "$(head -n 1 "$bake")" = '#!/bin/bash' ]
  cat >"$bin/mooring-fetch" <<'STUB'
#!/bin/bash
set -euo pipefail
echo "mooring-fetch modules=[$MOORING_MODULES] cc=[${MOORING_CLAUDE_CODE_VERSION:-}]" >>"$STUB_LOG"
[ -z "${FAIL_FETCH:-}" ] || exit 3
for m in $MOORING_MODULES; do
  [ "$m" != unfetched ] || continue
  d="$HOME/.local/share/mooring/fetch/$m"
  mkdir -p "$d/1.0.0"
  echo "$m" >"$d/1.0.0/$m"
  : >"$d/1.0.0/.complete"
  : >"$d/1.0.0/.archive"
  ln -sfn 1.0.0 "$d/current"
done
STUB
  chmod +x "$bin/mooring-fetch"
  export PATH="$bin:$PATH" MOORING_BAKE_HOME="$BATS_TEST_TMPDIR/scratch"
  out="$BATS_TEST_TMPDIR/out"
}

teardown() {
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

@test "no module creates the destination only and fetches nothing" {
  run "$bake" "$out"
  [ "$status" -eq 0 ]
  [ -d "$out" ]
  [ ! -e "$out/mooring" ]
  [ ! -s "$STUB_LOG" ]
}

@test "each module's current version is copied, without the archive, read-only" {
  run "$bake" "$out" claude-code rex
  [ "$status" -eq 0 ]
  logged 'mooring-fetch modules=[claude-code rex] cc=[]'
  [ "$(cat "$out/mooring/baked/rex/rex")" = rex ]
  [ -f "$out/mooring/baked/claude-code/.complete" ]
  [ ! -e "$out/mooring/baked/rex/.archive" ]
  [ ! -L "$out/mooring/baked/rex" ]
  [ ! -w "$out/mooring/baked/rex/rex" ]
}

@test "CLAUDE_CODE_VERSION becomes MOORING_CLAUDE_CODE_VERSION" {
  CLAUDE_CODE_VERSION=2.1.0 run "$bake" "$out" claude-code
  [ "$status" -eq 0 ]
  logged 'mooring-fetch modules=[claude-code] cc=[2.1.0]'
}

@test "a module without fetched files fails" {
  run "$bake" "$out" rex unfetched
  [ "$status" -eq 1 ]
  [[ "$output" == *"no fetched files for unfetched"* ]]
}

@test "a failing mooring-fetch fails" {
  FAIL_FETCH=1 run "$bake" "$out" rex
  [ "$status" -ne 0 ]
  [ ! -e "$out/mooring" ]
}

@test "Dockerfile: one bake implementation, separate public and test payloads" {
  local df="$REPO_ROOT/Dockerfile"
  # Both bake stages call the shared script; neither repeats its loop.
  [ "$(grep -c 'mooring-bake /out' "$df")" -eq 2 ]
  [ "$(grep -c 'fetch/\$m/current' "$df")" -eq 1 ]
  # The public image takes only bake, the test image only bake-test.
  awk '/^FROM image AS final/ { f = 1 } f && /^COPY --from=/ { print $2 }' "$df" | grep -qx -- '--from=bake'
  [ "$(awk '/^FROM image AS final/ { f = 1 } f && /^COPY --from=/' "$df" | wc -l)" -eq 1 ]
  awk '/^FROM image AS test/ { f = 1 } /^FROM image AS final/ { f = 0 } f && /^COPY --from=/ { print $2 }' "$df" | grep -qx -- '--from=bake-test'
  # The CI-only stages refuse to fetch an unpinned Claude Code.
  [ "$(grep -c '\[ -n "\$CLAUDE_CODE_VERSION" \] ||' "$df")" -eq 2 ]
}
