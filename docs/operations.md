# Operations

This page covers running a session after you installed it: reading its
status and logs, upgrading, taking snapshots, working without internet
access, rotating tokens, setting the time zone, and moving a 0.x values file
to 1.0. The commands run on your workstation unless the text says "in the
pod". `<session>` is the `session` value and `<namespace>` is the release
namespace.

## Status and logs

### In the pod

`mooring-status` prints the start-up status of every module that has run a
step. A module with several steps shows the latest one.

```console
$ mooring-status
MODULE       PHASE       STATE   TIME  MESSAGE
claude-code  configure   ok      0s
github       background  ok      1s
repos        background  failed  12s   error: gh repo clone example/project failed

Details (from a machine with access to the namespace):
  kubectl logs mooring-demo-0 -c background
```

| Column | Meaning |
| --- | --- |
| `PHASE` | `fetch`, `configure` or `background` |
| `STATE` | `running`, `ok`, `failed` or `skipped` |
| `TIME` | How long the step took, or has taken so far |
| `MESSAGE` | The last line the step printed, for a failure. A step that ran out of time says `timed out after <n>s` |

`mooring-status --failed` prints only failed steps and nothing when all is
well. A login runs it, so a failure shows up in front of you. The exit code
is 1 when any step failed, 2 on a usage error and 0 otherwise.

