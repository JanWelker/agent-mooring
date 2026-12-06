#!/usr/bin/env bash
# Phase 2, offline. Writes the argocd CLI settings into the env file:
# ARGOCD_SERVER=<MOORING_ARGOCD_SERVER>:443, ARGOCD_OPTS=--grpc-web and
# GRPC_ENFORCE_ALPN_ENABLED=false (a Gateway in passthrough mode offers no
# ALPN, which gRPC otherwise refuses). The token is read per call by the
# /usr/local/bin/argocd wrapper.
set -euo pipefail

# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh
. "${MOORING_LIB:-/usr/local/lib/mooring/lib.sh}"

server="${MOORING_ARGOCD_SERVER:-}"
[ -n "$server" ] || fail "MOORING_ARGOCD_SERVER is empty; set modules.argocd.server"
env_set ARGOCD_SERVER "$server:443"
env_set ARGOCD_OPTS --grpc-web
env_set GRPC_ENFORCE_ALPN_ENABLED false
mooring-token argocd >/dev/null 2>&1 || warn "no token for argocd yet"
log "argocd CLI configured for $server:443"
