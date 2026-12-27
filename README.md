# agent-mooring

> A mooring keeps a boat where you left it. This one is for coding agents.

agent-mooring is a container image and a Helm chart that run a coding agent
as a long-running pod on Kubernetes. One Helm release is one session: one
pod, one persistent volume, one network policy and one set of secrets. You
reach the pod over SSH. The pod keeps the agent's conversation and working
copies across restarts, so you can pick the work up from any device.

A harness is a module you turn on. [Claude Code](https://code.claude.com)
runs in a terminal of the pod. The [OpenCode](https://opencode.ai) server
runs in the pod for OpenCode clients on your own machine. Plugins,
integrations and the [Rex](https://www.superlogical.com/rex) terminal
multiplexer are modules too. With no module on, the pod is an SSH
server with the Kubernetes command-line tools and nothing else.

| Artifact | Reference |
| --- | --- |
| Image | `ghcr.io/janwelker/agent-mooring:<version>` (amd64, arm64) |
| TLS sidecar image | `ghcr.io/janwelker/agent-mooring-tls-proxy:<version>` (amd64, arm64) |
| Chart | `oci://ghcr.io/janwelker/charts/agent-mooring` |

The image holds only open-source software. Claude Code and Rex are not open
source, so the pod downloads and verifies them when it starts. So it does
with OpenCode, which is open source but large. Images and
chart are signed; see [Releases](docs/release.md).

## Quick start

You need Kubernetes 1.29 or newer with a default StorageClass, `helm`,
`kubectl` and an SSH key pair. No Cilium, Gateway API, cert-manager or
External Secrets is needed.

Put your public key in a values file. `session` and `ssh.authorizedKeys` are
the only required values:

```bash
cat > values.yaml <<EOF
session: demo
ssh:
  authorizedKeys:
    - "$(cat ~/.ssh/id_ed25519.pub)"
EOF
```

Install the chart and wait for the pod:

```bash
helm install demo oci://ghcr.io/janwelker/charts/agent-mooring -f values.yaml
kubectl rollout status statefulset/mooring-demo
```

The default `ingress.mode: none` creates no external route. Forward the SSH
port and log in:

```bash
kubectl port-forward pod/mooring-demo-0 2222:2222
```

In a second terminal:

```bash
ssh -p 2222 agent@localhost
```

You get a shell with `kubectl`, `helm`, `argocd`, `cilium` and `bao` on the
`PATH`. No harness runs, because no module is on. `mooring-status` lists the
start-up steps of the modules that are on:

```console
$ mooring-status
No start-up status recorded in /tmp/mooring/status.
```

## Run Claude Code

Turn the `claude-code` module on. Add this to `values.yaml`:

```yaml
modules:
  claude-code:
    enabled: true
```

Upgrade the release:

```bash
helm upgrade demo oci://ghcr.io/janwelker/charts/agent-mooring -f values.yaml
```

The new pod starts in `Init` while the `fetch` init container downloads
Claude Code and checks it against Anthropic's signed manifest. When the pod
is Ready, forward the port again and log in. The login attaches tmux session
`main`, which runs Claude Code. On the first run, sign in with `/login`.
Detach with `Ctrl-b d`; Claude Code keeps running. The session also appears
in the Claude apps as `mooring-demo` through Remote Control.

If the download fails, the pod stays in `Init`. `kubectl logs
mooring-demo-0 -c fetch` names the module, the URL and the reason.

## Run the OpenCode server

To work from an OpenCode client on your machine instead, turn the `opencode`
module on in place of `claude-code`:

```yaml
modules:
  opencode:
    enabled: true
```

After the upgrade the pod runs the OpenCode server on loopback port 4096.
Forward the port over SSH and ask for a one-time link:

```bash
ssh -N -p 2222 -L 4096:127.0.0.1:4096 agent@localhost &
ssh -p 2222 agent@localhost opencode pair --url http://localhost:4096
```

Open the link in a browser or in the OpenCode desktop app. The
[module's README](modules/opencode/README.md) has the terminal client, model
providers, what protects the server, and an option to serve it at an HTTPS
URL without the port forward.

To spread parallel work over more nodes, add workers: pods of the same session
that sleep until you connect to them. See [Workers](docs/workers.md).

The other modules turn on the same way: `egm`, `openappa`, `mcp`, `skills`,
`repos`, `github`, `argocd` and `rex`. The first three need `claude-code`. The [modules page](docs/modules.md)
lists them, and the [values reference](docs/values.md) lists every key.

## Documentation

| Page | What it covers |
| --- | --- |
| [Documentation index](docs/index.md) | Where to start |
| [Architecture](docs/architecture.md) | Pod, start-up phases, workers, image |
| [Modules](docs/modules.md) | What each module does, how to write one |
| [Workers](docs/workers.md) | Extra pods that sleep until used, to spread parallel work over nodes |
| [Operations](docs/operations.md) | Status, logs, upgrades, backups, mirrors, moving from 0.x |
| [Security](docs/security.md) | Threat model, and what each control does and does not do |
| [Values](docs/values.md) | Every chart value, generated |
| [Releases](docs/release.md) | How releases are made and verified |
| [Glossary](docs/glossary.md) | The words this project uses |
| [Contributing](CONTRIBUTING.md) | Build, test, add a module or a tool |
| [Security policy](SECURITY.md) | Reporting a vulnerability |

[`examples/homelab-values.yaml`](examples/homelab-values.yaml) is a complete
setup with Cilium, a Gateway, cert-manager and External Secrets.

## Trademarks

An independent project, not affiliated with or endorsed by Anthropic. Claude
and Claude Code are trademarks of Anthropic, PBC, named here only to say what
the image runs.

## License

[Apache License 2.0](LICENSE). The license covers this repository's code and
chart, not the third-party software the image installs, which keeps its own
terms.
