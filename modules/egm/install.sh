#!/bin/bash
# Keep the upstream Claude plugin intact. The bundled OpenCode installer
# targets V1, so generate V2 commands and agents from the canonical sources.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/plugins/egm"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bash "$here/../plugin-source.sh" "$here/module.yaml" "$work"
if [ ! -f "$work/src/.claude-plugin/plugin.json" ]; then
  echo "egm install.sh: no .claude-plugin/plugin.json" >&2
  exit 1
fi

# EGM marks its skills user-invocable only. Give each an explicit command;
# a skills search path alone would leave them hidden from the model.
for f in "$work"/src/skills/*/SKILL.md; do
  yq --front-matter=extract -o=json '.' "$f"
done >"$work/skills"
for f in "$work"/src/agents/*.md; do
  yq --front-matter=extract -o=json '.' "$f" |
    jq --rawfile body "$f" '. + {body: ($body | split("\n---\n") | .[1:] | join("\n---\n"))}'
done >"$work/agents"
jq -n --arg root "$out" --slurpfile skills "$work/skills" --slurpfile agents "$work/agents" \
  -f "$here/opencode.jq" >"$work/src/opencode.json"
rm -rf "$out"
mkdir -p "${out%/*}"
mv "$work/src" "$out"
chmod -R a+rX "$out"
