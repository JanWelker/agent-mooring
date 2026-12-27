# Modules

This page lists the modules, explains how to turn them on, and shows how to
write a new one. A module is anything the chart can switch on: a harness, a
plugin, an integration or a runtime. The image carries all of them. The chart
runs only the ones you enable.

## The modules

The table is generated from each `modules/<name>/module.yaml` by
`scripts/check-modules.sh --docs`. Do not edit it by hand. Each module's
directory has a README with its values, egress hosts, the state it leaves on
the volume and how to remove that state.

<!-- modules:begin -->
| Module | Kind | Requires | Phases | Description |
| --- | --- | --- | --- | --- |
| `argocd` | integration | - | configure | The argocd CLI pointed at the chart's Argo CD server, with the token read on every call |
| `claude-code` | harness | - | build, fetch, configure, session | Claude Code with Remote Control in session main, fetched at start-up and checked against Anthropic's signed manifest |
| `egm` | plugin (claude-code) | `claude-code` | build | The Elephant-Goldfish Model plugin for Claude Code, loaded in place from the image |
| `github` | integration | - | configure, background | GitHub token for gh and git over HTTPS, read on every call, and the git identity of its user |
| `mcp` | integration | `claude-code` | configure | User-scope MCP servers for Claude Code from the chart, merged into ~/.claude.json |
| `openappa` | plugin (claude-code) | `claude-code` | build, configure | OpenAPPA policy enforcement for Claude Code, restored offline from a bundle made at build time |
| `opencode` | harness | - | build, fetch, configure, session | OpenCode server in session main for remote OpenCode clients, fetched at start-up and checked against the release's checksums |
| `repos` | integration | `github` | background | Work repositories cloned once into the PVC; never pulled or reset |
| `rex` | runtime | - | build, fetch, configure | Rex session multiplexer; runs the harness session when enabled, with tmux as fallback |
| `skills` | integration | `github` | background, session-start | A shared skills repository cloned into ~/.claude/skills and kept current by fast-forward |
<!-- modules:end -->

| Module | README |
| --- | --- |
| `argocd` | [modules/argocd](../modules/argocd/README.md) |
| `claude-code` | [modules/claude-code](../modules/claude-code/README.md) |
| `egm` | [modules/egm](../modules/egm/README.md) |
| `github` | [modules/github](../modules/github/README.md) |
| `mcp` | [modules/mcp](../modules/mcp/README.md) |
| `openappa` | [modules/openappa](../modules/openappa/README.md) |
| `opencode` | [modules/opencode](../modules/opencode/README.md) |
| `repos` | [modules/repos](../modules/repos/README.md) |
| `rex` | [modules/rex](../modules/rex/README.md) |
| `skills` | [modules/skills](../modules/skills/README.md) |

