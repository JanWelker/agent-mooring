# Operations

Run these commands on your workstation in the release namespace unless a
step says “in the pod”. The examples use the [quick start](../README.md#quick-start)
session `demo`. For other installations, see [resource names and placeholders](index.md#reading-the-examples).

[Upgrades](#upgrades-and-the-state-version) · [Workers](#workers) ·
[Snapshots](#volume-snapshots) · [Offline installs](#offline-mirror-and-baking) ·
[Tokens](#token-rotation) · [Host keys](#ssh-host-keys-from-a-secret) ·
[Time zone](#time-zone) · [Migration from 0.x](#moving-a-0x-values-file-to-10)

## Status and logs

Start with `kubectl get pod mooring-demo-0`. **Ready means sshd accepts
connections.** A clone can still be running, a module can have failed, or
the harness can still be starting.

```mermaid
flowchart TB
  accTitle: Where to look when a session fails
  accDescr: Check pod events if a container cannot start, fetch logs for a failed download, and agent logs for sshd. Once SSH works, mooring-status points to the affected module and its log.
  ready{"Pod Ready?"}
  ready -->|No| events["Read pod events"]
  events -->|Pending| storage["Check scheduling,<br/>PVC and Secrets"]
  events -->|Init failed| init["Read the failed<br/>container's log"]
  events -->|Agent restarting| agent["Read the<br/>agent log"]
  ready -->|Yes| ssh{"Can you log in?"}
  ssh -->|No| route["Check the route,<br/>SSH key and logs"]
  ssh -->|Yes| status["Run<br/>mooring-status"]
```

```bash
kubectl describe pod mooring-demo-0
```

If the `agent` container is running, you can also check its status without
SSH, provided you have permission to exec into the pod:

```bash
kubectl exec mooring-demo-0 -c agent -- mooring-status
```

### In the pod

`mooring-status` prints the start-up status of every module that has run a
step, one row per phase. A failed phase stays listed when a later phase of
the same module passes. For example, here SSH works and the GitHub identity
is set, but the checkout failed:

```console
$ mooring-status
MODULE       PHASE       STATE   TIME  MESSAGE
claude-code  configure   ok      0s
github       configure   ok      0s
github       background  ok      1s
repos        background  failed  12s   error: clone failed: example/project

Details (from a machine with access to the namespace):
  kubectl logs mooring-demo-0 -c background
```

| Column | Meaning |
| --- | --- |
| `PHASE` | `fetch`, `configure` or `background` |
| `STATE` | `running`, `ok`, `failed` or `skipped` |
| `TIME` | How long the step took, or has taken so far |
| `MESSAGE` | The last line the step printed, for a failure. A step that ran out of time says `timed out after <n>s` |

`mooring-status --failed` prints only failed or unreadable entries. An
interactive login runs it automatically. Either form exits 1 for a failed
or unreadable entry, 2 on a usage error and 0 otherwise. A `running` step
can still fail later.

The files behind it are `/tmp/mooring/status/<module>.json`, with one
record per phase under `phases`. The top-level fields summarise them: a
running phase, else the latest failed one, else the latest one. They are on
the `/tmp` emptyDir, so replacing the pod clears them. A restart of a
single container keeps them, and a phase that passes on that retry replaces
its own earlier failure. An unsupported volume version shows as a failed
`mooring` entry for each phase that found it; see
[Upgrades](#upgrades-and-the-state-version).

### From the cluster

Pick the container that ran the step. Only `agent` is always present.
For a different namespace, add `-n <namespace>` to `kubectl`.

```bash
kubectl logs mooring-demo-0 -c fetch
kubectl logs mooring-demo-0 -c agent
kubectl logs mooring-demo-0 -c background
kubectl logs mooring-demo-0 -c tls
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

After a container restart, use `kubectl logs mooring-demo-0 -c agent --previous`
with the affected container name. A finished init container keeps its log
while the pod exists.

### Common failures

| What you see | What to check |
| --- | --- |
| `Pending` or `FailedMount` | Read the pod events. Check `kubectl get pvc mooring-demo`, the StorageClass and any Secret names and keys the event mentions. A missing Secret can block startup before there are logs. |
| `fetch` fails in `Init` | Its log names the module and the failed download or check. Check DNS, [egress](security.md#network-policy) and any [mirror](#a-mirror). SSH must wait for verification to pass. |
| Connection refused after an upgrade | Restart the [port forward](connect.md#port-forward). In Gateway mode check the [TLSRoute and certificate](connect.md#gateway). |
| `Permission denied (publickey)` | Use `ssh -v` to see which key the client offers. Check `ssh.authorizedKeys` and the `agent` log. sshd ignores `~/.ssh/authorized_keys` on the volume. |
| An interactive login opens a shell | With no harness this is expected. With [Rex](../modules/rex/README.md), follow the printed attach command. Otherwise check the `agent` log for the session launcher. |
| The pane shows a shell instead of the harness | Check `~/.mooring-hold` in the pod. See [Resume a stopped harness](#resume-a-stopped-harness). |
| OpenCode won't connect | Run `opencode service status` in the pod. If stopped, inspect `main`. If it prints a URL, check the [tunnel or HTTPS route](../modules/opencode/README.md#connect). A `401` means the server rejected the credentials. |
| `repos`, `skills` or `github` failed | Check the `background` log, GitHub access and the [token's scope](security.md#tokens). Background steps retry on the next pod start. |
| The `mooring` row reports a state version error | Check [which image can read the volume](#upgrades-and-the-state-version). |
| `rollout status` hangs after a rollback | The pod from the faulty revision is not replaced; see [Rolling back](#rolling-back). |

### Resume a stopped harness

Pressing `Ctrl-C` during the restart pause leaves a shell in the pane.
`touch ~/.mooring-hold` prevents automatic restarts across pod replacements.
To resume, run `rm -f ~/.mooring-hold` **in that pane** and start your
harness again:

- Claude Code: `/opt/mooring/modules/claude-code/session.sh`
- OpenCode: `/opt/mooring/modules/opencode/session.sh`

## Upgrades and the state version

Read the [release notes](https://github.com/JanWelker/agent-mooring/releases)
and [take a snapshot](#volume-snapshots) before upgrading.

If a module has been retired, read `modules/<name>/README.md` at the Git
tag for your **current release** for removal instructions. An image upgrade
can leave Claude Code hooks in `~/.claude/settings.json` and MCP registrations
in `~/.claude.json` on each home volume. Review those entries and replace
any security controls you rely on before restarting the harness. Remove the
entire module entry from your values file. The schema rejects unknown module
names even with `enabled: false`.

Use the Helm release name for `helm upgrade` and the `session` value for `kubectl`:

```bash
helm upgrade <release> oci://ghcr.io/janwelker/charts/agent-mooring \
  --version <version> -f values.yaml
kubectl rollout status statefulset/mooring-<session>
```

The chart version, the image tag and the `appVersion` are the same number.
The packaged chart [pins both images by digest](release.md#verifying-images-and-chart).
Changing only `image.tag` leaves that pin in effect.

When the pod template changes, the StatefulSet replaces the pod. Reconnect
any port forwards and run `mooring-status`. The home volume keeps sign-ins,
clones and conversations. Claude Code resumes the last conversation with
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
| Newer than the image, not a number or unreadable | Nothing touches the volume. sshd starts so you can inspect the failed `mooring` entries |

Every phase runs the same check before it uses the volume. With an
unsupported version, `fetch` downloads, links and deletes nothing and lets
the pod start; the entrypoint configures no module; the `background`
sidecar runs no step; and `mooring-session` starts no harness, also not from
a login, which prints the failed `mooring` rows and opens a plain shell.
Only the entrypoint writes the file, and only to raise it to the image's
version. Upgrade to an image that supports the volume or restore a snapshot
made before the newer image ran. Do not edit the state file to force a
start.

### Rolling back

`helm rollback <release> <revision>`, or reverting the values in Git for
Argo CD, restores the previous pod template. It leaves the volume as it is.
If the older image does not support the volume's state version, the pod
starts with sshd only, as described above. Restore the snapshot taken before
the upgrade, or upgrade again.

The StatefulSet uses the default `OrderedReady` pod management and rolling
updates. If the faulty revision left `mooring-demo-0` not Ready, for
example in `Init` or `CrashLoopBackOff`, the controller waits for that pod
and does not replace it, even after you revert the template. Kubernetes
calls this a [forced rollback](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback).
After reverting:

1. Compare the revisions. When the pod's hash differs from the update
   revision, the pod still runs the faulty template:

   ```bash
   kubectl get statefulset mooring-demo -o jsonpath='{.status.updateRevision}{"\n"}'
   kubectl get pod mooring-demo-0 -o jsonpath='{.metadata.labels.controller-revision-hash}{"\n"}'
   ```

2. Delete only that pod. The controller recreates it from the reverted
   template. The volume, and everything on it, stays:

   ```bash
   kubectl delete pod mooring-demo-0
   kubectl rollout status statefulset/mooring-demo
   ```

3. Log in or run `kubectl exec mooring-demo-0 -c agent -- mooring-status`.

An awake worker is recovered the same way, with `mooring-<session>-<name>`
and its pod `mooring-<session>-<name>-0`. A sleeping worker has no pod and
starts from the reverted template when it wakes. Do not delete the claim.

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
| Retire a worker | Remove its name from `workers.names` and upgrade. Once the pod is gone and the data is backed up, `kubectl delete pvc mooring-<session>-<name>` discards its retained home directory |

A Helm upgrade or an Argo CD sync does not change a worker's replicas. The
StatefulSet has no `replicas` field, so what the activator or you set stays.
Snapshots of a worker's volume work as for the session's: see
[Volume snapshots](#volume-snapshots), with the claim `mooring-<session>-<name>`.

## Volume snapshots

Snapshot the home claim, `mooring-<session>` by default or the claim named
in `persistence.existingClaim`. Each worker has a separate claim. **Protect
snapshots like credentials.** They can contain SSH host keys, Claude Code's
login, OpenCode's server password and provider credentials, as well as
clones, conversations and plugin data. Back up the chart values and module
Secrets separately.

With a CSI driver that supports snapshots, save this as `snapshot.yaml`.
Replace `my-snapshot-class` with a class from `kubectl get volumesnapshotclass`.
Give each snapshot a new name and use that name in the wait and restore
steps below.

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

A snapshot of a running pod is crash-consistent. For a clean snapshot,
finish running work and wait for the pod to stop before taking it. This
interrupts the session. Pause any reconciliation that would scale it back
up. For a worker, keep clients disconnected so the activator leaves it asleep.

```bash
kubectl scale statefulset/mooring-demo --replicas=0
kubectl wait --for=delete pod/mooring-demo-0 --timeout=120s
```

Once the pod is gone, create the snapshot and wait for it to become ready:

```bash
kubectl create -f snapshot.yaml
kubectl wait volumesnapshot/mooring-demo-before-upgrade \
  --for=jsonpath='{.status.readyToUse}'=true --timeout=300s
```

If the wait times out, inspect `kubectl describe volumesnapshot mooring-demo-before-upgrade`.
When you're ready to resume, restart the session and any paused reconciliation:

```bash
kubectl scale statefulset/mooring-demo --replicas=1
```

To restore, save the following as `restore.yaml`. Use the source volume's
StorageClass and at least its original size. This example uses the default
StorageClass and a 20 GiB volume.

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

Run `kubectl create -f restore.yaml`, then set the new claim in `values.yaml`
and [upgrade the release](#upgrades-and-the-state-version). Verify the
restored data before retiring the old claim.

```yaml
persistence:
  existingClaim: mooring-demo-restored
```

Snapshots do not replace pushing your work. The agent's clones are working
copies; the `repos` module clones once and never pulls or resets.

## Offline mirror and baking

The `fetch` init container downloads Claude Code from Anthropic, OpenCode
from GitHub and Rex from Superlogical. If the cluster cannot reach a download
host, use a mirror or a private image. The agent still needs network access
to its model provider and any services you use.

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

With Cilium, include the mirror host in `extraEgress`. The default Kubernetes
NetworkPolicy already allows TCP 443 to any address outside `exceptCIDRs`.

### Baking

Bake the modules you need into a private image. The pod skips downloads for
those modules. The public image must stay free of baked files.

```bash
docker buildx build \
  --build-arg MOORING_BAKE=claude-code,rex \
  --build-arg CLAUDE_CODE_VERSION=<claude-code-version> \
  -t registry.example.com/agent-mooring:<image-version>-baked --push .
```

`MOORING_BAKE` is a comma-separated list of modules. The build fetches and
verifies them with the same code as the init container and puts them in
`/opt/mooring/baked/<module>/`. Point the chart at your image and enable
the corresponding modules. Set `digest` to your private image's digest,
or clear the packaged digest to use a tag:

```yaml
image:
  repository: registry.example.com/agent-mooring
  digest: ""
  tag: <image-version>-baked
```

A baked copy wins over `modules.claude-code.version`. The `fetch` init
container still runs, finds the copy, links it and exits at once. Its log says
`using the copy baked into the image`. The `tls` sidecar keeps its own image,
`tls.image.*`.

## Token rotation

The kubelet mounts GitHub and Argo CD tokens from Secrets at
`/var/run/secrets/mooring/<module>/token`. The `gh` and `argocd` wrappers and
Git's credential helper read the file on every call. A new token needs no
restart.

With `secrets.source: existingSecret`, replace the Secret's value. This
Bash example updates the default GitHub Secret for `demo`:

```bash
read -rsp 'New GitHub token: ' token
printf '\n'
printf '%s' "$token" | kubectl create secret generic mooring-demo-github \
  --from-file=token=/dev/stdin --dry-run=client -o yaml | kubectl apply -f -
unset token
```

Allow time for the kubelet to update the file. Check access **in the pod**
before revoking the old token:

```bash
gh auth status
```

With `secrets.source: externalSecrets`, change the value in the store. The
ExternalSecret refreshes hourly. To refresh now:

```bash
kubectl annotate externalsecret mooring-<session>-github \
  force-sync=$(date +%s) --overwrite
```

| Other credential | How to rotate it |
| --- | --- |
| Argo CD | Follow the GitHub steps with the `-argocd` Secret and check with `argocd account get-user-info`. |
| MCP credentials in `modules.mcp.secretEnv` | Update the `-mcp` Secret or its source. Restart the harness once the mounted files change. For OpenCode, run `opencode service stop` and let the session restart it with the new credentials. |
| Claude Code login | Run `/login` in the session. |
| OpenCode server password | Follow the [OpenCode rotation instructions](../modules/opencode/README.md#security). Clients need to reconnect with the new password or a fresh pairing link. |

A running command can retain a token it read before rotation.

## SSH host keys from a Secret

By default each pod keeps its own host keys in `~/.ssh/host/` on its home
volume. Use a Secret if the host identity must survive volume replacement.
**The session and all its workers will use the same keys.** Generate them
in a temporary directory on your workstation and keep the fingerprints
for clients to check:

```bash
keydir=$(mktemp -d)
for type in ed25519 ecdsa; do
  ssh-keygen -q -t "$type" -N '' -f "$keydir/ssh_host_${type}_key"
  ssh-keygen -lf "$keydir/ssh_host_${type}_key.pub"
done
kubectl create secret generic mooring-demo-hostkeys \
  --from-file="$keydir/ssh_host_ed25519_key" --from-file="$keydir/ssh_host_ecdsa_key"
```

Once the keys are stored securely, remove the temporary files. Merge
`hostKeys` into your existing `ssh` block, keeping `authorizedKeys`, and
[upgrade the release](#upgrades-and-the-state-version):

```yaml
ssh:
  hostKeys:
    existingSecret: mooring-demo-hostkeys
```

At startup the entrypoint copies both keys to a private runtime directory.
A missing or empty key stops startup. To rotate, update the Secret and
restart the affected pods. Verify the new fingerprints before changing
`known_hosts`. Clearing `existingSecret` restores the keys on the volume,
or generates them if absent.

## Session names

The StatefulSet `mooring-<session>` may have at most 52 characters, so a
session has at most 44. Kubernetes labels each pod with
`<StatefulSet name>-<10-character hash>`, and a label value has at most 63
characters. A longer name is accepted by the API server, but no pod is
created. Workers (`mooring-<session>-<name>`) have the same 52-character
budget. Helm now rejects a name over the limit before it renders anything.

A release whose session has 45 to 50 characters never started a pod, but its
PVC may exist (the chart keeps it). Keep the volume while you shorten the
name:

```bash
kubectl get pvc mooring-<old-session>      # confirm the claim exists
helm uninstall <release>                   # the PVC is kept (resource policy)
helm install <release> oci://ghcr.io/janwelker/charts/agent-mooring \
  -f values.yaml --set session=<short> \
  --set persistence.existingClaim=mooring-<old-session>
```

The SSH host becomes `<short>.<ingress.domain>`. Workers were already
limited to 52 characters, so no existing worker is affected.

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
not converted. The table maps the main 0.x keys. Resources are now named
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
