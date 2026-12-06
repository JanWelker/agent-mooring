# agent-mooring

> A mooring keeps a boat where you left it. This one is for coding agents.

Laptops sleep, terminals close, and the agent that was halfway through a
refactor goes down with them. Tie it up in your cluster instead: it stays
afloat through restarts, keeps its conversation, and is still there in the
morning, wherever you row out to it from. No knots required.

A container image and Helm chart that run [Claude Code](https://code.claude.com)
as a long-running agent on Kubernetes. One release is one session: a pod with
Claude Code in tmux or [Rex](https://www.superlogical.com/rex), reachable over SSH through a Gateway API `TLSRoute` and
from claude.ai/code through Remote Control.

```text
ssh -> openssl s_client -> :443 Gateway (TLS passthrough, SNI <session>.ssh.wlkr.ch)
    -> Service :2222 -> tls sidecar (tls-proxy, cert-manager certificate) -> sshd 127.0.0.1:2223
```

| Artifact | Reference |
| --- | --- |
| Image | `ghcr.io/janwelker/agent-mooring:<claude-code-version>[-<build>]` (amd64, arm64) |
| TLS sidecar | `ghcr.io/janwelker/agent-mooring-tls-proxy:<same tag>` (amd64, arm64) |
| Chart | `oci://ghcr.io/janwelker/charts/agent-mooring` |

A release workflow checks npm every hour. Each new Claude Code version gets an
image tagged with that version and a chart whose `appVersion` is that version,
so an instance only ever bumps the chart version. A change to `Dockerfile`,
`rootfs/`, `cmd/` or `chart/` merged to `main` is released at once as a new
build of the current version, `<version>-2`, `-3` and so on; no tag is ever
pushed twice.

The images are pushed by digest and tagged only after a smoke test and a Trivy
scan that fails on any fixable CRITICAL finding; fixable HIGH and CRITICAL
findings are listed in the release notes. Both images carry SLSA provenance and
an SBOM, and images and chart are signed with cosign, keyless:

```bash
cosign verify ghcr.io/janwelker/agent-mooring:<tag> \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github.com/JanWelker/agent-mooring/\.github/workflows/release\.yml@'
```

## Image

[Wolfi](https://github.com/wolfi-dev), uid/gid 1000 (`agent`), home `/home/agent`. Works with
`readOnlyRootFilesystem`; the writable paths are `$HOME` and `/tmp`, plus
`/dev/shm/agent` as `XDG_RUNTIME_DIR`: Claude Code refuses to put its
cross-session messaging sockets under a directory that `fsGroup` made
shared-writable without the sticky bit.

| Contents | |
| --- | --- |
| Claude Code | native binary, `/usr/local/bin/claude`, auto-updater off |
| Shell | openssh-server, tmux, git, gh, jq, ripgrep, rsync, python3, less |
| Node.js | `node`, `npm`, `npx` for MCP servers; `claude-agent-acp`, also as `claude-code-acp` |
| Cluster | kubectl, helm, argocd, cilium, bao |
| Guardrails | [`appa`](https://github.com/archestra-ai/OpenAPPA), the OpenAPPA CLI |
| Plugins | The pinned [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model) release, installed on start with `egm.enabled` |

The build verifies every download: Claude Code against its release manifest,
whose GPG signature must come from Anthropic's
[release signing key](https://code.claude.com/docs/en/setup#binary-integrity-and-code-signing)
(fingerprint pinned in the `Dockerfile`), and each CLI against the checksum
file its project publishes.

The entrypoint ([`entrypoint.sh`](rootfs/usr/local/bin/entrypoint.sh)) runs on
every start and is idempotent:

1. Generates SSH host keys once under `~/.ssh/host`.
2. Copies `authorized_keys` from `/etc/agent-mooring/authorized_keys`.
3. With a GitHub token: git's credential helper set to `gh`, the git identity from the token's
   user, and a one-time clone of each of `AGENT_REPOS` (space-separated) into `~/<name>`;
   existing clones are never pulled or reset, the agent owns them. A failed
   clone is logged and skipped.
   With `AGENT_SKILLS_REPO` too: clones it to `~/.claude/skills` (a non-git
   directory there is moved to `~/.claude/skills.local-<timestamp>`, never
   deleted), or fast-forwards an existing checkout; a pull that cannot
   fast-forward is logged and left alone. Network steps run under `timeout`,
   so sshd always starts.
4. Merges `/etc/agent-mooring/mcp.json` into `~/.claude.json`, removing servers
   the chart set before and no longer lists (tracked in
   `~/.claude/agent-mcp-servers.json`). Marks `$HOME` and each cloned
   repository trusted there, so Claude does not ask on every start; Claude
   never saves an answer given in `$HOME` itself.
5. With `AGENT_APPA=true`: runs `appa plugin install claude-code` for the
   image's `appa` version when that version is not deployed yet. It writes
   OpenAPPA's hooks to `~/.claude/settings.json`, the `appa` MCP server, the
   `appa-guide` skill (excluded from git in the skills checkout), the policy in
   `~/.config/appa`, and the runtime and `clappa` under `~/.local`; an
   existing policy is kept. A set `appa.policy` then replaces the policy when
   it loads. Turned off again, `appa plugin remove claude-code`
   drops the registration and keeps the policy.
   With `AGENT_EGM=true`: adds the `egm` marketplace from
   `google/elephant-goldfish-model` at the image's `AGENT_EGM_VERSION` tag and
   installs `egm@egm`, when that version is not installed yet. A marketplace
   cannot change its ref in place, so a new version removes and adds it again.
   `~/.claude/agent-egm` records what the chart installed; turned off, the
   marketplace and plugin are removed only when that file exists.
6. Writes the container environment to `/tmp/agent/env`, which login shells
   source, since sshd does not pass it on.
7. Starts session `main` in tmux, or with `AGENT_MULTIPLEXER=rex` in a Rex
   server (after [`agent-rex-install`](rootfs/usr/local/bin/agent-rex-install)
   fetched the pinned build into `~/.local`; a failed download falls back to
   tmux), with
   `claude --remote-control claude-<session> --continue`, in the repository
   directory when there is exactly one repository, otherwise in `~`.
   [`agent-claude`](rootfs/usr/local/bin/agent-claude) restarts Claude
   whenever it exits, backing off up to 5 minutes when it keeps failing.
   With `AGENT_APPA=true` it runs `clappa` instead, which turns the hooks on;
   if `clappa` is missing it does not start Claude unprotected.
8. Execs `sshd -D` on `127.0.0.1:2223` with a config generated in `/tmp/agent`.

An SSH login without a command attaches `main`; a login with a command runs it,
so `scp`, `rsync`, `sftp` and ACP work.

The chart runs [`tls-proxy`](cmd/tls-proxy/main.go) as a native sidecar from
its own image, a static Go binary on distroless `static`, so the one container
reachable from outside the pod carries no shell and no packages. It terminates
TLS on :2222 with the session's certificate and forwards to sshd. It re-reads
the certificate every minute, so a renewal reaches the next handshake; open
connections keep running. It serves at most 64 connections at once and closes the rest on accept
(`TLS_MAX_CONNECTIONS`), so a flood of handshakes on the public hostname
cannot exhaust the sidecar's memory.

## Chart values

| Value | Default | Meaning |
| --- | --- | --- |
| `session` | required | DNS label. Resources are `claude-<session>`; SSH host `<session>.<ssh.domain>` |
| `repos` | `[]` | `owner/name` list, each cloned once into `~/<name>`. One PAT covers all. Empty (and no `repo` or `skills.repo`): no PAT, no clone, no GitHub egress |
| `skills.repo` | `""` | `owner/name` of the shared skills repository, cloned to `~/.claude/skills` and fast-forwarded on start and at each session start. Its root has the layout of `~/.claude/skills`. The PAT must cover it; set alone, it still gets the PAT and GitHub egress |
| `skills.ref` | `main` | Branch cloned. A changed value is checked out on the next start, unless the checkout has local changes |
| `repo` | `""` | Deprecated alias: appended to `repos`, duplicates dropped |
| `image.digest` | `""` | `sha256:...` manifest digest appended to the tag. The release workflow sets it in the published chart, so a re-pushed tag is pulled again despite `IfNotPresent` |
| `image.repository` | `ghcr.io/janwelker/agent-mooring` | |
| `image.tag` | `""` | Empty: the chart's `appVersion` |
| `image.pullPolicy` | `IfNotPresent` | |
| `kubernetes.access` | `none` | `none`: own ServiceAccount, no token. `read`/`write`: `claude-reader`/`claude-writer` with a token |
| `argocd.enabled` | `false` | Mounts the Argo CD token and sets `ARGOCD_SERVER`, `ARGOCD_OPTS=--grpc-web` |
| `argocd.server` | `argo-grpc.infra.k8s.wlkr.ch` | |
| `argocd.gateway` | `true` | Egress to the `ingress` entity on 443, for a server behind a Cilium Gateway in this cluster. Set `false` for one outside it |
| `argocd.backend` | `{namespace: argocd, labels: {app.kubernetes.io/name: argocd-server}, port: 8080}` | The Argo CD server pod behind that Gateway; empty `namespace` omits the rule |
| `ssh.authorizedKeys` | `[]` | Public key lines |
| `ssh.gateway` | `apps-gateway`/`kube-system`/`ssh` | `TLSRoute` parent: name, namespace, sectionName |
| `ssh.domain` | `ssh.wlkr.ch` | |
| `tls.existingSecret` | `""` | A `kubernetes.io/tls` Secret in the namespace to serve instead of a per-session certificate, for example one `*.<ssh.domain>` wildcard for all sessions; no `Certificate` is created, and the session name stays out of certificate transparency logs |
| `tls.issuerRef` | `letsencrypt-prod`, `ClusterIssuer` | Issuer of the `claude-<session>-tls` certificate the sidecar serves when `tls.existingSecret` is empty |
| `tls.image.*` | `ghcr.io/janwelker/agent-mooring-tls-proxy`, tag and digest as `image.*` | The TLS sidecar image |
| `acp.enabled` | `false` | Opens npm registry egress for ACP clients |
| `multiplexer` | `tmux` | `rex` runs the main session in a Rex server instead. Rex is proprietary with no redistribution terms, so the image carries only the pinned build's URL and checksum and the pod downloads it from `blob.superlogical.com` on start. Rex has no in-terminal attach: open the session from a Rex client with `rex hosts add <session> ssh://agent@<session>.<domain>`; a plain `ssh` gets a shell. Sessions are not restored across pod restarts, as with tmux |
| `appa.enabled` | `false` | Protects the main session with [OpenAPPA](https://openappa.com): installs its Claude Code plugin on start and runs Claude under `clappa`. Only that session is gated; ACP and `claude` started by hand are not. Run `/appa-guide` in it once to tune the policy |
| `appa.policy` | `""` | Root OpenAPPA policy (`appa.toml`). When set, it replaces `~/.config/appa/appa.toml` on start if it loads, keeping the old file as `appa.toml.bak`; one that does not load leaves the current policy. Changing it restarts the pod. Empty leaves the policy on the PVC |
| `egm.enabled` | `false` | Installs the [Elephant-Goldfish Model](https://egm.dev) plugin (`egm@egm`) on start, at the release pinned in the image, and opens GitHub egress. Its skills run as `/egm:egm-brainstorm`, `/egm:egm-draft`, `/egm:egm-review` and so on. Turned off, it is removed again |
| `mcpServers` | `{}` | User-scope MCP servers, `.mcp.json` format, merged into `~/.claude.json` on start. A server removed here is removed there; servers added by hand are kept |
| `extraEgressFQDNs` | `[]` | `[{matchName: host, port: 443}]` or `[{matchPattern: "*.host"}]` |
| `settings` | `{}` | Merged over the default `managed-settings.json` |
| `claudeMd` | `""` | Managed `CLAUDE.md` for every session in the pod |
| `persistence.existingClaim` | `""` | Use this PVC instead of creating `claude-<session>` |
| `persistence.size` | `20Gi` | |
| `persistence.storageClass` | `rook-ceph-block` | |
| `resources` | 500m/2Gi, limit 8Gi | |
| `secretStore` | `openbao`, `ClusterSecretStore` | External Secrets store |
| `extraEnv` | `[]` | Extra container env |
| `nodeSelector`, `tolerations`, `affinity` | empty | |

[`values.schema.json`](chart/agent-mooring/values.schema.json) validates every
value. Secrets come from the store, without the `kv/` prefix:

| Secret | Key | When |
| --- | --- | --- |
| `claude-<session>-github` → `github-token` | `claude-<session>/github`, property `token`; one PAT for all repositories | `repos`, `repo` or `skills.repo` set |
| `claude-<session>-argocd` → `argocd-token` | `claude-<session>/argocd`, property `token` | `argocd.enabled` |

The tokens are files under `/var/run/secrets/agent-mooring`, not environment
variables. `gh`, git's credential helper and `argocd` are wrappers that read
them on every call, so a rotated token takes effect without a restart: once
the ExternalSecret refreshes (hourly, or at once with
`kubectl -n claude-agents annotate externalsecret claude-<session>-github force-sync=$(date +%s) --overwrite`),
the kubelet updates the file within a minute or two. A login shell also
exports `GH_TOKEN` and `ARGOCD_AUTH_TOKEN` as of its start, for other tools.

### Managed settings

The chart's [defaults](chart/agent-mooring/templates/_helpers.tpl) turn on
Remote Control for every session, drop commit and PR attribution, allow
read-only `kubectl`, `gh pr checks` and `argocd app get`, and run a
SessionStart hook that tells Claude which GitHub user, cloned repositories, Kubernetes access and
Argo CD server it has. `settings` merges over them; a list replaces the
default list.

The default `deny` list is a best-effort guard inside the agent, not a
boundary. Claude Code matches each rule against the command text Claude
writes ([Bash rule limits](https://code.claude.com/docs/en/permissions#what-a-bash-rule-doesnt-match)),
so it stops the usual spellings and nothing else. It denies:

- `gh pr merge` in any form, `gh api` calls that PUT to a `merge` path, the `mergePullRequest` GraphQL mutation and writes to `git/refs/heads/main`;
- `git push` (also `git -C <dir> push` and `git -c <k=v> push`) that names `main`, including `HEAD:main`, `:refs/heads/main` and `main --flag`, that forces (`--force`, `--force-with-lease`, `-f`, `-fu`) or that uses a `+` refspec;
- `kubectl delete namespace` and `kubectl delete ns`.

It cannot catch a git or gh invoked by path or through `sh -c`, an alias, a
shell variable or a script that pushes, a push to a branch that is not
literally `main` (`master`, a renamed default branch), or a push refspec built
from variables. The control that holds is branch protection (a ruleset that
requires a pull request and the status checks, and forbids force pushes) on
every repository the session's token can write to.

### Network policy

The `CiliumNetworkPolicy` lets port 2222 in from the `ingress` entity (the
Gateway, on any node) and `host` (the kubelet's startup probe of the sidecar),
and lets out:

| Egress | When |
| --- | --- |
| DNS to kube-dns | always |
| Claude Code's hosts from the [network requirements](https://code.claude.com/docs/en/network-config#network-access-requirements) | always |
| `github.com`, `api.github.com`, `*.githubusercontent.com`, `ghcr.io` | `repos`, `repo` or `skills.repo` set, or `appa.enabled` or `egm.enabled` |
| `registry.npmjs.org` | `acp.enabled` or `mcpServers` set |
| `blob.superlogical.com` | `multiplexer: rex` |
| `kube-apiserver` entity | `kubernetes.access` not `none` |
| `argocd.server` (FQDN, for a server outside the cluster) | `argocd.enabled` |
| `ingress` entity, 443: every hostname on the cluster's Gateways, not only `argocd.server`, because Cilium classifies a Gateway address as `ingress` and an FQDN rule never selects it | `argocd.enabled` and `argocd.gateway` |
| `argocd.backend` pod, TCP `port`: Cilium checks the caller's egress against the Gateway's backend too | `argocd.enabled` and `argocd.backend.namespace` set |
| `extraEgressFQDNs` | listed |

## SSH

The Gateway passes TLS for `*.ssh.wlkr.ch` through by SNI and the pod
terminates it, so the client wraps SSH in TLS. Add this to `~/.ssh/config`:

```text
Host *.ssh.wlkr.ch
  User agent
  ProxyCommand openssl s_client -quiet -verify_return_error -servername %h -connect %h:443
```

Then `ssh <session>.ssh.wlkr.ch` attaches the tmux session (with Rex, add the
host to a Rex client instead, which uses the same SSH config). Detach with
`C-b d`; Claude keeps running. After `/exit` Claude comes back within seconds;
press Ctrl-C during the pause for a shell in the pane instead, or
`touch ~/.agent-mooring-hold` to stop restarts until the file is removed and
`agent-claude` is run again.

## First run

1. `ssh <session>.ssh.wlkr.ch`.
2. In the Claude pane, `/login`, or `claude auth login` in a second tmux window.
3. `/config` → **Enable Remote Control for all sessions**.
4. The session appears at claude.ai/code as `claude-<session>`.

Login and the conversation live on the PVC, so they survive restarts and image
updates; `--continue` resumes the last conversation.

## ACP from Zed

Zed runs the agent over SSH. In `settings.json`:

```json
{
  "agent_servers": {
    "claude-homelab": {
      "command": "ssh",
      "args": ["homelab.ssh.wlkr.ch", "claude-code-acp"]
    }
  }
}
```

## Upgrading from claude-agent

The project was called `claude-agent` up to chart 0.4. Chart 0.5.0 is the same
chart under the new name:

| | Before | From 0.5.0 |
| --- | --- | --- |
| Image | `ghcr.io/janwelker/claude-agent` | `ghcr.io/janwelker/agent-mooring` |
| Chart | `oci://ghcr.io/janwelker/charts/claude-agent` | `oci://ghcr.io/janwelker/charts/agent-mooring` |
| Label | `app.kubernetes.io/name: claude-agent` | `app.kubernetes.io/name: agent-mooring` |
| Hold file | `~/.claude-agent-hold` | `~/.agent-mooring-hold` |

Resource names (`claude-<session>`), the PVC and the secret paths are
unchanged, so login, clones and conversation carry over. The label is part of
the StatefulSet's selector, which Kubernetes does not let a release change:
delete the StatefulSet once and let the new chart create it again. The PVC is
a separate object and is kept.

```bash
kubectl -n <namespace> delete statefulset claude-<session>
```

## Development

```bash
container build -t agent-mooring:dev .        # or docker build
container run --rm --read-only --tmpfs /tmp --tmpfs /home/agent agent-mooring:dev check   # sshd -t
helm lint chart/agent-mooring -f chart/agent-mooring/ci/full-values.yaml
```

CI runs hadolint, `helm lint`, `helm template` through kubeconform, and an image
smoke test that logs in over SSH through the TLS sidecar with a self-signed
certificate.

## Trademarks

An independent project, not affiliated with or endorsed by Anthropic. Claude
and Claude Code are trademarks of Anthropic, PBC, named here only to say what
the image runs.

## License

[Apache License 2.0](LICENSE). The license covers this repository's code and
chart, not the third-party software the image installs, which keeps its own
terms.
