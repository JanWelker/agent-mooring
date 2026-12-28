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
  accDescr: The plugins and MCP servers require either Claude Code or OpenCode. Repositories and skills require GitHub.
  egm --> harness["claude-code or opencode"]
  impeccable --> harness
  tokeneconomizer --> harness
  openappa --> harness
  mcp --> harness
  repos --> github
  skills --> github
```

- `harness` in the table means you can enable either `claude-code` or
  `opencode`. See [Modules and the harness](#modules-and-the-harness).
- [Repositories](../modules/repos/README.md) and [skills](../modules/skills/README.md)
  use the [GitHub token](../modules/github/README.md). Cloning works even
  without a harness. Claude Code refreshes skills on `SessionStart` and
  OpenCode reloads them at the first prompt of each conversation.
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
| `egm` | plugin | `harness` | build | Elephant-Goldfish Model skills and design reviewers |
| `github` | integration | - | configure, background | GitHub token for gh and git over HTTPS, read on every call, and the git identity of its user |
| `impeccable` | plugin | `harness` | build | Impeccable design skill with its matching local detection engine |
| `mcp` | integration | `harness` | configure | Local and remote MCP servers from the chart for either harness |
| `openappa` | plugin | `harness` | build, configure | OpenAPPA policy enforcement using the selected harness's adapter |
| `opencode` | harness | - | build, fetch, configure, session | OpenCode server in session main for remote OpenCode clients, fetched at start-up and checked against the release's checksums |
| `repos` | integration | `github` | background | Work repositories cloned once into the PVC; never pulled or reset |
| `rex` | runtime | - | build, fetch, configure | Rex session multiplexer; runs the harness session when enabled, with tmux as fallback |
| `skills` | integration | `github` | background, session-start | A shared Agent Skills checkout kept current by fast-forward |
| `tokeneconomizer` | plugin | `harness` | build | TokenEconomizer session analysis, repository facts and failure-loop intervention |
<!-- modules:end -->

## Modules and the harness

To use [EGM](../modules/egm/README.md) reviewers, the
[Impeccable](../modules/impeccable/README.md) design skill and
[TokenEconomizer](../modules/tokeneconomizer/README.md) with OpenCode:

```yaml
modules:
  opencode: {enabled: true}
  egm: {enabled: true}
  impeccable: {enabled: true}
  tokeneconomizer: {enabled: true}
```

Enable only the plugins you need. TokenEconomizer can make extra model
calls through your account. Its experimental OpenCode adapter omits tool
pruning. Impeccable's Claude Code hooks can scan edited UI files automatically.

To use Claude Code, replace the `opencode` line with `claude-code: {enabled: true}`.
Claude Code loads the image's inline plugins through `CLAUDE_CODE_PLUGIN_DIRS`.
OpenCode reads the enabled skills, commands, agents and plugins from
`/tmp/mooring/opencode.json`, rebuilt at each start.

Both harnesses accept the same local and Streamable HTTP
[MCP server definitions](../modules/mcp/README.md) and `${NAME}` secret
references. [Rex](../modules/rex/README.md) sets up its skill for the
selected harness and keeps your session naming preference.

[OpenAPPA](../modules/openappa/README.md) uses separate policies. Claude
Code runs under `clappa`, which activates its hooks. OpenCode uses AppenCode
and a local policy runtime. Check the policy and sandbox requirements before
switching: AppenCode's default policy blocks loading skills.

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
  session-start.sh   optional: runs when a harness conversation starts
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
