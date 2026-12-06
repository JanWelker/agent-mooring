#!/usr/bin/env bats
# modules/mcp/configure.sh: merges $MOORING_ETC_DIR/mcp/servers.json into
# ~/.claude.json and keeps the names it set in ~/.claude/mooring-mcp-servers.json.
#
#   no servers.json                              exit 0, "nothing to merge", ~/.claude.json not created
#   servers into an empty or missing ~/.claude.json   mcpServers = the chart's; managed list = their names
#   servers added by hand                        stay
#   a server dropped from the chart              removed on the next run; hand-made ones stay
#   a changed definition                         the chart's wins
#   other keys of ~/.claude.json                 kept
#   servers.json is not JSON                     exit 1, ~/.claude.json and the managed list unchanged
#   empty mcpServers                             exit 0, "none"

load helpers

setup() {
  setup_env
  mod="$REPO_ROOT/modules/mcp"
  mkdir -p "$MOORING_ETC_DIR/mcp"
  servers="$MOORING_ETC_DIR/mcp/servers.json"
  managed="$HOME/.claude/mooring-mcp-servers.json"
}

@test "without servers.json nothing happens" {
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing to merge"* ]]
  [ ! -e "$HOME/.claude.json" ]
}

@test "the chart's servers are merged into an empty state" {
  echo '{"mcpServers": {"docs": {"type": "http", "url": "https://docs.example"}, "git": {"command": "git-mcp"}}}' >"$servers"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$HOME/.claude.json" '.mcpServers.docs.url')" = https://docs.example ]
  [ "$(jqf "$HOME/.claude.json" '.mcpServers.git.command')" = git-mcp ]
  [ "$(jq -c . "$managed")" = '["docs","git"]' ]
  [[ "$output" == *"MCP servers: docs, git"* ]]
}

@test "hand-made servers and other keys stay, a changed definition is replaced" {
  echo '{"theme": "dark", "mcpServers": {"mine": {"command": "x"}, "docs": {"url": "old"}}}' >"$HOME/.claude.json"
  echo '{"mcpServers": {"docs": {"url": "new"}}}' >"$servers"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$HOME/.claude.json" .theme)" = dark ]
  [ "$(jqf "$HOME/.claude.json" '.mcpServers.mine.command')" = x ]
  [ "$(jqf "$HOME/.claude.json" '.mcpServers.docs.url')" = new ]
}

@test "a server dropped from the chart is removed, hand-made ones stay" {
  echo '{"mcpServers": {"docs": {"url": "d"}, "git": {"command": "g"}}}' >"$servers"
  run "$mod/configure.sh"
  jq '.mcpServers.mine = {"command": "m"}' "$HOME/.claude.json" >"$BATS_TEST_TMPDIR/c.json"
  mv "$BATS_TEST_TMPDIR/c.json" "$HOME/.claude.json"
  echo '{"mcpServers": {"docs": {"url": "d"}}}' >"$servers"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(jqf "$HOME/.claude.json" '.mcpServers | keys | join(",")')" = docs,mine ]
  [ "$(jq -c . "$managed")" = '["docs"]' ]
}

@test "an empty server list removes the chart's servers" {
  echo '{"mcpServers": {"docs": {"url": "d"}}}' >"$servers"
  run "$mod/configure.sh"
  echo '{"mcpServers": {}}' >"$servers"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"MCP servers: none"* ]]
  [ "$(jqf "$HOME/.claude.json" '.mcpServers | length')" -eq 0 ]
}

@test "a servers.json that is not JSON changes nothing" {
  echo '{"mcpServers": {"docs": {"url": "d"}}}' >"$servers"
  run "$mod/configure.sh"
  cp "$HOME/.claude.json" "$BATS_TEST_TMPDIR/state"
  cp "$managed" "$BATS_TEST_TMPDIR/managed"
  echo '{nope' >"$servers"
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"~/.claude.json left unchanged"* ]]
  cmp "$HOME/.claude.json" "$BATS_TEST_TMPDIR/state"
  cmp "$managed" "$BATS_TEST_TMPDIR/managed"
  [ ! -e "$HOME/.claude.json.tmp" ]
}
