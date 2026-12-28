# Chart values

A long-running coding agent session in one pod, reachable over SSH. The harness (Claude Code or the OpenCode server), plugins, integrations and the Rex multiplexer are modules turned on by switches.

## Requirements

Kubernetes: `>=1.29.0-0`

Every key of the `agent-mooring` chart, generated from `values.yaml` by
helm-docs. A module is turned on with `modules.<name>.enabled`; see
`docs/modules.md` for what each module does.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Pod affinity. |
| agentsMd | string | Project instructions and subagent guidance; see `values.yaml` | Shared Markdown instructions for the enabled harness. Set `""` to disable the chart default. Stored in a ConfigMap; never put secrets here. |
| extraEgress | list | `[]` | Extra egress, added to what the enabled modules need: a list of `{host, ports}`. `host` is a name or a `*.` pattern; `ports` defaults to `[443]`. Cilium matches the host; a plain NetworkPolicy opens the ports only. |
| extraEnv | list | `[]` | Extra environment for the `fetch`, `background` and `agent` containers, as a list of EnvVar. Use unique names. The chart reserves `HOME`, `PATH`, `XDG_RUNTIME_DIR`, `MOORING_*` and names set or exported by enabled modules. |
| fetch.mirror | string | `""` | Sets `MOORING_FETCH_MIRROR`: a URL whose scheme and host replace those of every download in the `fetch` init container; the path is kept. |
| image.digest | string | `""` | Image digest (`sha256:...`). Wins over `image.tag`; the release sets it in the packaged chart. |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy. |
| image.repository | string | `"ghcr.io/janwelker/agent-mooring"` | Agent image. |
| image.tag | string | `""` | Image tag; empty uses the chart's `appVersion`. Ignored when `image.digest` is set. |
| ingress.domain | string | `""` | Required in `gateway` mode. The SSH host is `<session>.<domain>`. |
| ingress.gateway.name | string | `""` | Required in `gateway` mode. Gateway the TLSRoute attaches to. |
| ingress.gateway.namespace | string | `""` | Gateway namespace; empty uses the release namespace. |
| ingress.gateway.sectionName | string | `""` | Gateway listener; empty attaches to every matching listener. |
| ingress.loadBalancer.annotations | object | `{}` | Service annotations in `loadBalancer` mode. |
| ingress.loadBalancer.sourceRanges | list | `[]` | Client CIDRs allowed to reach SSH in `loadBalancer` mode, such as `203.0.113.0/24`. Empty allows every source. When set, the Service gets `loadBalancerSourceRanges` and `externalTrafficPolicy: Local` (so the pod sees the client address), and the network policy's ingress rule admits only these CIDRs. |
| ingress.mode | string | `"none"` | How SSH is reached: `gateway` (TLS passthrough on a Gateway API TLSRoute, terminated by the `tls` sidecar), `loadBalancer` (a Service of type LoadBalancer) or `none` (`kubectl port-forward`). |
| modules.argocd.backend.namespace | string | `""` | Cilium only: namespace of the Argo CD server pods, for a server behind a Cilium Gateway in this cluster. Empty omits the rule. |
| modules.argocd.backend.podLabels | object | `{}` | Cilium only: labels of the Argo CD server pods. |
| modules.argocd.enabled | bool | `false` | Integration: the `argocd` CLI with a token. |
| modules.argocd.secret.key | string | `"token"` | With `existingSecret`: the key in the Secret. With `externalSecrets`: the property of the remote key. |
| modules.argocd.secret.name | string | `""` | With `existingSecret`: the Secret holding the token; empty uses `mooring-<session>-argocd`. |
| modules.argocd.secret.remoteKey | string | `""` | Required with `externalSecrets`: the remote key. |
| modules.argocd.server | string | `""` | Required when enabled. Argo CD server host, reached on port 443 with gRPC-Web. |
| modules.claude-code.claudeMd | string | `nil` | Override `agentsMd` for Claude Code. By default the chart writes the shared text to `~/.claude/CLAUDE.md`. Set `""` to leave it alone. |
| modules.claude-code.enabled | bool | `false` | Harness: Claude Code, downloaded and verified by the `fetch` init container, run in tmux session `main` with Remote Control. |
| modules.claude-code.settings | object | `{}` | Merged over the chart's default managed settings (`/etc/claude-code/managed-settings.json`). WARNING: stored in a plain ConfigMap and in the Helm release; never put a secret (for example `env.ANTHROPIC_API_KEY`) here. |
| modules.claude-code.signingKeyFingerprint | string | `"31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"` | Fingerprint of Anthropic's Claude Code release signing key; the release manifest's signature must come from it. |
| modules.claude-code.version | string | the version pinned in `values.yaml` | Claude Code version to fetch; the default is the version CI tested, bumped by Renovate. |
| modules.egm.enabled | bool | `false` | Elephant-Goldfish Model skills and reviewers. Requires a harness. |
| modules.github.enabled | bool | `false` | Integration: GitHub token for `gh` and git over HTTPS, and the git identity of the token's user. |
| modules.github.secret.key | string | `"token"` | With `existingSecret`: the key in the Secret. With `externalSecrets`: the property of the remote key. |
| modules.github.secret.name | string | `""` | With `existingSecret`: the Secret holding the token; empty uses `mooring-<session>-github`. |
| modules.github.secret.remoteKey | string | `""` | Required with `externalSecrets`: the remote key. |
| modules.impeccable.enabled | bool | `false` | Impeccable design skill and engine. Requires a harness. |
| modules.mcp.enabled | bool | `false` | MCP servers for the selected harness. Requires a harness. |
| modules.mcp.secret.name | string | `""` | With `existingSecret`: the Secret holding one key per `secretEnv` name; empty uses `mooring-<session>-mcp`. |
| modules.mcp.secret.remoteKey | string | `""` | With `externalSecrets`: the store path whose properties are the `secretEnv` names. |
| modules.mcp.secretEnv | list | `[]` | Names of environment variables whose values come from the module's Secret (an ExternalSecret or `secret.name`, like the other modules), one key per name. Each is a file under `/var/run/secrets/mooring/mcp/` and is exported to the harness at launch. Use `${NAME}` in `servers`. Restart the harness after rotation. Empty: nothing changes. |
| modules.mcp.servers | object | `{}` | MCP servers (`command`, `args`, `env` for local, `url`, `headers` for remote), added to the harness configuration at startup. WARNING: stored in a plain ConfigMap and in the Helm release; never put a token, an `Authorization` header or any other secret here. Write `${NAME}` and list NAME in `secretEnv`. |
| modules.openappa.enabled | bool | `false` | OpenAPPA guardrails. Requires a harness. On OpenCode, reserves loopback port 8789 and restricts tools to the AppenCode policy. |
| modules.openappa.policy | string | `""` | Root OpenAPPA policy for the selected adapter. Installed when valid under `~/.config/appa/` (Claude Code) or `~/.config/appa/opencode/` (OpenCode). Empty keeps an existing policy. |
| modules.opencode.config | object | `{}` | Mounted as `/etc/mooring/opencode/opencode.json`. At startup the harness combines this with enabled modules in `/tmp/mooring/opencode.json` (`OPENCODE_CONFIG`), leaving user configuration alone. The default sets `update: disable`, because the image pins the version. WARNING: stored in a plain ConfigMap and in the Helm release; never put an API key here. Sign in with `opencode auth login` in the pod, or from a client. |
| modules.opencode.enabled | bool | `false` | Harness: the OpenCode server (opencode.ai), downloaded and verified by the `fetch` init container and run in session `main` in place of an agent in a terminal. Remote OpenCode clients (terminal, desktop app, browser) reach it through an SSH port forward. At most one harness may be enabled. |
| modules.opencode.https.enabled | bool | `false` | Serve the OpenCode server at `https://<session>.<ingress.domain>`, the session's SSH host, so clients need no SSH port forward. Needs `ingress.mode: gateway`: the `tls` sidecar tells HTTPS from SSH by the TLS handshake (ALPN `http/1.1`), or without ALPN by the first bytes, and passes it on to the loopback port. No extra host name, certificate, route or open port. WARNING: anyone who can reach the Gateway can then try the server's password; with `false` an SSH key is needed first. |
| modules.opencode.port | int | `4096` | Loopback TCP port of the server. |
| modules.repos.enabled | bool | `false` | Integration: GitHub repositories cloned once into the home volume; never pulled or reset. Requires `github`. |
| modules.repos.list | list | `[]` | Repositories as `{repo, path}`: `repo` is `owner/name`, `path` defaults to `~/<name>`. |
| modules.rex.enabled | bool | `false` | Runtime: run the harness session in a Rex server (superlogical.com) instead of tmux, downloaded and verified by the `fetch` init container. |
| modules.skills.enabled | bool | `false` | Integration: a shared skills repository, cloned and fast-forwarded. Requires `github`. |
| modules.skills.path | string | `""` | Override the checkout path. Empty uses `~/.agents/skills` for new installs, preserving `~/.claude/skills` for Claude Code and existing clones. OpenCode also registers custom paths as skill sources. |
| modules.skills.ref | string | `"main"` | Branch to check out. |
| modules.skills.repo | string | `""` | Required when enabled. Skills repository, `owner/name`. |
| modules.tokeneconomizer.enabled | bool | `false` | TokenEconomizer session analysis and loop guard. May make additional model calls through your account. Requires a harness. |
| networkPolicy.dns.to | list | the `k8s-app: kube-dns` pods in `kube-system` | With `kubernetes`: where DNS (UDP and TCP 53) may go, as a list of NetworkPolicy peers. The default is the cluster's kube-dns pods. Set other selectors if your resolver has other labels, or `[]` to allow DNS to any address, for example with a node-local DNS cache. |
| networkPolicy.exceptCIDRs | list | `[]` | With `kubernetes`: IPv4 CIDRs the egress on TCP 443, 22 and the modules' ports may not reach, such as the pod, Service and node CIDRs and `169.254.0.0/16`. The rule then allows `0.0.0.0/0` except these, so no IPv6 destination, and TCP 6443 for the Kubernetes API (with `rbac.access` not `none`) gets its own rule to any address. Empty allows any address. |
| networkPolicy.type | string | `"kubernetes"` | `cilium` (a CiliumNetworkPolicy with host names), `kubernetes` (a plain NetworkPolicy, ports only) or `none`. |
| nodeSelector | object | `{}` | Pod node selector. |
| persistence.existingClaim | string | `""` | Use this PVC instead of creating `mooring-<session>`. |
| persistence.size | string | `"20Gi"` | Size of the home volume. |
| persistence.storageClass | string | `""` | StorageClass; empty uses the cluster default. |
| podAnnotations | object | `{}` | Extra pod annotations. |
| podLabels | object | `{}` | Extra pod labels. |
| rbac.access | string | `"none"` | Kubernetes access of the agent in the release namespace: `none` (no token mounted), `read` or `write`. Never Secrets, never cluster-wide. The token is mounted into the `agent` container only. `write` changes pods, workloads, Services, ConfigMaps and PVCs, with exec and port-forward, but only reads Endpoints, Ingresses, NetworkPolicies, Gateway API routes and ServiceAccounts. |
| rbac.create | bool | `true` | Create the ServiceAccount `mooring-<session>` and, for `read` and `write`, a Role and RoleBinding. With `false`, create a ServiceAccount of that name yourself, or name an existing one in `serviceAccountName`. |
| rbac.manageIngresses | bool | `false` | With `access: write`, also create, change and delete Ingresses. An Ingress publishes a Service through the cluster's ingress controller, so this is off by default; the render fails with any other `access`. |
| rbac.serviceAccountName | string | `""` | Run the pod as this existing ServiceAccount instead of `mooring-<session>`; only with `create: false`. Its rights are whatever the cluster binds to it, for example a cluster-wide read role; `access` then only decides whether the token is mounted. |
| resources.agent | object | `{"limits":{"memory":"8Gi"},"requests":{"cpu":"500m","memory":"2Gi"}}` | Resources of the `agent` container. |
| resources.background | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"50m","memory":"128Mi"}}` | Resources of the `background` sidecar. |
| resources.fetch | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"50m","memory":"128Mi"}}` | Resources of the `fetch` init container. |
| resources.tls | object | `{"limits":{"memory":"128Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}` | Resources of the `tls` sidecar. |
| secrets.externalSecrets.store | object | `{"kind":"ClusterSecretStore","name":""}` | Required with `externalSecrets`. The SecretStore or ClusterSecretStore. |
| secrets.source | string | `"existingSecret"` | Where module Secrets come from: `existingSecret` (Secrets you create) or `externalSecrets` (one ExternalSecret per module that needs a Secret). |
| session | string | `""` | Required. Session name, a DNS label of at most 44 characters, so that the StatefulSet `mooring-<session>` stays within 52. Resources are named `mooring-<session>`; in `gateway` mode the SSH host is `<session>.<ingress.domain>`. |
| ssh.authorizedKeys | list | `[]` | Required. Public key lines for user `agent`, at least one. |
| ssh.hostKeys.existingSecret | string | `""` | Optional. A Secret in the release namespace with the sshd host keys as the keys `ssh_host_ed25519_key` and `ssh_host_ecdsa_key` (OpenSSH private key format, both required). Mounted read-only outside the home volume and copied to a 0600 tmpfs path at start; sshd uses them and the entrypoint generates nothing. Empty: the keys are generated once into `~/.ssh/host/` on the home volume. |
| tls.certManager.issuerRef | object | `{"kind":"ClusterIssuer","name":""}` | Required with `certManager`. Issuer of the per-session certificate. |
| tls.existingSecret | string | `""` | Required with `existingSecret`. A `kubernetes.io/tls` Secret in the release namespace, for example one wildcard shared by every session. |
| tls.image.digest | string | `""` | Image digest; wins over the tag. The release sets it. |
| tls.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy. |
| tls.image.repository | string | `"ghcr.io/janwelker/agent-mooring-tls-proxy"` | tls-proxy image, a distroless build of `cmd/tls-proxy`. |
| tls.image.tag | string | `""` | Image tag; empty uses the chart's `appVersion`. |
| tls.source | string | `"certManager"` | Where the `tls` sidecar's certificate comes from in `gateway` mode: `certManager` (a per-session Certificate) or `existingSecret`. |
| tolerations | list | `[]` | Pod tolerations. |
| workers.activator.resources | object | `{"limits":{"memory":"128Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}` | Resources of the activator, one small pod per session with workers. |
| workers.idleTimeout | int | `1800` | Seconds a worker stays up with no open connection and no activity of its harness; `0` never stops a worker. Stopping a worker ends what runs on it; the home volume stays. |
| workers.names | list | `[]` | Workers: more pods of this session, to spread parallel work over more than one node. Each name is a DNS label and makes a StatefulSet `mooring-<session>-<name>` with its own home volume, the session's modules, tokens and `ssh.authorizedKeys`, reached at `<name>.<ingress.domain>`. A worker sleeps at zero replicas; the activator starts it when a connection for its host arrives and stops it again after `idleTimeout`. Needs `ingress.mode: gateway`. With `tls.source: existingSecret` the certificate must cover every worker host. |
| workers.persistence.size | string | `""` | Size of each worker's home volume; empty uses `persistence.size`. |
| workers.persistence.storageClass | string | `""` | StorageClass of the workers' volumes; empty uses `persistence.storageClass`. |
| workers.ssh.publicKey | string | `""` | Optional. Public key line of the key the session's own pod logs in to its workers with, for `ssh <name>` and `rex -S <name> run` from inside the session. Authorized on the workers only. Empty: the session's pod cannot reach its workers. |
| workers.ssh.secret.key | string | `"id_ed25519"` | With `existingSecret`: the key in the Secret. With `externalSecrets`: the property of the remote key. |
| workers.ssh.secret.name | string | `""` | With `existingSecret`: the Secret holding the private key of `publicKey`; empty uses `mooring-<session>-workers`. |
| workers.ssh.secret.remoteKey | string | `""` | Required with `externalSecrets` and a `publicKey`: the remote key. |
| workers.wakeTimeout | int | `300` | Seconds a connection waits for a sleeping worker to start. |
