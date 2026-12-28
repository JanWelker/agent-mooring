# modules

## Overview

One directory per module: anything the chart can turn on. The Dockerfile's
`modules` stage copies `modules/` to `/opt/mooring/modules/` and runs each
`install.sh` in name order; the runtime scripts in `rootfs/usr/local/bin/`
run the other scripts in their phase. The guide is [README.md](README.md);
this file is the contract (contracts C2 and C4 of
`docs/designs/agent-mooring-1.0.md`, with the details fixed by the
implementation).

## Interface

### Manifest (`module.yaml`, C4)

| Field | Meaning |
| --- | --- |
| `name` | The directory name |
| `description` | One line, for the generated table in `docs/modules.md` |
| `kind` | `harness`, `plugin`, `integration` or `runtime` |
| `requires` | Dependencies enabled before this module. A plugin must require `harness` (resolved to the selected harness by Helm) or a specific harness module |
| `version`, `digest` | Pinned upstream version (and commit), `# renovate: datasource=... depName=...` on the line above `version:` (C5 regex) |
| `fetch.method` | `sha256` or `gpg-manifest` |
| `fetch.bin` | Files of the fetched directory linked into `~/.local/bin/` |
| `fetch.timeout` | Seconds, default 300 |
| `fetch.chartVersion` | `true`: the version is `MOORING_<NAME>_VERSION`; no `version:` line |
| `fetch.extract` | `sha256`: file to take from the `.tar.gz` |
| `fetch.manifest`, `fetch.signature`, `fetch.url`, `fetch.platform` | `gpg-manifest`: URL templates (`{version}`, `{platform}`) and the Docker-architecture-to-platform map |
| `fetch.key`, `fetch.fingerprint`, `fetch.defaultVersion` | `gpg-manifest`: read by `install.sh` only |
| `background.timeout` | Seconds, default 180 |
| `url`, `arch`, `verify`, `extract`, `checksums` | Build-time download fields read by the module's own `install.sh`. For `rex`, `{digest}` in `url` and `checksums` is the pinned build commit |
| `source`, `ref` | Plugins built by `plugin-source.sh`: the git URL and the ref template (`refs/tags/{version}` or `refs/heads/<branch>`) that must name or contain `digest` |

`<NAME>` is the module name upper-cased with `-` replaced by `_`.

### Plugin source (`plugin-source.sh <module.yaml> <work>`)

Called by the `install.sh` of `egm`, `impeccable` and `tokeneconomizer`
before they read any upstream file. It fails without writing `<work>/src`
unless:

- `digest` is a 40-character commit ID, and git can fetch that commit
  (depth 1, with `transfer.fsckObjects`) from `source`;
- `ref` with `{version}` expanded is a tag that names `digest`, or a branch
  that contains it.

