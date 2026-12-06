#!/usr/bin/env bash
# Manual check for the 1.0 design, not run in CI.
#
# (a) Do two plugins behind one CLAUDE_CODE_PLUGIN_DIRS parent directory load
#     in a real Claude Code session, with their skills and agents, and does a
#     skill run?
# (b) What does `appa plugin install claude-code` write, and can the same
#     result be restored without network from a bundle made beforehand?
#
# Usage: scripts/spikes/inline-plugins.sh
#
# Needs: claude, appa, git, jq. Part (a) makes one model call. With
# ANTHROPIC_API_KEY set it uses a throwaway Claude Code config directory;
# without it, it uses the login of the current user, whose own plugins are
# then loaded too (the check looks only at the two inline plugins).
#
# Environment:
#   EGM_DIR   Existing checkout of the EGM plugin; cloned when unset.
#   EGM_REPO  Repository to clone (default google/elephant-goldfish-model).
#   KEEP=1    Keep the work directory.
# shellcheck disable=SC2016 # jq programs are single-quoted on purpose
set -euo pipefail

EGM_REPO="${EGM_REPO:-https://github.com/google/elephant-goldfish-model.git}"
TOKEN="MOORING-SPIKE-7f3a91"

work="$(mktemp -d)"
cleanup() {
  if [[ "${KEEP:-}" == 1 ]]; then
    echo "work directory kept: $work"
  else
    rm -rf "$work"
  fi
}
trap cleanup EXIT

failures=0
pass() { echo "PASS  $*"; }
fail() {
  echo "FAIL  $*"
  failures=$((failures + 1))
}
check() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi
}

for tool in claude appa git jq; do
  command -v "$tool" >/dev/null || {
    echo "missing: $tool" >&2
    exit 2
  }
done

echo "claude: $(claude --version)"
echo "appa:   $(appa --version)"
echo

# --- (a) inline plugins ------------------------------------------------------

plugins="$work/plugins"
mkdir -p "$plugins"
if [[ -n "${EGM_DIR:-}" ]]; then
  cp -R "$EGM_DIR" "$plugins/egm"
else
  git clone --quiet --depth 1 "$EGM_REPO" "$plugins/egm"
fi

spike="$plugins/mooring-spike"
mkdir -p "$spike/.claude-plugin" "$spike/skills/token" "$spike/agents"
cat >"$spike/.claude-plugin/plugin.json" <<'EOF'
{
  "name": "mooring-spike",
  "version": "0.0.1",
  "description": "Test plugin of the agent-mooring inline plugin check"
}
EOF
cat >"$spike/skills/token/SKILL.md" <<EOF
---
name: token
description: Print the mooring spike token. Use when asked for the mooring spike token.
---
Reply with exactly this line and nothing else: $TOKEN
EOF
cat >"$spike/agents/spike-agent.md" <<'EOF'
---
name: spike-agent
description: Test agent of the agent-mooring inline plugin check.
---
You are a test agent. Reply with the word ok.
EOF

export CLAUDE_CODE_PLUGIN_DIRS="$plugins"
if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
  export CLAUDE_CONFIG_DIR="$work/claude-config"
  mkdir -p "$CLAUDE_CONFIG_DIR"
fi

# A new directory, so workspace trust has never been granted for it.
session_dir="$work/untrusted-project"
mkdir -p "$session_dir"
cd "$session_dir"

echo "(a) two plugins behind CLAUDE_CODE_PLUGIN_DIRS=$plugins"
claude plugin list --json >"$work/plugin-list.json"
check "plugin list has egm@inline" \
  jq -e 'any(.[]; .id == "egm@inline" and .enabled)' "$work/plugin-list.json"
check "plugin list has mooring-spike@inline" \
  jq -e 'any(.[]; .id == "mooring-spike@inline" and .enabled)' "$work/plugin-list.json"

claude -p '/mooring-spike:token' --output-format stream-json --verbose \
  --max-turns 3 </dev/null >"$work/session.jsonl" 2>"$work/session.err" ||
  fail "claude -p exited non-zero (see $work/session.err; rerun with KEEP=1)"