The phases in the table are the ones in which the module acts: `build` (image
build), `fetch` (init container), `configure` (agent container, offline),
`background` (sidecar), `session` (the harness's pane command) and
`session-start` (Claude Code's `SessionStart` hook).

## Turn modules on

Each module has `modules.<name>.enabled`, which defaults to `false`. A module
that needs another says so in `requires`, and the chart stops the render with
an error that names the missing one. For example, a session that clones
repositories needs `github`, `repos` and, to run an agent, `claude-code`:

```yaml
modules:
  claude-code:
    enabled: true
  github:
    enabled: true
    secret:
      name: my-github-token
  repos:
    enabled: true
    list:
      - repo: example/project
```

The `github` module reads its token from the Secret `my-github-token`, key
`token`. Create it first:

```bash
kubectl create secret generic my-github-token --from-literal=token=<token>
```

Without `secret.name`, the chart expects a Secret named
`mooring-<session>-github`. With `secrets.source: externalSecrets`, the chart
creates one ExternalSecret per module that needs a Secret; see
[Values](values.md).

At most one harness may be enabled: `claude-code`, which runs Claude Code in
a terminal of the pod, or `opencode`, which runs the OpenCode server for
clients on your own machine.

## Modules and the harness

The plugins `egm` and `openappa` and the integration `mcp` are for Claude
Code: each requires `claude-code`, so the chart refuses them with `opencode`.
`github`, `repos`, `skills`, `argocd` and `rex` work with either harness.

Plugin modules are plugins for a harness. The image holds the EGM plugin
read-only. When `claude-code` and `egm` are both enabled, `claude-code`'s
`configure.sh` links the plugin into `/run/mooring/plugins/` and points
`CLAUDE_CODE_PLUGIN_DIRS` at that directory. Claude Code loads it in place as
`egm@inline`, with no copy on the volume and no network.

OpenAPPA has no plugin directory. Its install writes hooks, an MCP server and
a skill into Claude Code's own files. So the image holds a bundle built at
build time, and `openappa`'s `configure.sh` restores it offline in phase 2.
The session then runs under `clappa`, which turns the hooks on.

When `claude-code` and `rex` are both enabled, `rex`'s `configure.sh` sets up
the Rex skill for Claude Code. The first setup in a home directory turns on
session naming, so Claude names the Rex session after its task. Later starts
keep your choice.

`claude-code` sets a status line in the managed settings. It shows the model,
context use, the session and week limits and the cost. To use another command,
set `modules.claude-code.settings.statusLine`. Times use the pod's time zone;
see [Operations](operations.md#time-zone).

## Write a module

A module is a directory plus a chart fragment. CI (`make modules`) fails when
any required file is missing.

```text
modules/<name>/
  module.yaml        manifest
  install.sh         optional, runs at image build
  configure.sh       optional, phase 2, offline
  background.sh      optional, phase 3, may use the network
  session.sh         harness modules only: the command of session main
  session-start.sh   optional: runs when a Claude Code session starts
  test.sh            image test
  README.md          what it does, values, egress, state, removal
chart/agent-mooring/modules/<name>.yaml    the Kubernetes side
```

Steps:

1. Write `modules/<name>/module.yaml`. A minimal manifest:

   ```yaml
   name: example
   description: One line for the generated table
   kind: integration
   requires: [github]
   background:
     timeout: 120
   ```

   `kind` is `harness`, `plugin`, `integration` or `runtime`. A plugin also
   sets `plugin.for`. Software the module pins gets a `version:` line with a
   `# renovate:` comment above it. Software the image may not redistribute,
   or that is too large for it, gets a `fetch` section.
2. Add the scripts you need. They are executable bash with
   `set -euo pipefail` that source `/usr/local/lib/mooring/lib.sh`. Keep
   `configure.sh` offline: it may write files, make links and call `env_set`.
   Put anything that needs the network in `background.sh`.
3. Write `test.sh` and `README.md`.
4. Write the chart fragment `chart/agent-mooring/modules/<name>.yaml`. It is
   a Helm template that renders to YAML with these keys, all optional except
   `kind`:

   | Key | Effect |
   | --- | --- |
   | `kind`, `requires` | Equal to the manifest. `requires` fails the render when a module is missing |
   | `fetch` | `true` when the manifest has a `fetch` section. Adds the `fetch` init container |
   | `background` | `true` when the module has `background.sh`. Adds the `background` sidecar |
   | `env` | Environment variables for all three containers. The same name from two modules fails the render |
   | `egress` | `{host, ports}` entries. Cilium opens the host, a plain NetworkPolicy opens the ports |
   | `ciliumEgress` | Raw Cilium egress rules, for what a host name cannot say |
   | `files` | `{path, mode, content}` entries, mounted under `/etc/mooring/<name>/` |
   | `secrets` | `{name, key}` entries, mounted under `/var/run/secrets/mooring/<name>/` |
   | `settings` | A map merged into Claude Code's managed settings |
   | `http` | `{port}`: the `tls` sidecar passes HTTPS for the pod's host on to this loopback port. Gateway mode; one module at most |

5. Add `modules.<name>` to `chart/agent-mooring/values.yaml`, with a
   `# --` comment on each key, and to `values.schema.json`.
6. Run `make modules`, then `make docs`, and commit the regenerated files.

No Dockerfile change is needed: the `modules` stage runs every
`install.sh`. The exact manifest and fragment format, the environment the
scripts get and the invariants are in [`modules/README.md`](../modules/README.md)
and [`modules/EGM.md`](../modules/EGM.md). How to send the change is in
[Contributing](../CONTRIBUTING.md).

Plain command-line tools are not modules. A tool is one file under
[`tools/`](../tools/README.md).
