#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# modules/claude-code: configure.sh, session.sh (claude stub) and
# statusline.sh. install.sh needs gpg and the network; fetch.bats covers what
# it prepares.
#
# configure.sh:
#   fetched binary                               ~/.local/bin/claude links to current/claude; none: logged, rest still done
#   trust                                        ~/.claude.json: hasTrustDialogAccepted for $HOME and every MOORING_REPOS directory; other keys kept; repeatable
#   broken ~/.claude.json                        exit 1, file unchanged, no .tmp left
#   CLAUDE.md from $MOORING_ETC_DIR/claude-code  installed; unchanged file not rewritten; no source: an existing file stays
#   plugins                                      links for enabled modules of kind plugin for claude-code that have .claude-plugin/plugin.json;
#                                                stale links removed; CLAUDE_CODE_PLUGIN_DIRS in the env file
#   mcp off, record of an earlier start          the chart's MCP servers removed, own definitions back, record removed;
#                                                mcp on or no record: ~/.claude.json's servers untouched
# session.sh:
#   first start                                  claude --remote-control mooring-<session> --name mooring-<session> --continue
#   --continue fails (no conversation yet)       the same command without --continue
#   mcp secretEnv files                          exported to claude only, not written to the env file
#   mcp secret rotated while claude runs         the restarted claude gets the new value
#   hold file ~/.mooring-hold                    claude not started, message
#   openappa enabled                             ~/.local/bin/clappa runs instead of claude; missing clappa: message, claude not started
#   openappa rejected the policy (marker)        message with the reason, neither clappa nor claude started
# statusline.sh:
#   all data                                     `Model: Opus 5.5 | Context: 36% | Session: 17% (resets 00:00) | Week: 9% (resets Thu 00:00) | Cost: $3.22`
#   missing parts                                left out; model `?`; cost always shown with two decimals

load helpers

setup() {
  setup_env
  mod="$REPO_ROOT/modules/claude-code"
  export TZ=UTC
}

@test "configure: links the fetched binary" {
  local cur="$HOME/.local/share/mooring/fetch/claude-code/current"
  mkdir -p "$cur"
  printf '#!/bin/sh\n' >"$cur/claude"
  chmod +x "$cur/claude"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.local/bin/claude")" = "$cur/claude" ]
}

@test "configure: without a fetched binary the rest still applies" {
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"binary not fetched"* ]]
  [ ! -e "$HOME/.local/bin/claude" ]
  [ "$(jq -r '.projects[env.HOME].hasTrustDialogAccepted' "$HOME/.claude.json")" = true ]
}

@test "configure: HOME and the repository directories are trusted, other keys stay" {
  echo '{"theme":"dark","projects":{"/x":{"allowedTools":["a"]}}}' >"$HOME/.claude.json"
  export MOORING_REPOS=$'acme/app\nacme/two@~/w/two'
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$HOME/.claude.json" .theme)" = dark ]
  [ "$(jqf "$HOME/.claude.json" '.projects["/x"].allowedTools[0]')" = a ]
  [ "$(jq -r --arg d "$HOME/app" '.projects[$d].hasTrustDialogAccepted' "$HOME/.claude.json")" = true ]
  [ "$(jq -r --arg d "$HOME/w/two" '.projects[$d].hasTrustDialogAccepted' "$HOME/.claude.json")" = true ]
  [ "$(jqf "$HOME/.claude.json" '.projects | length')" -eq 4 ]
  cp "$HOME/.claude.json" "$BATS_TEST_TMPDIR/before"
  run "$mod/configure.sh"
  cmp "$HOME/.claude.json" "$BATS_TEST_TMPDIR/before"
}

@test "configure: a ~/.claude.json that is not JSON is left alone and the step fails" {
  echo '{broken' >"$HOME/.claude.json"
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not mark the session's folders trusted"* ]]
  [ "$(cat "$HOME/.claude.json")" = '{broken' ]
  [ ! -e "$HOME/.claude.json.tmp" ]
}

