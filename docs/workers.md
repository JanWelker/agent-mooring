# Workers

Use a worker to run a build or a second agent on a separate pod. Kubernetes
can schedule it on another node. Connect by name when you need it, and the
worker scales back to zero after it goes idle.

[Set up](#set-up) · [Connect](#connect) · [Dispatch from the session](#dispatch-from-the-session) ·
[Sleep and wake](#sleep-and-wake) · [Troubleshooting](#troubleshooting)

## What a worker is

**Workers share access and have separate files.** They use the session's
image, modules, tokens, ServiceAccount and `ssh.authorizedKeys`. Each has
its own home volume, sign-ins, clones and conversations. Give a worker only
work you trust the session to do. See [Security](security.md#workers).

| | Session's own pod | Worker |
| --- | --- | --- |
| StatefulSet | `mooring-<session>` | `mooring-<session>-<name>` |
| Pod | `mooring-<session>-0` | `mooring-<session>-<name>-0` |
| Home volume (PVC) | `mooring-<session>` by default | `mooring-<session>-<name>` |
| SSH host | `<session>.<ingress.domain>` | `<name>.<ingress.domain>` |
| `MOORING_SESSION` | `<session>` | `<session>-<name>` |
| Replicas | 1, set by the chart | Set by the activator |

Both routes to `magni` pass through the same [activator](architecture.md#the-activator).
It reads the TLS server name and wakes the worker **before** SSH checks
your key. The worker handles TLS and SSH authentication.

```mermaid
flowchart TB
  accTitle: Two ways to reach the worker magni
  accDescr: A workstation connects through the Gateway. The session pod connects directly to the activator. The activator can scale the worker and forwards TLS unchanged.
  you["Workstation"] -->|SSH over TLS| gw["Gateway :443"]
  gw --> act["Activator :2222"]
  main["Session pod"] -->|ssh magni| act
  act -. scale .-> api["Kubernetes API"]
  act -->|TLS passthrough| w["Worker magni<br/>TLS sidecar :2222"]
  w --> sshd["sshd on loopback"]
```

## Set up

First [set up Gateway access](connect.md#gateway) and confirm you can
reach `demo.ssh.example.com`. Keep the `ingress` and `tls` blocks from
that setup. Add these values to the same file:

```yaml
workers:
  names: [magni, modi]
  idleTimeout: 1800   # seconds; 0 never stops a worker
  wakeTimeout: 300    # seconds a connection waits for a worker to start
```

1. Point `magni.ssh.example.com` and `modi.ssh.example.com` at the Gateway.
   The worker name replaces `demo` in the hostname. Choose names that are
   free across the whole domain.
2. With `tls.source: certManager`, the chart adds the hosts to the session
   Certificate. With `existingSecret`, supply a certificate covering all
   three hosts.
3. To run commands from the session pod, add the [dispatch key](#the-key-for-dispatching-from-the-session)
   before upgrading. For workstation access alone, skip the key.
4. [Upgrade the release](operations.md#upgrades-and-the-state-version).
   Each worker starts once with one replica. The activator then manages it.

Check the workers for `demo`. `1/1` means Ready, `0/0` means asleep.

```bash
kubectl get statefulset -l app.kubernetes.io/part-of=mooring-demo
```

Each worker has a volume of `workers.persistence.size` (default
`persistence.size`) in `workers.persistence.storageClass` (default
`persistence.storageClass`). The volumes carry `helm.sh/resource-policy: keep`
and `Prune=false`, so neither `helm uninstall` nor an Argo CD prune deletes
them.

### The key for dispatching from the session

Create a dedicated key pair outside your repository on your workstation:

```bash
keydir=$(mktemp -d)
ssh-keygen -t ed25519 -N '' -C mooring-demo-workers -f "$keydir/workers_key"
cat "$keydir/workers_key.pub"
```

Add the printed public key under the existing `workers` block. The chart
authorizes it only on the workers:

```yaml
workers:
  names: [magni, modi]
  ssh:
    publicKey: "ssh-ed25519 AAAA... mooring-demo-workers"
```

With the default `secrets.source: existingSecret`, put the private key in
the release namespace:

```bash
kubectl create secret generic mooring-demo-workers --from-file=id_ed25519="$keydir/workers_key"
```

Override the name and key with `workers.ssh.secret.name` and `.key`.
With `secrets.source: externalSecrets`, store the private key in your secret
store instead. Set `workers.ssh.secret.remoteKey` and, if the property is
different from `id_ed25519`, `workers.ssh.secret.key`. The chart creates
the ExternalSecret `mooring-<session>-workers`.

Once the key is safely stored, remove the temporary key files. Upgrade the
release to apply the values. The session pod copies the private key at
startup, so restart it after [rotating the key](operations.md#workers).

## Connect

On your workstation, add the worker names to the `Host` line of your
[Gateway SSH configuration](connect.md#gateway):

```sshconfig
Host demo.ssh.example.com magni.ssh.example.com modi.ssh.example.com
```

Check the worker's identity and start-up status, then log in:

```bash
ssh magni.ssh.example.com uname -n
ssh magni.ssh.example.com mooring-status
ssh magni.ssh.example.com
```

For `demo`, expect `mooring-demo-magni-0`. A sleeping worker may take up
to `workers.wakeTimeout` seconds to answer. With Rex, use your local client:

```bash
rex hosts add magni ssh://agent@magni.ssh.example.com
rex -S magni run -- uname -n
```

### First login per worker

- **Claude Code:** run `/login` in each worker's `main` session. Each worker
  appears in Remote Control as `mooring-<session>-<name>`.
- **OpenCode:** [pair with the worker's own server](../modules/opencode/README.md#workers).
  Each worker has its own password. Choose another local port if you're
  already forwarding 4096 to the session pod.

## Dispatch from the session

With the [dispatch key](#the-key-for-dispatching-from-the-session), run
these commands **in the session pod**. The example assumes the worker has
[cloned a repository](modules.md#clone-a-github-repository) to `~/project`
with a `test` target. Check the revision first. A worker won't see unpushed
edits in the session pod, and `repos` leaves existing clones alone.

```bash
ssh magni 'git -C ~/project log -1 --oneline'
ssh magni 'git -C ~/project status --short --branch'
ssh magni 'make -C ~/project test'
```

The entrypoint writes `/tmp/mooring/ssh_config`, which
`/etc/ssh/ssh_config.d/mooring.conf` includes, with one `Host` entry per
worker. When the harness runs in Rex, `mooring-session` also registers
each worker as a Rex host, so this works in the session:

```bash
rex -S magni run -- make -C /home/agent/project test
```

The session start text tells Claude Code or OpenCode which workers exist
and how to run a command on them. It also reports a missing dispatch key.

The path is the session's pod, then the activator, then the worker. The
activator picks the worker by the server name that `openssl s_client` sends,
so the same wake and idle rules apply. `ssh` does not verify the TLS
certificate on this path, because TLS is only the envelope the activator
routes by. It checks the worker's SSH host key and accepts it at the first
connection (`StrictHostKeyChecking accept-new`).

## Sleep and wake

An open connection keeps a worker awake. Once the last connection closes,
the idle timer starts. A busy harness can reset the timer by sending a
**hold**. A hold alone cannot wake a sleeping worker.

```mermaid
stateDiagram-v2
  accTitle: Worker lifecycle with automatic sleep enabled
  accDescr: After installation a worker is awake. When disconnected, each hold restarts the idle timer. A connection to a sleeping worker scales it back to one replica.
  state "Awake, no connections" as Waiting
  state "Connection open" as Active
  state "Asleep, zero replicas" as Asleep
  [*] --> Waiting: First install
  Waiting --> Active: Client connects
  Active --> Waiting: Last connection closes
  Waiting --> Waiting: Hold resets timer
  Waiting --> Asleep: Idle timeout expires
  Asleep --> Active: Connect and wake
```

For example, with the default 30-minute timeout, disconnecting at 14:00
and receiving a final hold at 14:12 makes the worker eligible to sleep at
14:42. The activator checks every 30 seconds. Restarting it resets the
timer. Set `workers.idleTimeout: 0` to disable automatic sleep.

When a client names a sleeping worker, the activator scales it to one
replica and retries the Service until `workers.wakeTimeout`. If time runs
out, the client connection closes. Clients that arrive together share one
wake. If the Kubernetes API refuses the scale, for example for missing
RBAC, their connections close at once with `not woken` in the log; if the
API does not answer, the activator tries the wake up to three times and
keeps retrying the Service. An unknown or missing server name gets
no answer. Helm upgrades and Argo CD syncs leave the replica count alone.

### Busy is not idle

With `workers.names` set, the `claude-code` module adds hooks to its managed
settings so a turn can continue after you disconnect:

| Hook | Runs |
| --- | --- |
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse` | `mooring-busy start` |
| `Stop`, `Notification`, `SessionEnd` | `mooring-busy stop` |

`mooring-busy` keeps one marker per Claude Code session. A marker expires
after an hour without a refresh, so a single longer tool call can go idle.

The [OpenCode watcher](../modules/opencode/README.md#workers) polls
`GET /api/session/active` every 30 seconds across all projects. It refreshes
one `opencode` marker while any session is working, even during a long tool
call. Waiting for a permission or an answer counts as idle.

For either harness, `mooring-keepalive` checks the markers every 60 seconds
and sends `POST /hold/<name>` to the activator if any marker is current.
Allow time for these checks when shortening the idle timeout.

**Keep an SSH connection open for a detached build** or disable automatic
sleep. A shell command running outside a harness turn sends no holds, even
in tmux or Rex.

### What survives a stop

Sleep ends builds, shells, tmux and Rex sessions and clears `/tmp`. The
home volume keeps your sign-ins, clones, fetched binaries and saved
conversations. On a normal shutdown `preStop` runs `mooring-session --stop`
so the harness can save its work. Claude Code uses `--continue` on wake.

## Limits

- Workers require `ingress.mode: gateway`. Each name must be a unique DNS
  label, different from the session name and `activator`. The full name
  `mooring-<session>-<name>` must fit in 52 characters, the same budget as
  the session's own `mooring-<session>` (see [session names](operations.md#session-names)).
- Each session has one activator. An upgrade that replaces it interrupts
  open worker connections.
- Removing a name from `workers.names` removes the StatefulSet. Its volume
  stays until you [delete it separately](operations.md#workers).

## Troubleshooting

For `demo` and worker `magni`, check the activator and the worker's desired
and ready replicas from your workstation:

```bash
kubectl logs deploy/mooring-demo-activator
kubectl get statefulset mooring-demo-magni
```

| What you see | What to check |
| --- | --- |
| SSH closes immediately | The activator closes connections with an unknown or missing TLS server name. Check the [SSH configuration](#connect), `-servername %h` and `kubectl describe tlsroute mooring-demo-workers`. |
| SSH hangs, then `no answer from ...` in the log | The worker missed `workers.wakeTimeout`. For `0/1`, check `kubectl describe pod mooring-demo-magni-0` for a pending volume, scheduling problems or a slow [fetch](operations.md#common-failures). |
| `not woken` or `replicas not read` | Check the API error in the log and `kubectl get role mooring-demo-activator -o yaml`. The activator needs `get` and `patch` on the named workers' `statefulsets/scale`. |
| Certificate error | With cert-manager, check `kubectl describe certificate mooring-demo-tls`. With `existingSecret`, verify that the certificate covers the worker host and the client trusts the issuer. |
| `ssh magni` fails from the session | Check `kubectl describe pod mooring-demo-0` for a missing Secret. If it started, look for `no key for the workers` in the `agent` log and check the [dispatch key](#the-key-for-dispatching-from-the-session). |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | Replacing the worker's volume can change its host keys. Verify the new fingerprint before updating `known_hosts`. See [SSH host keys](operations.md#ssh-host-keys-from-a-secret). |

**If a worker sleeps during a turn**, check `mooring-busy check` in the
worker while it's working. Exit code 0 means busy. For Claude Code, check
whether `modules.claude-code.settings.hooks` replaces the [busy hooks](#busy-is-not-idle).
For OpenCode, run `/opt/mooring/modules/opencode/busy.sh --once` in the
worker. If `kubectl logs mooring-demo-magni-0 -c agent` reports
`the activator did not take the hold`, check access to the activator on
TCP 8080.

To wake `magni` by hand, run `kubectl scale statefulset/mooring-demo-magni --replicas=1`.
The idle timeout still applies. Scaling to `--replicas=0` stops the pod
even if a client is connected or a job is running.
