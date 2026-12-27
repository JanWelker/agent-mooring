# Architecture

This page explains what runs in a session's pod, in which order it starts,
how the chart turns modules into Kubernetes objects, and how the image is
built. Read it before you change the start-up, or when a pod does not
behave as you expect. For the vocabulary, see the [glossary](glossary.md).

## One release, one session

One Helm release creates one StatefulSet with one replica. The pod name is
`mooring-<session>-0`. The release also creates a PersistentVolumeClaim
(PVC), a Service, a ConfigMap, a ServiceAccount and a network policy.
Depending on the values it creates a Role, a Certificate, a TLSRoute and
ExternalSecrets. Every object is named `mooring-<session>`. With
`workers.names` it also creates the workers and their activator; see
[Workers](#workers).

The pod runs as uid 1000 with a read-only root file system, all capabilities
dropped, no privilege escalation and the default seccomp profile.

## The pod

| Container | Kind | Image | Present when | Job |
| --- | --- | --- | --- | --- |
| `fetch` | init container | agent image, `mooring-fetch` | an enabled module has software to fetch (`claude-code`, `opencode`, `rex`) | Phase 1: download and verify pinned software into the volume |
| `tls` | native sidecar | tls-proxy image | `ingress.mode: gateway` | Terminate TLS on `:2222` and forward to sshd on `127.0.0.1:2223`. With `modules.opencode.https.enabled`, forward a connection that asked for HTTP/1.1 (ALPN), or for nothing without opening as ssh, to the OpenCode server on loopback instead |
| `background` | native sidecar | agent image, `mooring-background` | an enabled module has background work (`github`, `repos`, `skills`) | Phase 3: network-bound, best-effort work |
| `agent` | main container | agent image, `mooring-entrypoint` under `tini` | always | Phase 2: offline configuration, then the harness session and sshd |

With no module enabled, the pod has only the `agent` container.

```mermaid
flowchart LR
  subgraph pod["Pod mooring-SESSION-0"]
    fetch["fetch<br/>init container<br/>phase 1"]
    tls["tls<br/>gateway mode only<br/>:2222 to 127.0.0.1:2223"]
    bg["background<br/>native sidecar<br/>phase 3"]
    agent["agent<br/>phase 2, then sshd<br/>harness in tmux or Rex"]
  end
  pvc[("PVC<br/>/home/agent")]
  tmp[("emptyDir<br/>/tmp")]
  run[("emptyDir<br/>/run/mooring")]
  cfg[/"ConfigMap<br/>/etc/mooring"/]
  sec[/"Secrets<br/>/var/run/secrets/mooring/MODULE"/]
  fetch --> pvc
  fetch --> tmp
  bg --> pvc
  bg --> tmp
  agent --> pvc
  agent --> tmp
  agent --> run
  cfg -.-> bg
  cfg -.-> agent
  sec -.-> bg
  sec -.-> agent
  tls -- "TCP" --> agent
```

`background` and `agent` mount the same volumes; `fetch` mounts only
`/home/agent` and `/tmp`:

| Mount | Source | Holds |
| --- | --- | --- |
| `/home/agent` | PVC | Everything that must survive a restart. See [Where state lives](#where-state-lives) |
| `/tmp` | emptyDir, 4Gi | Per-start files: the env file, the sshd config, the status files |
| `/run/mooring` | emptyDir, 64Mi | Runtime links, such as the Claude Code plugin directory |
| `/etc/mooring` | ConfigMap, read-only | `ssh/authorized_keys` and the files each module declares |
| `/etc/claude-code` | ConfigMap, read-only | Claude Code's managed settings, when a module contributes any |
| `/var/run/secrets/mooring/<module>/` | Secret, read-only | The module's token, as the file `token` |

The `tls` container mounts only the certificate Secret at `/tls`. With
`rbac.access` not `none`, the `agent` container also gets the projected
ServiceAccount token at `/var/run/secrets/kubernetes.io/serviceaccount`; no
other container has it.

### How SSH reaches sshd

| `ingress.mode` | Route | sshd listens on |
| --- | --- | --- |
| `none` | `kubectl port-forward` to the pod | `0.0.0.0:2222` |
| `loadBalancer` | Service of type LoadBalancer on port 2222 | `0.0.0.0:2222` |
| `gateway` | Gateway API TLSRoute, TLS passthrough by SNI, to the `tls` sidecar | `127.0.0.1:2223` |

The Service always uses port 2222. In `gateway` mode the `tls` sidecar owns
that port and sshd is reachable only from inside the pod. The `tls` sidecar
is a static Go binary in a distroless image, so the one container that faces
the network has no shell and no packages. See
[`cmd/tls-proxy`](../cmd/tls-proxy/EGM.md).

sshd allows user `agent` with public keys only. Its `ForceCommand` is
`mooring-shell`:

- A login without a command prints failed start-up steps, starts the
  session `main` if it is not running, then attaches tmux. When Rex runs
  the session, it prints how to attach from a Rex client and opens a shell.
  With no session, it opens a login shell.
- A login with a command runs that command. `scp`, `rsync` and `sftp` work.

The probes check one thing: that sshd accepts a TCP connection on its port.
The `tls` sidecar's liveness probe runs `/tls-proxy probe`, which completes a
TLS handshake on loopback. It fails when every connection slot is taken, and
the sidecar restarts.

## Workers

`workers.names` adds pods to the session. See the [workers guide](workers.md)
for how to use them. The chart creates, for each name, a StatefulSet
`mooring-<session>-<name>`, a PVC and a ClusterIP Service of the same name,
and once for all of them:

| Object | Name | Job |
| --- | --- | --- |
| Deployment, one replica, strategy `Recreate` | `mooring-<session>-activator` | Runs `tls-proxy activator`, the same binary and image as the `tls` sidecar |
| Service | `mooring-<session>-activator` | Port 2222 (TLS) and 8080 (holds) |
| ServiceAccount, Role, RoleBinding | `mooring-<session>-activator` | `get` and `patch` on `statefulsets/scale` of the named workers, and nothing else |
| TLSRoute | `mooring-<session>-workers` | The worker hosts, to the activator on 2222 |
| NetworkPolicy or CiliumNetworkPolicy | `mooring-<session>-workers`, `mooring-<session>-activator` | See [Security](security.md#workers) |
| ExternalSecret | `mooring-<session>-workers` | The dispatch key, with `externalSecrets` and `workers.ssh.publicKey` |

A worker's pod is the session's pod template with other labels
(`app.kubernetes.io/component: worker`), its own volume, the same ConfigMap
and Secrets, and `ssh.worker_authorized_keys` as its authorized keys (the
session's keys plus `workers.ssh.publicKey`). It has `MOORING_SESSION`
`<session>-<name>`, `MOORING_SSH_DOMAIN` `<name>.<ingress.domain>`,
`MOORING_WORKER` `<name>` and `MOORING_ACTIVATOR`. The session's own pod gets
`MOORING_WORKERS` (the worker hosts, space separated) and `MOORING_ACTIVATOR`.
`MOORING_ACTIVATOR`, `MOORING_WORKERS` and `MOORING_WORKER` are reserved:
`extraEnv` cannot set them. A worker's StatefulSet has no `replicas` field, so Kubernetes starts one
replica at the first install and the activator owns the field after that.

The connection path to a worker:

```text
ssh -> Gateway :443 (TLS passthrough, SNI magni.DOMAIN) -> activator Service :2222
    -> activator (reads the server name, scales the worker 0 to 1, waits)
    -> worker Service :2222 -> worker's tls-proxy -> sshd 127.0.0.1:2223
```

From the session's pod, the same path starts at `ssh magni`, whose
`ProxyCommand` is `openssl s_client -servername <host> -connect
mooring-<session>-activator:2222`.

The activator reads the TLS ClientHello of each connection, takes the server
name, and passes the bytes on unchanged, the ClientHello first. It never ends
TLS and holds no certificate. Its environment:

| Variable | Default | Meaning |
| --- | --- | --- |
| `ACTIVATOR_ROUTES` | none, required | `host=statefulset` pairs, comma separated; set by the chart |
| `ACTIVATOR_IDLE_TIMEOUT` | `1800` | Seconds without a connection or hold before a worker is scaled to zero; `0` never |
| `ACTIVATOR_WAKE_TIMEOUT` | `300` | Seconds a connection waits for its worker |
| `ACTIVATOR_PORT` | `2222` | The TLS passthrough listener |
| `ACTIVATOR_HOLD_PORT` | `8080` | Plain HTTP for the cluster: `POST /hold/<name>` and `GET /healthz` (the probes) |
| `ACTIVATOR_MAX_CONNECTIONS` | `256` | Connections in flight; more are closed at once |
| `ACTIVATOR_SERVICEACCOUNT_DIR` | `/var/run/secrets/kubernetes.io/serviceaccount` | Where the token, `ca.crt` and `namespace` are read from; for tests |

A worker is stopped when it had no open connection and no hold for
`ACTIVATOR_IDLE_TIMEOUT`. On a worker, `mooring-keepalive` is started by
`mooring-entrypoint`. Every 60 seconds, while `mooring-busy check` says a
harness is working, it sends `POST http://$MOORING_ACTIVATOR:8080/hold/$MOORING_WORKER`.
`mooring-busy` keeps one marker file per Claude Code session in
`/tmp/mooring/busy`; the claude-code module's hooks call it. See
[Sleep and wake](workers.md#sleep-and-wake).

## Start-up phases

The pod starts in three phases. Phase 2 needs no network, so SSH never
waits on a download or on GitHub.

```mermaid
sequenceDiagram
  participant K as kubelet
  participant F as fetch (init)
  participant T as tls (sidecar)
  participant B as background (sidecar)
  participant A as agent
  K->>F: start
  F->>F: for each enabled module with a fetch section<br/>use the cache, or download, verify, install and prune
  F-->>K: exit 0 (a non-zero exit keeps the pod in Init)
  K->>T: start sidecar (gateway mode)
  K->>B: start sidecar
  K->>A: start
  par phase 3
    B->>B: wait for the ready marker of phase 2
    B->>B: each module's background.sh in parallel<br/>under its timeout, then write status
  and phase 2
    A->>A: state version, host keys, authorized_keys,<br/>sshd config, env file
    A->>A: each module's configure.sh, offline, 30 s each
    A->>A: write the ready marker
    A->>A: start mooring-session in the background
    A->>A: exec sshd (the probes pass)
  end
  A->>A: mooring-session waits for the repos status, at most 120 s<br/>then starts the harness in tmux or Rex session main
```

### Phase 1: fetch

`mooring-fetch` runs in the `fetch` init container. For each enabled module
whose `module.yaml` has a `fetch` section, it downloads and verifies the
software the image may not redistribute. Modules fetch in parallel, each
under its `fetch.timeout`: 600 s for `claude-code` and `opencode`, 300 s for `rex`.

Two methods exist:

| Method | Module | Check |
| --- | --- | --- |
| `gpg-manifest` | `claude-code` | The image holds Anthropic's signing key and its fingerprint. The init container downloads `manifest.json` and its signature, checks that the signature's primary key has the pinned fingerprint, then checks the binary against the manifest's sha256 |
| `sha256` | `opencode`, `rex` | The image holds the URL and sha256 of the pinned build for each architecture, written at build time. The init container downloads the archive and compares |

Verified files go to `~/.local/share/mooring/fetch/<module>/<version>/`.
`.complete` is written last. The link `current` points at the active
version, other versions are deleted, and each declared binary is linked into
`~/.local/bin/`. The init container keeps what it verified with: the
archive for `sha256`, the manifest and its signature for `gpg-manifest`. The
home volume is writable by the agent, so a cached version is verified again
on every start, offline, against the hash or key in the image: the archive's
sha256, or the stored manifest's signature, and then the binary. One that
verifies is not downloaded again, so later restarts take seconds. One that
does not is deleted and downloaded again. `fetch.mirror` replaces the scheme and host of every
download URL, for clusters without internet access. An image built with
`MOORING_BAKE` carries the files and downloads nothing. Both are described
in [Operations](operations.md#offline-mirror-and-baking).

A failure exits non-zero. The pod stays in `Init` and nothing unverified is
installed. This is the one place where a failure keeps the pod down.

### Phase 2: configure

`mooring-entrypoint` runs in the `agent` container under `tini`. It is
offline: it only writes files. In order:

1. Read `~/.mooring/state-version`. A newer version than the image supports
   means a downgrade: no module is configured, only sshd starts, and the
   status says why. Missing or older, it runs the upgrade steps (version 1
   has none) and writes the current version.
2. Create the status directory and `XDG_RUNTIME_DIR` (`/dev/shm/mooring`).
3. Create the SSH host keys once, under `~/.ssh/host`, or, with `ssh.hostKeys.existingSecret`, copy the Secret's keys to a 0600 tmpfs path.
4. Remove a `~/.ssh/authorized_keys` left by an older image. sshd reads
   the keys from the ConfigMap's read-only `/etc/mooring/ssh/authorized_keys`.
5. Write the env file `/tmp/mooring/env`: the container environment, for
   logins, panes and the background sidecar. It never holds tokens.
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

`mooring-background` runs in the `background` sidecar. It waits up to 120 s
for the ready marker, then runs each enabled module's `background.sh` in
parallel, each under its `background.timeout` (default 180 s). These steps
clone repositories, update the skills checkout and set the git identity. A
failed step is recorded and is not retried until the next pod start. When
all steps are done the sidecar sleeps, because Kubernetes restarts a native
sidecar that exits. Native sidecars need Kubernetes 1.29.

### The session

`mooring-session` starts the session `main`. The pane command is the
harness module's `session.sh`. With the `rex` module on and working, the
session runs in a Rex server; if Rex fails, it runs in tmux for this start.
Before it starts, it waits while the `repos` module's clone is running, for
at most `MOORING_SESSION_WAIT` seconds (default 120). The working directory
is the single cloned repository, otherwise `$HOME`. With no harness module,
nothing starts and a login gets a plain shell.

With workers and the entrypoint's ssh config, `mooring-session` also adds each
worker as a Rex host when Rex runs the session.

`mooring-shell` runs `mooring-session` at every login, so a session that
ended is started again. The pod's `preStop` hook runs
`mooring-session --stop`, so the harness gets a hangup and saves its
conversation before the pod goes.

### Logs and status

Every script prefixes its output with the phase and the module, for example
`[fetch] [claude-code] ...` or `[configure] [mcp] ...`. The output goes to
the container's stdout and stderr, so Kubernetes collects it. Nothing
writes log files. The `agent` container's log holds phase 2, the session
launcher and sshd (`sshd -e`).

A user inside the pod usually cannot read the pod's logs, because
`rbac.access` is `none` by default. So each step also writes a status file
`/tmp/mooring/status/<module>.json` with `state` (`running`, `ok`, `failed`
or `skipped`), `phase`, `started`, `finished`, `exit` and `message` (the
last output line). `mooring-status` prints them. See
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
for one module. See [Modules](modules.md) for the keys of a fragment.

The merge fails the render when:

- two enabled fragments have `kind: harness`;
- an enabled module requires a module that is not enabled;
- two modules set the same environment variable, or a module sets one the
  chart owns;
- the `requires` of the enabled modules form a cycle.

## Where state lives

| Place | Lifetime | Holds |
| --- | --- | --- |
| `/home/agent` (PVC; a worker has its own) | The release, across restarts and upgrades | Host keys, `~/.mooring/state-version`, fetched binaries, Claude Code's login and conversations, repository clones, the skills clone, OpenAPPA's policy and runtime |
| `/tmp` (emptyDir) | The pod | `/tmp/mooring/`: `env`, `ready`, `sshd_config`, `ssh_config` (with workers), `sshd.pid`, `session.lock/`, `status/` and `busy/` (on a worker) |
| `/run/mooring` (emptyDir) | The pod | `plugins/`: links to the enabled Claude Code plugins |
| `/dev/shm/mooring` | The container | `XDG_RUNTIME_DIR`, for the sockets of Claude Code and Rex |
| `/var/run/secrets/mooring` | The pod | Module tokens, mounted from Secrets, never copied |

`XDG_RUNTIME_DIR` is on `/dev/shm` because `fsGroup` leaves `/tmp` and the
home directory shared-writable without the sticky bit, and Claude Code
refuses to put its sockets there.

## The image

The Dockerfile has these stages. `final` is the last stage, so it is the
default target.

```mermaid
flowchart TB
  base["base<br/>Wolfi, pinned by digest<br/>apk packages, user agent 1000"]
  tools["tools<br/>tools/install.sh over tools/*.yaml"]
  modules["modules<br/>modules/*/install.sh<br/>to /opt/mooring"]
  vfetch["verify-fetch<br/>mooring-fetch of every fetch module"]
  verify["verify<br/>the fetched files only"]
  bake["bake<br/>MOORING_BAKE modules<br/>to /opt/mooring/baked"]
  baket["bake-test<br/>claude-code, opencode and rex"]
  tlsb["tls-proxy-build<br/>go build ./cmd/tls-proxy"]
  tlsi["tls-proxy<br/>distroless static image"]
  image["image<br/>base, tools, modules, rootfs"]
  test["test<br/>image plus bake-test<br/>CI only, never pushed"]
  final["final<br/>image plus bake output<br/>the published agent image"]
  base --> tools
  base --> modules
  base --> image
  modules --> vfetch --> verify
  modules --> bake
  modules --> baket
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
| `modules` | Runs each `modules/<name>/install.sh` in name order: Anthropic's signing key, the OpenCode and Rex pins, the EGM plugin, the OpenAPPA bundle |
| `verify-fetch`, `verify` | CI only. Fetch the pinned software of every fetch module with the same code as the init container, so CI checks the pins and Trivy scans the binaries. Never copied into the image |
| `bake`, `bake-test` | Fetch software at build time into `/opt/mooring/baked`. `bake` follows `MOORING_BAKE` and is empty by default. `bake-test` always takes `claude-code`, `opencode` and `rex`, for the test image |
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
