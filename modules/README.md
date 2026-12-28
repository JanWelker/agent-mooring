# Modules

A module is a directory for anything the chart can turn on: a harness, a
plugin, an integration or a runtime. The image carries every module; the
chart's `modules.<name>.enabled` decides which ones run, and passes their
names to the containers in `MOORING_MODULES`.

| Module | Kind | What it adds |
| --- | --- | --- |
| [`claude-code`](claude-code/README.md) | harness | Claude Code in session `main` |
| [`opencode`](opencode/README.md) | harness | The OpenCode server in session `main`, for remote OpenCode clients |
| [`egm`](egm/README.md) | plugin | The Elephant-Goldfish Model plugin |
| [`impeccable`](impeccable/README.md) | plugin | Frontend design skill and engine |
| [`tokeneconomizer`](tokeneconomizer/README.md) | plugin | Token usage and failure-loop detection |
| [`openappa`](openappa/README.md) | plugin | OpenAPPA policy enforcement |
| [`mcp`](mcp/README.md) | integration | MCP servers from the chart |
| [`skills`](skills/README.md) | integration | A shared skills repository |
| [`repos`](repos/README.md) | integration | Work repositories, cloned once |
| [`github`](github/README.md) | integration | GitHub token for gh and git, git identity |
| [`argocd`](argocd/README.md) | integration | The argocd CLI with a token |
| [`rex`](rex/README.md) | runtime | Rex instead of tmux for the session |

## Layout

```text
modules/<name>/
  module.yaml        manifest
  install.sh         optional, build time
  configure.sh       optional, phase 2 (agent container, offline)
  background.sh      optional, phase 3 (background sidecar, network)
  session.sh         harness modules only: the command of session main
  session-start.sh   optional: run when a harness session starts
  test.sh            image test
  README.md          what it does, values, egress, PVC state, removal
chart/agent-mooring/modules/<name>.yaml   the Kubernetes side
```

## When each script runs

| Script | When | Runs as | Limits |
| --- | --- | --- | --- |
| `install.sh` | Image build, `modules` stage, in name order, under `bash` | root, network | Writes only below `/opt/mooring/` (and `/usr/local/bin/appa`). `DESTDIR` prefixes every path for local runs. `TARGETARCH` is set. The tools of `tools/` are not there |
| `fetch` section | Pod start, `fetch` init container (`mooring-fetch`) | uid 1000, network | `fetch.timeout`, default 300 s; a failure keeps the pod in `Init` |
| `configure.sh` | Pod start, `agent` container (`mooring-entrypoint`), in the order of `MOORING_MODULES` | uid 1000, offline | 30 s; only files, links and `env_set`; no network command (CI checks) |
| `background.sh` | `background` sidecar (`mooring-background`), all in parallel, after phase 2 | uid 1000, network | `background.timeout`, default 180 s; not retried before the next pod start |
| `session.sh` | `mooring-session`, as the pane command of session `main` | uid 1000 | Runs until the pod stops |
| `session-start.sh` | `mooring-session-start`, from Claude Code's `SessionStart` hook or OpenCode's first prompt | uid 1000 | 10 s; stdout goes into the session context, stderr is dropped |
| `test.sh` | CI, in the `test` image (Claude Code, OpenCode and Rex baked in) | uid 1000, read-only root, no network | Exit non-zero on failure; use a temporary `HOME` |

Every script is bash with `set -euo pipefail` and sources
`/usr/local/lib/mooring/lib.sh` (`log`, `warn`, `fail`, `module_enabled`,
`module_field`, `env_set`, `expand_home`, `repo_entries`). Output is
prefixed with phase and module and goes to the container log; the exit code
and the last output line go to the phase's record in
`/tmp/mooring/status/<name>.json`, which `mooring-status` prints.

## Write a module

1.  Create `modules/<name>/module.yaml`:

    ```yaml
    name: example
    description: One line for the docs table
    kind: integration
    requires: [github]
    background:
      timeout: 120
    ```

    A plugin declares `requires: [harness]` for both harnesses, or names a
    specific harness in `requires`. The chart puts that harness first.
    A pinned upstream version is a `version:` line with
    `# renovate: datasource=... depName=...` directly above it, optionally
    followed by `digest:`. GitHub release pins have no leading `v`.
    A plugin built from a GitHub repository also sets `source` (the git
    URL) and `ref` (`refs/tags/{version}`, or `refs/heads/<branch>` for a
    `git-refs` pin), and its `install.sh` calls `plugin-source.sh`
    (see below).
2.  Add the scripts you need, executable, with `#!/bin/bash`. Keep
    `configure.sh` offline; put network work in `background.sh`. `lib.sh`
    sets `PATH` to the system directories; call `user_bin_path` first when
    a script runs a fetched binary such as `claude`, `opencode` or `rex`.
3.  Add `test.sh` and `README.md`.
4.  Add `chart/agent-mooring/modules/<name>.yaml`, `modules.<name>` in
    `values.yaml` and its entry in `values.schema.json`.
5.  Run `make modules` (`scripts/check-modules.sh`), then `make docs`.

No Dockerfile or template change is needed. See [EGM.md](EGM.md) for the
exact manifest and fragment format.

## Review a pin update

Renovate changes `version` and `digest` together. Upstream content becomes
trusted at that review, so check both before you merge:

- Plugins (`egm`, `impeccable`, `tokeneconomizer`): `digest` is a full commit
  ID. Compare it with `git ls-remote <source> <ref>` (`^{}` gives the commit of
  an annotated tag). For a branch pin, the commit must be on that branch.
  Read the upstream diff between the two commits. The build fetches exactly
  this commit with git and fails when the tag names another commit or the
  branch does not contain it.
- Rex: `digest` is the build commit that the
  [stable release API](https://blob.superlogical.com/api/releases/rex/stable)
  gives for `version`. The build reads the checksums from that commit's
  `SHA256SUMS`, so an image of an older pin still builds after a newer
  stable release. It fails when that file is gone.
