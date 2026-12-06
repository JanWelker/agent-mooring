# agent-mooring Blueprint

## System Overview
A container image and Helm chart that run a coding agent on Kubernetes; one Helm release is one session. Everything the chart can turn on is a module: a directory under `modules/` plus a fragment under `chart/agent-mooring/modules/`. With no module enabled the pod is an SSH server with the CLIs in `tools/` (the empty pod). The human guide is [README.md](./README.md) and [docs/index.md](./docs/index.md); this file is the EGM contract index.

The [Dockerfile](./Dockerfile) builds two published images, on stages `base tools modules verify-fetch verify bake bake-test tls-proxy-build tls-proxy image test final`:
- **Agent image** (target `final`, Wolfi, uid/gid 1000 `agent`): Wolfi packages, `tools/install.sh` output, `/opt/mooring/modules` and `/opt/mooring/plugins` from each module's `install.sh`, then `COPY rootfs/ /`. Entrypoint: `tini -- /usr/local/bin/mooring-entrypoint`. Exposes 2222 and 2223. It holds no Claude Code, Rex or Claude Agent SDK; `/opt/mooring/baked` exists only when built with `MOORING_BAKE`.
- **TLS sidecar** (`--target tls-proxy`, distroless static): the `cmd/tls-proxy` binary. Exposes 2222.

Start-up has three phases: `mooring-fetch` in the `fetch` init container (download and verify), `mooring-entrypoint` in the `agent` container (offline configuration, then sshd), `mooring-background` in the `background` sidecar (network work). Connection path in `gateway` mode (other modes: the Service reaches sshd on `0.0.0.0:2222`, or `kubectl port-forward` does):

```text
ssh -> Gateway :443 (TLS passthrough, SNI) -> Service :2222
    -> tls-proxy (TLS termination) -> sshd 127.0.0.1:2223 -> ForceCommand mooring-shell
    -> tmux or Rex session "main" -> harness module's session.sh (claude-code)
```

## Subdirectories & System Boundaries
- modules: [./modules/EGM.md](./modules/EGM.md) - One directory per module: manifest `module.yaml`, scripts per phase, test, README. Contracts C2 and C4.
- tools: [./tools/EGM.md](./tools/EGM.md) - One `tools/<name>.yaml` per plain CLI and `install.sh`, which downloads, verifies and installs them in the `tools` stage. Contract C5.
- scripts: [./scripts/EGM.md](./scripts/EGM.md) - Scripts that run outside the image: `check-modules.sh`, `check-licenses.sh`, `release/`, `spikes/`.
- cmd: [./cmd/EGM.md](./cmd/EGM.md) - Go `main` packages; contains `tls-proxy`, the TLS-terminating sidecar in front of sshd.
- rootfs (no contract; scripts are documented in [docs/architecture.md](./docs/architecture.md)) - Overlay copied to `/` in the agent image: `mooring-entrypoint`, `mooring-fetch`, `mooring-background`, `mooring-session`, `mooring-shell`, `mooring-status`, `mooring-session-start`, `mooring-token`, the `gh` and `argocd` token wrappers (`/usr/local/bin`), `lib.sh` (`/usr/local/lib/mooring`), the env hook (`/etc/profile.d`) and `/etc/tmux.conf`.
- chart/agent-mooring (no contract; non-code YAML and templates) - Helm chart: StatefulSet (containers `fetch`, `tls`, `background`, `agent`), ServiceAccount, Role, PVC, Service, TLSRoute, Certificate, ExternalSecrets, NetworkPolicy or CiliumNetworkPolicy, ConfigMap. `_helpers.tpl:mooring.modules` merges the enabled fragments. CI lints and renders it with the values in `chart/agent-mooring/ci/` and `examples/`, and runs helm-unittest on `chart/agent-mooring/tests/`.
- docs, examples (no contract) - User documentation, the design in `docs/designs/`, and `examples/homelab-values.yaml`.

