# Contributing

This page tells you how to build, check and test agent-mooring, how commit
messages decide the next version, and how to add a module or a tool. For what
the pieces are, read the [architecture](docs/architecture.md) first.

## Local tools

The `make` targets call these programs by name. CI installs the versions
pinned as `env:` values in [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

| Needed for | Programs |
| --- | --- |
| Everything | `bash`, `make`, `git`, `jq`, `yq` (mikefarah, v4) |
| `make lint` | `shellcheck`, `shfmt`, `hadolint`, `node` and `npm` (for the Mermaid check, which also downloads a headless Chrome) |
| `make unit` | `bats`, `helm` (the `check-modules.sh` tests render fragments) |
| `make modules` | `helm` (the module fragments are rendered with it) |
| `make chart` | `helm` with the `unittest` plugin, `helm-docs`, `kubeconform` |
| `make go` | `go` (the version in `go.mod`) |
| `make image` | `docker` with `buildx`, a registry on `localhost:5000`, `trivy` |
| `make e2e` | `docker`, `kind`, `kubectl`, `helm` |
| `make release-dry-run` | `git-cliff` |

Each target checks first that the programs it calls are on `PATH` and fails
with `<target>: <program> is not on PATH` otherwise.
## Make targets

| Target | What it does |
| --- | --- |
| `make all` | `lint`, `unit`, `modules`, `chart` and `go` |
| `make lint` | shellcheck and `shfmt -d` on every shell file, hadolint on the Dockerfile, a parse of every Mermaid diagram in `docs/*.md` |
| `make unit` | bats suites in `tests/unit` |
| `make modules` | `scripts/check-modules.sh`, then regenerates the module tables and fails if they differ from git |
| `make chart` | `helm lint --strict` and `helm template` through kubeconform for every values file in `chart/agent-mooring/ci/` and `examples/`, helm-unittest, and a check that `docs/values.md` is current |
| `make go` | `gofmt`, `go vet`, `go test -race` and `govulncheck` (run with `go run`, so it needs the network) |
| `make sandbox-audit` | `npm audit` of the OpenAPPA sandbox lockfile, against `audit-exceptions.json`. Needs the network and `npm`; not part of `make all`, run by the `Sandbox audit` workflow |
| `make image` | Builds the images, scans both, runs the image tests and the license check. Needs Docker and a local registry |
| `make e2e` | Builds both images and runs the kind end-to-end test |
| `make docs` | Regenerates `docs/values.md`, the table in `docs/modules.md` and the table in `tools/README.md` |
| `make release-dry-run` | Prints the version and the notes a push to `main` would release |
| `make claude-code-version` | Prints `modules.claude-code.version` of the chart; fails unless it is `X.Y.Z`. `make image` and the release workflow build the `test` and `verify` stages with it |

CI runs one job per target (`lint`, `unit`, `modules`, `chart`, `go`, `image`
and `e2e`), so `make <job>` locally runs what CI runs. The inputs of a target
(the test suites, scripts, values files and Dockerfile stages) are required:
a missing one fails the target. `scripts/check-modules.sh` renders the chart
fragments with Helm, so a template error fails `make modules`. Release
dry runs run `make image` and `make e2e` as well (see
[Releases](docs/release.md#dry-runs)).

Commit the output of `make docs`. `make modules` and `make chart` fail when a
generated file differs from what is in git.

## Commit messages and versions

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org).
They drive the version and the release notes. Nobody tags a release by hand.
Pull requests are squash-merged, so the pull request title is the message
that counts.

| Type | Effect on the version | Section in the notes |
| --- | --- | --- |
| `feat` | minor | Features |
| `fix` | patch | Bug fixes |
| `perf` | patch | Performance |
| `deps`, `chore(deps)`, `fix(deps)` | patch | Dependencies |
| `refactor`, `docs`, `test`, `ci`, `build`, `chore`, `revert` | patch | their own sections |
| Any type with `!` after it, or a `BREAKING CHANGE:` footer | major | the type's section, marked breaking |

[`cliff.toml`](cliff.toml) holds the rules. A message that is not
conventional does not appear in the notes and counts for nothing in the
version. When it changes a shipped path, the release is still at least a
patch.

Whether a push to `main` releases at all does not depend on the type. It
depends on the files. A release happens when a commit since the last release
changed a shipped path: `Dockerfile`, `.dockerignore`, `go.mod`, `go.sum`,
`LICENSE`, `NOTICE`, `cmd/`, `rootfs/`, `modules/`, `tools/` or
`chart/agent-mooring/`, except Markdown files, `modules/*/test.sh` and what
`chart/agent-mooring/.helmignore` keeps out of the chart package (`ci/`,
`tests/`, `README.md.gotmpl`). A documentation, test or CI change alone does
not release. The version is computed from all conventional commits since the
last tag, so a `feat` in a documentation-only change still counts when a later
shipped change releases. See [Releases](docs/release.md) and
[`scripts/release/next-version.sh`](scripts/release/next-version.sh).

Write the type for what a user sees. A change to the chart's values that
breaks existing values files is `feat!` or `fix!`, with a `BREAKING CHANGE:`
footer that says what to do.

## Add a module

A module is a directory plus a chart fragment. Read
[`modules/README.md`](modules/README.md) for the layout and when each script
runs, and [`modules/EGM.md`](modules/EGM.md) for the exact formats. In short,
you add these files and nothing else:

| File | Side |
| --- | --- |
| `modules/<name>/module.yaml` | Image: the manifest |
| `modules/<name>/install.sh`, `configure.sh`, `background.sh`, `session.sh`, `session-start.sh` | Image: the scripts the module needs |
| `modules/<name>/test.sh`, `modules/<name>/README.md` | Image: the test and the docs |
| `chart/agent-mooring/modules/<name>.yaml` | Chart: the fragment |
| `modules.<name>` in `chart/agent-mooring/values.yaml` | Chart: the switch and the settings, with `# --` comments |
| the module's entry in `chart/agent-mooring/values.schema.json` | Chart: the schema |
| `chart/agent-mooring/tests/` | Chart: helm-unittest cases for the module's fragment |

Then:

```bash
scripts/check-modules.sh      # structure, fragment against manifest, no network in configure.sh
make docs                     # regenerate docs/modules.md and docs/values.md
make modules chart
```

`scripts/check-modules.sh` fails when a module lacks its manifest, a script
it declares, `test.sh`, `README.md`, its fragment, its `values.yaml` key or
its schema entry, when a script is not executable bash, or when
`configure.sh` runs a network command. The Dockerfile needs no change.

## Add a tool

A tool is a plain command-line program with no configuration. Add one file,
`tools/<name>.yaml`, with the pinned version under a `# renovate:` comment,
the URL template and how the download is verified. The format and an example
are in [`tools/README.md`](tools/README.md). Run:

```bash
make docs
make modules
```

That regenerates the table in `tools/README.md`. The Dockerfile's `tools`
stage and Renovate pick the file up. A tool that needs configuration or a
secret is a module instead.

## Tests

| Tier | Where | Run with |
| --- | --- | --- |
| Shell unit tests, with stubbed programs | `tests/unit/*.bats` | `make unit` |
| Chart tests | `chart/agent-mooring/tests/` | `make chart` |
| Image tests, and each module's `test.sh` | `tests/image/run.sh`, `modules/<name>/test.sh` | `make image` |
| End to end on kind | `tests/e2e/kind.sh` | `make e2e` |
| Go | `cmd/tls-proxy/main_test.go` | `make go` |

### What the integration tests verify

| Behavior | Where | Not covered |
| --- | --- | --- |
| Public image holds no Claude Code, OpenCode, Rex, Agent SDK or baked file, each checked on its own; the runtime env file holds no credential or mounted secret | `tests/image/run.sh` with the pure checks in `tests/image/checks.sh`, proved by negative fixtures in `tests/unit/image-checks.bats` | A listing or env file that cannot be read fails; it is never an absence |
| Chart MCP servers reach Claude Code and OpenCode without their secret; one home switched between the two keeps each client's own state | `tests/image/run.sh` (`test` image, `--network none`) | |
| OpenCode at `https://<host>` beside ssh on the one TLS port (ALPN `http/1.1`, no ALPN, the password read over ssh); a rotated MCP Secret reaches the MCP server after `opencode service stop`, the env file holds neither value | `tests/image/run.sh` (`test` image and the tls-proxy image in one `--network none` namespace, as in a pod), the restart for both harnesses in `tests/unit/module-*.bats` | A real Gateway in front; Claude Code against a live MCP server (it needs a login) |
| License allow list: SPDX `AND`/`OR`/`WITH` and parentheses, and a failed container inspection | `scripts/check-licenses.sh`, `tests/unit/check-licenses.bats` | |
| Install, Claude Code fetch, gateway TLS, token rotation, a worker waking, held by a connection, idle and upgraded | `tests/e2e/kind.sh` on Kubernetes 1.29 (the minimum) and a current version (`KIND_CURRENT_NODE_IMAGE` in `ci.yml`) in the one `e2e` job | NetworkPolicy enforcement (kindnet does not enforce; needs a CNI such as Cilium), a real Gateway routing the `TLSRoute` (a schema-less CRD stands in, and the activator is reached by port-forward), cert-manager, ExternalSecrets, OpenCode over HTTPS (the public image fetches OpenCode, which the e2e suite does not download; see the OpenCode HTTPS row) |

A module's `test.sh` runs in CI inside the `test` image, which has Claude
Code, OpenCode and Rex baked in. It must use a temporary `HOME`.

The scripts read their paths from environment variables, so the tests can
run them against temporary directories. These variables exist for tests only
and have production defaults. Do not set them in a chart:

`MOORING_RUN_DIR`, `MOORING_STATUS_DIR`, `MOORING_ETC_DIR`,
`MOORING_MODULES_DIR`, `MOORING_TOKEN_DIR`, `MOORING_BAKED_DIR`,
`MOORING_PLUGINS_DIR`, `MOORING_PLUGIN_LINK_DIR`, `MOORING_LIB`,
`MOORING_REAL_GH`, `MOORING_REAL_ARGOCD`, `MOORING_READY_TIMEOUT`,
`MOORING_SESSION_WAIT`, `MOORING_SERVICEACCOUNT_DIR`, `MOORING_SYSTEM_PATH`,
`MOORING_SSHD`, `DESTDIR` (for `install.sh` scripts and `tools/install.sh`),
`TOOLS_DIR` and `TARGETARCH`.

Scripts call external programs by bare name (`curl`, `gpg`, `gh`, `git`,
`claude`, `opencode`, `tmux`, `rex`, `jq`, `yq`), so a test puts a stub first on
`PATH`. `lib.sh` resets `PATH` to `MOORING_SYSTEM_PATH`, so a test sets that
too (the unit tests' `setup_env` does), and `mooring-entrypoint` starts
`MOORING_SSHD` (default `/usr/sbin/sshd`). Scripts that ship in the image
start with `#!/bin/bash`, not `#!/usr/bin/env bash`: the agent can write
`~/.local/bin`, so nothing at start-up may look a command up there.

If you run the scripts on a machine where `REX_SERVER` is set, unset it, and
use a temporary `HOME`, `XDG_RUNTIME_DIR`, `TMUX_TMPDIR` and
`CLAUDE_CONFIG_DIR`. Otherwise a test can reach your real Rex or tmux server
and your real configuration.

## Style

- Shell: `bash`, `set -euo pipefail`, two-space indent, clean under
  `shellcheck` and `shfmt -d` (settings are in `.editorconfig`). Scripts in
  the image (`rootfs/`, `modules/`) source `/usr/local/lib/mooring/lib.sh`
  with a `# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh` line.
  Scripts outside the image (`scripts/`, `tools/install.sh`, `tests/`) do not.
- GitHub Actions are pinned to a full commit SHA with a `# vX.Y.Z` comment.
  Tool versions are `env:` values with a `# renovate:` comment.
- Documentation: short sentences, concrete commands, no marketing words.
  Diagrams are Mermaid in a fenced `mermaid` block in `docs/*.md`;
  `make lint` parses them. Do not put a `;` in a sequence diagram message.
- Each directory with a contract has an `EGM.md`: [root](EGM.md),
  [`modules/`](modules/EGM.md), [`tools/`](tools/EGM.md),
  [`scripts/`](scripts/EGM.md), [`cmd/`](cmd/EGM.md). Update it when you
  change an interface or an invariant.
