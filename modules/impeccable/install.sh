#!/bin/bash
# Install the two upstream skill builds and one engine. Its version and
# checksum come from the pinned skill, as in the upstream launcher.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${DESTDIR:-}/opt/mooring/plugins/impeccable"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bash "$here/../plugin-source.sh" "$here/module.yaml" "$work"
plugin="$work/src/plugin"
test -f "$plugin/.claude-plugin/plugin.json"
mv "$work/src/.opencode/skills" "$plugin/opencode-skills"
cp "$work/src/LICENSE" "$work/src/NOTICE.md" "$plugin/"
scripts="$plugin/skills/impeccable/scripts"
other="$plugin/opencode-skills/impeccable/scripts"
cmp "$scripts/VERSION" "$other/VERSION"
cmp "$scripts/engine-checksums.txt" "$other/engine-checksums.txt"
arch="$(A="${TARGETARCH:?}" yq -er '.arch[strenv(A)]' "$here/module.yaml")"
version="$(cat "$scripts/VERSION")"
asset="impeccable-linux-$arch"
want="$(awk -v v="$version" -v a="$asset" '$1 == v && $2 == a {print $3}' "$scripts/engine-checksums.txt")"
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || {
  echo "missing checksum for $asset $version" >&2
  exit 1
}
url="$(yq -r '.url' "$here/module.yaml")"
url="${url//\{version\}/$version}"
curl -fsSL --retry 3 -o "$work/engine" "${url//\{arch\}/$arch}"
echo "$want  $work/engine" | sha256sum -c -
install -Dm755 "$work/engine" "$scripts/bin/linux-$arch/impeccable"
ln -s ../../../skills/impeccable/scripts/bin "$other/bin"

# The upstream Markdown command uses V1's skill argument and subtask field.
jq -n --arg root "$out" '{
  skills: ["\($root)/opencode-skills"],
  commands: {impeccable: {
    description: "Impeccable design, critique and accessibility checks",
    template: "Call skill({ id: \"impeccable\" }) and follow its Setup and Commands sections. The skill directory is \($root)/opencode-skills/impeccable.\nRequest: $ARGUMENTS"
  }}
}' >"$plugin/opencode.json"
mkdir -p "${out%/*}"
rm -rf "$out"
mv "$plugin" "$out"
chmod -R a+rX "$out"