init="$work/init.json"
jq -c 'select(.type == "system" and .subtype == "init")' "$work/session.jsonl" |
  head -n 1 >"$init"
check "session loads egm from the inline directory" \
  jq -e --arg p "$plugins/egm" 'any(.plugins[]; .source == "egm@inline" and .path == $p)' "$init"
check "session loads mooring-spike from the inline directory" \
  jq -e 'any(.plugins[]; .source == "mooring-spike@inline")' "$init"
check "session lists an EGM skill (egm:egm-review)" \
  jq -e 'any(.skills[]; . == "egm:egm-review")' "$init"
check "session lists an EGM agent (egm:egm-synthesizer)" \
  jq -e 'any(.agents[]; . == "egm:egm-synthesizer")' "$init"
check "session lists the test skill and agent" \
  jq -e 'any(.skills[]; . == "mooring-spike:token") and any(.agents[]; . == "mooring-spike:spike-agent")' "$init"
check "the test skill runs in the untrusted directory" \
  jq -e --arg t "$TOKEN" 'select(.type == "result") | .result | contains($t)' "$work/session.jsonl"
echo

# --- (b) OpenAPPA ------------------------------------------------------------

unset CLAUDE_CODE_PLUGIN_DIRS CLAUDE_CONFIG_DIR
echo "(b) appa plugin install claude-code"
home1="$work/home-online"
home2="$work/home-offline"
mkdir -p "$home1" "$home2"

HOME="$home1" appa plugin install claude-code --no-agent-yell --json \
  >"$work/appa-install.json" 2>"$work/appa-install.err" ||
  fail "online install failed (see $work/appa-install.err)"

echo "files written below HOME (store contents collapsed):"
(cd "$home1" && find . \( -type f -o -type l \) | sed 's|^\./||' |
  sed -E 's|^(\.config/appa/\.appa)/.*|\1/... (store)|; s|^(\.config/appa/batteries)/.*|\1/...|; s|^(\.local/share/appa/sandbox-runtime)/.*|\1/...|' |
  sort -u | sed 's/^/  /')

plugin_json="$(find "$home1" -name plugin.json -path '*.claude-plugin*')"
if [[ -n "$plugin_json" ]]; then
  pass "the install contains a Claude Code plugin directory"
else
  echo "NOTE  the install contains no Claude Code plugin directory (.claude-plugin/plugin.json)"
fi
check "hooks are written to ~/.claude/settings.json" \
  jq -e '.hooks.PreToolUse | length > 0' "$home1/.claude/settings.json"
check "the MCP server is written to ~/.claude.json" \
  jq -e '.mcpServers.appa' "$home1/.claude.json"
check "the clappa launcher is written to ~/.local/bin" test -x "$home1/.local/bin/clappa"

HOME="$home1" appa bundle --output "$work/appa-bundle.tar.gz" --json >"$work/appa-bundle.json"
sha="$(jq -r '.result.sha256' "$work/appa-bundle.json")"
echo "bundle: $(du -h "$work/appa-bundle.tar.gz" | cut -f1), sha256 $sha"

# Proxy variables that point nowhere stand in for "no network".
HOME="$home2" HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 \
  ALL_PROXY=http://127.0.0.1:9 \
  appa plugin install claude-code --from "$work/appa-bundle.tar.gz" --sha256 "$sha" --json \
  >"$work/appa-offline.json" 2>"$work/appa-offline.err" ||
  fail "offline install from the bundle failed (see $work/appa-offline.err)"
check "offline install reports the plugin registered" \
  jq -e '.status == "ok" and .result.state == "registered"' "$work/appa-offline.json"
check "offline install writes hooks, MCP server and clappa" \
  bash -c "jq -e '.hooks.PreToolUse | length > 0' '$home2/.claude/settings.json' && jq -e '.mcpServers.appa' '$home2/.claude.json' && test -x '$home2/.local/bin/clappa'"
echo

if ((failures > 0)); then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
