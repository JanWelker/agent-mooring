#!/bin/bash
# Image test (uid 1000, no network): the credential helper follows the
# token, the gh wrapper exports GH_TOKEN and GITHUB_TOKEN and drops every
# inherited token variable, and background.sh sets
# the git identity from a `gh` stand-in.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run" MOORING_TOKEN_DIR="$work/tokens"
export GIT_CONFIG_GLOBAL="$work/gitconfig"
mkdir -p "$HOME" "$MOORING_TOKEN_DIR/github" "$work/bin"
echo ' tok en ' >"$MOORING_TOKEN_DIR/github/token"
cfg=/opt/mooring/modules/github/configure.sh

bash "$cfg"
grep -qxF '!/usr/local/bin/gh auth git-credential' < <(git config --global --get-all credential.https://github.com.helper)

cat >"$work/bin/real-gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = api ]; then printf 'octo\t42\tOcto Cat\n'; else echo "GH_TOKEN=${GH_TOKEN:-unset} GITHUB_TOKEN=${GITHUB_TOKEN:-unset}"; fi
SH
chmod +x "$work/bin/real-gh"
export MOORING_REAL_GH="$work/bin/real-gh"
[ "$(GITHUB_TOKEN=old /usr/local/bin/gh x)" = "GH_TOKEN=token GITHUB_TOKEN=token" ]
bash /opt/mooring/modules/github/background.sh
[ "$(git config --global user.email)" = "42+octo@users.noreply.github.com" ]

rm "$MOORING_TOKEN_DIR/github/token"
[ "$(GH_TOKEN=old GITHUB_TOKEN=old /usr/local/bin/gh x)" = "GH_TOKEN=unset GITHUB_TOKEN=unset" ]
if bash "$cfg"; then
  echo "FAIL  configure.sh passed without a token" >&2
  exit 1
fi
if git config --global --get-all credential.https://github.com.helper; then
  echo "FAIL  the credential helper stayed" >&2
  exit 1
fi
echo "ok    github token wiring"
