# shellcheck shell=bash
# Assertions of tests/image/run.sh that need no container, so
# tests/unit/image-checks.bats can prove them with fixtures that must fail.
# Sourced; defines functions only.

# Patterns of what the public image must not hold, one per product, so each
# absence is a check of its own. The Claude Code and Rex ones cover what 0.x
# shipped (git show 32f6d35:Dockerfile): /usr/local/bin/claude,
# claude-agent-acp and claude-code-acp with node_modules/@anthropic-ai/
# (claude-agent-sdk), the Rex binary and pin. OpenCode is fetched (or baked
# in the test image) and ships as opencode, opencode-linux-<arch> or an
# opencode-<os>-<arch> package; the module directory modules/opencode and its
# files are not binaries.
# shellcheck disable=SC2034 # read by run.sh and the unit tests
PROPRIETARY_CLASSES=(claude rex sdk opencode baked)

proprietary_pattern() {
  case "$1" in
    claude) echo '(^|/)claude$|(^|/)\.claude/(local|bin)(/|$)' ;;
    rex) echo '(^|/)rex$|(^|/)rex-linux-[^/]*$|(^|/)rex\.env$' ;;
    sdk) echo '@anthropic-ai(/|$)|claude-agent-(sdk|acp)|claude-code-acp|claude_agent_sdk' ;;
    opencode) echo '(^|/)opencode$|(^|/)opencode-(linux|darwin|windows|musl)[^/]*(/|$)|(^|/)opencode-ai(/|$)|@opencode-ai(/|$)' ;;
    baked) echo '(^|/)opt/mooring/baked(/|$)' ;;
    *) return 2 ;;
  esac
}

# proprietary_hits <class> <file list>: the paths of the list (one per
# line, as `tar -t` prints them) that belong to the class. Only the
# Apache-2.0 sandbox runtime's namespace prefix is exempt; the rest of such a
# path is still checked for nested packages or binaries. Exit 0 when the
# listing was read, whether or not it has hits; 2 for an unknown class or an
# unreadable or empty listing, which is no verified absence.
proprietary_hits() {
  local class="$1" list="$2" pat
  pat="$(proprietary_pattern "$class")" || return 2
  [ -s "$list" ] || return 2
  sed -E 's#^opt/mooring/plugins/openappa/sandbox/node_modules/@anthropic-ai/($|sandbox-runtime/)#sandbox-runtime/#' "$list" |
    { grep -E -e "$pat" || [ "$?" -eq 1 ]; }
}

# env_credential_hits <env file> <secret value>...: the names of the
# `export NAME=...` lines of the runtime environment file that must not
# exist (a credential variable) or that hold one of the secret values. The
# values themselves are never printed. Exit 2 when the file is unreadable or
# empty (the entrypoint always writes PATH), so a missing file is not a clean
# one.
env_credential_hits() {
  local file="$1" line name value s
  shift
  [ -s "$file" ] || return 2
  while IFS= read -r line; do
    [[ "$line" == export\ * ]] || continue
    name="${line#export }"
    name="${name%%=*}"
    value="${line#*=}"
    if [[ "$name" =~ ^(GH_TOKEN|GITHUB_TOKEN|ARGOCD_AUTH_TOKEN|ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN|OPENCODE_SERVER_PASSWORD)$ ||
      "$name" =~ (TOKEN|SECRET|PASSWORD|API_KEY|AUTH)$ ]]; then
      echo "$name"
      continue
    fi
    for s in "$@"; do
      [ -n "$s" ] || continue
      if [[ "$value" == *"$s"* ]]; then
        echo "$name (holds a secret value)"
        break
      fi
    done
  done <"$file"
  return 0
}
