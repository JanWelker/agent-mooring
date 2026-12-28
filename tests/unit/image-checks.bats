#!/usr/bin/env bats
# tests/image/checks.sh, the container-free assertions of tests/image/run.sh,
# proved with fixtures that must fail. A check that cannot fail would let a
# claude, OpenCode, Rex or baked file, or a credential in the runtime env
# file, through unnoticed.
#
#   clean listing                                no hits in any class
#   one product's file                           a hit in that class only
#   the sandbox runtime's namespace              exempt; other @anthropic-ai paths are not
#   modules/opencode and its files               no hit (a module is not the binary)
#   empty or missing listing                     status 2, not a clean result
#   env file with a token variable or a secret   named, value never printed
#   clean, empty or missing env file             nothing / status 2 / status 2

load helpers

setup() {
  setup_env
  # shellcheck source=tests/image/checks.sh
  . "$REPO_ROOT/tests/image/checks.sh"
  list="$BATS_TEST_TMPDIR/files.txt"
  printf '%s\n' usr/bin/bash usr/local/bin/mooring-fetch opt/mooring/modules/opencode/ \
    opt/mooring/modules/opencode/session.sh opt/mooring/modules/mcp/opencode.jq \
    opt/mooring/modules/claude-code/module.yaml \
    opt/mooring/plugins/openappa/sandbox/node_modules/@anthropic-ai/sandbox-runtime/package.json >"$list"
}

# hits_of <class>: the hits of the fixture listing.
hits_of() {
  proprietary_hits "$1" "$list"
}

@test "a clean listing has no hit in any class" {
  local c
  for c in "${PROPRIETARY_CLASSES[@]}"; do
    run hits_of "$c"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

@test "each product fails in its own class only" {
  local c class file
  while IFS='|' read -r class file; do
    echo "$file" >>"$list"
    for c in "${PROPRIETARY_CLASSES[@]}"; do
      run hits_of "$c"
      [ "$status" -eq 0 ]
      if [ "$c" = "$class" ]; then
        [ "$output" = "$file" ] || {
          echo "$class: expected $file, got '$output'"
          return 1
        }
      else
        [ -z "$output" ] || {
          echo "$c reported $file of $class"
          return 1
        }
      fi
    done
    sed -i '$d' "$list"
  done <<'FIXTURES'
claude|usr/local/bin/claude
claude|home/agent/.claude/local/claude
rex|usr/local/bin/rex
rex|opt/rex-linux-x64
rex|etc/rex.env
sdk|usr/lib/node_modules/@anthropic-ai/claude-agent-sdk/index.js
sdk|usr/lib/python3/site-packages/claude_agent_sdk/__init__.py
sdk|opt/claude-code-acp/index.js
opencode|usr/local/bin/opencode
opencode|opt/opencode-linux-x64/bin/tool
opencode|usr/lib/node_modules/opencode-ai/package.json
opencode|usr/lib/node_modules/@opencode-ai/plugin/index.js
baked|opt/mooring/baked/x/notes.txt
FIXTURES
}

@test "only the sandbox runtime namespace is exempt" {
  echo opt/mooring/plugins/openappa/sandbox/node_modules/@anthropic-ai/claude-agent-sdk/index.js >>"$list"
  echo opt/mooring/plugins/openappa/sandbox/node_modules/@anthropic-ai/sandbox-runtime/node_modules/@anthropic-ai/other/x.js >>"$list"
  run hits_of sdk
  [ "$status" -eq 0 ]
  [ "$(wc -l <<<"$output")" -eq 2 ]
  [[ "$output" != *"sandbox-runtime/package.json"* ]]
}

@test "an unreadable, empty or unknown listing is no verified absence" {
  run proprietary_hits claude "$BATS_TEST_TMPDIR/missing"
  [ "$status" -eq 2 ]
  : >"$BATS_TEST_TMPDIR/empty"
  run proprietary_hits opencode "$BATS_TEST_TMPDIR/empty"
  [ "$status" -eq 2 ]
  run proprietary_hits other "$list"
  [ "$status" -eq 2 ]
}

env_file() {
  printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/env"
}

@test "a runtime env file without credentials is clean" {
  env_file "export PATH='/usr/bin'" "export MOORING_SESSION='s'" "export CLAUDE_CODE_PLUGIN_DIRS='/x'"
  run env_credential_hits "$BATS_TEST_TMPDIR/env" tok-a tok-b
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a token variable or a secret value in the env file is reported without its value" {
  env_file "export PATH='/usr/bin'" "export GH_TOKEN='tok-a'" "export DOCS_AUTH='x'" \
    "export MOORING_NOTE='see tok-b here'" "export OPENCODE_SERVER_PASSWORD='p'"
  run env_credential_hits "$BATS_TEST_TMPDIR/env" tok-a tok-b
  [ "$status" -eq 0 ]
  [[ "$output" == *GH_TOKEN* ]]
  [[ "$output" == *DOCS_AUTH* ]]
  [[ "$output" == *"MOORING_NOTE (holds a secret value)"* ]]
  [[ "$output" == *OPENCODE_SERVER_PASSWORD* ]]
  [[ "$output" != *tok-a* && "$output" != *tok-b* ]]
}

@test "a missing or empty env file is no verified isolation" {
  run env_credential_hits "$BATS_TEST_TMPDIR/none" tok
  [ "$status" -eq 2 ]
  : >"$BATS_TEST_TMPDIR/env"
  run env_credential_hits "$BATS_TEST_TMPDIR/env" tok
  [ "$status" -eq 2 ]
}
