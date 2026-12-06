#!/usr/bin/env bash
# shellcheck disable=SC2016 # jq programs and literal dollar signs
# Image test (uid 1000, no network): the env file gets the CLI settings, and
# the argocd wrapper exports the token and drops an inherited one.
set -euo pipefail

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" MOORING_RUN_DIR="$work/run" MOORING_TOKEN_DIR="$work/tokens"
mkdir -p "$HOME" "$MOORING_TOKEN_DIR/argocd" "$work/bin"
echo secret >"$MOORING_TOKEN_DIR/argocd/token"

MOORING_ARGOCD_SERVER=argocd.example.com bash /opt/mooring/modules/argocd/configure.sh
(
  # shellcheck source=/dev/null
  . "$MOORING_RUN_DIR/env"
  [ "$ARGOCD_SERVER" = argocd.example.com:443 ]
  [ "$ARGOCD_OPTS" = --grpc-web ]
  [ "$GRPC_ENFORCE_ALPN_ENABLED" = false ]
)
if MOORING_ARGOCD_SERVER="" bash /opt/mooring/modules/argocd/configure.sh; then
  echo "FAIL  an empty server passed" >&2
  exit 1
fi

printf '#!/usr/bin/env bash\necho "${ARGOCD_AUTH_TOKEN:-unset}"\n' >"$work/bin/real-argocd"
chmod +x "$work/bin/real-argocd"
export MOORING_REAL_ARGOCD="$work/bin/real-argocd"
[ "$(/usr/local/bin/argocd)" = secret ]
rm "$MOORING_TOKEN_DIR/argocd/token"
[ "$(ARGOCD_AUTH_TOKEN=old /usr/local/bin/argocd)" = unset ]
/usr/local/libexec/argocd version --client >/dev/null
echo "ok    argocd settings and token wrapper"
