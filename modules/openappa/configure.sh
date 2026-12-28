#!/bin/bash
# Phase 2, offline. Registers AppenCode in the OpenCode service config, or
# restores OpenAPPA's Claude Code integration from the
# bundle in the image when the installed release differs from the image's
# (hooks in ~/.claude/settings.json, the `appa` MCP server, the appa-guide
# skill, the runtime and `clappa` under ~/.local), then installs the chart's
# policy when it loads, and keeps the skill out of the skills clone's git
# status.
#
# A policy that does not load is never installed: the last valid policy
# stays on disk, $MOORING_RUN_DIR/openappa.rejected holds the reason, and
# the harness's session.sh does not start the managed session while it
# exists. The file is removed first on every run and written before the
# check, so a check that is killed by the timeout counts as rejected and a
# file from an earlier container start is never trusted.
set -euo pipefail

: "${HOME:=/home/agent}"
: "${MOORING_ETC_DIR:=/etc/mooring}"
: "${MOORING_PLUGINS_DIR:=/opt/mooring/plugins}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"
# appa registers with claude, which mooring-fetch links into ~/.local/bin.
user_bin_path

dir="$MOORING_PLUGINS_DIR/openappa"
src="$MOORING_ETC_DIR/openappa/policy.toml"
rejected="$MOORING_RUN_DIR/openappa.rejected"
rm -f "$rejected"

# checking <policy>: marks the check as unfinished until accepted or rejected.
checking() {
  mkdir -p "$MOORING_RUN_DIR"
  printf 'the check of %s did not finish\n' "$1" >"$rejected"
  chmod 0644 "$rejected"
}
accepted() {
  rm -f "$rejected"
}
# reject <message>: records the reason for session.sh, then fails.
reject() {
  printf '%s\n' "$1" >"$rejected"
  fail "$1"
}

# An interrupted install must not let a stale launcher start a session.
checking "$src"
if module_enabled opencode; then
  # AppenCode uses a separate policy, database and MCP endpoint. Keep the
  # registration in the ephemeral config so it goes away with the module.
  plugin="$dir/marketplace/plugins/opencode"
  policy="$HOME/.config/appa/opencode/appa.toml"
  mkdir -p "${policy%/*}"
  test -s "$plugin/index.js" || fail "missing AppenCode plugin in the image"
  if [ ! -s "$src" ]; then
    src="$policy"
    [ -f "$src" ] || src="$plugin/default.appa.toml"
  fi
  candidate="$policy.chart"
  trap 'rm -f "$candidate"' EXIT
  cp "$src" "$candidate"
  appa describe --adapter opencode --config "$candidate" \
    --batteries-dir "$dir/marketplace/batteries" --check >/dev/null ||
    reject "OpenCode policy does not load; the last valid policy stays and OpenCode does not start"
  if ! cmp -s "$candidate" "$policy"; then
    [ ! -f "$policy" ] || cp -p "$policy" "$policy.bak"
    mv "$candidate" "$policy"
  fi
  config="$MOORING_RUN_DIR/opencode.json"
  if ! jq -e --arg plugin "$plugin" '
      if .mcp.servers.appa then error("the appa MCP server name is reserved") else . end
      | .plugins += [$plugin]
      | .mcp.servers.appa = {type: "remote", url: "http://127.0.0.1:8789/mcp", oauth: false}
      | .mcp.servers |= map_values(.codemode = false)
    ' "$config" >"$config.tmp"; then
    rm -f "$config.tmp"
    fail "could not register AppenCode"
  fi
  mv "$config.tmp" "$config"
  accepted
  log "AppenCode configured with $policy"
  exit 0
fi

bundle="$dir/bundle.tar.gz"
[ -r "$bundle" ] || fail "no $bundle in the image"
want="$(cat "$dir/release")"
sha="$(cat "$dir/bundle.sha256")"
active="$HOME/.config/appa/.appa/appa.toml/active.json"
have="$(jq -r '.generation.release // empty' "$active" 2>/dev/null || true)"

if [ "$have" != "$want" ] || [ ! -x "$HOME/.local/bin/clappa" ]; then
  command -v claude >/dev/null || fail "claude is not installed; OpenAPPA cannot register with it"
  log "installing OpenAPPA $want for Claude Code from the image (was: ${have:-none})"
  if ! out="$(appa plugin install claude-code --from "$bundle" --sha256 "$sha" --json 2>&1)"; then
    printf '%s\n' "$out" >&2
    fail "OpenAPPA install from $bundle failed: $(jq -r '.error.message // empty' <<<"$out" 2>/dev/null || true)"
  fi
  log "OpenAPPA $want installed"
fi

# The chart's policy replaces the root policy. It is checked in place,
# beside the batteries its include list names; one that does not load
# leaves the current policy intact.
policy="$HOME/.config/appa/appa.toml"
if [ -s "$src" ] && [ -d "${policy%/*}" ] && ! cmp -s "$src" "$policy"; then
  candidate="${policy%/*}/.appa.toml.chart"
  cp "$src" "$candidate"
  described="$(appa describe --config "$candidate" 2>/dev/null || true)"
  if grep -q '^Config: .* (loadable)$' <<<"$described"; then
    [ ! -f "$policy" ] || cp -p "$policy" "$policy.bak"
    mv "$candidate" "$policy"
    log "policy installed from modules.openappa.policy"
  else
    rm -f "$candidate"
    reject "modules.openappa.policy does not load; the last valid policy stays and Claude Code does not start"
  fi
fi
accepted

# The appa-guide skill lands in the skills clone; keep it out of git status,
# which gates switching the skills ref.
if module_enabled skills; then
  skills="$(skills_dir)"
  exclude="$skills/.git/info/exclude"
  if [ -d "$skills/.git" ] && ! grep -qxF /appa-guide/ "$exclude" 2>/dev/null; then
    mkdir -p "${exclude%/*}"
    echo /appa-guide/ >>"$exclude"
  fi
fi
