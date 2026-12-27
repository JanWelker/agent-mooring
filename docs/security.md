# Security

This page describes who and what agent-mooring trusts, which controls the
chart and the image apply, and what each control does not do. Read it before
you give a session a token, cluster access or network access. To report a
vulnerability, see the [security policy](../SECURITY.md).

## What a session is

A session is a pod where a coding agent can run any shell command as user
`agent` (uid 1000). Whoever has an SSH key listed in `ssh.authorizedKeys` has
the same shell. Everything below follows from one assumption: **the agent
can be made to do things you did not intend**. A repository file, a web page
or an MCP server can carry instructions that the model follows.

So the controls limit what the pod has, not what the agent promises to do:
which tokens are mounted, what the service account may touch, which hosts the
network policy lets the pod reach, and what is on the volume.

## Trust boundaries

```mermaid
flowchart LR
  subgraph outside["Outside the cluster: untrusted"]
    user["You, with an SSH key"]
    attacker["Anyone on the internet"]
    vendors["Anthropic, GitHub, MCP servers<br/>other hosts"]
  end
  subgraph cluster["Cluster: trusted, assumed not compromised"]
    gw["Gateway or LoadBalancer<br/>or kubectl port-forward"]
    api["Kubernetes API"]
    subgraph pod["Pod: the agent runs here as uid 1000"]
      tls["tls sidecar<br/>no shell"]
      sshd["sshd<br/>public keys only"]
      agent["Agent session<br/>can run any command"]
      fetch["fetch init container"]
    end
    pvc[("PVC<br/>login, clones, state<br/>no tokens")]
    sec[/"Secrets<br/>module tokens"/]
    net{{"Network policy"}}
  end
  user -- "SSH over TLS" --> gw
  attacker -. "blocked without a key" .-> gw
  gw --> tls --> sshd --> agent
  agent --> pvc
  sec -- "mounted as files" --> agent
  agent -- "ServiceAccount token<br/>only if rbac.access is not none" --> api
  agent --> net --> vendors
  fetch --> net
```

| Boundary | What crosses it | What guards it |
| --- | --- | --- |
| Internet to pod | SSH | Public keys only, no root login, TLS in `gateway` mode, the network policy's ingress rule |
| Pod to the rest of the cluster | Network traffic, Kubernetes API calls | The network policy, and the ServiceAccount's Role |
| Pod to the internet | Downloads, GitHub, Anthropic, MCP servers | The network policy's egress rules, and your tokens' scopes |
| Image to pod | Code that runs as the agent | Signed images, pinned and verified downloads |
| Agent to the host | A container escape | The pod security settings; the cluster's own hardening |

Out of scope: a compromised node, kubelet, CNI or cluster admin; isolation
between modules in one pod (a disabled module is not started or configured,
but its files may be in the image); and several people sharing one session,
who share one shell.

## Threats and controls

