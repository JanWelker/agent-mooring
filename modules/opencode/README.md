# opencode

A harness module: the [OpenCode](https://opencode.ai) server runs in the
session `main` and restarts whenever it exits. No agent runs in a terminal of
the pod. You work from an OpenCode client on your own machine (the terminal
client, the desktop app or a browser). The client reaches the server through
an SSH port forward or, when you turn it on, at an HTTPS URL.

OpenCode is the harness in place of `claude-code`: at most one harness may be
enabled. [Shared modules](../../docs/modules.md#modules-and-the-harness)
provide EGM, Impeccable, TokenEconomizer, MCP servers and skills.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Reads the pinned release's `SHA256SUMS` and writes the URLs and sha256 sums of the amd64 and arm64 archives (glibc builds) to `/opt/mooring/modules/opencode/fetch.env`. The binary is not in the image, because it is about 270 MB |
| 1, fetch | `mooring-fetch` | Downloads the archive for this architecture, checks its sha256, unpacks `opencode`, keeps the archive and links `~/.local/bin/opencode`. On later starts it checks the kept archive against the pinned sha256 and `opencode` against the archive, and downloads again when either differs |
| 2, configure | `configure.sh` | Links `~/.local/bin/opencode` and writes the server's address, `127.0.0.1` and `modules.opencode.port`, into `~/.config/opencode/service.json`. The other keys of that file stay, the password among them |
| session | `session.sh` | `opencode serve --service` in a restart loop with backoff (5 s doubling to 5 min). It prints the commands below before each start, and, on a worker, runs `busy.sh` beside the server |
| session | `busy.sh` | Every 30 s (`MOORING_OPENCODE_BUSY_INTERVAL`): asks the server whether an agent works and keeps the `mooring-busy` marker. See [Workers](#workers) |

The server runs as OpenCode's background service, so an `opencode` command in
a shell of the pod uses the same server and the same conversations. It
listens on loopback only. The chart opens no port for it: the Service and the
network policy admit port 2222 and nothing else, with or without the HTTPS
URL.

## Connect

`modules.opencode.port` cannot be 2222 (sshd, or the `tls` sidecar in
`gateway` mode) or 2223 (sshd in `gateway` mode). Enabling
[usage metrics](#usage-metrics) also reserves 9464.

The pane of session `main` prints these commands with your host and port
filled in. In `gateway` mode the host is `<session>.<ingress.domain>` and the
`ProxyCommand` from the chart's notes applies. In the other modes add
`-p 2222` and use the address of the Service or of your port forward.

1. Forward the port and leave the command running:

   ```bash
   ssh -N -L 4096:127.0.0.1:4096 agent@<host>
   ```

2. For a browser or the desktop app, ask the server for a one-time link and
   open it. The link works once and expires after five minutes:

   ```bash
   ssh agent@<host> opencode pair --url http://localhost:4096
   ```

3. For the terminal client, pass the server's password:

   ```bash
   OPENCODE_PASSWORD="$(ssh agent@<host> opencode service get password)" \
     opencode --server http://localhost:4096
   ```

If port 4096 is taken on your machine, forward another one, for example
`-L 5000:127.0.0.1:4096`, and use `http://localhost:5000` in both commands.

### A direct URL

In `gateway` mode the server can also answer at the session's own host,
without a port forward:

```yaml
modules:
  opencode:
    enabled: true
    https:
      enabled: true
```

The URL is `https://<session>.<ingress.domain>`, the host you already use for
SSH, on port 443. Nothing else changes: no new host name, certificate, route
or port. The `tls` sidecar already ends TLS for that host. With this option
it offers HTTP/1.1 in the TLS handshake (ALPN): a browser or an OpenCode
client asks for it and reaches the server, and `ssh` through
`openssl s_client` does not ask and reaches sshd as before. A client that
does not ask, as the OpenCode desktop app, reaches the server unless its
first bytes are ssh's.

```bash
ssh agent@<host> opencode pair --url https://<host>
OPENCODE_PASSWORD="$(ssh agent@<host> opencode service get password)" \
  opencode --server https://<host>
```

The first prints a one-time link for a browser or the desktop app, the second
starts the terminal client. The password and the link still come over SSH.
The port forward keeps working. Read [Security](#security) before you turn
this on.

The server works in any directory of the pod: the client chooses the project
directory. Repositories from the `repos` module are under `~/<name>`.

## Model providers

OpenCode needs a model provider. Sign in once; the credentials stay on the
volume in `~/.local/share/opencode/`:

- from a connected client, with its connect command, or
- in a shell of the pod: `opencode auth login`.

The module opens OpenCode's own hosts. A provider's API host is not among
them. With `networkPolicy.type: cilium`, name it in `extraEgress`:

```yaml
extraEgress:
  - host: api.anthropic.com
```

Do not put an API key in `modules.opencode.config`: it is stored in a
ConfigMap and in the Helm release.

## Values

| Key | Meaning |
| --- | --- |
| `agentsMd` | Shared session instructions; `""` disables the chart's guide |
| `modules.opencode.enabled` | Turns the module on |
| `modules.opencode.port` | Loopback TCP port of the server, default `4096` |
| `modules.opencode.https.enabled` | Serves the server at `https://<session>.<ingress.domain>` through the `tls` sidecar. Needs `ingress.mode: gateway`. Default `false` |
| `modules.opencode.usageMetrics.enabled` | Serves [usage metrics](#usage-metrics) on the pod. Default `false` |
| `modules.opencode.config` | Mounted as `/etc/mooring/opencode/opencode.json` with `update: disable` by default |

At startup the chart settings override plugin defaults. The `plugins` and
`skills` arrays are combined. The MCP module then adds its servers.
`OPENCODE_CONFIG` points to the result in `/tmp/mooring/opencode.json`,
rebuilt on every boot. Your own JSON and JSONC files stay untouched. A
server plugin runs `mooring-session-start` at the first prompt of each
conversation to refresh skills and add the environment summary.

The version is the image's `module.yaml` pin, bumped by Renovate. An image
built with `MOORING_BAKE=opencode` carries the binary and downloads nothing.
A project's own `opencode.json` still applies and wins over
`modules.opencode.config`, as in every OpenCode setup.

The chart mounts the guide at `/etc/mooring/opencode/AGENTS.md`. On start,
`configure.sh` links it to `~/.config/opencode/AGENTS.md` if that path is
free. A file or link of your own always wins. This global guide takes
precedence over OpenCode's `~/.claude/CLAUDE.md` fallback on a reused volume.
Set `agentsMd: ""` to remove the managed link and restore normal discovery.
Project `AGENTS.md` files still apply.

## Usage metrics

With `modules.opencode.usageMetrics.enabled: true`, `session.sh` starts a
separate HTTP listener on each running pod, workers included. Scrape
`GET /metrics` on the named `usage-metrics` port (TCP 9464) once a minute.
The chart adds no Service, route or ingress permission. **Restrict ingress
before enabling it:** anyone who can reach this port can read the metrics
without a password. Readers of the Prometheus datasource can see them too.

The exporter opens `~/.local/share/opencode/opencode.db` read-only. It
contacts no provider and exports no prompts, paths, session IDs, account
identifiers or credentials. To inspect a snapshot without opening the port:

```bash
python3 -I /opt/mooring/modules/opencode/usage.py show
```

All series are gauges. A missing reading differs from zero use.

| Metric | Meaning |
| --- | --- |
| `mooring_opencode_read_success` | 1 if the OpenCode query worked, 0 for a missing, locked or incompatible database |
| `mooring_opencode_model_steps`, `mooring_opencode_model_output_tokens` | Per `provider`, `model` and trailing `period` (`1h`, `5h`, `24h`, `7d`): assistant messages and the sum of reported output tokens. Like OpenCode, counts tool steps, subagents and attempts without token reports; excludes copied fork history. Sum across running pods |
| `mooring_subscription_observed_timestamp_seconds` | Latest report per `provider` and `window` (`5h`, `7d`), with `source` and `outlook`. Zero means no current report. For pods sharing an account, select the pod with the latest report for each window |
| `mooring_subscription_used_ratio`, `mooring_subscription_elapsed_ratio` | Fractions of allowance used and window elapsed at that report |
| `mooring_subscription_reset_timestamp_seconds`, `mooring_subscription_forecast_timestamp_seconds` | Unix seconds at reset and, when projected before reset, at exhaustion |

Claude (`claude-agent`) supplies account readings on some replies. Activity
elsewhere can change the balance between reports. OpenAI (`openai`) token
sharing provides model counts here without a quota reading. If the provider
shows a matching window, record its **percentage used** and exact reset
time with UTC offset on the main pod. For example, replace both figures:

```bash
python3 -I /opt/mooring/modules/opencode/usage.py record openai 5h 37 2027-01-01T14:00:00+01:00
```

Use `claude` or `openai` and `5h` or `7d`. The newest valid report wins.
At reset the exporter stops using it. Each manual entry replaces one private
file; remove the file to withdraw it. Prometheus keeps earlier samples
according to its own retention policy.

The forecast divides the time elapsed at the report by the fraction used
and adds that duration to the window start (reset minus window length).
It assumes a steady pace. It waits five minutes after the start and drops
the estimate when it passes or the report ages beyond one hour for `5h`
or one day for `7d`. It never converts model token counts to quota.

## Security

- The server asks every request for a password (HTTP basic authentication,
  user `opencode`). OpenCode generates it at the first start and keeps it in
  `~/.config/opencode/service.json`, mode 0600. It is not in the chart, in a
  Secret or in the environment of the tools the agent runs.
- Reading the password or making a pairing link needs an SSH login, so your
  SSH key is what admits a client. A paired client keeps its access until
  the password changes. To end every client's access, run
  `opencode service set password <new>` in the pod. That stops the server,
  and the pane starts it again with the new password within seconds.
- The server speaks plain HTTP on loopback. The SSH connection encrypts the
  traffic to your machine, or with `https.enabled` the `tls` sidecar does,
  with the session's certificate.
- Without `https.enabled`, nobody reaches the server without an SSH key.
  With it, everyone who can reach the Gateway can send requests, and the
  password alone decides. It is 256 random bits, so guessing is not the
  risk; a leaked password or a flaw in OpenCode's own login is. Nothing
  limits the rate of attempts. The HTTPS connections share the sidecar's 64
  connection slots with SSH.
- `opencode pair --remote` asks a tunnel service (`opentunnel.xyz`) to
  publish the server on the internet. With `networkPolicy.type: cilium` the
  pod cannot reach that service. With a plain NetworkPolicy it can, so do
  not run that command in a session you do not want published. To turn
  pairing off altogether, links for the port forward included, add this to
  `modules.opencode.config`; the terminal client with the password still
  works:

  ```yaml
  policies:
    - effect: deny
      action: experimental.server.pair
      resource: "*"
  ```
- Anyone who can use the server can run commands in the pod as `agent`, like
  anyone with an SSH login.

## Egress

`github.com` and `*.githubusercontent.com` (the release download),
`opencode.ai`, `*.opencode.ai`, `models.dev` and `registry.npmjs.org`, all
TCP 443.

## Workers

A [worker](../../docs/workers.md) of a session with this module runs its own
OpenCode server on its own loopback, with its own password; reach it with a
port forward to the worker's host, or with `https.enabled` at
`https://<name>.<ingress.domain>`.

A worker that works is not stopped as idle, with no client connected. On a
worker (`MOORING_WORKER` and `MOORING_ACTIVATOR` set, as for
`mooring-keepalive`) and nowhere else, the watcher `busy.sh` asks the
server every 30 seconds for the sessions whose agent runs
(`GET /api/session/active`, across all projects) and tells
[`mooring-busy`](../../docs/workers.md#busy-is-not-idle):

| The server says | Counts as |
| --- | --- |
| A session runs: the model answers, a tool runs (for any length of time), a retry waits, a subagent runs | Working |
| Every running session waits for a permission or for your answer | Idle |
| No session runs, or the server does not answer | Idle |

`/opt/mooring/modules/opencode/busy.sh --once` in a shell of the pod says
what it sees now: exit 0 for working. Limits:

- A session that waits for a permission while another of its tool calls
  still runs counts as idle.
- A command left running in the background after the turn ended does not
  count.
- A turn cut off by a killed server is not continued by itself; the worker
  then counts as idle.

## State on the PVC

| Path | Content |
| --- | --- |
| `~/.local/share/mooring/fetch/opencode/<version>/` | The verified binary and its archive (`.archive`), about 400 MB together; `current` links to it |
| `~/.local/bin/opencode` | Link to the binary |
| `~/.config/opencode/AGENTS.md` | Link to the chart guide unless disabled or supplied by the user |
| `~/.config/opencode/service.json` | The server's address and password |
| `~/.config/opencode/`, `~/.local/share/opencode/`, `~/.local/state/opencode/`, `~/.cache/opencode/` | OpenCode's own state: provider credentials, conversations, logs |
| `~/.mooring/usage/<provider>-<window>.json` | Optional manual reading: fraction used, observation time and reset time |
| `~/.mooring-hold` | Created by you: `session.sh` stops restarting the server and leaves a shell |

To remove the module's state, delete
`~/.local/share/mooring/fetch/opencode` and `~/.local/bin/opencode`. The
other paths hold your credentials and conversations.

## Session

`Ctrl-C` during the restart pause, or `touch ~/.mooring-hold`, leaves a shell
in the pane. Remove the file and run
`/opt/mooring/modules/opencode/session.sh` to start the server again.
To restart the managed service, use `opencode service stop` and let the
pane bring it back. `opencode service restart` in a shell starts a separate
server outside the pane without the mounted MCP credentials. The pane
waits until that server ends.
