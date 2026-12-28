#!/bin/bash
# Build time: installs appa to $DESTDIR/usr/local/bin/appa (checked against
# the release's SHA256SUMS), runs `appa plugin install claude-code` for the
# same release in a scratch HOME, and exports the result with `appa bundle`
# to $DESTDIR/opt/mooring/plugins/openappa/:
#   bundle.tar.gz   the offline bundle
#   bundle.sha256   its sha256
#   release         its release tag (v<version>), compared by configure.sh
# OpenAPPA has no Claude Code plugin directory, so nothing here is linked
# into /run/mooring/plugins.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="${DESTDIR:-}"
out="$dest/opt/mooring/plugins/openappa"
appa="$dest/usr/local/bin/appa"

if [ -z "${TARGETARCH:-}" ]; then
  case "$(uname -m)" in
    x86_64) TARGETARCH=amd64 ;;
    aarch64) TARGETARCH=arm64 ;;
  esac
fi
version="$(yq -r '.version' "$here/module.yaml")"
arch="$(A="$TARGETARCH" yq -r '.arch[strenv(A)] // ""' "$here/module.yaml")"
[ -n "$arch" ] || {
  echo "openappa install.sh: no arch entry for '${TARGETARCH:-}'" >&2
  exit 1
}
sub() {
  local s="$1"
  s="${s//\{version\}/$version}"
  printf '%s' "${s//\{arch\}/$arch}"
}
url="$(sub "$(yq -r '.url' "$here/module.yaml")")"
sums="$(sub "$(yq -r '.verify.url' "$here/module.yaml")")"
extract="$(yq -r '.extract' "$here/module.yaml")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
file="${url##*/}"
curl -fsSL --retry 3 -o "$work/$file" "$url"
curl -fsSL --retry 3 -o "$work/SHA256SUMS" "$sums"
want="$(awk -v n="$file" '$2 == n || $2 == "*" n { print $1; exit }' "$work/SHA256SUMS")"
got="$(sha256sum "$work/$file" | awk '{ print $1 }')"
if [ -z "$want" ] || [ "$want" != "$got" ]; then
  echo "openappa install.sh: sha256 of $file is $got, SHA256SUMS lists '${want:-nothing}'" >&2
  exit 1
fi
tar -xzf "$work/$file" -C "$work" "$extract"
install -D -m 0755 "$work/$extract" "$appa"

# The plugin install, in a scratch HOME with only HOME set, as appa reads
# the XDG variables. It registers its MCP server with `claude mcp get` and
# `claude mcp add-json`; Claude Code is not in this build stage, so a stand-in
# for those two commands edits the scratch ~/.claude.json. The registration
# is not part of the bundle: configure.sh runs the real claude at start-up.
scratch="$work/home"
mkdir -p "$scratch" "$work/xdg" "$work/bin"
chmod 0700 "$work/xdg"
cat >"$work/bin/claude" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
state="$HOME/.claude.json"
[ -s "$state" ] || echo '{}' >"$state"
case "${1:-} ${2:-}" in
  "mcp get")
    if jq -e --arg n "$3" '.mcpServers[$n]' "$state" >/dev/null; then
      jq -r --arg n "$3" '.mcpServers[$n] | "\($n):\n  Type: \(.type)\n  URL: \(.url)"' "$state"
    else
      echo "No MCP server named \"$3\"." >&2
      exit 1
    fi
    ;;
  "mcp add-json")
    shift 2
    [ "${1:-}" != --scope ] || shift 2
    jq --arg n "$1" --argjson v "$2" '.mcpServers[$n] = $v' "$state" >"$state.tmp"
    mv "$state.tmp" "$state"
    ;;
  *)
    echo "claude stand-in: unsupported: $*" >&2
    exit 1
    ;;
esac
SHIM
chmod 0755 "$work/bin/claude"
run_appa() {
  env -i PATH="$work/bin:$PATH" HOME="$scratch" XDG_RUNTIME_DIR="$work/xdg" LANG=C.UTF-8 "$appa" "$@"
}
run_appa plugin install claude-code --revision "v$version" --no-agent-yell --json >"$work/install.json"
jq -e '.status == "ok"' "$work/install.json" >/dev/null
mkdir -p "$out"
run_appa bundle --output "$out/bundle.tar.gz" --json >"$work/bundle.json"
jq -e '.status == "ok"' "$work/bundle.json" >/dev/null
sha="$(jq -er '.result.sha256' "$work/bundle.json")"
[ "$(sha256sum "$out/bundle.tar.gz" | awk '{ print $1 }')" = "$sha" ]
release="$(jq -er '.version.release' "$work/bundle.json")"
printf '%s\n' "$sha" >"$out/bundle.sha256"
printf '%s\n' "$release" >"$out/release"
chmod 0644 "$out/bundle.tar.gz" "$out/bundle.sha256" "$out/release"
# The verified bundle includes the matching V2 adapter and batteries.
# Use its manual deployment layout: no npm install or user-config edits.
tar -xzf "$out/bundle.tar.gz" -C "$out" marketplace/plugins/opencode marketplace/batteries
test -s "$out/marketplace/plugins/opencode/index.js"
test -s "$out/marketplace/plugins/opencode/default.appa.toml"
chmod -R a+rX "$out/marketplace"
echo "openappa install.sh: appa $version, bundle $release ($sha)"