| Threat | Control | Limit |
| --- | --- | --- |
| Someone connects to SSH | Public-key login for `agent` only. Password and keyboard-interactive login are off. In `gateway` mode, TLS ends in the `tls` sidecar, which is a static binary without a shell. The sidecar serves at most 64 connections at once and frees a slot a few seconds after either side closes. Its liveness probe restarts it when no slot is free. sshd exempts loopback from its per-source penalties, because every client behind the sidecar comes from `127.0.0.1` | Many open connections from one client still fill the slots until the restart, which ends every connection. In `loadBalancer` mode sshd faces the network directly. Restrict the sources with `ingress.loadBalancer.sourceRanges` |
| A stolen SSH key | Remove it from `ssh.authorizedKeys` and upgrade. sshd reads the keys from the read-only ConfigMap mount, never from the home volume, and a changed ConfigMap restarts the pod | Until the pod restarts, an open connection stays open |
| The agent adds an SSH key or a login script for itself | sshd reads `authorized_keys` only from `/etc/mooring/ssh/authorized_keys`, which the agent cannot write, and does not run `~/.ssh/rc` (`PermitUserRC no`). A key added by hand in the pod does not work; every key must be in `ssh.authorizedKeys` | None known |
| The agent pushes to a protected branch or merges a PR | Deny rules in the managed settings, as a guard | See [Deny rules](#deny-rules). Branch protection is the real control. The rules are Claude Code's: with the `opencode` harness the chart sets none |
| Someone connects to the OpenCode server | It listens on loopback only, and the chart opens no port for it. A client comes in through an SSH port forward, so through your SSH key, and then needs the server's password or a one-time pairing link | With `modules.opencode.https.enabled` the password is the only control. See [The OpenCode server](#the-opencode-server) |
| The agent leaks or misuses a token | Tokens are Secrets mounted as files, never copied to the volume or the env file | The agent can read the file. See [Tokens](#tokens) |
| The agent reaches hosts it should not | Network policy | See [Network policy](#network-policy) |
| The agent changes the cluster | `rbac.access: none` by default, namespaced Roles only | See [RBAC](#rbac) |
| A bad image or download | Signed images, pinned tools, verified downloads | See [Supply chain](#supply-chain) |
| A client wakes a worker, or keeps it awake | The activator wakes a worker for any connection that names its host, and a hold keeps one up. Neither gives a shell | See [Workers](#workers). Anyone who can reach the Gateway can cost you a pod's resources, and no more |
| A malicious MCP server or plugin | You choose them: `modules.mcp.servers`, and plugins from the image | An MCP server runs with the agent's rights and network. Add its host to `extraEgress` only if you trust it |

## Deny rules

The `claude-code` module writes Claude Code's managed settings to
`/etc/claude-code/managed-settings.json`. Managed settings sit above the
user's own Claude Code settings. Among other things they hold `permissions`:
an `allow` list of read-only commands (`kubectl get`, `gh pr view`,
`argocd app get` and similar) and a `deny` list.

The `deny` list stops these:

- `gh pr merge` in any form, and `--admin`.
- `gh api` calls that `PUT` to a merge path, the `mergePullRequest` GraphQL
  mutation, and anything that touches `git/refs/heads/main`.
- `git push` (also `git -C <dir> push` and `git -c <k=v> push`) that names
  `main`, including `HEAD:main` and `:refs/heads/main`, that forces
  (`--force`, `--force-with-lease`, `-f`) or that uses a `+` refspec.
- `kubectl delete namespace` and `kubectl delete ns`.

These rules are a guard, not a boundary. Claude Code matches each rule
against the command text it is about to run. A rule catches the usual spelling
and nothing else. It does not catch:

- `git` or `gh` called by a path, through `sh -c`, an alias, a shell
  variable or a script that does the push;
- a push to a branch that is not literally `main`, such as `master` or a
  renamed default branch;
- a refspec built from variables;
- any command that runs outside Claude Code's Bash tool, such as one you or a
  script type into the shell.

The control that holds is branch protection on every repository the token
can write to: a ruleset that requires a pull request and the status checks,
and forbids force pushes. Set it up on GitHub. Without it, the deny rules
are the only barrier, and they are weak.

You can extend the list with `modules.claude-code.settings`. A list you give
replaces the default list, so copy the defaults you want to keep.

## The OpenCode server

With the `opencode` module the pod runs an HTTP server that can run commands
as `agent`. Three things stand between it and a client:

- It listens on `127.0.0.1`. The module writes that address on every start,
  and the chart adds no Service port and no ingress rule: the pod's ingress
  stays TCP 2222.
- You reach loopback through `ssh -L`, which sshd allows
  (`AllowTcpForwarding local`). That needs a key in `ssh.authorizedKeys`.
- Every request needs the server's password. OpenCode generates it and keeps
  it in `~/.config/opencode/service.json` on the home volume. A browser or
  the desktop app gets in with a one-time link from `opencode pair`, which
  only someone logged in to the pod can make.

`modules.opencode.https.enabled` removes the second of the three. In
`gateway` mode the `tls` sidecar then passes a connection that asked for
HTTP/1.1 in its TLS handshake (ALPN), or asked for nothing and did not open
with `SSH-`, on to the server, and every other connection to sshd, so the server answers at `https://<session>.<domain>`.
Anyone who can reach the Gateway can send it requests, and only the password
stands in the way: 256 random bits, with no limit on the rate of attempts
and no second factor. The password and a pairing link still come over SSH.
Leave the option off unless you need a client that cannot forward a port.

Limits: the agent can read the password, as it can read everything on the
home volume, and every process in the pod can reach loopback. The password
is not rotated for you. `opencode pair --remote` publishes the server through
a tunnel service on the internet; `networkPolicy.type: cilium` blocks that,
a plain NetworkPolicy does not. The chart's deny rules do not exist for
OpenCode: set its `permission` rules in `modules.opencode.config`, and
protect your branches. Details are in the
[module's README](../modules/opencode/README.md#security).

## Tokens

Each module that needs a token (`github`, `argocd`) mounts a Secret at
`/var/run/secrets/mooring/<module>/token`. The token is on a volume the
kubelet fills from the Secret. It is never written to the PVC, the env
file `/tmp/mooring/env`, or `~/.gitconfig`. The `gh` and `argocd` wrappers
and git's credential helper read the file on every call and pass the token
to the real program only in that process's environment.

This protects the volume and the snapshots. It does not hide the token from
the agent. The file is group-readable by gid 1000, so any command the agent
runs can read it. Treat the token as the agent's own credential:

- Use a fine-grained GitHub token limited to the repositories the session
  needs, with the least rights, and expiry.
- One token per session. Do not reuse a personal token.
- Rotate on a schedule. See [Operations](operations.md#token-rotation).

### MCP credentials and the ConfigMap

`modules.mcp.servers` and `modules.claude-code.settings` are rendered into the
plain ConfigMap `mooring-<session>` (and are in the Helm release and your
GitOps repository). They must not hold secrets: an `Authorization` header in
`servers` or `env.ANTHROPIC_API_KEY` in `settings` is readable by every
container that mounts `/etc/mooring`, and by anyone who may read ConfigMaps
in the namespace.

For an MCP server that needs a credential, list the variable in
`modules.mcp.secretEnv` and refer to it as `${NAME}` in `servers`, for
example `headers: {Authorization: "${DOCS_AUTH}"}`. The value comes from the
module's Secret, one key per name (`modules.mcp.secret`, or an ExternalSecret
with `secret.remoteKey`, like the other modules). Each is a file under
`/var/run/secrets/mooring/mcp/`. The session starter exports them to the
Claude Code process only: they are not in the env file, not in the container
environment of sshd or other logins, and not on the PVC. The agent can still
read the files and the Claude Code process environment, as with any token.
The files are read when Claude Code starts; restart it after a rotation.
`secretEnv` is empty by default.

Claude Code's own login is not a token of this kind. Claude Code stores it
on the volume. Treat the PVC and its snapshots as holding that login.

## SSH host keys

By default sshd's host keys are generated once into `~/.ssh/host/` on the
PVC, owned by the session user, so anything that can write the volume can
replace them. Set `ssh.hostKeys.existingSecret` to a Secret with the keys
`ssh_host_ed25519_key` and `ssh_host_ecdsa_key` (OpenSSH private key format,
both required) to keep them off the volume. The Secret is mounted read-only
at `/var/run/secrets/mooring-ssh-host-keys`. Because the mount is
group-readable through fsGroup, which sshd refuses for a private key, the
entrypoint copies the keys with mode 0600 to `/dev/shm/mooring/host-keys`
(tmpfs, not persisted, falling back to `/tmp/mooring/host-keys` when that is
not writable) and generates nothing. The agent can still read its own host
key, as it runs sshd. Rotate by updating the Secret and restarting the pod.

## Network policy

`networkPolicy.type` picks how the pod's traffic is limited. The pod's
ingress is TCP 2222 only. Egress is DNS plus what the enabled modules and
`extraEgress` name.

| Type | What it creates | What it does |
| --- | --- | --- |
| `cilium` | A `CiliumNetworkPolicy` | Egress by host name (`toFQDNs`) for each module's hosts. Ingress on 2222 from the Gateway (`ingress` entity) in `gateway` mode, from `world` (or only `ingress.loadBalancer.sourceRanges`) in `loadBalancer` mode and from the cluster in `none` mode. A rule for the kube-apiserver when `rbac.access` is not `none` |
| `kubernetes` | A `NetworkPolicy` | DNS to the kube-dns pods (`networkPolicy.dns.to`), and the union of the modules' egress ports (at least TCP 443 and 22) **to any address** less `networkPolicy.exceptCIDRs`. Ingress on 2222 from anywhere, or only from `ingress.loadBalancer.sourceRanges` in `loadBalancer` mode |
| `none` | Nothing | The pod's traffic is limited only by what else in your cluster applies |

A plain NetworkPolicy cannot match host names. So with `kubernetes`, the pod
can open TCP 443 and 22 to any address: the internet and every cluster
service on those ports. It cannot tell the Gateway from another pod. Use
`cilium` when you need host names. With `kubernetes`, the host names in
`extraEgress` only open their ports.

What `kubernetes` can limit:

- **DNS.** By default DNS goes only to the pods labelled `k8s-app: kube-dns`
  in `kube-system`, which is what CoreDNS has on most clusters. If your
  resolver has other labels, set `networkPolicy.dns.to` to other
  NetworkPolicy peers. With a node-local DNS cache, the pod sends DNS to an
  address on its node, which a pod selector does not match: set
  `networkPolicy.dns.to` to an `ipBlock` for that address, or to `[]` to
  allow DNS to any address as before.
- **Cluster addresses.** `networkPolicy.exceptCIDRs` takes IPv4 CIDRs the
  egress on 443, 22 and the modules' ports may not reach. Put in the pod,
  Service and node CIDRs and `169.254.0.0/16` (the cloud metadata service),
  and the pod can no longer reach other in-cluster services on those ports.
  The rule then allows `0.0.0.0/0` less these, so no IPv6 destination. It
  also covers `extraEgress` ports, so an `extraEgress` host inside these
  ranges is unreachable. With `rbac.access` not `none`, TCP 6443 stays open
  to any address for the Kubernetes API. If your API server answers on 443
  at an address in these ranges, leave that address out.
- **SSH sources.** In `loadBalancer` mode, `ingress.loadBalancer.sourceRanges`
  sets `loadBalancerSourceRanges` on the Service and the same CIDRs in the
  policy's ingress rule. The Service then uses `externalTrafficPolicy: Local`,
  so the pod sees the client's address and not a node's.

A network policy works only if the cluster's CNI enforces it. If it does
not, the objects exist and do nothing.

In `cilium` mode the Argo CD module adds a rule for the `ingress` entity on
443. A server behind a Cilium Gateway in the same cluster resolves to that
entity, which a host-name rule never matches. The rule opens every host name
on the cluster's Gateways, not only the Argo CD server. Cilium also checks
the caller's egress against the Gateway's backend, so a second rule names the
Argo CD server pods (`modules.argocd.backend`).

## RBAC

`rbac.access` sets what the pod's ServiceAccount can do. The chart creates a
namespaced Role and RoleBinding, never a ClusterRole.

| `rbac.access` | Token mounted | Rights in the release namespace |
| --- | --- | --- |
| `none` (default) | No | None |
| `read` | In the `agent` container | `get`, `list` and `watch` on pods, pod logs, services, endpoints, configmaps, events, PVCs, ServiceAccounts, workloads (Deployments, StatefulSets, DaemonSets, ReplicaSets, Jobs, CronJobs), Ingresses, NetworkPolicies and Gateway API routes |
| `write` | In the `agent` container | The same, plus `create`, `update`, `patch` and `delete` on pods, pod logs, services, endpoints, configmaps, events, PVCs, workloads and Ingresses, and `create` on `pods/exec` and `pods/portforward`. NetworkPolicies, HTTPRoutes, TLSRoutes and ServiceAccounts stay read-only |

The pod never automounts a token. When `rbac.access` is not `none`, the
chart projects the ServiceAccount token, `ca.crt` and `namespace` into the
`agent` container only, at the usual
`/var/run/secrets/kubernetes.io/serviceaccount`, so `kubectl` in the session
works as before. The `fetch`, `tls` and `background` containers have no token.

The Role never names Secrets. Know the limits:

- `read` shows ConfigMaps and pod specs, including environment values that
  other pods in the namespace set in plain text.
- `write` cannot change NetworkPolicies, routes or ServiceAccounts, but it
  still administers the namespace's workloads. It can create pods and
  workloads with any labels and any ServiceAccount in the namespace, and such
  a pod can mount any Secret there and runs outside the session's network
  policy, which selects the session pod by its labels. It can exec into and
  port-forward to every pod in the namespace, including other sessions, and
  read their token files. It can patch its own StatefulSet. It can create an
  Ingress, which an ingress controller may publish.
- So give each session with `write` its own namespace, and enforce the Pod
  Security `restricted` level on that namespace, so the pods the agent
  creates cannot run privileged, mount host paths or run as root:

  ```bash
  kubectl label namespace <namespace> pod-security.kubernetes.io/enforce=restricted
  ```

  The session pod meets `restricted`.
- With `rbac.create: false`, you create a ServiceAccount named
  `mooring-<session>` yourself and own its rights.
- With `rbac.create: false` and `rbac.serviceAccountName`, the pod runs as
  that existing ServiceAccount. Use it when the cluster already binds a role
  to a ServiceAccount, for example a cluster-wide read role, or when network
  policies select the pod by its ServiceAccount. `rbac.access` then only
  decides whether the token is mounted (`none` mounts no token).

## Supply chain

**Images.** The release workflow builds both images on native runners,
tests and scans the exact digest, and only then signs and tags it. The Trivy
gate scans the amd64 and the arm64 image and fails the release on a fixable
CRITICAL finding, and for the tls-proxy image on a fixable HIGH one. CI runs
`govulncheck` on the Go code and scans the tls-proxy image as well. A weekly rebuild picks
up base package fixes. Images and chart are signed with cosign, keyless, from
the repository's workflow. The images carry an SBOM and a vulnerability
attestation. How to verify all of it is in [Releases](release.md#verifying-images-and-chart).
Pin your install to the digest the signature covers; the packaged chart does
this for you. A registry tag is not immutable: the refusal to retag lives in
the release workflow, not in GHCR. So verify with cosign against the identity
`release.yml@refs/heads/main`, or pull by digest, instead of trusting a tag.

**What the image contains.** Wolfi packages, the tools in `tools/` and the
module payloads. A license check in CI fails on a license outside the allow
list and on any baked file. The public image holds no Claude Code, OpenCode,
Rex or Claude Agent SDK.

**Build-time downloads.** Each tool in `tools/*.yaml` is checked against a
checksum or a signature that the build downloads from the vendor over HTTPS.
The repository holds no hashes. So the check shows that the file is what the
vendor published, not that the vendor was not compromised. The EGM plugin is
checked against a pinned commit. OpenAPPA is checked against its release's
`SHA256SUMS`. Renovate proposes every version change as a pull request.

**Fetched binaries.** The pod downloads what the image may not contain, and
OpenCode, which is too large for it:

| Software | Verification at start | Trust root |
| --- | --- | --- |
| Claude Code | The release manifest's GPG signature must verify and its primary key must equal the fingerprint in the image. Then the binary's sha256 must equal the manifest's entry for this architecture | Anthropic's signing key, with the key and fingerprint fixed in the image at build |
| Rex | The archive's sha256 must equal the value pinned in the image | The release API response at image build time |
| OpenCode | The archive's sha256 must equal the value pinned in the image | The GitHub release's `SHA256SUMS` at image build time |

A failed check keeps the pod in `Init`, and nothing unverified is installed.
The files live on the home volume, which the agent can write, so the checks
run again on every start: the cached binary must still match the pinned
archive sha256 (Rex, OpenCode), or the stored manifest must still carry a valid
signature from the pinned key and the binary must match it (Claude Code). A
cached version that fails is deleted and downloaded again. Because the trust
root is in the image, a file the agent replaced or a version directory it
created in advance does not pass. A cache written by an image before this
check has no stored archive or signature and is downloaded once more.
`fetch.mirror` redirects the download, not the trust. The value
`modules.claude-code.signingKeyFingerprint` exists for tests. Leave it at
its default; changing it changes which key you trust.

**Commands on the home volume.** `~/.local/bin` is on the home volume. The
image's `PATH` holds only the system directories. The start-up scripts
(`mooring-fetch`, `mooring-entrypoint`, `mooring-background`, the module
scripts they run, `mooring-session-start`) start with `#!/bin/bash`, set
`PATH` to the system directories and start sshd by its path, and the probes
run `/bin/bash`. Login shells, tmux and Rex panes and the harness session
add `~/.local/bin` after the system directories: `claude`, `opencode`, `rex`,
`clappa` and what you install there still run, but a file there cannot replace a
system command such as `bash`, `gpg` or `sshd`. Files the programs read
from the home directory, such as `~/.bashrc` in login shells and panes, are
not covered by this.

## Workers

With `workers.names`, the session has more pods, and an activator that wakes
and stops them. [Workers](workers.md) explains how they work. This section
lists what they change.

**Same trust as the session.** A worker runs the agent with the session's
module tokens, the session's ServiceAccount (so the same `rbac.access`) and
the session's `ssh.authorizedKeys`, and it has the same network egress. A
compromised worker is a compromised session: it can read every token the
session has. Add a worker only for work you would give the session itself. A
worker has its own volume, so its Claude Code login and clones are not shared.
With `rbac.access: write`, the agent can also scale the workers' StatefulSets
by hand, because it may patch StatefulSets.

**The activator's rights.** The activator has its own ServiceAccount and Role.
The Role allows `get` and `patch` on `statefulsets/scale`, only for the named
workers. It cannot read a Secret or a pod, change a StatefulSet's template, or
touch anything else in the namespace. The pod never automounts a token; the
chart projects the token, `ca.crt` and `namespace` into the activator
container, which reads the token on every call. The container has the same
hardening as every other, and the image is the distroless `tls-proxy` image.
The activator holds no certificate and no SSH key. It reads the TLS
ClientHello of a connection and passes the bytes on, so it sees the server
name and does not decrypt the rest.

**Waking is not authenticated.** The activator wakes a worker for any
connection with that worker's server name, before anyone has logged in. SSH
authenticates after that, at the worker. So whoever can reach the Gateway, or
the activator's Service, can wake a worker and hold a connection open until
sshd closes it. This costs the worker's resources and nothing more. The
activator closes a connection with an unknown name or no name, waits at most
10 seconds for the ClientHello and serves at most `ACTIVATOR_MAX_CONNECTIONS`
(256) connections at once.

**The hold port is not authenticated.** `POST /hold/<name>` on port 8080 is
plain HTTP with no key. A hold sets the time of last use of that worker to
now. It does not wake a sleeping worker, and it does nothing else. Anyone who
can reach the port can keep a worker awake. The network policy lets only the
workers' pods, and the kubelet's probes, reach it. With `networkPolicy.type:
none`, or on a cluster that does not enforce policies, any pod in the cluster
can.

**The dispatch key.** `workers.ssh.publicKey` is authorized on the workers
only, never on the session's own pod, and the key is for nothing else. The
private half is a Secret mounted read-only into the session's `agent`
container; the entrypoint copies it with mode 0600 to a tmpfs path, because
`ssh` refuses a group-readable key. The agent can read it, as it can read a
token. The workers' hosts are reachable through the Gateway, so a stolen key
works from outside the cluster too. Rotate it by creating a new pair, changing
the value and the Secret, and restarting the session's pod. A worker has no
key for the other workers.

**No certificate check on the in-cluster path.** From the session's pod,
`openssl s_client` does not verify the TLS certificate of the worker, because
the connection goes to the activator's Service name and TLS is only the
envelope the activator routes by. `ssh` checks the worker's host key and
accepts it at the first connection. A first connection that something
intercepted is trusted from then on. Set `ssh.hostKeys.existingSecret` to
give the workers fixed host keys, and add them to `~/.ssh/known_hosts` of the
session if this matters to you.

**Network policy.** With `networkPolicy.type` not `none`, the chart creates a
policy for the workers and one for the activator:

| Pods | In | Out |
| --- | --- | --- |
| Workers | TCP 2222 from the activator only, so nothing else, not even the session's pod, reaches a worker's sshd | What the session's pod may reach, and TCP 8080 to the activator |
| Activator | TCP 2222: with `cilium`, from the Gateway (`ingress` entity) and from the session's pod when `workers.ssh.publicKey` is set; with `kubernetes`, from any source. TCP 8080 from the workers (and the kubelet's probes) | DNS, the workers on 2222 and the Kubernetes API |
| Session's pod | As before | Also TCP 2222 to the activator, when `workers.ssh.publicKey` is set |

## Pod hardening

Every container runs as uid 1000 with a read-only root file system, all
capabilities dropped, no privilege escalation, `runAsNonRoot` and the
default seccomp profile. `enableServiceLinks` is off, and the ServiceAccount
token is mounted only into the `agent` container and only when `rbac.access`
asks for it. The activator is the one other pod with a token, its own. The `fetch` init container mounts the home volume and `/tmp`,
no module token. sshd allows only
`agent`, only with the keys of `ssh.authorizedKeys` (read from the
read-only ConfigMap mount), only local port forwarding, no agent or X11
forwarding, and no `~/.ssh/rc`.

The writable places are the volume at `/home/agent`, `/tmp`, `/run/mooring`
and `/dev/shm`. Everything under `/opt/mooring` is read-only.
