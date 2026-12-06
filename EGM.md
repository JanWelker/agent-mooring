# agent-mooring Blueprint

## System Overview
A container image and Helm chart that run Claude Code as a long-running agent on Kubernetes; one Helm release is one session. The human user guide is [README.md](./README.md); this file is the EGM contract index.

The [Dockerfile](./Dockerfile) builds two images:
- **Agent image** (Wolfi, uid/gid 1000 `agent`): tools from build stages, `claude-agent-acp` from [acp/package-lock.json](./acp/package-lock.json), then `COPY rootfs/ /`. Entrypoint: `tini -- /usr/local/bin/entrypoint.sh`. Exposes 2223.
- **TLS sidecar** (`--target tls-proxy`, distroless static): the `cmd/tls-proxy` binary. Exposes 2222.

Connection path (tls-proxy and sshd verified against `cmd/tls-proxy` and `entrypoint.sh`; the chart's TLSRoute attaches to an external Gateway listener by `sectionName`, and port 443 is that Gateway's, as described in [README.md](./README.md)):

```text
ssh -> Gateway :443 (TLS passthrough, SNI) -> Service :2222
    -> tls-proxy (TLS termination) -> sshd 127.0.0.1:2223 -> ForceCommand agent-shell
    -> session "main" (tmux or Rex) running agent-claude -> claude (or clappa) --remote-control
```

## Subdirectories & System Boundaries
- cmd: [./cmd/EGM.md](./cmd/EGM.md) - Go `main` packages; contains `tls-proxy`, the TLS-terminating sidecar in front of sshd.
- rootfs: [./rootfs/EGM.md](./rootfs/EGM.md) - Overlay copied to `/` in the agent image: entrypoint, session and token-wrapper scripts (`/usr/local/bin`), tmux config and the bash env hook (`/etc`).
- chart/agent-mooring (no contract; pruned as non-code YAML/templates) - Helm chart: StatefulSet with the agent and TLS sidecar containers, ServiceAccount, PVC, Service, TLSRoute, cert-manager Certificate, ExternalSecrets, CiliumNetworkPolicy, ConfigMap. CI lints and renders it with the values in `chart/agent-mooring/ci/`.
- acp (no contract; manifest and lockfile only) - Pins `claude-agent-acp` and its dependency tree for `npm ci` in the image build.

## Global Invariants
- sshd listens on `127.0.0.1:2223` by default, so the TLS sidecar on `:2222` is the only way in. `SSHD_LISTEN` / `SSHD_PORT` are only defaults and the chart's `extraEnv` can set them, so this holds only while neither is overridden [rootfs/usr/local/bin/entrypoint.sh:SSHD_LISTEN, SSHD_PORT, cmd/tls-proxy/main.go:main].
- SSH is public-key only for user `agent`, with `ForceCommand agent-shell`; the mounted ConfigMap is the source of truth for `authorized_keys` [rootfs/usr/local/bin/entrypoint.sh:SSHD_CONFIG, AUTHORIZED_KEYS_SRC].
- Tokens (GitHub, Argo CD) are read from `${AGENT_TOKEN_DIR:-/var/run/secrets/agent-mooring}/<name>-token` on every `gh` / `argocd` / git-credential call, so rotation needs no restart; they are never written to the PVC. Removal is not immediate: when the file is gone the wrappers keep an inherited `GH_TOKEN` / `ARGOCD_AUTH_TOKEN`, and `agent-env.sh` exports a start-of-shell copy, so existing shells keep the old token [rootfs/usr/local/bin/agent-token, gh, argocd, rootfs/etc/profile.d/agent-env.sh].
- `entrypoint.sh` is safe to re-run on every start: each step checks existing state or rewrites its result in full; work repos are cloned once and never pulled or reset [rootfs/usr/local/bin/entrypoint.sh].
- Session `main` is started with `agent-claude` (which runs `clappa` instead of `claude` when `AGENT_APPA=true`); if Rex is not selected or fails, it runs in tmux. On Ctrl-C or `~/.agent-mooring-hold`, `agent-claude` becomes `bash -l` and the pane holds a plain shell [rootfs/usr/local/bin/agent-session, agent-multiplexer, agent-claude].
- The TLS sidecar caps connections in flight (`TLS_MAX_CONNECTIONS`, default 64), closing extras immediately, and keeps the current certificate when a reloaded pair does not parse [cmd/tls-proxy/main.go:serve, certStore.reload].
- Every file under `rootfs/` ships in the agent image at the same path [Dockerfile:COPY rootfs/ /].

## Global Side Effects
- Persistent volume (`$HOME`): SSH host keys, `authorized_keys`, `.gitconfig`, repo and skills clones (plus `~/.claude/skills.local-<timestamp>` set-asides), `~/.claude.json` MCP servers and project trust, `~/.claude/agent-mcp-servers.json`, the `~/.local/bin/{claude,rex}` symlinks, the Rex store `~/.local/share/agent-mooring/rex/<version>`, OpenAPPA policy and install (`~/.local/share/appa`, `~/.local/bin/clappa`, Claude Code hooks), EGM plugin marker [rootfs/usr/local/bin/entrypoint.sh, agent-rex-install].
- `/dev/shm/agent` (sticky tmpfs, outside the PVC and the emptyDir): `XDG_RUNTIME_DIR` for Claude Code's sockets [rootfs/usr/local/bin/entrypoint.sh].
- emptyDir `/tmp/agent`: `env` (exported container environment, sourced by [rootfs/etc/profile.d/agent-env.sh]), `sshd_config`, `sshd.pid`, `workdir`, install logs [rootfs/usr/local/bin/entrypoint.sh].
- Network: GitHub (API, clones, fetches; a skills `git pull` on every Claude session start; `gh api user` and work-repo clones run without a timeout before sshd starts), the EGM plugin marketplace, OpenAPPA plugin install, the Rex download (sha256-checked), Kubernetes API (`kubectl auth whoami`), Claude Remote Control [rootfs/usr/local/bin/entrypoint.sh, agent-rex-install, agent-session-start, agent-claude].
- TLS sidecar: listens on `:TLS_PORT`, dials sshd once per completed handshake, re-reads `TLS_CERT` / `TLS_KEY` every `TLS_RELOAD_INTERVAL` seconds [cmd/tls-proxy/main.go].

## System Verification
- Run: `go test ./...` (CI: `gofmt -l .`, `go vet ./...`, `go test -race ./...`).
- Chart and image: the `helm lint` / `helm template | kubeconform` and image smoke-test jobs in [.github/workflows/ci.yml](./.github/workflows/ci.yml); no local command covers the shell scripts.