## Global Invariants
- sshd listens on `127.0.0.1:2223` in `gateway` mode, so the TLS sidecar on `:2222` is the only way in, and on `0.0.0.0:2222` otherwise. The chart sets `MOORING_SSHD_LISTEN`, and the probes use the same port [chart/agent-mooring/templates/_helpers.tpl:mooring.sshdListen, chart/agent-mooring/templates/statefulset.yaml, rootfs/usr/local/bin/mooring-entrypoint:MOORING_SSHD_LISTEN].
- SSH is public-key only for user `agent`, with `ForceCommand mooring-shell`; the ConfigMap is the source of truth for `authorized_keys` and is copied on every start [rootfs/usr/local/bin/mooring-entrypoint:sshd_config, keys_src].
- Phase 2 is offline and bounded: each `configure.sh` runs under `timeout -k 5 30`, a failure is recorded in the module's status file and does not stop the loop, and sshd starts whatever happened. `check-modules.sh` rejects network commands in any `configure.sh` [rootfs/usr/local/bin/mooring-entrypoint, rootfs/usr/local/lib/mooring/lib.sh:run_step, scripts/check-modules.sh:check_files].
- A `~/.mooring/state-version` newer than `MOORING_STATE_VERSION` is never downgraded silently: no module is configured, no session starts, the `mooring` status says why, and sshd still starts [rootfs/usr/local/bin/mooring-entrypoint:state_ok].
- Only verified software is installed in phase 1. A download is moved into `<version>/` after its signature and checksum matched, `.complete` is written last, and any failure exits 1, which keeps the pod in `Init`. A cached `<version>/` is verified again on every start against the image's pin (the kept `.archive` for `sha256`, the kept `manifest.json` and `manifest.json.sig` for `gpg-manifest`) and deleted and fetched again when it does not verify. `MOORING_FETCH_MIRROR` changes the URL, not the checks [rootfs/usr/local/bin/mooring-fetch:fetch_one, cache_verifies, verify_sha256, verify_gpg_manifest].
- Nothing at start-up looks a command up in the agent-writable `~/.local/bin`: the image `PATH` and `lib.sh` hold the system directories only, image scripts start with `#!/bin/bash`, sshd is started by its path and the probes run `/bin/bash`. `~/.local/bin` comes after the system directories in login shells and the harness session [Dockerfile:ENV PATH, rootfs/usr/local/lib/mooring/lib.sh:MOORING_SYSTEM_PATH, user_bin_path, rootfs/etc/profile.d/mooring-env.sh, rootfs/usr/local/bin/mooring-shell, mooring-session].
- Phase 3 is best effort: a failed or timed-out `background.sh` is recorded and not retried before the next pod start, and neither readiness nor sshd depends on it. The probes check only that sshd accepts a connection [rootfs/usr/local/bin/mooring-background, chart/agent-mooring/templates/statefulset.yaml:readinessProbe].
- Tokens are files from Secrets under `${MOORING_TOKEN_DIR:-/var/run/secrets/mooring}/<module>/token`, read on every `gh`, `argocd` and git-credential call, so rotation needs no restart. They are never written to the PVC or to the env file, which skips `GH_TOKEN`, `GITHUB_TOKEN` and `ARGOCD_AUTH_TOKEN`; a removed file also drops an inherited variable [rootfs/usr/local/bin/mooring-token, gh, argocd, mooring-entrypoint:skip_env].
- The chart has no template branch for a specific module. Fragments are loaded by name from `chart/agent-mooring/modules/<name>.yaml`; the render fails on two harnesses, a missing `requires`, a cycle, and an environment variable set by two modules or by the chart [chart/agent-mooring/templates/_helpers.tpl:mooring.modules, mooring.mergeFragments].
- Every module has `module.yaml`, `test.sh`, `README.md`, a chart fragment whose `kind`, `requires`, `fetch` and `background` match the manifest, a `modules.<name>` key in `values.yaml` and an entry in `values.schema.json` [scripts/check-modules.sh].
- The Role the chart creates is namespaced and never names Secrets, and no token is mounted when `rbac.access` is `none` [chart/agent-mooring/templates/role.yaml, chart/agent-mooring/templates/statefulset.yaml:automountServiceAccountToken].
- Every container runs as uid 1000 with a read-only root file system, all capabilities dropped and no privilege escalation [chart/agent-mooring/templates/_helpers.tpl:mooring.containerSecurityContext, chart/agent-mooring/templates/statefulset.yaml:securityContext].
- The published agent image bakes nothing: `/opt/mooring/baked` exists only when `MOORING_BAKE` is set at build, and `check-licenses.sh` fails an image that has it or a license outside the allow list [Dockerfile:bake, scripts/check-licenses.sh].
- The session `main` is started by `mooring-session` with the harness module's `session.sh`; with the `rex` module on and working it runs in Rex, otherwise in tmux. With no harness module nothing starts. A login runs `mooring-session` again [rootfs/usr/local/bin/mooring-session, mooring-shell].
- The TLS sidecar caps connections in flight (`TLS_MAX_CONNECTIONS`, default 64), closing extras immediately, and keeps the current certificate when a reloaded pair does not parse [cmd/tls-proxy/main.go:serve, certStore.reload].
- Every file under `rootfs/` ships in the agent image at the same path [Dockerfile:COPY rootfs/ /].
- A release exists only when a commit since the last release tag changed a shipped path; tags are plain semver without `v` [scripts/release/next-version.sh:is_shipped, shipped_changed, cliff.toml:tag_pattern].