@test "configure: CLAUDE.md comes from the chart and is left alone without one" {
  mkdir -p "$HOME/.claude"
  echo mine >"$HOME/.claude/CLAUDE.md"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.claude/CLAUDE.md")" = mine ]
  mkdir -p "$MOORING_ETC_DIR/claude-code"
  echo "from the chart" >"$MOORING_ETC_DIR/claude-code/CLAUDE.md"
  run "$mod/configure.sh"
  [ "$(cat "$HOME/.claude/CLAUDE.md")" = "from the chart" ]
  [[ "$output" == *"wrote ~/.claude/CLAUDE.md"* ]]
  run "$mod/configure.sh"
  [[ "$output" != *"wrote ~/.claude/CLAUDE.md"* ]]
}

@test "configure: enabled plugins for claude-code are linked, stale links go" {
  enable claude-code egm openappa rex
  mkdir -p "$MOORING_PLUGINS_DIR/egm/.claude-plugin" "$MOORING_PLUGINS_DIR/openappa" "$MOORING_PLUGINS_DIR/rex/.claude-plugin"
  echo '{}' >"$MOORING_PLUGINS_DIR/egm/.claude-plugin/plugin.json"
  echo '{}' >"$MOORING_PLUGINS_DIR/rex/.claude-plugin/plugin.json"
  mkdir -p "$MOORING_PLUGIN_LINK_DIR"
  ln -s /nonexistent "$MOORING_PLUGIN_LINK_DIR/stale"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(readlink "$MOORING_PLUGIN_LINK_DIR/egm")" = "$MOORING_PLUGINS_DIR/egm" ]
  [ ! -e "$MOORING_PLUGIN_LINK_DIR/openappa" ]
  [ ! -e "$MOORING_PLUGIN_LINK_DIR/rex" ]
  [ ! -L "$MOORING_PLUGIN_LINK_DIR/stale" ]
  [[ "$output" == *"plugins: egm"* ]]
  [ "$(bash -c '. "$1"; printf %s "$CLAUDE_CODE_PLUGIN_DIRS"' _ "$MOORING_RUN_DIR/env")" = "$MOORING_PLUGIN_LINK_DIR" ]
}

@test "configure: no plugin enabled links nothing" {
  enable claude-code
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"plugins: none"* ]]
  [ -z "$(ls -A "$MOORING_PLUGIN_LINK_DIR")" ]
}

@test "configure: with mcp off the MCP servers it registered are released" {
  echo '{"mcpServers": {"docs": {"url": "old"}, "mine": {"command": "x"}}}' >"$HOME/.claude.json"
  mkdir -p "$MOORING_ETC_DIR/mcp"
  echo '{"mcpServers": {"docs": {"url": "new"}, "git": {"command": "g"}}}' >"$MOORING_ETC_DIR/mcp/servers.json"
  enable claude-code mcp
  run "$REPO_ROOT/modules/mcp/configure.sh"
  [ "$status" -eq 0 ]
  run "$mod/configure.sh"
  [ "$(jqf "$HOME/.claude.json" '.mcpServers | keys | join(",")')" = docs,git,mine ]
  enable claude-code
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jq -c .mcpServers "$HOME/.claude.json")" = '{"mine":{"command":"x"},"docs":{"url":"old"}}' ]
  [ ! -e "$HOME/.claude/mooring-mcp-servers.json" ]
  cp "$HOME/.claude.json" "$BATS_TEST_TMPDIR/before"
  run "$mod/configure.sh"
  cmp "$HOME/.claude.json" "$BATS_TEST_TMPDIR/before"
}

