# Glossary

**Activator.** The Deployment `mooring-<session>-activator` that runs
`tls-proxy activator`. It wakes a sleeping worker when a connection names its
host, passes the connection through, and stops the worker when it was unused
for `workers.idleTimeout`. See [Sleep and wake](workers.md#sleep-and-wake).

**Dispatch key.** An optional SSH key pair for running commands from the
session pod on its workers. Only the session pod mounts the private key.
Only the workers authorize the public key. See [Dispatch from the session](workers.md#dispatch-from-the-session).

**Empty pod.** A session with no module enabled. It runs sshd and has the
command-line tools, and it starts no harness. It is what `helm install` gives
you with only `session` and `ssh.authorizedKeys` set.

**Fragment.** The Kubernetes side of a module: the file
`chart/agent-mooring/modules/<name>.yaml`. It is a Helm template that renders
to a map with keys such as `kind`, `env`, `egress`, `files`, `secrets` and
`settings`. The chart renders the fragment of every enabled module and merges
the results. See [Modules](modules.md).

**Harness.** The module that runs [Claude Code](../modules/claude-code/README.md)
or the [OpenCode server](../modules/opencode/README.md). A session can have
one harness or none.

**Hold.** A message from a worker to the activator, `POST /hold/<name>`, that
says the worker is in use. `mooring-keepalive` sends one every 60 seconds while
the harness works, so the worker is not stopped as idle. See
[Workers](workers.md#busy-is-not-idle).

**Ingress mode.** How SSH reaches the pod. `ingress.mode` selects a local
port forward (`none`), a dedicated Service address (`loadBalancer`) or TLS
passthrough (`gateway`). See [Connect to a session](connect.md).

**Integration.** A module that connects the session to a service or a
repository: `github`, `repos`, `skills`, `argocd` and `mcp`.

**Module.** A directory under `modules/` plus its fragment, for anything the
chart can turn on. Its manifest is `module.yaml`. The image carries every
module. `modules.<name>.enabled` decides which ones run. Its kind is
`harness`, `plugin`, `integration` or `runtime`.

**Phase.** One of the three stages of start-up. Phase 1 (`fetch` init
container) downloads and verifies software. Phase 2 (`agent` container) is
offline configuration, then sshd. Phase 3 (`background` sidecar) is
network-bound, best-effort work. See [Architecture](architecture.md#start-up-phases).

**Plugin.** A module that extends a harness. For example, `egm` adds skills
and `openappa` enforces a policy. The [module table](modules.md#the-modules)
lists the dependencies for each plugin. `harness` means either Claude Code
or OpenCode.

**PVC.** A Kubernetes PersistentVolumeClaim. Each session pod and each worker
mounts its own claim at `/home/agent`. See [Where state lives](architecture.md#where-state-lives).

**Runtime.** A module that changes how the harness runs. The
[`rex` runtime](../modules/rex/README.md) uses the Rex terminal multiplexer
with tmux as a fallback.

**Session.** One [Helm release](architecture.md#one-release-one-session),
with a long-running pod and optional workers. The `session` value determines
resource names. Inside each pod, `main` is the tmux or Rex session that
runs the harness.

**Tool.** A plain command-line program in the image, such as `kubectl` or
`helm`. A tool is one file under `tools/`. It has no switch, no
configuration and no status. A tool is not a module.

**Worker.** An extra pod with its own home volume, reached at
`<name>.<ingress.domain>`. The activator scales its StatefulSet
`mooring-<session>-<name>` down to zero replicas when idle and back to one
when a client connects. See [Workers](workers.md).
