# Glossary

This page defines the words the documentation and the code use. Terms are in
alphabetical order.

**Activator.** The Deployment `mooring-<session>-activator` that runs
`tls-proxy activator`. It wakes a sleeping worker when a connection names its
host, passes the connection through, and stops the worker when it was unused
for `workers.idleTimeout`. See [Workers](workers.md).

**Empty pod.** A session with no module enabled. It runs sshd and has the
command-line tools, and it starts no harness. It is what `helm install` gives
you with only `session` and `ssh.authorizedKeys` set.

**Fragment.** The Kubernetes side of a module: the file
`chart/agent-mooring/modules/<name>.yaml`. It is a Helm template that renders
to a map with keys such as `kind`, `env`, `egress`, `files`, `secrets` and
`settings`. The chart renders the fragment of every enabled module and merges
the results. See [Modules](modules.md).

**Harness.** The module that runs the coding agent in the session:
`claude-code`, or `opencode` for the OpenCode server. At most one harness may
be enabled.

**Hold.** A message from a worker to the activator, `POST /hold/<name>`, that
says the worker is in use. `mooring-keepalive` sends one every 60 seconds while
the harness works, so the worker is not stopped as idle. See
[Workers](workers.md#busy-is-not-idle).

**Integration.** A module that connects the session to something else and
needs no harness code of its own: `github`, `repos`, `skills`, `argocd` and
`mcp`.

**Module.** A directory under `modules/` plus its fragment, for anything the
chart can turn on. Its manifest is `module.yaml`. The image carries every
module. `modules.<name>.enabled` decides which ones run. Its kind is
`harness`, `plugin`, `integration` or `runtime`.

**Phase.** One of the three stages of start-up. Phase 1 (`fetch` init
container) downloads and verifies software. Phase 2 (`agent` container) is
offline configuration, then sshd. Phase 3 (`background` sidecar) is
network-bound, best-effort work. See [Architecture](architecture.md#start-up-phases).

**Plugin.** A module that extends a harness: `egm` and `openappa` for Claude
Code. `plugin.for` in the manifest names the harness. A plugin ships in the
image and needs no network at run time.

**Runtime.** A module that changes how the session runs rather than what it
runs: `rex`, a terminal multiplexer used instead of tmux.

**Session.** One Helm release. It has one pod (and, with `workers.names`, its
workers), one volume, one network policy and one set of secrets. Its name is the `session` value, and its resources are
named `mooring-<session>`. The word also names the tmux or Rex session
`main`, in which the harness runs. The text says which one it means when
that is not clear.

**Tool.** A plain command-line program in the image, such as `kubectl` or
`helm`. A tool is one file under `tools/`. It has no switch, no
configuration and no status. A tool is not a module.

**Worker.** An extra pod of a session, a StatefulSet
`mooring-<session>-<name>` with its own home volume, reached at
`<name>.<ingress.domain>`. It sleeps at zero replicas until the activator wakes
it. See [Workers](workers.md).