@test "configure: switching to OpenCode and back with mcp off releases the servers" {
  mkdir -p "$MOORING_ETC_DIR/mcp" "$MOORING_RUN_DIR"
  echo '{"mcpServers": {"docs": {"url": "new"}}}' >"$MOORING_ETC_DIR/mcp/servers.json"
  echo '{"mcpServers": {"mine": {"command": "x"}}}' >"$HOME/.claude.json"
  enable claude-code mcp
  "$REPO_ROOT/modules/mcp/configure.sh"
  # OpenCode on the same volume: ~/.claude.json and the record stay.
  enable opencode mcp
  "$REPO_ROOT/modules/opencode/configure.sh"
  "$REPO_ROOT/modules/mcp/configure.sh"
  jq -e '.mcp.servers.docs.url == "new"' "$MOORING_RUN_DIR/opencode.json"
  [ "$(jqf "$HOME/.claude.json" '.mcpServers | keys | join(",")')" = docs,mine ]
  # Back to Claude Code without the mcp module.
  enable claude-code
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jq -c .mcpServers "$HOME/.claude.json")" = '{"mine":{"command":"x"}}' ]
}

@test "session: starts Claude Code with Remote Control and --continue" {
  export STUB_CLAUDE_TOUCH="$HOME/.mooring-hold"
  MOORING_SESSION=demo run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged 'claude --remote-control mooring-demo --name mooring-demo --continue'
  [ "$(call_count claude)" -eq 1 ]
  [[ "$output" == *"not restarting Claude"* ]]
}

@test "session: without a conversation to continue it starts a new one" {
  export STUB_CLAUDE_TOUCH="$HOME/.mooring-hold" STUB_CLAUDE_CONTINUE_EXIT=1
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged 'claude --remote-control mooring-agent --name mooring-agent --continue'
  logged 'claude --remote-control mooring-agent --name mooring-agent'
}

@test "session: modules.mcp.secretEnv files are exported to Claude Code only" {
  mkdir -p "$MOORING_TOKEN_DIR/mcp"
  printf 'Bearer s3cret\n' >"$MOORING_TOKEN_DIR/mcp/DOCS_AUTH"
  export STUB_CLAUDE_TOUCH="$HOME/.mooring-hold" STUB_ENV_VARS=DOCS_AUTH
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged 'env DOCS_AUTH=Bearer s3cret'
  [ ! -e "$MOORING_ENV_FILE" ] || ! grep -q s3cret "$MOORING_ENV_FILE"
}

@test "session: a rotated MCP secret reaches the next Claude start, not the env file" {
  mkdir -p "$MOORING_TOKEN_DIR/mcp" "$BATS_TEST_TMPDIR/bin"
  printf 'Bearer old\n' >"$MOORING_TOKEN_DIR/mcp/DOCS_AUTH"
  # The first claude sees the old value and the Secret is rotated while it
  # runs; the second sees the new one and sets the hold file. The restart
  # pause (10 s after a quick exit) is skipped.
  cat >"$BATS_TEST_TMPDIR/bin/claude" <<'SH'
#!/bin/bash
echo "DOCS_AUTH=$DOCS_AUTH" >>"$HOME/seen"
if [ "$(wc -l <"$HOME/seen")" -eq 1 ]; then
  printf 'Bearer new\n' >"$MOORING_TOKEN_DIR/mcp/DOCS_AUTH"
else
  touch "$HOME/.mooring-hold"
fi
SH
  printf '#!/bin/sh\n[ "$1" = 10 ] || exec %s "$@"\n' "$(command -v sleep)" >"$BATS_TEST_TMPDIR/bin/sleep"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  MOORING_SYSTEM_PATH="$BATS_TEST_TMPDIR/bin:$MOORING_SYSTEM_PATH" run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/seen")" = $'DOCS_AUTH=Bearer old\nDOCS_AUTH=Bearer new' ]
  [ ! -e "$MOORING_ENV_FILE" ] || ! grep -q Bearer "$MOORING_ENV_FILE"
}

@test "session: the hold file keeps Claude from starting" {
  touch "$HOME/.mooring-hold"
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  [ "$(call_count claude)" -eq 0 ]
  [[ "$output" == *"$HOME/.mooring-hold exists; not restarting Claude"* ]]
}

