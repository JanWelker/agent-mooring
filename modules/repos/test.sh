#!/bin/bash
# Image test (uid 1000, no network): background.sh clones each entry once
# (a `gh` stand-in runs git clone from local repositories), honours paths,
# leaves existing directories alone and reports a failed clone.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run" MOORING_TOKEN_DIR="$work/tokens"
export PATH="$work/bin:$PATH"
# lib.sh resets PATH to the system directories; the gh stand-in stays first.
export MOORING_SYSTEM_PATH="$PATH"
mkdir -p "$HOME" "$MOORING_TOKEN_DIR/github" "$work/bin" "$work/origins"
echo token >"$MOORING_TOKEN_DIR/github/token"
# Keep GitHub origins on disk, with all transport confined to the fixture.
export GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_ALLOW_PROTOCOL=file
git config --global url."$work/origins/".insteadOf https://github.com/octo/
for r in one two; do
  git init -q "$work/origins/$r"
  git -C "$work/origins/$r" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
done
cat >"$work/bin/gh" <<'SH'
#!/usr/bin/env bash
# gh repo clone <owner/name> <dir>
exec git clone -q "https://github.com/$3" "$4"
SH
chmod +x "$work/bin/gh"
bg=/opt/mooring/modules/repos/background.sh

export MOORING_REPOS=$'octo/one\nocto/two@~/src/second\n'
bash "$bg"
test -d "$HOME/one/.git"
test -d "$HOME/src/second/.git"
touch "$HOME/one/keep"
bash "$bg"
test -e "$HOME/one/keep"
if MOORING_REPOS="octo/missing" bash "$bg"; then
  echo "FAIL  a failed clone passed" >&2
  exit 1
fi
test ! -e "$HOME/missing"
echo "ok    repos cloned once"
