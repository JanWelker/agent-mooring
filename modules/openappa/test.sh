#!/bin/bash
# Image test (`test` image, uid 1000, no network): configure.sh restores
# OpenAPPA from the bundle, registers its hooks and clappa, and a policy
# that loads is accepted by `appa describe`.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run" MOORING_ETC_DIR="$work/etc"
export MOORING_MODULES="claude-code openappa" PATH="$work/home/.local/bin:$PATH"
mkdir -p "$HOME"

appa --version
for dep in bwrap socat rg; do command -v "$dep" >/dev/null; done
/opt/mooring/plugins/openappa/sandbox/node_modules/.bin/srt --version
test -s /opt/mooring/plugins/openappa/bundle.tar.gz
mooring-fetch >/dev/null
bash /opt/mooring/modules/openappa/configure.sh
test -x "$HOME/.local/bin/clappa"
jq -e '.hooks.PreToolUse | length > 0' "$HOME/.claude/settings.json" >/dev/null
jq -e '.mcpServers.appa' "$HOME/.claude.json" >/dev/null
out="$(appa describe --config "$HOME/.config/appa/appa.toml")"
grep -q '^Config: .* (loadable)$' <<<"$out"
# A second run finds the release installed and changes nothing.
again="$(bash /opt/mooring/modules/openappa/configure.sh)"
if grep -q installing <<<"$again"; then
  echo "FAIL  the second run installed again" >&2
  exit 1
fi
echo "ok    OpenAPPA restored offline, hooks and clappa present, policy loads"