The files behind it are `/tmp/mooring/status/<module>.json`. They are on the
`/tmp` emptyDir, so a pod restart clears them. A downgrade that the state
version refuses shows as a failed `mooring` entry; see
[Upgrades](#upgrades-and-the-state-version).

### From the cluster

Every script prefixes its output with the phase and the module. Read each
container's log:

```bash
kubectl logs -n <namespace> mooring-<session>-0 -c fetch
kubectl logs -n <namespace> mooring-<session>-0 -c background
kubectl logs -n <namespace> mooring-<session>-0 -c agent
kubectl logs -n <namespace> mooring-<session>-0 -c tls
```

| Container | What its log shows |
| --- | --- |
| `fetch` | Phase 1: each download, each check, the module and the reason for a failure. Present when `claude-code`, `opencode` or `rex` is on |
| `agent` | Phase 2, the session launcher and sshd, including each login attempt |
| `background` | Phase 3: clones, the skills update, the git identity. Present when `github`, `repos` or `skills` is on |
| `tls` | The TLS sidecar's connection and certificate messages. Present in `gateway` mode |

With workers, a worker's pod is `mooring-<session>-<name>-0` and has the same
containers. The activator's log is `kubectl logs deploy/mooring-<session>-activator`;
it says when it wakes and stops a worker and why a connection got no answer.

Use `kubectl logs --previous` after a container restart. A finished init
container keeps its log while the pod exists.

### Common failures

| What you see | Where to look | Likely cause |
| --- | --- | --- |
| Pod stays in `Init:0/1` or `Init:Error` | `kubectl logs -c fetch`, `kubectl describe pod` | The download or a check failed. The log names the module, the URL and the reason. Nothing unverified was installed |
| Pod Ready, no Claude Code in the session | `mooring-status`, `kubectl logs -c agent` | The binary was not fetched, or `session.sh` failed. Check the `claude-code` row |
| OpenCode client cannot connect | `mooring-status`, `ssh agent@<host> opencode service status` | `stopped`: the binary was not fetched or the server failed, see session `main`. A URL: check the port forward, or with `modules.opencode.https.enabled` that the client reaches `https://<host>`; a `401` means a wrong password |
| `repos`, `skills` or `github` row failed | `kubectl logs -c background` | GitHub is unreachable, the token is missing or too narrow. The pod and SSH still work. The session starts in `$HOME` once it has waited at most 120 s for the clone |
| `Permission denied (publickey)` | `ssh.authorizedKeys` in your values, `kubectl logs -c agent` | The key is not in `ssh.authorizedKeys`. sshd reads only that list, from `/etc/mooring/ssh/authorized_keys`; a key added to `~/.ssh/authorized_keys` in the pod is ignored |
| Login works, no tmux session | `ls ~/.mooring-hold` | The hold file exists. Remove it and run `/opt/mooring/modules/claude-code/session.sh` |
| A `mooring` row failed with "state version" | `mooring-status` | The volume was written by a newer image. See below |

To keep Claude Code from restarting, press `Ctrl-C` during the pause after
it exits, or run `touch ~/.mooring-hold`.

## Upgrades and the state version

Upgrade with Helm:

```bash
helm upgrade <release> oci://ghcr.io/janwelker/charts/agent-mooring \
  --version <version> -f values.yaml
```

The chart version, the image tag and the `appVersion` are the same number.
The packaged chart pins the image by digest, so a chart version always runs
the images it was released with. Read the changes first: the
[release notes](https://github.com/JanWelker/agent-mooring/releases) list
each commit by type and the packages that changed in the image. A `!` or
`BREAKING CHANGE` in a commit gives a major version; see
[Releases](release.md).

The StatefulSet restarts the pod. The volume stays, so login, clones and the
conversation survive. Claude Code resumes the last conversation with
`--continue`.

`modules.claude-code.version` picks the Claude Code version to fetch. Each
chart release sets a default, which Renovate keeps current. Changing it
fetches the new version at the next start and deletes the old one.

The volume has a state version in `~/.mooring/state-version`. The image
knows the highest version it supports (`MOORING_STATE_VERSION`, currently 1).

| Volume's version | What the pod does |
| --- | --- |
| Missing | A new volume, or one from before 1.0. It writes the current version |
| Older than the image | Runs the image's upgrade steps, then writes the current version. Version 1 has none |
| Newer than the image | Does not configure any module and does not touch the volume. sshd starts so you can log in. The `mooring` status entry says why. This is a downgrade, and it is never done silently |

To leave this state, upgrade the chart to a version whose image supports the
volume's state version, or restore a snapshot made before the newer image ran.
Do not edit the state file to force a start.

`helm rollback` works while the volume's state version has not changed.

## Workers

[Workers](workers.md) add pods that sleep. What to do with them:

| Task | How |
| --- | --- |
| See which workers run | `kubectl get statefulset -l app.kubernetes.io/part-of=mooring-<session>` (`READY 1/1` is awake, `0/0` asleep) |
| Wake or stop one by hand | `kubectl scale statefulset mooring-<session>-<name> --replicas=1` or `--replicas=0`. A worker you wake by hand is stopped again after `workers.idleTimeout` without a connection or hold |
| Keep workers up | `workers.idleTimeout: 0` never stops a worker. Removing a name from `workers.names` deletes its StatefulSet and Service and keeps its volume |
| Find why a connection hangs | `kubectl logs deploy/mooring-<session>-activator`, then the worker's pod events |
| Change the idle or wake time | Change `workers.idleTimeout` or `workers.wakeTimeout` and upgrade. The activator restarts and counts the idle time again from zero |
| Rotate the dispatch key | Make a new key pair; set `workers.ssh.publicKey`, replace the Secret (`mooring-<session>-workers`, key `id_ed25519`, or the store entry), upgrade and restart the session's pod |
| Delete a worker's volume | `kubectl delete pvc mooring-<session>-<name>`. The chart keeps it on `helm uninstall`. The worker then has no login and a new SSH host key |

A Helm upgrade or an Argo CD sync does not change a worker's replicas. The
StatefulSet has no `replicas` field, so what the activator or you set stays.
Snapshots of a worker's volume work as for the session's: see
[Volume snapshots](#volume-snapshots), with the claim `mooring-<session>-<name>`.

## Volume snapshots

Everything that matters is on the PVC `mooring-<session>`: Claude Code's
login and conversations, clones, the SSH host keys, fetched binaries and the
OpenAPPA policy. Tokens are not on it. A snapshot holds Claude Code's login,
so protect it like a credential.

With a CSI driver that supports snapshots, create a `VolumeSnapshot`:

```yaml
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: mooring-demo-before-upgrade
spec:
  volumeSnapshotClassName: my-snapshot-class
  source:
    persistentVolumeClaimName: mooring-demo
```

A snapshot of a running pod is crash-consistent. For a clean one, scale to
zero first, take the snapshot, then scale back:

```bash
kubectl scale statefulset/mooring-<session> --replicas=0
kubectl apply -f snapshot.yaml
kubectl wait volumesnapshot/mooring-demo-before-upgrade \
  --for=jsonpath='{.status.readyToUse}'=true --timeout=300s
kubectl scale statefulset/mooring-<session> --replicas=1
```

To restore, create a PVC from the snapshot and point the release at it:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: mooring-demo-restored
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 20Gi
  dataSource:
    apiGroup: snapshot.storage.k8s.io
    kind: VolumeSnapshot
    name: mooring-demo-before-upgrade
```

```yaml
persistence:
  existingClaim: mooring-demo-restored
```

Snapshots do not replace pushing your work. The agent's clones are working
copies; the `repos` module clones once and never pulls or resets.

## Offline mirror and baking

The `fetch` init container downloads from Anthropic and Superlogical. If your
cluster cannot reach them, use one of two ways.

### A mirror

`fetch.mirror` sets `MOORING_FETCH_MIRROR`. Its scheme and host replace those
of every download URL, and the original path is kept. Serve the same files
there. The mirror gets no trust: the signature and checksum checks run as
before, against the key and pins in the image.

```yaml
fetch:
  mirror: https://mirror.example.com
extraEgress:
  - host: mirror.example.com
    ports: [443]
```

The paths a mirror must serve:

| Module | Paths |
| --- | --- |
| `claude-code` | `/claude-code-releases/<version>/manifest.json`, `.../manifest.json.sig` and `.../<platform>/claude`, with `<platform>` `linux-x64` or `linux-arm64` |
| `opencode` | The path of the URLs in `/opt/mooring/modules/opencode/fetch.env` of the image |
| `rex` | The path of the URLs in `/opt/mooring/modules/rex/fetch.env` of the image |

`extraEgress` is needed because the network policy otherwise allows only
the module hosts. A plain NetworkPolicy opens the port to any address.

### Baking

Build the image with the software inside. Then the pod downloads nothing.
This is for a private registry only: the public image must not contain
software that is not open source, and CI fails a build that does.

```bash
docker buildx build \
  --build-arg MOORING_BAKE=claude-code,rex \
  --build-arg CLAUDE_CODE_VERSION=<version> \
  -t registry.example.com/agent-mooring:<version>-baked .
```

`MOORING_BAKE` is a comma-separated list of modules. The build fetches and
verifies them with the same code as the init container and puts them in
`/opt/mooring/baked/<module>/`. Point the chart at your image:

```yaml
image:
  repository: registry.example.com/agent-mooring
  tag: <version>-baked
```

A baked copy wins over `modules.claude-code.version`. The `fetch` init
container still runs, finds the copy, links it and exits at once. Its log says
`using the copy baked into the image`. The `tls` sidecar keeps its own image,
`tls.image.*`.

## Token rotation

Tokens are files that the kubelet mounts from a Secret at
`/var/run/secrets/mooring/<module>/token`. The `gh` and `argocd` wrappers and
git's credential helper read the file on every call. A new token needs no
restart.

With `secrets.source: existingSecret`, replace the Secret's value:

```bash
kubectl create secret generic mooring-<session>-github \
  --from-literal=token=<new-token> --dry-run=client -o yaml | kubectl apply -f -
```

The kubelet updates the mounted file within a minute or two. Check in the
pod:

```bash
gh auth status
```

With `secrets.source: externalSecrets`, change the value in the store. The
ExternalSecret refreshes hourly. To refresh now:

```bash
kubectl annotate externalsecret mooring-<session>-github \
  force-sync=$(date +%s) --overwrite
```

MCP credentials from `modules.mcp.secretEnv` are read when Claude Code
starts, not per call: restart the session (or the pod) after a change. For
Argo CD, the name ends in `-argocd`. The env file never holds a token,
so no shell keeps an old one. A process that read the token before the
change, such as a command you started and left running, still holds the old
one.

This does not rotate Claude Code's own login, which Claude Code keeps on the
volume. Run `/login` in the session for that.

## SSH host keys from a Secret

By default the host keys live in `~/.ssh/host/` on the volume. To supply
them, create a Secret with both keys and name it in `ssh.hostKeys.existingSecret`:

```bash
ssh-keygen -q -t ed25519 -N '' -f ssh_host_ed25519_key
ssh-keygen -q -t ecdsa -N '' -f ssh_host_ecdsa_key
kubectl create secret generic mooring-<session>-hostkeys \
  --from-file=ssh_host_ed25519_key --from-file=ssh_host_ecdsa_key
```

The pod then uses these keys, copied to a tmpfs path at every start, and does
not generate or read `~/.ssh/host/`. A key missing from the Secret stops the
entrypoint with an error. To rotate, change the Secret and restart the pod;
clients see a new fingerprint. Switching back (empty value) uses the keys on
the volume, or generates new ones.

## Time zone

The pod runs in UTC. The image has `tzdata`. Set `TZ` through `extraEnv`:

```yaml
extraEnv:
  - name: TZ
    value: Europe/Zurich
```

It applies to the shell, to `date` and to the times in Claude Code's status
line. Time stamps in status files stay in UTC.

## Moving a 0.x values file to 1.0

1.0 is a rewrite of the chart's keys. Values files and volumes from 0.x are
not converted. The table maps each 0.x key. Resources are now named
`mooring-<session>` instead of `claude-<session>`, and the environment
variables are `MOORING_*` instead of `AGENT_*`.

| 0.x key | 1.0 key |
| --- | --- |
| `session` | `session` (required) |
| `ssh.authorizedKeys` | `ssh.authorizedKeys` (required) |
| `ssh.gateway.name`, `.namespace`, `.sectionName` | `ingress.gateway.name`, `.namespace`, `.sectionName`, with `ingress.mode: gateway` |
| `ssh.domain` | `ingress.domain` |
| `tls.issuerRef` | `tls.certManager.issuerRef`, with `tls.source: certManager` |
| `tls.existingSecret` | `tls.existingSecret`, with `tls.source: existingSecret` |
| `repos` | `modules.repos.list`, as `{repo, path}` entries, with `modules.repos.enabled` and `modules.github.enabled` |
| `repo` | Removed. Use `modules.repos.list` |
| `skills.repo`, `skills.ref` | `modules.skills.repo`, `modules.skills.ref`, with `modules.skills.enabled` and `modules.github.enabled` |
| `kubernetes.access` | `rbac.access` |
| `argocd.enabled`, `argocd.server` | `modules.argocd.enabled`, `modules.argocd.server` |
| `argocd.backend.namespace`, `.labels` | `modules.argocd.backend.namespace`, `.podLabels` (the port is fixed at 8080) |
| `argocd.gateway` | Removed. The Cilium rule for the `ingress` entity is always part of the module |
| `multiplexer: rex` | `modules.rex.enabled: true` |
| `appa.enabled`, `appa.policy` | `modules.openappa.enabled`, `modules.openappa.policy` |
| `egm.enabled` | `modules.egm.enabled` |
| `settings` | `modules.claude-code.settings` |
| `claudeMd` | `modules.claude-code.claudeMd` |
| `mcpServers` | `modules.mcp.servers`, with `modules.mcp.enabled` |
| `secretStore` | `secrets.externalSecrets.store`, with `secrets.source: externalSecrets` |
| `extraEgressFQDNs` | `extraEgress`, as `{host, ports}`. `matchName: h` and `port: p` become `host: h` and `ports: [p]`. `matchPattern: "*.h"` becomes `host: "*.h"` |
| `acp.enabled` | Removed. ACP is not part of 1.0 |
| `resources` | `resources.agent`. The other containers have `resources.fetch`, `.background` and `.tls` |
| `persistence.*` | `persistence.*`. `storageClass` is empty by default, which uses the cluster default |
| `image.*`, `tls.image.*`, `extraEnv`, `nodeSelector`, `tolerations`, `affinity` | Unchanged |

Differences in behaviour to plan for:

- Claude Code is a module. Set `modules.claude-code.enabled: true`, or the
  pod runs no agent.
- Nothing points at one cluster any more. `ingress.mode` defaults to `none`,
  `networkPolicy.type` to `kubernetes` and `secrets.source` to
  `existingSecret`. The [homelab example](../examples/homelab-values.yaml)
  shows the 0.x setup in 1.0 keys.
- The token Secrets are named `mooring-<session>-<module>`. With
  `externalSecrets`, set `modules.<name>.secret.remoteKey`.
- A reused volume keeps the SSH host keys, clones and Claude Code's login.
  Set `persistence.existingClaim` to the old claim. Old files that 1.0 no
  longer uses stay on the volume. The README of each module lists them, for
  example the old Rex directory and the EGM marketplace entry. This path is
  not covered by the project's tests; take a snapshot first.
- The 0.x entrypoint and `AGENT_*` variables are gone, and so is the GitHub
  token in a login shell's environment. Use `gh`, which reads the file.
