#!/bin/bash
# The hooks for both harnesses share the self-contained Python bundle.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/plugins/tokeneconomizer"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bash "$here/../plugin-source.sh" "$here/module.yaml" "$work"
python3 "$work/src/scripts/build_plugin.py" --out "$work/build"
plugin="$work/build/tokeneconomizer"
test -f "$plugin/.claude-plugin/plugin.json"
test -x "$plugin/scripts/te-hook"
# Configured V2 plugins are directories, with an index.ts entry point.
mv "$plugin/opencode/tokeneconomizer.ts" "$plugin/opencode/index.ts"
cp "$work/src/LICENSE" "$plugin/"
jq -n --arg root "$out" '{plugins: ["\($root)/opencode"]}' >"$plugin/opencode.json"
mkdir -p "${out%/*}"
rm -rf "$out"
mv "$plugin" "$out"
chmod -R a+rX "$out"
