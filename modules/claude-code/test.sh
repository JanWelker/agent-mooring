#!/bin/bash
# shellcheck disable=SC2016 # jq programs and literal dollar signs
# Image test, run in the `test` image (Claude Code baked in) as uid 1000,
# read-only root, no network: phase 1 from the baked copy, then
# configure.sh, then the checks.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run" MOORING_PLUGIN_LINK_DIR="$work/plugins"
export MOORING_ETC_DIR="$work/etc" MOORING_MODULES="claude-code egm impeccable tokeneconomizer" MOORING_REPOS="octo/one"
mkdir -p "$HOME" "$MOORING_ETC_DIR/claude-code"
echo "# test" >"$MOORING_ETC_DIR/claude-code/CLAUDE.md"

failures=0
check() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "ok    $what"; else
    echo "FAIL  $what"
    failures=$((failures + 1))
  fi
}

MOORING_MODULES=claude-code mooring-fetch
bash /opt/mooring/modules/claude-code/configure.sh

check "the linked claude runs" "$HOME/.local/bin/claude" --version
check "the plugin link directory lists egm" test -L "$MOORING_PLUGIN_LINK_DIR/egm"
check "the env file sets CLAUDE_CODE_PLUGIN_DIRS" \
  grep -qxF "export CLAUDE_CODE_PLUGIN_DIRS='$MOORING_PLUGIN_LINK_DIR'" "$MOORING_RUN_DIR/env"
check "\$HOME is trusted" \
  jq -e --arg d "$HOME" '.projects[$d].hasTrustDialogAccepted' "$HOME/.claude.json"
check "the repository directory is trusted" \
  jq -e --arg d "$HOME/one" '.projects[$d].hasTrustDialogAccepted' "$HOME/.claude.json"
check "CLAUDE.md written" cmp "$MOORING_ETC_DIR/claude-code/CLAUDE.md" "$HOME/.claude/CLAUDE.md"
CLAUDE_CODE_PLUGIN_DIRS="$MOORING_PLUGIN_LINK_DIR" "$HOME/.local/bin/claude" plugin list --json >"$work/plugins.json"
for plugin in egm impeccable tokeneconomizer; do
  check "claude loads $plugin@inline" jq -e --arg id "$plugin@inline" \
    'any(.[]; .id == $id and (.errors | length) == 0)' "$work/plugins.json"
done
sl=/opt/mooring/modules/claude-code/statusline.sh
sample='{"model":{"display_name":"Opus 5.5"},"context_window":{"used_percentage":36},"cost":{"total_cost_usd":3.2249},"rate_limits":{"five_hour":{"used_percentage":17.2,"resets_at":1796586600},"seven_day":{"used_percentage":9,"resets_at":1796925600}}}'
check "the status line shows every part" test \
  "$(TZ=UTC "$sl" <<<"$sample")" = 'Model: Opus 5.5 | Context: 36% | Session: 17% (resets 19:50) | Week: 9% (resets Thu 18:00) | Cost: $3.22'
check "the status line leaves out absent parts" test "$("$sl" <<<'{}')" = 'Model: ? | Cost: $0.00'
if [ -r /etc/claude-code/managed-settings.json ]; then
  check "claude doctor accepts the managed settings" timeout 60 "$HOME/.local/bin/claude" doctor
fi

[ "$failures" -eq 0 ]