## Global Side Effects
- Persistent volume (`$HOME`, PVC `mooring-<session>`): `~/.mooring/state-version`, SSH host keys under `~/.ssh/host`, `~/.ssh/authorized_keys`, fetched software under `~/.local/share/mooring/fetch/<module>/` with links in `~/.local/bin`, `~/.claude.json` (trust, MCP servers), `~/.claude/` (login, conversations, `CLAUDE.md`, `mooring-mcp-servers.json`, the OpenAPPA and Rex skills), `~/.gitconfig`, repository and skills clones (with `<path>.local-<timestamp>` set-asides), `~/.config/appa`, `~/.local/share/appa`, `~/.local/bin/clappa`, `~/.mooring-hold` [rootfs/usr/local/bin/mooring-entrypoint, mooring-fetch, modules/*/configure.sh, modules/*/background.sh].
- `/tmp/mooring` (emptyDir): `env` (container environment plus `env_set` lines, no tokens), `ready`, `sshd_config`, `sshd.pid`, `session.lock/`, `status/<module>.json` [rootfs/usr/local/lib/mooring/lib.sh, rootfs/usr/local/bin/mooring-entrypoint].
- `/run/mooring/plugins` (emptyDir): one link per enabled Claude Code plugin; `/dev/shm/mooring`: `XDG_RUNTIME_DIR` for Claude Code and Rex sockets [modules/claude-code/configure.sh, rootfs/usr/local/bin/mooring-entrypoint].
- Network, by phase: `fetch` downloads from `downloads.claude.ai` and the Rex release host (or `fetch.mirror`); `background` talks to GitHub; the harness talks to Anthropic and to the MCP servers; nothing in phase 2 does [rootfs/usr/local/bin/mooring-fetch, modules/*/background.sh, chart/agent-mooring/modules/*.yaml:egress].
- Kubernetes API: the pod calls it only with `rbac.access` not `none`; the chart creates the objects listed under chart/agent-mooring above [chart/agent-mooring/templates/].
- TLS sidecar: listens on `:TLS_PORT`, dials sshd once per completed handshake, re-reads `TLS_CERT` and `TLS_KEY` every `TLS_RELOAD_INTERVAL` seconds [cmd/tls-proxy/main.go].
- Release workflow: pushes images by digest, signs and attests them, pushes and signs the chart, creates the git tag and the GitHub release, and opens an issue on failure [.github/workflows/release.yml, scripts/release/].

## System Verification
- Local, one target per CI job: `make lint`, `make unit`, `make modules`, `make chart`, `make go` (`make all` runs these five); `make image` and `make e2e` need Docker and kind and run in CI [Makefile, .github/workflows/ci.yml].
- `make modules` runs `scripts/check-modules.sh` and fails when `docs/modules.md` or `tools/README.md` differ from the generated tables; `make chart` fails when `docs/values.md` differs from `helm-docs` output.
- Shell is checked by shellcheck and shfmt, scripts by bats suites with stubbed programs (`tests/unit/`), the image by `tests/image/run.sh` and each module's `test.sh`, the chart by helm-unittest (`chart/agent-mooring/tests/`) and kubeconform, and the whole by `tests/e2e/kind.sh`; Go by `gofmt`, `go vet` and `go test -race`.
- Documentation diagrams in `docs/*.md` are parsed by `make lint`.