It then writes the tree of `digest` (`git archive`, so `export-ignore`
applies as in GitHub's archives) to `<work>/src`, with no `.git`. Git checks
each object against its ID, so the tree does not depend on how the host
packs it, and a rebuild of the same pin gets the same files.

### Files written by `install.sh` that the runtime reads

| File | Module | Read by |
| --- | --- | --- |
| `/opt/mooring/modules/<name>/fetch.env` (`VERSION`, `URL_AMD64`, `SHA256_AMD64`, `URL_ARM64`, `SHA256_ARM64`) | `sha256` fetch modules (`opencode`, `rex`) | `mooring-fetch` |
| `/opt/mooring/modules/<name>/key.asc`, `fingerprint`, `default-version` | `gpg-manifest` modules (`claude-code`) | `mooring-fetch` |
| `/opt/mooring/plugins/<name>/.claude-plugin/plugin.json` | `egm`, `impeccable`, `tokeneconomizer` | `claude-code/configure.sh` links the directory into `/run/mooring/plugins/` |
| `/opt/mooring/plugins/<name>/opencode.json` | `egm`, `impeccable`, `tokeneconomizer` | `opencode/configure.sh` loads these defaults before the chart settings. The `plugins` and `skills` arrays are concatenated |
| `/opt/mooring/plugins/openappa/bundle.tar.gz`, `bundle.sha256`, `release`, `marketplace/` | `openappa` | `openappa/configure.sh` and `opencode/session.sh` |
| `/usr/local/bin/appa` | `openappa` | `openappa/configure.sh`, users |

### Chart fragment (`chart/agent-mooring/modules/<name>.yaml`, C2)

A Helm template rendered with `tpl` against the root context and parsed
with `fromYaml`. Keys: `kind` (required, equal to `module.yaml`),
`requires` (equal to `module.yaml`), `fetch` (`true` exactly when
`module.yaml` has a `fetch` section), `background` (`true` exactly when the
module has `background.sh`), `env`, `egress`, `ciliumEgress`, `files`
(below `/etc/mooring/<name>/`), `secrets` (`{name, key, path?}`, mounted
below `/var/run/secrets/mooring/<name>/` in the `agent` container),
`backgroundSecrets` (names of enabled modules whose `secrets` the
`background` sidecar also mounts; only with `background: true`, so phase 3
gets the credentials it uses and no other), `exportEnv` (names the module
exports to the harness at run time, checked like `env`), `settings` (merged into Claude
Code's managed settings), `http` (`{port}`: in gateway mode the `tls` sidecar
passes HTTPS for the pod's host on to this loopback port; one module at
most). `scripts/check-modules.sh` renders every fragment with Helm against
the chart's values and helpers, as the chart does, and compares `kind`,
`requires`, `fetch` and `background` with the module; a fragment whose
template fails is a finding.

Harness fragments expose the top-level `agentsMd` through `files`: `AGENTS.md`
for `opencode`, `CLAUDE.md` for `claude-code`. A string in the latter's
`claudeMd` overrides the shared value. Empty text omits the file.

### What the scripts get

Environment: the C3 variables (`MOORING_SESSION`, `MOORING_MODULES`,
`MOORING_SSHD_LISTEN`, `MOORING_SSH_DOMAIN`, `MOORING_FETCH_MIRROR`,
`MOORING_KUBERNETES_ACCESS`, the module's own variables, which are absent
when the module is off), `MOORING_PHASE` and `MOORING_MODULE`. Phase 3
scripts also get what phase 2 wrote to the env file. Path overrides, used
only by tests: `MOORING_RUN_DIR` (`/tmp/mooring`), `MOORING_STATUS_DIR`
(`$MOORING_RUN_DIR/status`), `MOORING_ETC_DIR` (`/etc/mooring`),
`MOORING_MODULES_DIR` (`/opt/mooring/modules`), `MOORING_TOKEN_DIR`
(`/var/run/secrets/mooring`), `MOORING_BAKED_DIR` (`/opt/mooring/baked`),
`MOORING_PLUGINS_DIR` (`/opt/mooring/plugins`), `MOORING_PLUGIN_LINK_DIR`
(`/run/mooring/plugins`), `MOORING_LIB` (`/usr/local/lib/mooring/lib.sh`).

`skills_dir` in `lib.sh` resolves `MOORING_SKILLS_PATH` for configuration,
clone, refresh and status. An empty value selects the client default or the
existing checkout as described in [skills](skills/README.md#values).
`checkout_state`, `repo_entries` and `repo_conflicts` check that a directory
holds the configured repository before it is refreshed or reported as
available; a mismatch is never modified or moved
([skills](skills/README.md#checkout-identity), [repos](repos/README.md)).

`PATH`: sourcing `lib.sh` sets it to the system directories
(`MOORING_SYSTEM_PATH`, overridden only by tests), so nothing on the
agent-writable home volume is looked up; `user_bin_path` appends
`~/.local/bin`, for scripts that run a fetched binary (`claude-code`'s and
`opencode`'s `session.sh`, `rex` and `openappa`'s `configure.sh`).

Tokens: `mooring-token <module>` prints `$MOORING_TOKEN_DIR/<module>/token`;
scripts never write a token to the PVC or the env file.

## Invariants

- `configure.sh` is offline and only writes files, links and env-file lines
  (`env_set`); `scripts/check-modules.sh` rejects network commands in it.
- A failing `configure.sh` or `background.sh` is recorded in
  `/tmp/mooring/status/<name>.json` (`state` `failed`, `exit`, `message` =
  last output line) and does not stop the other modules. The file keeps one
  record per phase under `phases`; the top-level keys are a running phase,
  else the latest failed one, else the latest one, so a later phase never
  hides an earlier failure. A retry of the same phase replaces its record.
- `install.sh` writes only below `$DESTDIR/opt/mooring/` and, for
  `openappa`, `$DESTDIR/usr/local/bin/appa`; `/opt/mooring` is read-only at
  run time.
- Only enabled plugins with a `.claude-plugin/plugin.json` are linked into
  `/run/mooring/plugins/`. OpenCode starts from a new `/tmp/mooring/opencode.json`
  each boot. MCP and OpenAPPA add their registrations there in phase 2.
- `openappa/configure.sh` never installs a policy that does not load. It
  removes `$MOORING_RUN_DIR/openappa.rejected` first on every run and writes
  it before each check, removing it only when the policy loads. While the
  file exists, the harness's `session.sh` (`claude-code`, `opencode`) does
  not start the managed session. sshd is unaffected.
- The chart's MCP servers for Claude Code live in `~/.claude.json` and are
  reconciled by `mcp/claude-code.sh` with the record
  `~/.claude/mooring-mcp-servers.json` (`{managed: [names], shadowed: {name:
  definition}}`; a plain list of names from older images is read as
  `managed`). The chart's definition wins a name. A definition that held it
  before is kept in `shadowed` and restored when the chart drops the name.
  With `mcp` off, `claude-code/configure.sh` runs it without servers to
  release them and delete the record. Names outside the record are never
  changed.
- Every `*.sh` in a module directory is executable and starts with
  `#!/bin/bash`; every module has `test.sh` and `README.md`
  [scripts/check-modules.sh].
