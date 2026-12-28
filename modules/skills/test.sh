#!/bin/bash
# Image test (uid 1000, no network): background.sh clones from a local
# repository (a `gh` stand-in runs git clone), fast-forwards, refuses to
# switch a dirty checkout, and session-start.sh pulls.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run" MOORING_TOKEN_DIR="$work/tokens"
export MOORING_SKILLS_REPO=octo/skills MOORING_SKILLS_REF=main MOORING_SKILLS_PATH="" MOORING_MODULES="github skills"
export GIT_CONFIG_GLOBAL="$work/gitconfig" PATH="$work/bin:$PATH"
# lib.sh resets PATH to the system directories; the gh stand-in stays first.
export MOORING_SYSTEM_PATH="$PATH"
mkdir -p "$HOME" "$MOORING_TOKEN_DIR/github" "$work/bin"
echo token >"$MOORING_TOKEN_DIR/github/token"
git config --global user.email t@example.com
git config --global user.name test
export GIT_ALLOW_PROTOCOL=file
git config --global url."$work/origin".insteadOf https://github.com/octo/skills
git init -q -b main "$work/origin"
git -C "$work/origin" commit -q --allow-empty -m one
cat >"$work/bin/gh" <<'SH'
#!/usr/bin/env bash
# gh repo clone <repo> <dir> -- <git args>
repo=$3 dst=$4
shift 5
exec git clone -q "$@" "https://github.com/$repo" "$dst"
SH
chmod +x "$work/bin/gh"
dir="$HOME/.agents/skills"
bg=/opt/mooring/modules/skills/background.sh

bash "$bg"
test -d "$dir/.git"
git -C "$work/origin" commit -q --allow-empty -m two
bash "$bg"
[ "$(git -C "$dir" rev-parse HEAD)" = "$(git -C "$work/origin" rev-parse HEAD)" ]
git -C "$work/origin" commit -q --allow-empty -m three
bash /opt/mooring/modules/skills/session-start.sh
[ "$(git -C "$dir" rev-parse HEAD)" = "$(git -C "$work/origin" rev-parse HEAD)" ]
touch "$dir/dirty"
git -C "$work/origin" branch -q other
if MOORING_SKILLS_REF=other bash "$bg"; then
  echo "FAIL  switched a dirty checkout" >&2
  exit 1
fi
[ "$(git -C "$dir" symbolic-ref --short HEAD)" = main ]
echo "ok    skills clone, fast-forward, dirty checkout kept"
