#!/bin/bash
# Phase 2, offline. Restores OpenAPPA's Claude Code integration from the
# bundle in the image when the installed release differs from the image's
# (hooks in ~/.claude/settings.json, the `appa` MCP server, the appa-guide
# skill, the runtime and `clappa` under ~/.local), then installs the chart's
# policy when it loads, and keeps the skill out of the skills clone's git
# status.
set -euo pipefail

: "${HOME:=/home/agent}"
: "${MOORING_ETC_DIR:=/etc/mooring}"
: "${MOORING_PLUGINS_DIR:=/opt/mooring/plugins}"
# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"
# appa registers with claude, which mooring-fetch links into ~/.local/bin.
user_bin_path

dir="$MOORING_PLUGINS_DIR/openappa"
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
# leaves the current policy serving.
src="$MOORING_ETC_DIR/openappa/policy.toml"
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
    fail "modules.openappa.policy does not load; the current policy stays"
  fi
fi

# The appa-guide skill lands in the skills clone; keep it out of git status,
# which gates switching the skills ref.
if module_enabled skills; then
  skills="$(expand_home "${MOORING_SKILLS_PATH:-~/.claude/skills}")"
  exclude="$skills/.git/info/exclude"
  if [ -d "$skills/.git" ] && ! grep -qxF /appa-guide/ "$exclude" 2>/dev/null; then
    mkdir -p "${exclude%/*}"
    echo /appa-guide/ >>"$exclude"
  fi
fi
