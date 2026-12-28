# Modules

A module adds a feature to a session. All modules start disabled. The image
contains their scripts, and the chart chooses which ones run.

## Turn modules on

Set `modules.<name>.enabled: true` in your values file. Choose at most one
harness: [Claude Code](../modules/claude-code/README.md) runs in the pod's
terminal, and [OpenCode](../modules/opencode/README.md) serves clients on
your machine. Leave both off for an SSH shell.

Each arrow points to a dependency you must also enable. Check the
[Requires column](#the-modules) before switching harnesses. Helm reports
missing dependencies when it renders the chart.

```mermaid
flowchart TB
  accTitle: Common module dependencies
  accDescr: egm, openappa and mcp require claude-code. repos and skills both require github.
  egm --> harness["claude-code"]
  openappa --> harness
  mcp --> harness
  repos --> github
  skills --> github
```

- [EGM](../modules/egm/README.md), [OpenAPPA](../modules/openappa/README.md)
  and [MCP servers](../modules/mcp/README.md) require `claude-code`.
  Disable them when switching to OpenCode.
- [Repositories](../modules/repos/README.md) and [skills](../modules/skills/README.md)
  use the [GitHub token](../modules/github/README.md). Cloning works even
  without a harness. Claude Code also updates skills on `SessionStart`.
- [Argo CD](../modules/argocd/README.md) and [Rex](../modules/rex/README.md)
  have no module dependencies.

### Clone a GitHub repository

This example adds a checkout to the [quick start](../README.md#quick-start).
Create a [fine-grained token](security.md#tokens) with read access to the
repository's contents. In Bash, create the Secret in the release namespace.
The prompt keeps the token out of your command history and values file.

```bash
read -rsp 'GitHub token: ' token
printf '\n'
printf '%s' "$token" | kubectl create secret generic mooring-demo-github --from-file=token=/dev/stdin
unset token
```

Merge these entries into the **same** `modules` block as your harness, if
you enabled one. Replace `example/project` with `owner/repository`.

```yaml
modules:
  github:
    enabled: true
  repos:
    enabled: true
    list:
      - repo: example/project
```

Apply the change and check the clone:

```bash
helm upgrade demo oci://ghcr.io/janwelker/charts/agent-mooring -f values.yaml
kubectl rollout status statefulset/mooring-demo
kubectl exec mooring-demo-0 -c agent -- mooring-status
```

The pod can be Ready while `repos` is still `running`. Check again until it
says `ok`, then look in `~/project` in the pod. The default path is
`~/<repository>`. Existing paths are left alone on later starts, so your
local edits survive. If the clone fails, read the
[background log](operations.md#from-the-cluster).

The default Secret name is `mooring-<session>-github`, with key `token`.
To use a different Secret, set `modules.github.secret.name`. For External
Secrets, see the [homelab example](../examples/homelab-values.yaml).

## The modules

`make docs` generates this table from the module manifests. See
[when each script runs](../modules/README.md#when-each-script-runs) for
the phase names, timeouts and failure behaviour. Each
[module directory](../modules/) has a README covering settings, outbound
connections and files left on the volume.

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

## Modules and the harness

The image holds the EGM plugin read-only. When `claude-code` and `egm`
are both enabled, `claude-code`'s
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

   `kind` is `harness`, `plugin`, `integration` or `runtime`. For a plugin,
   declare the harness dependency as in the [EGM manifest](../modules/egm/module.yaml).
   Software the module pins gets a `version:` line with a `# renovate:`
   comment above it. Software the image may not redistribute, or that is
   too large for it, gets a `fetch` section.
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
   `# --` comment on each key, and to `values.schema.json`. Cover the
   fragment in `chart/agent-mooring/tests/`.
6. Run `scripts/check-modules.sh` and `make docs`. Include the generated
   tables in your commit. On a clean checkout, `make modules chart` checks
   that regenerating them produces no changes.

No Dockerfile change is needed: the `modules` stage runs every
`install.sh`. The exact manifest and fragment format, the environment the
scripts get and the invariants are in [`modules/README.md`](../modules/README.md)
and [`modules/EGM.md`](../modules/EGM.md). How to send the change is in
[Contributing](../CONTRIBUTING.md).

Plain command-line tools are not modules. A tool is one file under
[`tools/`](../tools/README.md).
