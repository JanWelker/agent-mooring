# agent-mooring

> A mooring keeps a boat where you left it. This one is for coding agents.

Run [Claude Code](https://code.claude.com) or the [OpenCode](https://opencode.ai)
server on Kubernetes. Disconnect your laptop and the agent keeps working.
Reconnect over SSH from another machine to pick up the same session.

**One Helm release is one session.** You choose what runs in the pod and
connect from your own machine:

```mermaid
flowchart LR
  accTitle: Where the agent runs
  accDescr: Choose one setup. A terminal connects to a shell or Claude Code over SSH. An OpenCode client connects to the server over an SSH tunnel. Each setup keeps the home directory on a persistent volume.
  subgraph client["Your machine"]
    terminal["Terminal"]
    app["OpenCode client"]
  end
  subgraph pod["Kubernetes pod · choose one"]
    shell["Shell or<br/>Claude Code"]
    server["OpenCode server"]
  end
  terminal -->|SSH| shell
  app -->|SSH tunnel| server
  shell --- home[("Persistent home<br/>/home/agent")]
  server --- home
```

If Kubernetes replaces the pod, its processes start over. Your checkouts,
sign-ins and saved conversations [stay on the volume](docs/architecture.md#where-state-lives).

## Quick start

You need Kubernetes 1.29 or newer, a default StorageClass, `helm`, `kubectl`
and an SSH key pair. Use a namespace where `demo` is free. The example
requests 20 GiB of storage, creates no external route and gives the pod
no Kubernetes API token. It needs no Gateway or certificate.

### Choose what to run

In a new directory, create `values.yaml` with your **public** key. Adjust
the path if your key has a different name.

```bash
cat > values.yaml <<EOF
session: demo
ssh:
  authorizedKeys:
    - "$(cat ~/.ssh/id_ed25519.pub)"
EOF
```

For a shell with the [command-line tools](tools/README.md), that's all you
need. To run an agent, add **one** of these lines to `values.yaml`. The
module that runs the agent is called the *harness*.

| How you want to work | Add to `values.yaml` |
| --- | --- |
| [Claude Code in a terminal](#run-claude-code) | `modules: {claude-code: {enabled: true}}` |
| [OpenCode from your own client](#run-the-opencode-server) | `modules: {opencode: {enabled: true}}` |

Both harnesses support [shared skills, EGM, Impeccable, TokenEconomizer,
MCP servers and OpenAPPA](docs/modules.md#modules-and-the-harness).

### Install and connect

Run these commands on your workstation. Leave the port forward running.

```bash
helm upgrade --install demo oci://ghcr.io/janwelker/charts/agent-mooring -f values.yaml
kubectl rollout status statefulset/mooring-demo
kubectl port-forward pod/mooring-demo-0 2222:2222
```

On the first start with a harness, the pod stays in `Init` while it downloads
and verifies the software. If it gets stuck, check
`kubectl logs mooring-demo-0 -c fetch` or follow the
[troubleshooting guide](docs/operations.md#status-and-logs).

In a **second terminal**, check the session without attaching to it:

```bash
ssh -p 2222 agent@localhost mooring-status
```

With no modules enabled, expect `No start-up status recorded in /tmp/mooring/status.`
Run `ssh -p 2222 agent@localhost` for a shell. With a harness, look for
its `configure` row, then follow the matching section below.

To change your choice, edit `values.yaml` and repeat the
[install and connect steps](#install-and-connect). Replacing the pod closes
the old port forward.

## Run Claude Code

With `claude-code` enabled, attach to the running terminal:

```bash
ssh -p 2222 agent@localhost
```

Sign in with `/login` the first time. Press `Ctrl-b`, then `d` to detach
from tmux. Run the same SSH command to reattach to `main`. Claude Code
also starts Remote Control as `mooring-demo`.

See the [Claude Code module](modules/claude-code/README.md) for managed
settings, `CLAUDE.md` and the status line.

## Run the OpenCode server

With `opencode` enabled, the server listens on `127.0.0.1:4096` inside the
pod. In the second terminal, run `ssh -p 2222 agent@localhost opencode service status`.
Once it prints the server URL, ask for a one-time link and open the tunnel:

```bash
ssh -p 2222 agent@localhost opencode pair --url http://localhost:4096
ssh -N -o ExitOnForwardFailure=yes -p 2222 -L 4096:127.0.0.1:4096 agent@localhost
```

Leave both terminals running. Open the link within five minutes in your
browser or the OpenCode desktop app, then
[connect a model provider](modules/opencode/README.md#model-providers).
To reconnect a paired client, restart the port forward and SSH tunnel.
For the terminal client or a direct HTTPS URL, see
[OpenCode connection options](modules/opencode/README.md#connect).

## Remove the demo

Stop the forwards with `Ctrl-C`, then remove the release:

```bash
helm uninstall demo
kubectl get pvc mooring-demo
```

The chart keeps the home volume. It can still contain credentials and
uncommitted work, and storage charges may continue. To reuse it, set
`persistence.existingClaim: mooring-demo` on the next install. Only run
`kubectl delete pvc mooring-demo` if you intend to discard that data.

## Documentation

- [Connect through a LoadBalancer or Gateway](docs/connect.md) to reach the
  pod without `kubectl port-forward`.
- [Explore the architecture](docs/architecture.md) and
  [choose modules](docs/modules.md) for your session.
- [Clone a GitHub repository](docs/modules.md#clone-a-github-repository)
  into the session, or [add workers](docs/workers.md) for parallel jobs.
- [Review security](docs/security.md) before giving the agent credentials
  or [Kubernetes access](docs/security.md#rbac).
- [Check logs, upgrade or back up a session](docs/operations.md).

[All guides](docs/index.md) · [Chart values](docs/values.md) ·
[Homelab example](examples/homelab-values.yaml) ·
[Contributing](CONTRIBUTING.md) · [Report a vulnerability](SECURITY.md)

## Published artifacts

| Artifact | Reference |
| --- | --- |
| Image | `ghcr.io/janwelker/agent-mooring:<version>` (amd64, arm64) |
| TLS sidecar image | `ghcr.io/janwelker/agent-mooring-tls-proxy:<version>` (amd64, arm64) |
| Chart | `oci://ghcr.io/janwelker/charts/agent-mooring` |

The public image contains only open-source software. Claude Code and
[Rex](https://www.superlogical.com/rex) are proprietary. OpenCode is open
source but large. The pod [fetches and verifies](docs/architecture.md#phase-1-fetch)
these binaries when enabled. Both images and the chart are
[signed](docs/release.md#verifying-images-and-chart).

## Trademarks

An independent project, not affiliated with or endorsed by Anthropic. Claude
and Claude Code are trademarks of Anthropic, PBC, named here only to say what
the image runs.

## License

[Apache License 2.0](LICENSE). The license covers this repository's code and
chart, not the third-party software the image installs, which keeps its own
terms.
