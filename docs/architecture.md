# Architecture

[Pod](#the-pod) · [Start-up](#start-up-phases) · [Modules](#modules-and-the-chart) ·
[State](#where-state-lives) · [Workers](#workers) · [Image build](#the-image)

## One release, one session

A Helm release runs one session pod in a StatefulSet. Closing SSH leaves the
pod running. Replacing the pod ends its processes, but the new pod mounts
the same home directory at `/home/agent`.

For example, `session: demo` gives you `mooring-demo-0`. In Gateway mode,
adding `magni` to `workers.names` gives you a second pod on demand. The two
pods use the same module settings and access rights. Each has its own
PersistentVolumeClaim (PVC), so an edit in one checkout is visible only
in that pod.

```mermaid
flowchart TB
  accTitle: A session with one optional worker
  accDescr: The demo pod and its worker magni share settings and module credentials. Each mounts a separate persistent home directory.
  config["Session: demo<br/>Shared settings"]
  config --> main["Session pod"]
  config -.-> worker["Optional worker"]
  main --> home[("demo's PVC<br/>/home/agent")]
  worker --> other[("magni's PVC<br/>/home/agent")]
```

By default the StatefulSet, Service, ConfigMap, ServiceAccount, network
policy and home claim use the name `mooring-<session>`. The chart can also
create a Role and RoleBinding, a Certificate, a TLSRoute and ExternalSecrets.
See [Workers](#workers) for the extra resources in the example.

## The pod

The [quick start](../README.md#quick-start) with no modules runs just
`agent`. All containers run as uid 1000 with a read-only root file system,
all capabilities dropped, no privilege escalation and the default seccomp
profile.

| Container | Kind | Present when | Job |
| --- | --- | --- | --- |
| `fetch` | Init container | `claude-code`, `opencode` or `rex` enabled | Verify cached or downloaded binaries before the pod can start |
| `tls` | Native sidecar | `ingress.mode: gateway` | End TLS on port 2222 and forward to sshd or the optional OpenCode HTTP endpoint |
| `background` | Native sidecar | `github`, `repos` or `skills` enabled | Wait for configuration, then run network tasks in parallel |
| `agent` | Main container | Always | Configure modules offline, start the harness if enabled and serve SSH |

`fetch`, `background` and `agent` use the agent image. The following
mounts are shared by `background` and `agent`. Only the first two are
available to `fetch`.

| Mount | Source | Holds |
| --- | --- | --- |
| `/home/agent` | PVC | Everything that must survive a restart. See [Where state lives](#where-state-lives) |
| `/tmp` | emptyDir, 4Gi | Per-start files: the env file, the sshd config, the status files |
| `/run/mooring` | emptyDir, 64Mi | Runtime links, such as the Claude Code plugin directory |
| `/etc/mooring` | ConfigMap, read-only | `ssh/authorized_keys` and the files each module declares |
| `/etc/claude-code` | ConfigMap, read-only | Claude Code's managed settings, when a module contributes any |
| `/var/run/secrets/mooring/<module>/` | Secret, read-only | The `github` or `argocd` token, or one file per `mcp.secretEnv` name. `background` mounts only the Secrets a fragment names in `backgroundSecrets` (the GitHub token) |

The `tls` container mounts only the certificate Secret at `/tls`. With
`rbac.access` not `none`, the `agent` container also gets the projected
ServiceAccount token at `/var/run/secrets/kubernetes.io/serviceaccount`; no
other container in this pod has it. The optional [SSH host keys](security.md#ssh-host-keys)
and [worker dispatch key](security.md#workers) also mount only in `agent`.

### How SSH reaches sshd

| `ingress.mode` | Route | sshd listens on |
| --- | --- | --- |
| `none` | `kubectl port-forward` to the pod | `0.0.0.0:2222` |
| `loadBalancer` | Service of type LoadBalancer on port 2222 | `0.0.0.0:2222` |
| `gateway` | Gateway API TLSRoute, TLS passthrough by SNI, to the `tls` sidecar | `127.0.0.1:2223` |

The [connection guide](connect.md) shows each path and its SSH command.
The Service always uses port 2222. In `gateway` mode the `tls` sidecar owns
that port and sshd listens on loopback. The sidecar runs a
[static Go binary](../cmd/tls-proxy/EGM.md) in a distroless image.

By default the sidecar forwards every connection to sshd. With
`modules.opencode.https.enabled`, it routes connections that negotiate
`http/1.1` via ALPN to [OpenCode](security.md#the-opencode-server).
Without ALPN it waits up to one second for four bytes. An `SSH-` prefix
or fewer than four bytes sends the connection to sshd. Any other four
bytes send it to OpenCode.

sshd allows user `agent` with public keys only. Its `ForceCommand` is
`mooring-shell`:

- A login without a command prints failed start-up steps, starts the
  session `main` if it is not running, then attaches tmux. When Rex runs
  the session, it prints how to attach from a Rex client and opens a shell.
  With no session, it opens a login shell.
- A login with a command runs that command. `scp`, `rsync` and `sftp` work.

The `agent` probes check that sshd accepts a TCP connection on its port.
The `tls` sidecar's liveness probe runs `/tls-proxy probe`, which completes a
TLS handshake on loopback. It fails when every connection slot is taken, and
the sidecar restarts.

## Start-up phases

**SSH waits for verified downloads and offline configuration.** Once
configuration finishes, sshd can accept connections while the background
sidecar clones repositories. The harness launcher waits up to 120 seconds
for `repos`. This is why a pod can be Ready before `main` appears.

The diagram shows a session with a harness and `repos`. In Gateway mode
Kubernetes also starts `tls` before `background`.

```mermaid
sequenceDiagram
  accTitle: What must finish before SSH and the harness start
  accDescr: Fetch must succeed before the sidecars and agent start. After offline configuration, sshd can accept connections while repositories clone. The harness waits up to 120 seconds for repos.
  participant F as fetch
  participant K as kubelet
  participant A as agent
  participant B as background
  K->>F: Start init container
  Note over F: Phase 1<br/>Verify binaries
  F-->>K: Success
  K->>B: Start sidecar
  K->>A: Start main container
  Note over A: Phase 2<br/>Configure offline
  A-->>B: Write ready file
  par SSH
    K->>A: Probe sshd
    A-->>K: Port open
  and Background work and harness
    Note over B: Phase 3<br/>Clone repos
    B-->>A: Write repos status
    Note over A: Start main after repos<br/>or after 120 s
  end
```

The ready file signals the sidecar. Kubernetes checks sshd separately.
While `main` is starting, an interactive login can wait for the launcher.
An SSH command such as `mooring-status` runs immediately.
For a failed start, [match the phase to the container log](operations.md#status-and-logs).

### Phase 1: fetch

`mooring-fetch` runs in the `fetch` init container. It handles each enabled
module whose `module.yaml` has a `fetch` section. Modules fetch in parallel,
each under its `fetch.timeout`: 600 s for `claude-code` and `opencode`,
300 s for `rex`.

| Method | Module | Check |
| --- | --- | --- |
| `gpg-manifest` | `claude-code` | Verify the release manifest against Anthropic's signing key and pinned fingerprint, then check the binary's SHA-256 against the manifest |
| `sha256` | `opencode`, `rex` | Compare the downloaded archive's SHA-256 with the checksum pinned in the image for this architecture |

Verified files go to `~/.local/share/mooring/fetch/<module>/<version>/`.
The init container writes `.complete` last, points `current` at that version,
links the binaries into `~/.local/bin/` and removes old versions.

The agent can write to the home volume. On every start, `fetch` rechecks
the saved archive or signed manifest offline and compares the cached binary
with it. A valid cache saves the download. An invalid cache is deleted and
fetched again. If the new download or verification fails, the pod stays in
`Init`. A home volume whose state version the image does not support is
left alone: nothing is fetched, linked or deleted, and the pod starts so
sshd is reachable. For restricted networks, see [mirrors and baking](operations.md#offline-mirror-and-baking).

### Phase 2: configure

`mooring-entrypoint` runs in the `agent` container under `tini`. It is
offline: it only writes files. In order:

1. Prepare the status directory and check `~/.mooring/state-version`.
   An unsupported version skips module configuration and automatic harness
   startup. sshd still starts. A missing or older version is raised to the
   image's; a stored version is never lowered. See [Upgrades](operations.md#upgrades-and-the-state-version).
2. Create `XDG_RUNTIME_DIR` (`/dev/shm/mooring`).
3. Create the SSH host keys once, under `~/.ssh/host`, or, with `ssh.hostKeys.existingSecret`, copy the Secret's keys to a 0600 tmpfs path.
4. Remove a `~/.ssh/authorized_keys` left by an older image. sshd reads
   the keys from the ConfigMap's read-only `/etc/mooring/ssh/authorized_keys`.
5. Write the env file `/tmp/mooring/env` for logins, panes and the
   background sidecar. The module tokens stay in their Secret mounts.
6. Write the sshd config. With workers and a dispatch key, also write the ssh
   client config `/tmp/mooring/ssh_config`, which
   `/etc/ssh/ssh_config.d/mooring.conf` includes: one `Host` entry per worker.
7. Run each enabled module's `configure.sh`, in the order of
   `MOORING_MODULES`, each under `timeout -k 5 30`. A failure is recorded in
   the module's status file and does not stop the loop.
8. Write the ready marker `/tmp/mooring/ready`.
9. When a harness module is enabled, start `mooring-session` in the
   background. On a worker, start `mooring-keepalive` in the background.
10. `exec` sshd in the foreground. Its log goes to the container log.

`MOORING_MODULES` lists the enabled modules, each after the modules it
requires. `scripts/check-modules.sh` rejects network commands in any
`configure.sh`.

### Phase 3: background

`mooring-background` waits up to 120 seconds for the ready file. If the
file never appears, the sidecar marks all background steps as failed.
Otherwise it runs the enabled modules' `background.sh` scripts in parallel,
each with its own `background.timeout` (default 180 seconds). These steps
clone repositories, update the skills checkout and set the Git identity.

It checks the state version again after the ready file appears. With an
unsupported version no step runs.

The sidecar records the result of each step and then sleeps. Failed steps
retry on the next pod start. Kubernetes would restart a native sidecar that
exits, even after success.

### The session

`mooring-session` starts the session `main`. The pane command is the
harness module's `session.sh`. With the `rex` module on and working, the
session runs in a Rex server; if Rex fails, it runs in tmux for this start.
Before it starts, it waits while the `repos` module's clone is running, for
at most `MOORING_SESSION_WAIT` seconds (default 120). The working directory
is the single cloned repository, otherwise `$HOME`. With no harness module,
or on a home volume whose state version the image does not support, nothing
starts and a login gets a plain shell.

With workers and the entrypoint's ssh config, `mooring-session` also adds each
worker as a Rex host when Rex runs the session.

`mooring-shell` runs `mooring-session` at every interactive login to restart
a session that ended. On a normal shutdown the pod's `preStop` hook runs
`mooring-session --stop`, giving the harness a chance to save the conversation.

### Logs and status

Start-up steps prefix their output with the phase and the module, for example
`[fetch] [claude-code] ...` or `[configure] [mcp] ...`. The output goes to
the container's stdout and stderr, so Kubernetes collects it.
The `agent` container's log holds phase 2, the session
launcher and sshd (`sshd -e`).

A user inside the pod usually cannot read the pod's logs, because
`rbac.access` is `none` by default. So each step also writes a status file
`/tmp/mooring/status/<module>.json` with `state` (`running`, `ok`, `failed`
or `skipped`), `phase`, `started`, `finished`, `exit` and `message` (the
last output line). `phases` keeps one such record per phase, so a later
phase does not hide an earlier failure; the top-level fields summarise them.
`mooring-status` prints one row per phase. See
[Operations](operations.md#status-and-logs).

## Modules and the chart

A module is one directory under `modules/` plus one file under
`chart/agent-mooring/modules/`. The image carries every module. The chart
decides which ones run.

For each `modules.<name>` that is enabled, the chart's `mooring.modules`
helper renders `chart/agent-mooring/modules/<name>.yaml` with `tpl` and
reads the result as YAML. That result is a fragment. The helper merges all
fragments into the StatefulSet, the ConfigMap, the network policy, the
Secret mounts and Claude Code's managed settings. No template has an `if`
for one module. Before ordering the modules, Helm resolves `requires: [harness]`
to the selected harness. See [Modules](modules.md) for the keys of a fragment.

The merge fails the render when:

- two enabled fragments have `kind: harness`;
- two fragments request an `http` endpoint on the TLS sidecar;
- an enabled module requires a module that is not enabled;
- two modules set the same environment variable, or a module sets one the
  chart owns;
- the `requires` of the enabled modules form a cycle.

## Where state lives

| Place | Lifetime | Holds |
| --- | --- | --- |
| `/home/agent` (PVC; a worker has its own) | Until the claim is deleted, including after `helm uninstall` | Host keys by default, `~/.mooring/state-version`, fetched binaries, Claude Code login, OpenCode password and provider credentials, saved conversations, clones and OpenAPPA policy |
| `/tmp` (emptyDir) | The pod | `/tmp/mooring/`: `env`, `ready`, `sshd_config`, `ssh_config` (with workers), `sshd.pid`, `session.lock/`, `status/`, `opencode.json` (with OpenCode) and `busy/` (on a worker) |
| `/run/mooring` (emptyDir) | The pod | `plugins/`: links to the enabled Claude Code plugins |
| `/dev/shm/mooring` | The container | `XDG_RUNTIME_DIR`, for the sockets of Claude Code and Rex |
| `/var/run/secrets/mooring` | Mounted for the pod's lifetime | Module credentials projected from Kubernetes Secrets |

`XDG_RUNTIME_DIR` is on `/dev/shm` because `fsGroup` leaves `/tmp` and the
home directory shared-writable without the sticky bit, and Claude Code
refuses to put its sockets there.

## Workers

Each entry in `workers.names` adds a StatefulSet `mooring-<session>-<name>`,
a PVC and a ClusterIP Service of the same name. The chart omits `replicas`.
Kubernetes defaults to one replica on first install. After that, the
activator scales the worker [up and down](workers.md#sleep-and-wake).

These resources serve all workers in the release:

| Object | Name | Job |
| --- | --- | --- |
| Deployment, one replica, strategy `Recreate` | `mooring-<session>-activator` | Runs `tls-proxy activator`, the same binary and image as the `tls` sidecar |
| Service | `mooring-<session>-activator` | Port 2222 (TLS) and 8080 (holds) |
| ServiceAccount, Role, RoleBinding | `mooring-<session>-activator` | `get` and `patch` on `statefulsets/scale` of the named workers only |
| TLSRoute | `mooring-<session>-workers` | Routes the worker hosts to the activator on 2222 |
| NetworkPolicy or CiliumNetworkPolicy | `mooring-<session>-workers`, `mooring-<session>-activator` | See [Security](security.md#workers) |
| ExternalSecret | `mooring-<session>-workers` | The dispatch key, with `externalSecrets` and `workers.ssh.publicKey` |

A worker uses the session's pod template with the label
`app.kubernetes.io/component: worker`, its own claim and the ConfigMap key
`ssh.worker_authorized_keys` (the session's keys plus `workers.ssh.publicKey`).
For the `demo` session and worker `magni`, the chart sets:

| Environment variable | Session pod | Worker pod |
| --- | --- | --- |
| `MOORING_SESSION` | `demo` | `demo-magni` |
| `MOORING_SSH_DOMAIN` | `demo.ssh.example.com` | `magni.ssh.example.com` |
| `MOORING_ACTIVATOR` | `mooring-demo-activator` | `mooring-demo-activator` |
| `MOORING_WORKERS` | `magni.ssh.example.com` (space-separated for several workers) | Unset |
| `MOORING_WORKER` | Unset | `magni` |

### The activator

Both [routes to a worker](workers.md#what-a-worker-is) arrive at the
activator on port 2222. It reads the server name from the TLS ClientHello,
wakes the named worker if necessary and waits for its Service on port 2222.
It forwards the original bytes, starting with the ClientHello. Only the
worker's `tls` sidecar holds the certificate and terminates TLS.

| Variable | Default | Meaning |
| --- | --- | --- |
| `ACTIVATOR_ROUTES` | none, required | `host=statefulset` pairs, comma separated; set by the chart |
| `ACTIVATOR_IDLE_TIMEOUT` | `1800` | Seconds without a connection or hold before a worker is scaled to zero; `0` never |
| `ACTIVATOR_WAKE_TIMEOUT` | `300` | Seconds a connection waits for its worker |
| `ACTIVATOR_PORT` | `2222` | The TLS passthrough listener |
| `ACTIVATOR_HOLD_PORT` | `8080` | Plain HTTP for the cluster: `POST /hold/<name>` and `GET /healthz` (the probes) |
| `ACTIVATOR_MAX_CONNECTIONS` | `256` | Connections in flight; more are closed at once |
| `ACTIVATOR_SERVICEACCOUNT_DIR` | `/var/run/secrets/kubernetes.io/serviceaccount` | Where the token, `ca.crt` and `namespace` are read from; for tests |

On a worker, `mooring-entrypoint` starts `mooring-keepalive`. Every 60
seconds, while `mooring-busy check` finds a current marker in
`/tmp/mooring/busy`, it sends `POST http://$MOORING_ACTIVATOR:8080/hold/$MOORING_WORKER`.
The [worker guide](workers.md#busy-is-not-idle) explains how Claude Code
and OpenCode set these markers.

## The image

The Dockerfile has these stages. `final` is the last stage, so it is the
default target.

```mermaid
flowchart TB
  accTitle: Docker build stages
  accDescr: Wolfi provides the base for tools, modules and the agent image. CI fetches and tests extra binaries. The TLS sidecar builds independently.
  base["base<br/>Wolfi"]
  tools["tools"]
  modules["modules"]
  fetch["fetch<br/>mooring-bake"]
  vfetch["verify-fetch"]
  verify["verify<br/>CI scan"]
  bake["bake<br/>Empty by default"]
  baket["bake-test"]
  tlsb["tls-proxy-build"]
  tlsi["tls-proxy<br/>Sidecar image"]
  image["image"]
  test["test<br/>CI tests"]
  final["final<br/>Agent image"]
  base --> tools
  base --> modules
  base --> image
  modules --> fetch
  fetch --> vfetch --> verify
  fetch --> bake
  fetch --> baket
  tools --> image
  modules --> image
  image --> test
  baket --> test
  image --> final
  bake --> final
  tlsb --> tlsi
```

| Stage | Purpose |
| --- | --- |
| `base` | Wolfi base image pinned by digest, the apk packages (openssh, openssl, tmux, git, gh, jq, yq, nodejs, python, gnupg, tzdata and others) and the `agent` user |
| `tools` | Runs `tools/install.sh`, which downloads and verifies every `tools/*.yaml` into `/out`: kubectl, helm, argocd, cilium, bao, hadolint, kubeconform, git-cliff |
| `modules` | Runs each `modules/<name>/install.sh` in name order: Anthropic's signing key, the OpenCode and Rex pins, EGM, Impeccable, TokenEconomizer and the OpenAPPA bundle |
| `fetch` | `modules` plus `rootfs/` (the init container's fetch code) and `mooring-bake`, the one script both bake stages run. Never copied into the image |
| `verify-fetch`, `verify` | CI only. Fetch the pinned software of every fetch module with the same code as the init container, so CI checks the pins and Trivy scans the binaries. Never copied into the image. Needs `CLAUDE_CODE_VERSION`, the chart's pin |
| `bake`, `bake-test` | Fetch software at build time with `mooring-bake`, each into its own `/out`, copied to `/opt/mooring/baked`. `bake` follows `MOORING_BAKE`, is empty by default and is the only one `final` takes. `bake-test` always takes `claude-code`, `opencode` and `rex`, for the test image, and needs `CLAUDE_CODE_VERSION` |
| `tls-proxy-build`, `tls-proxy` | Build the TLS sidecar and put it in a distroless static image |
| `image` | The agent image without baked files: base, tools, modules and `rootfs/` |
| `test` | `image` plus the baked files, so module tests can run offline. CI only |
| `final` | `image` plus the `bake` output. This is what is published |

`rootfs/` holds only what no module owns: the runtime scripts
(`mooring-entrypoint`, `mooring-fetch`, `mooring-background`,
`mooring-session`, `mooring-shell`, `mooring-status`,
`mooring-session-start`, `mooring-token`, `mooring-busy`,
`mooring-keepalive`), the `gh` and `argocd` token wrappers, `lib.sh`, the
profile snippet, `/etc/tmux.conf` and `/etc/ssh/ssh_config.d/mooring.conf`.

The public image has no Claude Code, no OpenCode, no Rex and no Claude Agent SDK. A
license check in CI fails the build when the image has a license outside
[`scripts/licenses-allowed.txt`](../scripts/licenses-allowed.txt) or has
baked files. How the images are built, signed and released is on the
[releases page](release.md).
