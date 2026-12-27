# Workers

This page explains workers: more pods of one session, so that parallel work
spreads over several nodes. It covers the setup, how you and the session reach
a worker, when a worker sleeps and wakes, and what to check when one does not
answer. For the objects and the code, see [Architecture](architecture.md#workers).
For the risks, see [Security](security.md#workers).

## What a worker is

A worker is a second pod of the same session. It runs the same image and the
same modules as the session's own pod, with the same tokens, the same
ServiceAccount and the same `ssh.authorizedKeys`. It has a home volume of its
own, so it has its own Claude Code login, its own repository clones and its
own conversations.

A worker sleeps at zero replicas and costs no CPU or memory. The first
connection to its host name wakes it. After it was unused for
`workers.idleTimeout` seconds, it goes back to sleep. The home volume stays.

| | Session's own pod | Worker |
| --- | --- | --- |
| StatefulSet | `mooring-<session>` | `mooring-<session>-<name>` |
| Pod | `mooring-<session>-0` | `mooring-<session>-<name>-0` |
| Home volume (PVC) | `mooring-<session>` | `mooring-<session>-<name>` |
| SSH host | `<session>.<ingress.domain>` | `<name>.<ingress.domain>` |
| `MOORING_SESSION` | `<session>` | `<session>-<name>` |
| Replicas | 1, set by the chart | Set by the activator |

The activator is a small Deployment, `mooring-<session>-activator`, that sits
in front of the workers. It wakes a worker and stops it again.

```mermaid
flowchart LR
  you["You<br/>ssh magni.DOMAIN"] --> gw["Gateway :443"]
  gw --> act["activator<br/>reads the TLS server name"]
  main["Session's own pod<br/>ssh magni"] --> act
  act -- "scale 0 to 1" --> api["Kubernetes API"]
  act --> w["Worker magni<br/>tls sidecar, sshd"]
  w -- "POST /hold/magni<br/>while Claude works" --> act
```

## Set up

Workers need `ingress.mode: gateway`, because the activator picks the worker
by the TLS server name. The render fails in any other mode, on a name used
twice, on a name equal to the session or to `activator`, and on a name that
makes `mooring-<session>-<name>` longer than 52 characters.

Add the names to your values:

```yaml
ingress:
  mode: gateway
  domain: ssh.example.com
  gateway:
    name: apps-gateway
    namespace: kube-system
workers:
  names: [magni, modi]
  idleTimeout: 1800   # seconds; 0 never stops a worker
  wakeTimeout: 300    # seconds a connection waits for a worker to start
```

Then:

1. Make the TLS certificate cover `magni.<domain>` and `modi.<domain>`. With
   `tls.source: certManager` the chart adds them to the session's Certificate.
   With `tls.source: existingSecret` you must issue the certificate for them
   yourself.
2. Create the DNS records for the worker hosts, as for the session's host.
3. Upgrade the release. The workers start once, with one replica each, and
   the activator takes over the replicas after that.

Each worker has a volume of `workers.persistence.size` (default
`persistence.size`) in `workers.persistence.storageClass` (default
`persistence.storageClass`). The volumes carry `helm.sh/resource-policy: keep`
and `Prune=false`, so neither `helm uninstall` nor an Argo CD prune deletes
them.

### The key for dispatching from the session

Skip this section if you only connect to workers from your own machine. To let
the session's own pod, and so Claude Code, run commands on the workers,
create a key pair that is used for nothing else:

```bash
ssh-keygen -t ed25519 -N '' -C mooring-<session>-workers -f workers_key
```

Put the public half into the values. The chart authorizes it on the workers
only, never on the session's own pod:

```yaml
workers:
  ssh:
    publicKey: "ssh-ed25519 AAAA... mooring-<session>-workers"
```

Put the private half, the file `workers_key`, into a Secret under the key
`id_ed25519`:

| `secrets.source` | What you do |
| --- | --- |
| `existingSecret` | `kubectl create secret generic mooring-<session>-workers --from-file=id_ed25519=workers_key`. Another name goes in `workers.ssh.secret.name`, another key in `workers.ssh.secret.key` |
| `externalSecrets` | Store the private key in your secret store and set `workers.ssh.secret.remoteKey` (and `workers.ssh.secret.key` for the property, default `id_ed25519`). The chart creates the ExternalSecret `mooring-<session>-workers`; the render fails without `remoteKey` |

Then delete `workers_key` from your machine. The session's pod copies the key
at start, so restart it after you create or change the Secret.

## Connect

On your machine, add the worker hosts to `~/.ssh/config` the way you did for
the session's own host. The Gateway listens on 443 and routes by the TLS
server name, so `ssh` needs a TLS client in front of it:

```text
Host magni.ssh.example.com modi.ssh.example.com
  User agent
  ProxyCommand openssl s_client -quiet -servername %h -connect %h:443 2>/dev/null
```

Then:

```bash
ssh magni.ssh.example.com
```

The first connection to a sleeping worker waits while the pod starts, up to
`workers.wakeTimeout` seconds. A login without a command attaches the worker's
session `main`, as on the session's own pod. For Rex:

```bash
rex hosts add magni ssh://agent@magni.ssh.example.com
rex -S magni run -- make test
```

## Dispatch from the session

With `workers.ssh.publicKey` and its private key in the Secret, the session's
own pod can reach every worker by name:

```bash
ssh magni make test
```

The entrypoint writes `/tmp/mooring/ssh_config`, which
`/etc/ssh/ssh_config.d/mooring.conf` includes, with one `Host` entry per
worker. With the `rex` module on, `mooring-session` also adds each worker as
a Rex host under its name, so this works in the session:

```bash
rex -S magni run -- make test
```

The session start text tells Claude Code which workers exist and how to run
a command on them. A pod with no key says so there instead.

The path is the session's pod, then the activator, then the worker. The
activator picks the worker by the server name that `openssl s_client` sends,
so the same wake and idle rules apply. `ssh` does not verify the TLS
certificate on this path, because TLS is only the envelope the activator
routes by. It checks the worker's SSH host key and accepts it at the first
connection (`StrictHostKeyChecking accept-new`).

## Sleep and wake

| Event | What happens |
| --- | --- |
| A connection names a worker's host | The activator reads the server name, sets the StatefulSet to one replica if it has none, retries the worker's Service until `workers.wakeTimeout`, then passes the stream through to the worker's `tls` sidecar |
| A connection to a name that is no worker, or with no server name | The activator closes it without an answer |
| A connection or a hold, then none for `workers.idleTimeout` | The activator sets the StatefulSet to zero replicas |
| `workers.idleTimeout: 0` | The activator never stops a worker |
| `helm upgrade` or an Argo CD sync | Neither wakes nor stops a worker: the StatefulSet has no `replicas` field after its first install |

The activator checks every 30 seconds. The idle time counts from the last
connection that closed or the last hold. A restart of the activator starts the
count again, so a worker you started by hand stays up for one more
`idleTimeout`.

### Busy is not idle

A worker where Claude Code is working has often no client attached. So the
`claude-code` module adds Claude Code hooks to its managed settings when
`workers.names` is set:

| Hook | Runs |
| --- | --- |
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse` | `mooring-busy start` |
| `Stop`, `Notification`, `SessionEnd` | `mooring-busy stop` |

`mooring-busy` keeps one marker per Claude Code session. On a worker,
`mooring-keepalive` checks the markers every 60 seconds. While one counts, it
sends `POST /hold/<name>` to the activator, which counts as use. So a worker
that is working is not stopped, and `idleTimeout` runs from the last hold. It
works the same in tmux and in Rex. A marker that nobody refreshed for 3600
seconds is stale and no longer counts.

The `opencode` module has no hooks to use. Its watcher
(`modules/opencode/busy.sh`) asks the OpenCode server every 30 seconds which
sessions have a running agent (`GET /api/session/active`, all projects of
the server), and keeps the one marker `opencode` while a session runs that
waits for no permission and no answer. A tool call counts for as long as it
runs, also for hours, because the watcher refreshes the marker.

**Known limit.** Only a turn of the harness counts as busy. Work with no open
connection that is not a turn is stopped with the pod: a long build left
running in a shell, or a background task after the turn ended. Keep a
connection open for it, or set `workers.idleTimeout: 0`. With Claude Code, a
single tool call that runs longer than 3600 seconds goes stale too.

### What survives a stop

| Survives | Does not survive |
| --- | --- |
| The home volume: login, clones, fetched binaries, conversations | Running processes: builds, shells, tmux and Rex sessions |
| The conversation: the `preStop` hook runs `mooring-session --stop`, so Claude Code saves it, as for any pod stop | Files outside the home volume, and `/tmp` |

Push what must survive. Claude Code resumes the last conversation with
`--continue` when the worker starts again.

## First login per worker

A worker has its own home volume, so it has no Claude Code login yet. Connect
once, run `/login` in its session `main`, and sign in. The worker also clones
the repositories on its own volume, and each worker appears in Remote Control
under its own name, `mooring-<session>-<name>`.

## Limits

- Needs `ingress.mode: gateway`.
- The workers share the session's tokens and ServiceAccount. See
  [Security](security.md#workers).
- No work is moved between pods: each worker has its own clones and its own
  conversations.
- Work that is not a turn of the harness and has no open connection does not
  keep a worker awake. See [Busy is not idle](#busy-is-not-idle).
- Only the harness modules (`claude-code`, `opencode`) send the busy signal.
  A worker without one stops after `idleTimeout` with no connection.
- A worker's name is a DNS label, and `mooring-<session>-<name>` is at most 52
  characters.
- One activator per session. Its pod is replaced, not run twice, on upgrade.
- Removing a name from `workers.names` removes the StatefulSet. Its volume
  stays; delete it yourself.

## Troubleshooting

| What you see | Where to look | Likely cause |
| --- | --- | --- |
| `ssh magni...` hangs, then closes | `kubectl logs deploy/mooring-<session>-activator` | The worker did not answer within `workers.wakeTimeout`. The log says `no answer from ...`. Look at the worker's pod: `kubectl describe pod mooring-<session>-<name>-0` (a pending volume, no node capacity, a slow `fetch`) |
| `ssh magni...` closes at once | The activator log | A host that is no worker or has no server name. Check the `HostName` and `-servername` |
| The log says `not woken` or `replicas not read` | The activator log, `kubectl get role mooring-<session>-activator -o yaml` | The API refused. The Role allows `get` and `patch` on `statefulsets/scale` of the named workers only |
| Certificate error at the client | `kubectl get certificate mooring-<session>-tls` | With `tls.source: existingSecret`, the certificate lacks the worker hosts |
| A worker stops while Claude works | `kubectl logs mooring-<session>-<name>-0 -c agent`, `mooring-busy check` in the pod | No hook ran (your own `modules.claude-code.settings.hooks` set the same events, or Claude Code was not restarted since the upgrade), or the keepalive warned `the activator did not take the hold`. Check the network policy for port 8080 |
| `ssh magni` in the session says it has no key | `mooring-status`, the `agent` log | `workers.ssh.publicKey` is unset, or the Secret is missing or empty. The log says `no key for the workers` |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | `~/.ssh/known_hosts` | The worker's volume was recreated, so its host key changed. Set `ssh.hostKeys.existingSecret` to keep the keys |
| A worker you started by hand stops again | The activator log | It had no connection and no hold for `idleTimeout`. Connect to it, or raise the timeout |

Wake a worker by hand, and put it to sleep again:

```bash
kubectl scale statefulset mooring-<session>-<name> --replicas=1
kubectl scale statefulset mooring-<session>-<name> --replicas=0
```

Read the activator's log, and the state of every worker:

```bash
kubectl logs deploy/mooring-<session>-activator
kubectl get statefulset -l app.kubernetes.io/part-of=mooring-<session>
```