@test "session: with openappa clappa runs instead of claude" {
  enable claude-code openappa
  mkdir -p "$HOME/.local/bin"
  printf '#!/usr/bin/env bash\necho "clappa $*" >>"%s"\ntouch "$HOME/.mooring-hold"\n' "$STUB_LOG" >"$HOME/.local/bin/clappa"
  chmod +x "$HOME/.local/bin/clappa"
  run "$mod/session.sh" </dev/null
  [ "$status" -eq 0 ]
  logged_re '^clappa --remote-control mooring-agent --name mooring-agent --continue$'
  [ "$(call_count claude)" -eq 0 ]
}

@test "session: with openappa and no clappa Claude does not start unprotected" {
  enable claude-code openappa
  # The restart pause becomes the end of the loop: this sleep sets the hold file.
  mkdir -p "$BATS_TEST_TMPDIR/fakebin"
  printf '#!/bin/sh\ntouch "$HOME/.mooring-hold"\n' >"$BATS_TEST_TMPDIR/fakebin/sleep"
  chmod +x "$BATS_TEST_TMPDIR/fakebin/sleep"
  MOORING_SYSTEM_PATH="$BATS_TEST_TMPDIR/fakebin:$MOORING_SYSTEM_PATH" run "$mod/session.sh" </dev/null
  [[ "$output" == *"OpenAPPA is on but $HOME/.local/bin/clappa is missing"* ]]
  [ "$(call_count claude)" -eq 0 ]
}

@test "session: a rejected OpenAPPA policy keeps Claude from starting" {
  enable claude-code openappa
  mkdir -p "$HOME/.local/bin" "$MOORING_RUN_DIR" "$BATS_TEST_TMPDIR/fakebin"
  printf '#!/usr/bin/env bash\necho "clappa $*" >>"%s"\n' "$STUB_LOG" >"$HOME/.local/bin/clappa"
  chmod +x "$HOME/.local/bin/clappa"
  echo "modules.openappa.policy does not load" >"$MOORING_RUN_DIR/openappa.rejected"
  printf '#!/bin/sh\ntouch "$HOME/.mooring-hold"\n' >"$BATS_TEST_TMPDIR/fakebin/sleep"
  chmod +x "$BATS_TEST_TMPDIR/fakebin/sleep"
  MOORING_SYSTEM_PATH="$BATS_TEST_TMPDIR/fakebin:$MOORING_SYSTEM_PATH" run "$mod/session.sh" </dev/null
  [[ "$output" == *"OpenAPPA rejected the policy: modules.openappa.policy does not load"* ]]
  [[ "$output" == *"Fix modules.openappa.policy and restart the pod"* ]]
  not_logged_re '^clappa '
  [ "$(call_count claude)" -eq 0 ]
}

@test "statusline: all parts" {
  run "$mod/statusline.sh" <<'JSON'
{"model": {"display_name": "Opus 5.5"}, "context_window": {"used_percentage": 35.6},
 "rate_limits": {"five_hour": {"used_percentage": 17.2, "resets_at": 1767225600},
                 "seven_day": {"used_percentage": 9, "resets_at": 1767225600}},
 "cost": {"total_cost_usd": 3.216}}
JSON
  [ "$status" -eq 0 ]
  [ "$output" = 'Model: Opus 5.5 | Context: 36% | Session: 17% (resets 00:00) | Week: 9% (resets Thu 00:00) | Cost: $3.22' ]
}

@test "statusline: parts without data are left out" {
  run "$mod/statusline.sh" <<<'{"model": {"display_name": "Sonnet"}, "context_window": {"used_percentage": 4}}'
  [ "$output" = 'Model: Sonnet | Context: 4% | Cost: $0.00' ]
  run "$mod/statusline.sh" <<<'{}'
  [ "$output" = 'Model: ? | Cost: $0.00' ]
}

@test "statusline: the cost has two decimals" {
  local c
  for c in '3:$3.00' '0.5:$0.50' '12.1:$12.10' '0.004:$0.00' '7.999:$8.00'; do
    run "$mod/statusline.sh" <<<"{\"cost\": {\"total_cost_usd\": ${c%%:*}}}"
    [ "$output" = "Model: ? | Cost: ${c#*:}" ] || {
      echo "cost ${c%%:*}: $output" >&2
      return 1
    }
  done
}
