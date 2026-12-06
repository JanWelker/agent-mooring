# argocd

The `argocd` CLI, pointed at the chart's Argo CD server, with a token read
on every call.

## What it does

`configure.sh` (phase 2, offline) writes `ARGOCD_SERVER=<server>:443`,
`ARGOCD_OPTS=--grpc-web` and `GRPC_ENFORCE_ALPN_ENABLED=false` into the env
file that logins and panes source. `/usr/local/bin/argocd` reads
`/var/run/secrets/mooring/argocd/token` through `mooring-token` on every
call, exports it as `ARGOCD_AUTH_TOKEN`, and drops an inherited value when
the file is gone; then it runs `/usr/local/libexec/argocd` (a tool from
`tools/argocd.yaml`).

## Values

| Key | Meaning |
| --- | --- |
| `modules.argocd.enabled` | Turns the module on |
| `modules.argocd.server` | Argo CD host, without scheme or port |
| `modules.argocd.backend` | `{namespace, podLabels}` of the Argo CD server pods, for the Cilium rule |
| `modules.argocd.secret.name`, `.key`, `.remoteKey` | Where the token comes from |

## Egress

`modules.argocd.server` (TCP 443), plus the backend pod rule and the
`ingress` entity with Cilium.

## State on the PVC

None.
