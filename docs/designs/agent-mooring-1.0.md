# agent-mooring 1.0: modular, production-ready open-source release

*   **Author:** Jan Welker
*   **Status:** Proposed
*   **Date:** 2026-12-06

--------------------------------------------------------------------------------

## Overview

agent-mooring runs a coding agent as a long-running Kubernetes pod that a user
reaches over SSH. One Helm release is one session: one pod, one persistent
volume (PVC), one network policy and one set of secrets. The pod keeps the
agent's conversation and working copies across restarts, so work continues
from any device.

Today it is a personal prototype that runs on one homelab. This design turns
it into a 1.0 open-source project that anyone with a Kubernetes cluster can
install, and that its maintainer can keep current without manual work. The
session-per-release architecture, the SSH path, and the security hardening
(non-root, read-only root filesystem, no capabilities) stay. What changes is
how features are organised, what the public image contains, how the pod
starts, how releases are made, and what the chart assumes about the cluster.

## The Problem

**Every feature is spread across the whole repository.** Adding OpenAPPA, for
example, took edits in nine places:
- a Dockerfile build argument and the tools stage;
- a block in the 314-line `entrypoint.sh`;
- `values.yaml` and `values.schema.json`;
- an environment variable in the StatefulSet and a ConfigMap entry;
- a network policy egress rule;
- `agent-claude`;
- a CI check.

No single place tells a reader what a feature is or what it touches. The
maintainer reports that it is hard to keep an overview because of the number
of moving parts. Each new feature makes this worse, and the next planned ones
are whole new harnesses (OpenCode, Pi).

**Start-up can lock the user out.** `entrypoint.sh` runs every step in
sequence and starts sshd last. Several steps download software or call GitHub,
some without a timeout. The existing timeouts add up to about 15 minutes,
while the Kubernetes start-up probe gives up after 5 minutes. A slow GitHub
can make the container restart in a loop before SSH ever starts, leaving no
way in to debug. Failure details go to `/tmp`, which is lost when the
container restarts.

**The public image ships software it may not redistribute.** The image
contains the Claude Code binary (408 MB), which is not open source, and the
Claude Agent SDK, which is not open source either. Rex, a third proprietary
tool, is already handled correctly: the image ships only a pinned version and
checksum, and the pod downloads Rex itself.

**Claude Code is not optional.** The session, the SSH login, the shutdown hook
and CI all assume a Claude Code tmux session named `main`. A pod with only
SSH and command-line tools, and no agent running, cannot be expressed. Neither
can a session that runs a different harness.

**The chart only works on the maintainer's cluster.** It requires Cilium, a
Gateway API `TLSRoute` (experimental channel), cert-manager and
ExternalSecrets with OpenBao. Its defaults point at the maintainer's domain,
gateway, storage class and certificate issuer, and it assumes service
accounts it does not create.

**Releases follow Claude Code, not the project.** An hourly job tags a new
image whenever Claude Code publishes a version, and every merge cuts another
build of that version. That works for one bundled harness. With several
harnesses, or with Claude Code fetched rather than bundled, the version number
no longer says anything about the project. Neither does it give users a
stable contract for chart values.

**Tests cover the happy path only.** tls-proxy has Go tests, and CI runs an
image smoke test and renders the chart. None of the following is tested:
- the skills, OpenAPPA, EGM and MCP setup, including turning them off;
- repo clones;
- upgrades from an older PVC;
- network policy behaviour;
- arm64.

CI and the release workflow also build the image separately, so the image
that was tested is not the image that ships.

**Proposed solution.** Organise everything the chart can turn on as a module:
one directory per module, holding its install, configuration, start-up,
test and docs. Ship only open-source software in the image, and use the
existing Rex pattern (pin in the image, fetch and verify at start) for the
rest. Start the pod in three phases so SSH never waits on the network.
Release on every merge with semantic versioning computed from commit
messages. Make the chart's cluster dependencies optional behind switches,
with no homelab defaults.

## Goals

*   **One directory per module, plus its chart entry.** Adding or changing a
    harness, plugin or other feature the chart can turn on touches
    `modules/<name>/`, the module's chart part
    `chart/agent-mooring/modules/<name>.yaml`, and its entry in `values.yaml`
    and `values.schema.json`. CI rejects a module that lacks any of these, or
    its manifest, test or README.
*   **One line per CLI.** Adding a plain command-line tool is one entry in the
    `tools/` list, with its version, Renovate hint and checksum method.
*   **Empty pod by default.** With no module enabled, the pod provides SSH and
    the CLIs, and starts no harness. A CI image test checks this.
*   **SSH never waits on the network.** sshd starts after offline
    configuration only. In CI, phase 2 runs with networking turned off
    (`--network none`) and sshd still starts. A failed or slow module never
    makes the pod unready or unreachable.
*   **Visible failures.** Every module step logs to its container's stdout
    and stderr, so Kubernetes collects it, and leaves a short status that
    the `mooring-status` command and the login message show. A failed
    download shows in `kubectl describe` and `kubectl logs`. Nothing writes
    log files.
*   **No redistribution of software that is not open source.** The public
    image contains no Claude Code binary, Rex or Claude Agent SDK. A license
    check in CI fails on new non-open-source content.
*   **Hands-off releases.** Every merge to `main` that changes what ships
    produces a signed, scanned and smoke-tested release with a semver tag
    (`1.0.0`, no `v`), without anyone acting. Renovate automerge keeps the
    pins current. A weekly job picks up security fixes in base packages. The
    maintainer is involved only when a run fails and opens an issue.
*   **Installable on a plain cluster.** `helm install` with default values
    works on kind with a plain Kubernetes NetworkPolicy and no Cilium,
    Gateway API, cert-manager or ExternalSecrets. The user reaches SSH with
    `kubectl port-forward`. This setup is a required CI check.
*   **Tests for every major component.** CI runs:
    - shellcheck and bats on every script;
    - helm-unittest for every module's chart behaviour;
    - an image test;
    - the kind end-to-end test;
    - native arm64 builds.

    The image that passes these checks is the image that is signed and
    published.
*   **Documentation a newcomer can follow.** `docs/` contains:
    - architecture, operations, security and threat model, and release pages
      with Mermaid diagrams that CI parses;
    - a generated modules page and values reference;
    - a glossary.

    The README is a short quick start.

## Non-Goals

*   **Several sessions in one pod or release.** Isolation per release is the
    core concept. Making many releases easy to create is a goal; packing them
    into one pod is not.
*   **Installing tools or harnesses through the chart at run time.**
    Open-source software is baked into the image. Only pinned, verified
    software that may not be redistributed is fetched.
*   **A shared harness abstraction.** Each harness is its own module with its
    own configuration.
*   **Migration of existing sessions.** Values files and PVCs from 0.x are not
    converted. Only the general configuration concepts carry over: SSH keys,
    repos, skills, MCP, network policy and resources.
*   **Session creation outside the chart.** GitOps repositories, OpenBao
    paths and GitHub token creation stay with the operator.
*   **Headless or scripted agent runs.** The CLI-only mode is an interactive
    pod with tools and SSH.
*   **OpenCode and Pi in 1.0.** They come in 1.1, as proof that a new harness
    is one directory.
*   **ACP (`claude-agent-acp`, used from Zed)** in 1.0.
*   **Security isolation between modules.** A disabled module is not started,
    configured or given network access, but its files may still be in the
    image.

## Open Questions

*   **Plugin directory list format** (answered by PR 1 on Claude Code
    2.1.337, `scripts/spikes/inline-plugins.sh`): one parent directory in
    `CLAUDE_CODE_PLUGIN_DIRS` loads every plugin directory below it. With
    EGM and a test plugin side by side, `claude plugin list --json` shows
    `egm@inline` and `mooring-spike@inline`, both enabled with scope
    `session`. The plan keeps the single parent directory
    `/run/mooring/plugins`; the separator for several directories was not
    needed and stays untested.
*   **Inline plugins in a real session** (answered by PR 1, same version): a
    `claude -p` session started in a directory that was never trusted
    lists both plugins, EGM's skills (`egm:egm-review`, ...) and agents
    (`egm:egm-synthesizer`, ...) and the test plugin's skill and agent in
    its `init` event, and the test skill runs. An inline plugin wins over
    an installed plugin of the same name (`egm@egm` from a marketplace was
    installed in the test account; the session loaded `egm@inline`). The
    check ran in print mode, which shows no trust dialog; the interactive
    trust dialog is covered by `configure.sh` trusting `$HOME` and the
    repository directories, as in 0.x. The check is repeated before the
    cut-over (Verification Plan).
*   **OpenAPPA as an inline plugin** (answered by PR 1 with `appa` 0.48.0):
    no. `appa plugin install claude-code` produces no Claude Code plugin
    directory. It writes hooks with absolute paths into
    `~/.claude/settings.json`, an MCP server into `~/.claude.json`, the
    skill `~/.claude/skills/appa-guide/`, the launcher `~/.local/bin/clappa`,
    the deployment and its store under `~/.config/appa/`, and the runtime
    under `~/.local/share/appa/`. The second branch of the question
    applies: the module keeps a phase-2 install step, but without network.
    `appa bundle` exports the install as one archive (12 MB), and `appa
    plugin install claude-code --from <archive> --sha256 <hash>` restores it
    into an empty `HOME` with the network blocked. So `install.sh` creates
    the bundle at image build time and `configure.sh` restores it; file
    entry 36 is changed accordingly. OpenAPPA is still a module of kind
    `plugin`, but it is not linked into `/run/mooring/plugins`.
*   **Anthropic's terms**: a one-time check that a download triggered by the
    user's pod from Anthropic's URL is permitted.
*   **More than one harness**: 1.0 allows at most one enabled harness module
    (a chart template check enforces it). How several harnesses share the pod in 1.1
    (one tmux session each, or one chosen per release) is left to the 1.1
    design.
*   **Paths that count as "shipped"** for the release skip rule: the plan
    lists them in the Detailed Implementation Plan; review that list there.
*   **sshd hardening** for `loadBalancer` mode (rate limits, `MaxStartups`).
*   **Glossary wording** and the names of the docs pages.

## Critical User Journeys (CUJs)

### CUJ 1: A stranger installs an empty session on a plain cluster

*   **Given**: a Kubernetes 1.29+ cluster with a default StorageClass and no
    Cilium, Gateway API, cert-manager or ExternalSecrets; an SSH public key.
*   **When**: they run `helm install demo oci://ghcr.io/janwelker/charts/agent-mooring`
    with only `ssh.authorizedKeys` set, then `kubectl port-forward
    pod/mooring-demo-0 2222:2222` and `ssh -p 2222 agent@localhost`.
*   **Then**: the pod becomes Ready, the login gives a shell with the CLIs on
    `PATH`, no harness is running, and `mooring-status` lists no failed
    module.

### CUJ 2: The maintainer starts a Claude Code session with repos and plugins

*   **Given**: the homelab cluster with Cilium, a Gateway and ExternalSecrets;
    `examples/homelab-values.yaml` with `modules.claude-code`,
    `modules.egm`, `modules.github`, `modules.repos` and `modules.skills`
    enabled.
*   **When**: the release is synced by Argo CD.
*   **Then**: the `fetch` init container downloads and verifies Claude Code;
    sshd answers within seconds of the agent container starting; the
    background sidecar clones the repos and skills; Claude Code starts in
    tmux session `main` with Remote Control and EGM loaded from the image;
    the session appears in the Claude apps.

### CUJ 3: GitHub is down while the pod starts

*   **Given**: CUJ 2's values, a fresh PVC, and GitHub unreachable.
*   **When**: the pod starts.
*   **Then**: the pod becomes Ready and SSH works; `mooring-status` and the
    login message show the `repos`, `skills` and `github` background steps as
    failed with their last error line, and `kubectl logs -c background` has
    the full output; Claude Code starts in `$HOME` once its wait
    for the `repos` status runs out. Fetching Claude Code itself does not
    use GitHub.

### CUJ 4: Claude Code cannot be downloaded

*   **Given**: `modules.claude-code.enabled: true` and `downloads.claude.ai`
    unreachable or returning a manifest with a bad signature.
*   **When**: the pod starts.
*   **Then**: the pod stays in `Init`; `kubectl describe` shows the `fetch`
    init container failing and `kubectl logs -c fetch` names the module, the
    URL and the reason. Nothing unverified is installed.

### CUJ 5: A contributor adds a module

*   **Given**: a checkout of the repository.
*   **When**: they add `modules/<name>/` (manifest, install, configure,
    background or session scripts, test, README),
    `chart/agent-mooring/modules/<name>.yaml`, and the module's entries in
    `values.yaml` and `values.schema.json`, then open a pull request.
*   **Then**: CI's module check passes only if all of these exist; the
    module's image test and helm-unittest cases run; no other file needed to
    change.

### CUJ 6: An update ships without anyone acting

*   **Given**: Renovate opens a pull request that bumps a tool pin or the
    default Claude Code version.
*   **When**: the required checks pass and Renovate merges it.
*   **Then**: the release workflow computes the next patch version, builds
    and tests one digest per image, signs and attests it, pushes the chart,
    and creates the tag and GitHub release last. homelab-apps' Renovate
    picks up the new chart version. If any step fails, an issue is opened.

## Technical Plan (Architecture)

### Pod layout

One Helm release creates one StatefulSet with one replica. The pod has four
containers, all running as uid 1000 with a read-only root filesystem, no
capabilities and the default seccomp profile:

| Container | Kind | Image | Job |
| --- | --- | --- | --- |
| `fetch` | init container | agent image, command `mooring-fetch` | Phase 1: download and verify pinned software we may not redistribute into the PVC |
| `background` | native sidecar (init container with `restartPolicy: Always`) | agent image, command `mooring-background` | Phase 3: clones, skills sync, GitHub identity; writes status; then idles |
| `agent` | main container | agent image, entrypoint `mooring-entrypoint` | Phase 2: offline configuration; then the harness session in the background and sshd in the foreground |
| `tls` | native sidecar, only when `ingress.mode: gateway` | tls-proxy image | Terminates TLS and forwards to sshd |

```mermaid
flowchart LR
  subgraph pod["Pod mooring-&lt;session&gt;-0"]
    fetch["fetch<br/>(init container)<br/>phase 1"]
    bg["background<br/>(native sidecar)<br/>phase 3"]
    agent["agent<br/>phase 2, sshd 127.0.0.1:2223<br/>harness in tmux"]
    tls["tls (gateway mode only)<br/>:2222 -> 127.0.0.1:2223"]
  end
  pvc[("PVC<br/>$HOME")]
  tmp[("emptyDir<br/>/tmp")]
  fetch --> pvc
  bg --> pvc
  bg --> tmp
  agent --> pvc
  agent --> tmp
  tls --> agent
```

Volumes shared by `fetch`, `background` and `agent`: the PVC at
`/home/agent`, an emptyDir at `/tmp`, the chart ConfigMap at
`/etc/mooring`, and, per enabled module, the Secrets it declares under
`/var/run/secrets/mooring/<module>/`.

In `loadBalancer` and `none` modes there is no `tls` sidecar: sshd listens
on `0.0.0.0:2222` inside the pod and the Service points at it directly. In
`gateway` mode sshd stays on `127.0.0.1:2223` and only `tls` listens on
`:2222`.

### Start-up phases

```mermaid
sequenceDiagram
  participant K as kubelet
  participant F as fetch (init)
  participant B as background (sidecar)
  participant A as agent
  K->>F: start
  F->>F: for each enabled module with a fetch pin:<br/>cached? else download, verify, install, prune
  F-->>K: exit 0 (non-zero keeps the pod in Init)
  K->>B: start sidecar
  K->>A: start (sidecar has no startup probe, so at once)
  par phase 3
    B->>B: each enabled module's background.sh<br/>under timeout, in parallel, write status
  and phase 2
    A->>A: state-version check, host keys, authorized_keys,<br/>sshd config, env file, each configure.sh (offline)
    A->>A: start mooring-session in background
    A->>A: exec sshd (startupProbe passes)
  end
  A->>A: mooring-session waits for repos status (max 120 s),<br/>then starts the harness in tmux "main"
```

**Phase 1 (`mooring-fetch`).** For each enabled module whose
`module.yaml` has a `fetch` section, the init container reads the pin
written at image build time (`/opt/mooring/modules/<name>/fetch.env`) and
the version from the chart (`MOORING_<NAME>_VERSION` when the module
allows a chart-selected version). Two verification methods exist:

*   `sha256`: the pin holds the URL and sha256 for each architecture (Rex).
*   `gpg-manifest`: the image holds the vendor's signing-key fingerprint and
    public key; the fetch downloads `manifest.json` and its signature for
    the requested version, checks that the signature's `VALIDSIG` primary
    fingerprint equals the pinned one, then checks the binary against the
    manifest's checksum for this architecture (Claude Code). This is the
    check the Dockerfile runs today, moved to start-up.

Verified files go to `~/.local/share/mooring/fetch/<name>/<version>/`; a
symlink `~/.local/share/mooring/fetch/<name>/current` points at the active
version; other versions are deleted. A cached, already verified version is
not downloaded again, so later restarts take seconds. Each module's fetch
runs under its manifest's `fetch.timeout` (default 300 s); several modules
download in parallel. `MOORING_FETCH_MIRROR` replaces the URL prefix for
offline clusters. Building the image with `--build-arg MOORING_BAKE=<module
list>` copies those binaries into the image instead, and `mooring-fetch`
then uses the baked copy, as `agent-rex-install` does for Rex today.

**Phase 2 (`mooring-entrypoint`, offline).** In order:

1.  Read `~/.mooring/state-version`. If it is newer than the image's
    supported state version, write the reason to the status directory, start
    sshd without any module configuration, and do nothing else (no silent
    downgrade). If missing or older, run the image's state upgrade steps and
    write the current version.
2.  Host keys (generated once on the PVC), `authorized_keys` from the
    ConfigMap, sshd config, the env file `/tmp/mooring/env`, and
    `XDG_RUNTIME_DIR=/dev/shm/mooring`, as today.
3.  For each enabled module, in the order of `MOORING_MODULES`, run
    `configure.sh` under `timeout -k 5 30`. These scripts may only write
    files and links; a lint check rejects network commands in them. A
    failure is recorded as status and does not stop the loop.
4.  If a harness module is enabled, start `mooring-session` in the
    background.
5.  `exec` sshd in the foreground under tini.

The phase-2 image test runs it with `--network none`.

**Phase 3 (`mooring-background` sidecar).** Runs each enabled module's
`background.sh` in parallel, each under `timeout -k 10 <background.timeout>`
(default 180 s). Every step writes `/tmp/mooring/status/<module>.json`
(`state`: `running`, `ok`, `failed`, `timeout`; start and end times; exit
code; `message`, the last error line). Its output goes to the sidecar's
stdout and stderr, each line prefixed with the module name, so
`kubectl logs -c background` shows it. When all steps are
done the sidecar sleeps until the pod stops, because Kubernetes restarts an
exiting native sidecar. A failed step is not retried until the next pod
start. Native sidecars need Kubernetes 1.29 or newer.

**Harness session (`mooring-session`, agent container).** Waits until
`/tmp/mooring/status/repos.json` is no longer `running`, for at most 120 s,
then picks the working directory (the single cloned repository, else
`$HOME`, as today) and starts tmux session `main` with the harness module's
`session.sh` as its command (Rex when the `rex` module is enabled). The
harness launcher, for example Claude Code's restart loop, keeps today's
behaviour. With no harness module enabled, nothing is started and a login
gets a plain shell.

**Logs and status.** Every phase logs only to its container's stdout and
stderr, with each line prefixed by phase and module (`fetch claude-code:`,
`configure egm:`, `background repos:`, `session claude-code:`), so
Kubernetes collects everything and no log file is written anywhere. In the
agent container, phase 2 and `mooring-session` write to the entrypoint's
stdout and stderr, which sshd (`-e`) shares, so `kubectl logs -c agent`
shows start-up, the harness launcher and sshd together. The tmux pane
itself is interactive and not logged.

Status files are small JSON documents on the `/tmp` emptyDir, not logs:
state, times, exit code and the last error line. They exist because a user
inside the pod usually has no Kubernetes access to read its own logs
(`rbac.access: none` by default). `mooring-status` prints every module's
phase-1, phase-2 and phase-3 status and points at the `kubectl logs -c
<container>` command for details; the login message prints failed ones.
`mooring-fetch` writes its status files to the same directory before it
exits, so the agent container can show phase-1 results.

Readiness and liveness check only that sshd answers.

### Modules

A module is a directory for anything the chart can turn on. In 1.0 the
modules are `claude-code`, `egm`, `openappa`, `mcp`, `skills`, `repos`,
`github`, `argocd` and `rex`.

```text
modules/<name>/
  module.yaml        # manifest, read at image build time and by the runtime scripts
  install.sh         # optional, build time: install into /opt/mooring/modules/<name>/ (and /opt/mooring/plugins/<name>/ for plugins)
  configure.sh       # optional, phase 2: offline config (files, links, env)
  background.sh      # optional, phase 3: network-bound, best-effort work
  session.sh         # harness modules only: the pane command
  session-start.sh   # optional: run by the harness's session-start hook (e.g. skills fast-forward)
  test.sh            # image test, run in CI against the built image
  README.md          # what it does, its values, egress, PVC state, how to remove its state
chart/agent-mooring/modules/<name>.yaml   # the module's Kubernetes side (see below)
```

`module.yaml` fields:

| Field | Meaning |
| --- | --- |
| `name`, `description` | Identity and one-line summary |
| `kind` | `harness`, `plugin`, `integration` or `runtime` (a session multiplexer such as Rex) |
| `plugin.for` | For plugins: the harness it belongs to (`claude-code`) |
| `version` | Pinned upstream version, with a `# renovate:` comment on the line above |
| `fetch` | Optional: `method` (`sha256` or `gpg-manifest`), `url` template, per-architecture checksums or key fingerprint, `timeout`, `chartVersion` (whether the chart may choose the version) |
| `background.timeout` | Optional: phase-3 time limit |
| `requires` | Other modules that must be enabled (for example `egm` requires `claude-code`) |

The image build runs every module's `install.sh` in one stage, in name
order, so adding a module needs no Dockerfile change. Renovate reads the
`version` lines through one regex custom manager in `renovate.json` that
matches `modules/*/module.yaml` and `tools/*.yaml`.

**Kubernetes side.** `chart/agent-mooring/modules/<name>.yaml` is a Helm
template fragment that the chart renders with `tpl` for each enabled module.
It returns a YAML map with these optional keys:

| Key | Used by |
| --- | --- |
| `env` | Environment for `fetch`, `background` and `agent` |
| `egress` | FQDNs and ports added to the Cilium policy; ports added to the plain NetworkPolicy |
| `files` | Files added to the chart ConfigMap under `/etc/mooring/<name>/` |
| `secrets` | Secret names and keys mounted under `/var/run/secrets/mooring/<name>/` |
| `settings` | For Claude Code plugins and integrations: a fragment merged into Claude Code's managed settings |

`_helpers.tpl` iterates over `.Values.modules`, renders each enabled
module's fragment, and merges the results into the StatefulSet, ConfigMap,
network policy and settings. No template contains an `if` for a specific
module. The values keys are `modules.<name>.enabled` plus the module's own
settings; `values.schema.json` holds one hand-written entry per module, and
CI checks that every `modules/<name>/` has a matching chart fragment,
values key, schema entry, test and README.

**Plugins.** Plugin modules install their plugin into
`/opt/mooring/plugins/<name>/` at image build time and make it read-only.
The `claude-code` module's `configure.sh` creates `/run/mooring/plugins/`
(on the `/tmp`-backed runtime directory) with one link per enabled plugin
whose `plugin.for` is `claude-code`, and sets `CLAUDE_CODE_PLUGIN_DIRS` to
that directory in the env file and the managed settings' `env` block. Claude
Code loads them in place, with no writes to the PVC and no network. They
appear as `<name>@inline`. A disabled plugin has no link, so it is not
loaded.

**Harness `claude-code`.** Fetched with `gpg-manifest`; the version is
`modules.claude-code.version` (default: the version CI tested, bumped by
Renovate in `values.yaml`). `configure.sh` links
`~/.local/bin/claude` to the fetched binary, writes the trust and MCP
merges into `~/.claude.json` as today, and writes the plugin links.
`session.sh` is today's `agent-claude` loop. Managed settings
(`/etc/claude-code/managed-settings.json`) keep today's defaults; the
`SessionStart` hook calls `mooring-session-start`, which prints what the
agent can reach and runs each enabled module's `session-start.sh`.
`modules.claude-code.settings`, `.claudeMd` and `.mcpServers` replace the
top-level `settings`, `claudeMd` and `mcpServers`.

### Tools

Plain CLIs are not modules. Each is one file `tools/<name>.yaml` with its
version (and Renovate comment), download URL template, and checksum method
(`sha256-file`, `checksums-txt` or `gpg`). One build stage runs
`tools/install.sh`, a shared fetch-and-verify helper that replaces the
duplicated download blocks in today's Dockerfile, and installs every tool
into `/usr/local/bin`. In 1.0: kubectl, helm, argocd (installed as
`/usr/local/libexec/argocd` behind the token wrapper), cilium, bao, plus
`yq` for the runtime scripts. `appa` moves into the `openappa` module.
Wolfi packages (gh, git, tmux, openssh, jq, ripgrep, rsync, python, nodejs,
gnupg) stay in the base layer. CI runs `<tool> --version` for each and
generates the docs table from the files.

### Image

```mermaid
flowchart TB
  base["wolfi-base (pinned digest)<br/>apk: openssh, tmux, git, jq, gnupg, nodejs, python, ..."]
  tools["tools stage<br/>tools/install.sh over tools/*.yaml"]
  mods["modules stage<br/>modules/*/install.sh -> /opt/mooring/modules, /opt/mooring/plugins"]
  verify["verify stage (CI only)<br/>fetch pinned non-OSS binaries, check, scan, smoke-test; not copied"]
  final["agent image<br/>rootfs/ + tools + modules; no Claude Code, Rex or Agent SDK"]
  base --> tools --> final
  base --> mods --> final
  mods --> verify
```

The base stays Wolfi, pinned by digest. Because Wolfi packages change
continuously, each release's notes include the package difference between
its SBOM and the previous release's SBOM. The `verify` stage downloads the
pinned non-open-source binaries with the same code as `mooring-fetch`, so
CI checks the pins, scans them with Trivy and smoke-tests them, but they are
never copied into the published image. A license check in CI lists the
licenses of everything in the final image and fails on anything not on the
allow list (MIT, Apache-2.0, BSD, ISC, MPL-2.0, GPL and LGPL for Wolfi
packages, and the other licenses Wolfi already ships).

`rootfs/` keeps only what is not module-specific: the entrypoint and
runtime scripts (`mooring-entrypoint`, `mooring-fetch`,
`mooring-background`, `mooring-session`, `mooring-status`,
`mooring-session-start`, `mooring-token`), the `gh` and `argocd`
wrappers' shared helper, `/etc/profile.d/mooring-env.sh` and
`/etc/tmux.conf`.

### Chart

| Value | Options | Default |
| --- | --- | --- |
| `networkPolicy.type` | `cilium`, `kubernetes`, `none` | `kubernetes` |
| `ingress.mode` | `gateway`, `loadBalancer`, `none` | `none` |
| `ingress.gateway.{name,namespace,sectionName}`, `ingress.domain` | Gateway API target and SNI domain | empty; required in `gateway` mode |
| `tls.source` | `certManager`, `existingSecret` | required in `gateway` mode |
| `secrets.source` | `existingSecret`, `externalSecrets` | `existingSecret` |
| `rbac.create`, `rbac.access` | create the reader or writer Role and ServiceAccount; `none`, `read`, `write` | `true`, `none` |
| `persistence.storageClass`, `persistence.existingClaim` | | cluster default, empty |
| `modules.<name>` | per module | all disabled |

Resources are named `mooring-<session>`, environment variables `MOORING_*`,
and the default ServiceAccount is created by the chart. `rbac.access: write`
binds a namespaced Role, never a ClusterRole. `examples/homelab-values.yaml`
reproduces the maintainer's setup (Cilium, Gateway, cert-manager,
ExternalSecrets with OpenBao, `rook-ceph-block`) and CI renders and
validates it. The old top-level keys `repos`, `repo`, `skills`, `kubernetes`,
`argocd`, `multiplexer`, `acp`, `appa`, `egm`, `mcpServers`, `settings`,
`claudeMd`, `secretStore` and `extraEgressFQDNs` are removed; their
replacements are listed in the Detailed Implementation Plan.

### Releases

```mermaid
flowchart LR
  merge["merge to main"] --> bump["git-cliff --bumped-version<br/>(skip if nothing shipped changed)"]
  weekly["weekly schedule"] --> rebuild["rebuild; release patch only if<br/>Trivy fixable HIGH/CRITICAL count fell"]
  bump --> build
  rebuild --> build
  build["build amd64 + arm64 (native runners)<br/>push by digest, untagged"] --> test["smoke, image tests, kind e2e<br/>on that digest"]
  test --> scan["Trivy gate (fixable CRITICAL)<br/>license check"]
  scan --> sign["cosign sign + attest SBOM and provenance<br/>verify"]
  sign --> tag["tag images with the version"]
  tag --> chart["helm package --version --app-version<br/>push chart"]
  chart --> rel["git tag + GitHub release last<br/>(changelog + SBOM package diff)"]
  build -. failure .-> issue["open issue"]
  test -. failure .-> issue
  scan -. failure .-> issue
  sign -. failure .-> issue
  chart -. failure .-> issue
```

*   **Trigger.** Every push to `main`. `git-cliff --bumped-version`
    computes the version from conventional commits since the last tag
    (`fix`, `deps` and `chore(deps)` give a patch, `feat` a minor, `!` or
    `BREAKING CHANGE` a major). The release is skipped when no commit
    touched a shipped path. `git-cliff` also writes the release notes.
*   **Weekly refresh.** A scheduled run rebuilds from the latest release
    tag's commit with the current Wolfi packages and compares the Trivy
    count of fixable HIGH and CRITICAL findings with the last release's. If
    it fell, the same workflow releases a patch version on that commit; no
    commit or pull request is needed, so no extra token is needed.
*   **One version.** The agent image, the tls-proxy image and the chart
    share the version; `appVersion` equals the chart version. Only exact
    tags are pushed; there are no floating tags.
*   **Tested equals shipped.** Images are pushed by digest first; all tests
    and scans run against that digest; only then are tags, signatures and
    attestations added. Pull-request CI builds and tests the same Dockerfile
    locally, without pushing.
*   **Re-runnable.** Every step checks whether its result already exists
    (tag, signature, chart version, git tag) and skips it, so re-running a
    failed release finishes it. The git tag and GitHub release come last.
    A concurrency group runs one release at a time.
*   **Tags.** Plain semver without `v`, created with the workflow's
    `GITHUB_TOKEN` (the tag ruleset blocks deletion, update and force-push,
    not creation). The 243 old tags (`chart-*` and `v*`) and their GitHub releases are
    deleted once, before `1.0.0`; old GHCR images stay until the maintainer's
    sessions have moved.
*   **Failures** open a GitHub issue with the run link and failed step.
*   **Rulesets** are stored in `.github/rulesets/` as JSON and applied by
    the maintainer with `gh api`; the `main` ruleset lists every required
    check by name.

### Tests

| Tier | Tool | Runs | Covers |
| --- | --- | --- | --- |
| Static | shellcheck, shfmt, hadolint, `go vet`, Mermaid parse | every PR | scripts, Dockerfile, Go, docs diagrams |
| Script unit | bats with stubbed binaries | every PR | phase 1 verification paths (good, bad checksum, bad signature, cached), phase 2 steps, status files, state-version rules, module scripts |
| Module check | `scripts/check-modules.sh` | every PR | each module has manifest, scripts it declares, test, README, chart fragment, values key, schema entry; no network commands in `configure.sh` |
| Chart | helm-unittest, `helm lint --strict`, kubeconform | every PR | each switch and each module's fragment; schema rejects bad values |
| Image | `tests/image/*.sh` plus each module's `test.sh` | every PR (amd64), release (both) | empty pod, phase 2 with `--network none`, tools `--version`, license check, each module enabled alone |
| End to end | kind | every PR and release | default values: pod Ready, SSH through port-forward, `mooring-status` clean; with `claude-code` and a local fake download server: fetch verification and failure keeps pod in `Init` |
| Go | `go test -race` | every PR | tls-proxy |
| Real session | Claude Code with an API key secret | manual and weekly, not required | inline plugins load and work |

## Alternatives Considered

Grouped by the decision they belong to. Alternatives rejected during the
brainstorm come from [`agent-mooring-1.0-brief.md`](./agent-mooring-1.0-brief.md); the rest were weighed while
drafting the Technical Plan.

### What the image contains and where software comes from

#### Alternative A1: The chart installs tools and harnesses at start-up

Pinned downloads or OCI image volumes chosen in the values file.

*   **Pros**: Small base image; users add tools without rebuilding; no
    rebuild for a new tool version.
*   **Cons**: What runs is no longer one scanned, signed image but whatever
    the values file says. Every start depends on the network. Many more
    artefacts to pin, verify and keep current.
*   **Reason for Rejection**: Rejected by author: it breaks the single
    scanned and signed image and makes start-up depend on the network.
    Only software that may not be redistributed is fetched, and only with a
    pin or signature check.

#### Alternative A2: Bake Claude Code into the public image

*   **Pros**: No download at start; Trivy scans the binary in place; works
    offline from the first start.
*   **Cons**: Claude Code (408 MB), Rex and the Claude Agent SDK are not
    open source, and the public image would redistribute them.
*   **Reason for Rejection**: Rejected by author: the public image ships
    only open-source software. The `MOORING_BAKE` build argument keeps
    baking available for private registries.

#### Alternative A3: One image per harness

*   **Pros**: Each image carries only its harness, so a smaller CVE surface
    and fewer rebuilds per image.
*   **Cons**: Several images to build, scan, sign and test, and the chart
    must pick one; tools and shared scripts are duplicated.
*   **Reason for Rejection**: Rejected during review: it breaks the
    one-signed-image goal and multiplies the release matrix.

#### Alternative A4: Debian trixie-slim or Ubuntu 24.04 LTS as base image

*   **Pros**: A stable package set that changes only through security
    updates, reproducible builds through `snapshot.debian.org`, familiar
    `apt`, no dependence on one vendor's free tier.
*   **Cons**: More CVEs reported (mostly unfixed or "will not fix"); older
    Node.js and Python, so Node 24 would need another verified source; a
    larger image.
*   **Reason for Rejection**: Rejected by author in favour of Wolfi: fewer
    CVEs and current runtimes outweigh the stable package set. The release
    notes' SBOM package diff answers "what changed" for Wolfi's continuous
    updates.

#### Alternative A5: Keep ACP (`claude-agent-acp`)

*   **Pros**: Zed users keep their integration.
*   **Cons**: It pulls in the proprietary Claude Agent SDK, which would need
    the fetch pattern too, for one editor.
*   **Reason for Rejection**: Rejected by author for 1.0; it can return as a
    module.

### Modules and harnesses

#### Alternative B1: A shared harness interface

*   **Pros**: One way to start, configure and stop any harness.
*   **Cons**: Harnesses differ in exactly the parts that matter (Remote
    Control, plugins, settings, hooks), so the interface would shrink to
    "start a process" while each harness still needs its own code.
*   **Reason for Rejection**: Rejected by author: each harness is its own
    module.

#### Alternative B2: Every CLI as a module with its own switch

*   **Pros**: One concept for everything; users can hide CLIs they do not
    want.
*   **Cons**: Six full module directories for stateless binaries; hiding a
    binary from `PATH` gives no security benefit.
*   **Reason for Rejection**: Rejected by author: plain CLIs are a `tools/`
    list, one line each; only CLIs that need configuration or secrets get a
    small module.

#### Alternative B3: OpenCode and Pi in 1.0

*   **Pros**: The multi-harness goal is visible from the first release.
*   **Cons**: The module contract would be designed against three harnesses
    at once, before it is proven on one.
*   **Reason for Rejection**: Deferred by author to 1.1, where adding them
    tests that a new harness needs only its module.

#### Alternative B4: A generator for the chart side of modules (shell or Go)

`scripts/generate.sh` with `yq` and `jq`, or a Go program
`cmd/mooring-gen`, building `values.schema.json`, the values defaults, the
egress data and the docs table from each module's manifest.

*   **Pros**: A module would be exactly one directory; the schema could not
    drift from the module.
*   **Cons**: A generator and its drift check become their own maintenance
    surface; the shell version gets awkward as the manifest grows, the Go
    version adds code in a second language.
*   **Reason for Rejection**: Rejected by author in favour of a Helm-only
    chart side: a module is its directory plus its chart fragment and its
    values and schema entries, and CI checks that all exist.

### Plugins

#### Alternative C1: Install plugins from a local marketplace in phase 2

`claude plugin marketplace add /opt/mooring/plugins/<name>` plus `claude
plugin install`.

*   **Pros**: Plugins keep their normal identity (`egm@egm`) through
    documented commands; verified offline in the spike.
*   **Cons**: About 4.4 MB copied into the PVC per plugin and fresh PVC; a
    version check and an uninstall step per plugin, the same kind of state
    logic the design removes elsewhere.
*   **Reason for Rejection**: Rejected by author: inline plugin directories
    need the least machinery per plugin and overall.

#### Alternative C2: Claude Code's plugin seed directory

`CLAUDE_CODE_PLUGIN_SEED_DIR`, prepared at image build time.

*   **Pros**: Claude Code's own mechanism for plugins in a read-only layer,
    with a normal plugin identity.
*   **Cons**: The spike could not verify it without a real session; its
    layout was inferred from the binary.
*   **Reason for Rejection**: Rejected by author: unverified, and more
    machinery than inline directories.

### Claude Code version

#### Alternative D1: Pin Claude Code in the image

The image records the sha256 per architecture; Renovate bumps the pin.

*   **Pros**: Every image runs a Claude Code version CI tested; no GPG at
    run time; the simplest fetch.
*   **Cons**: Users cannot move to a new Claude Code version until an
    agent-mooring release; every Claude Code release is an image release.
*   **Reason for Rejection**: Rejected by author: a chart value checked
    against Anthropic's signed manifest lets users pin, hold back or move
    ahead, while the default stays the tested version.

#### Alternative D2: Track the newest Claude Code version

*   **Pros**: Always current with no release at all.
*   **Cons**: A restart can change the version silently; nothing is
    reproducible or tested; the network is needed on every start.
*   **Reason for Rejection**: Rejected by author: a bad Claude Code release
    would reach every session on its next restart.

### Start-up

#### Alternative E1: Keep the serial entrypoint with sshd last

*   **Pros**: No change; easy to read top to bottom.
*   **Cons**: Up to about 15 minutes of timeouts before sshd against a
    5-minute start-up probe, so a slow network causes a restart loop with no
    SSH.
*   **Reason for Rejection**: Rejected by author for the three-phase model.

#### Alternative E2: Repo and skills clones in an init container

*   **Pros**: Clone failures are visible to `kubectl`; the agent container
    starts with everything in place.
*   **Cons**: A bad repository name or expired token keeps the whole session
    down.
*   **Reason for Rejection**: Rejected by author: clones are user data and
    stay best-effort in phase 3.

#### Alternative E3: Phase 3 as bash jobs in the entrypoint

*   **Pros**: The least new code; tested with bats.
*   **Cons**: Weak supervision and signal handling, no retries, output mixed
    into the agent container.
*   **Reason for Rejection**: Rejected by author in favour of a native
    sidecar, which Kubernetes supervises and whose output `kubectl logs -c
    background` shows separately.

#### Alternative E4: A Go supervisor (`mooring`)

*   **Pros**: Retries, ordering and signal handling are straightforward;
    tested with `go test`; JSON status.
*   **Cons**: More code in a second language; a supervisor bug affects every
    module and sshd at once.
*   **Reason for Rejection**: Rejected by author in favour of the native
    sidecar.

#### Alternative E5: Persistent log files on the PVC

*   **Pros**: Logs readable from inside the pod and across restarts.
*   **Cons**: Logs outside Kubernetes' collection; rotation and disk use to
    manage.
*   **Reason for Rejection**: Rejected by author: all logs go to stdout and
    stderr; status files keep only the last error line.

### Releases

#### Alternative F1: Keep the hourly "build whatever is latest" job

*   **Pros**: Picks up every Claude Code release within an hour.
*   **Cons**: The version tracks Claude Code, not the project, which
    conflicts with semver as a stability promise; with Claude Code fetched,
    there is nothing for it to bundle.
*   **Reason for Rejection**: Rejected during review: releases follow merged
    pin bumps, and a weekly job picks up base-package fixes.

#### Alternative F2: release-please

*   **Pros**: A widely used tool with a reviewable release PR and changelog.
*   **Cons**: Its release PR needs a merge, or a second bot loop to
    automerge it, and adds nothing when nobody reviews it.
*   **Reason for Rejection**: Rejected by author's goal of not being
    involved: releases are cut on every merge.

#### Alternative F3: A nightly batch release

*   **Pros**: At most one release a day.
*   **Cons**: Up to a day of lag; a broken night is noticed later.
*   **Reason for Rejection**: Rejected: release on every merge is just as
    hands-off without the lag.

#### Alternative F4: Copy fest.wollbi.ch's release workflow

*   **Pros**: Short and simple.
*   **Cons**: No smoke test, scan, signing, SBOM or provenance; one
    architecture.
*   **Reason for Rejection**: Rejected: it is weaker than the current
    `release.yml`; only plain semver tags carry over.

#### Alternative F5: `v`-prefixed tags and floating image tags

`v1.4.2`, and image tags `1`, `1.4` and `latest` moved on each release.

*   **Pros**: Common conventions; floating tags give users automatic
    compatible updates.
*   **Cons**: A floating tag can change what a restart runs; moving several
    tags per release adds partial-failure cases.
*   **Reason for Rejection**: Rejected by author: plain semver tags without
    `v` (matching today's image tags), and exact image tags only.

#### Alternative F6: An aggregate CI-OK check

*   **Pros**: Adding a check needs no ruleset change.
*   **Cons**: One more workflow that waits on others.
*   **Reason for Rejection**: Rejected by author: removed from the shared
    configuration in renovate-config #20; the `main` ruleset lists every
    required check.

### Scope

#### Alternative G1: Several sessions in one pod

*   **Pros**: Fewer pods and PVCs.
*   **Cons**: Sessions share a process space, network policy and secrets.
*   **Reason for Rejection**: Rejected by author: isolation per release is
    the core concept.

#### Alternative G2: A migration path for 0.x sessions

*   **Pros**: Existing sessions upgrade in place.
*   **Cons**: Conversion code for values and PVC state that serves one user.
*   **Reason for Rejection**: Rejected by author: only the general
    configuration concepts carry over.

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Security & Privacy**:
    *   All containers keep today's hardening: uid 1000, read-only root
        filesystem, all capabilities dropped, `RuntimeDefault` seccomp, no
        privilege escalation.
    *   Software that is not open source is installed only after a sha256
        or GPG signature check against a pin in the image; a failed check
        keeps the pod in `Init`.
    *   Secrets are mounted as files per module and never written to the
        PVC or to logs; the env file holds no tokens.
    *   `docs/security.md` states what is not isolated: the shared Gateway,
        certificate issuer and secret store; the node; GitHub egress usable
        for exfiltration if a token allows it; DNS tunnelling through the
        DNS rule; `AllowTcpForwarding local`; certificate transparency
        exposing session names in `certManager` mode.
*   **Performance & Storage**:
    *   With every artefact cached, the agent container reaches a listening
        sshd within 10 s of starting (checked in the kind test).
    *   The first start with `claude-code` downloads about 210 MB per
        architecture; each module keeps one cached version on the PVC.
    *   The image drops the Claude Code binary (408 MB) and the Agent SDK.
*   **Rollout & Rollback**:
    *   1.0 is a new major version with no migration from 0.x; existing
        sessions move by creating a new release and copying data by hand.
    *   Rolling back the chart within 1.x is supported: the state-version
        file only changes when the PVC layout changes, which needs a major
        or minor release, and an older image refuses to configure modules on
        newer state instead of damaging it.
    *   Rolling back Claude Code alone is a values change
        (`modules.claude-code.version`).

--------------------------------------------------------------------------------

### Additional Resources

*   [`agent-mooring-1.0-brief.md`](./agent-mooring-1.0-brief.md): the brainstorm brief with its decisions and
    reviewer findings.
*   [`EGM.md`](../../EGM.md) and [`cmd/tls-proxy/EGM.md`](../../cmd/tls-proxy/EGM.md): interface contracts of the
    current code.
*   Plugin spike notes (scratchpad, 2026-12-06): read-only plugin
    directories load through `CLAUDE_CODE_PLUGIN_DIRS` with no writes or
    network on Claude Code 2.1.337 and EGM 0.2.0.
*   `JanWelker/renovate-config` #20: required checks listed per ruleset.

### Future Improvements

*   **OpenCode and Pi modules (1.1)**, and how several harnesses share a
    pod.
*   **tls-proxy metrics**: active and rejected connections, handshake
    failures, certificate expiry.
*   **A `slim` image variant** without optional modules, if image size
    becomes a problem.
*   **Ruleset drift check** applied by a workflow with an admin token.
*   **ACP** as a module that fetches the Agent SDK.
*   **Cluster-wide read access** through an optional ClusterRole; 1.0
    grants access only in the release namespace.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

The work lands as seven pull requests into the integration branch
`refactoring-for-v1`, not into `main`. Each pull request leaves that branch
passing the new `ci.yml` (PR 2 adds it, triggered on pull requests into the
branch). Until the cut-over at the end of this plan, `main` keeps the 0.x
`ci.yml` and `release.yml` unchanged, so 0.x keeps receiving releases and
no `1.0.0` can be released early. Files are listed once, under the pull
request that changes them; "the 0.x code" means commit `32f6d35`, cited as
`32f6d35:<path>`.

Scripts installed in the image (`rootfs/`, `modules/`) use `bash` with
`set -euo pipefail`, source `/usr/local/lib/mooring/lib.sh` with a
`# shellcheck source=rootfs/usr/local/lib/mooring/lib.sh` directive, and
pass shellcheck. Scripts that run outside the image (`scripts/`,
`tools/install.sh`, `tests/`) do not source `lib.sh`.

### Contracts

The interfaces below are referenced by the file entries. They are the
single definition; a file entry that disagrees with them is wrong.

#### C1. Chart values

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `session` | string, `^[a-z0-9]([-a-z0-9]*[a-z0-9])?$`, max 50 | required | Session name; resources are named `mooring-<session>` |
| `image.repository` | string | `ghcr.io/janwelker/agent-mooring` | Agent image |
| `image.tag` | string | `.Chart.AppVersion` | Used when `image.digest` is empty |
| `image.digest` | string | `""` | Wins over `image.tag` when set; the release fills it in the packaged chart |
| `image.pullPolicy` | string | `IfNotPresent` | |
| `tls.image.repository`, `.tag`, `.digest` | as `image` | `ghcr.io/janwelker/agent-mooring-tls-proxy` | tls-proxy image |
| `ssh.authorizedKeys` | list of strings, min 1 | required | Public keys for user `agent` |
| `ingress.mode` | `gateway`, `loadBalancer`, `none` | `none` | How SSH is reached |
| `ingress.domain` | string | `""` | Required in `gateway` mode; host is `<session>.<domain>` |
| `ingress.gateway.name`, `.namespace`, `.sectionName` | strings | `""` | Required in `gateway` mode; TLSRoute parent |
| `ingress.loadBalancer.annotations` | map | `{}` | Service annotations in `loadBalancer` mode |
| `tls.source` | `certManager`, `existingSecret` | `certManager` | Used only in `gateway` mode |
| `tls.certManager.issuerRef` | `{name, kind}` | `{name: "", kind: ClusterIssuer}` | Required with `certManager` |
| `tls.existingSecret` | string | `""` | Required with `existingSecret` |
| `networkPolicy.type` | `cilium`, `kubernetes`, `none` | `kubernetes` | |
| `extraEgress` | list of `{host, ports}` | `[]` | Added to the merged module egress |
| `secrets.source` | `existingSecret`, `externalSecrets` | `existingSecret` | |
| `secrets.externalSecrets.store` | `{name, kind}` | `{name: "", kind: ClusterSecretStore}` | Required with `externalSecrets` |
| `rbac.create` | bool | `true` | Create ServiceAccount, Role, RoleBinding |
| `rbac.serviceAccountName` | string | `""` | Existing ServiceAccount to run as; only with `rbac.create: false` (added for the homelab rollout: the platform binds a cluster-wide read role to `claude-reader` and selects it in network policies) |
| `rbac.access` | `none`, `read`, `write` | `none` | See file entry for `role.yaml` |
| `persistence.size` | quantity | `20Gi` | |
| `persistence.storageClass` | string | `""` | Empty uses the cluster default |
| `persistence.existingClaim` | string | `""` | Use this PVC instead of creating one |
| `resources.agent`, `.background`, `.fetch`, `.tls` | resource maps | today's agent and tls values; `background` and `fetch` 50m/128Mi requests, 1Gi limit | Per container |
| `nodeSelector`, `tolerations`, `affinity`, `podAnnotations`, `podLabels` | maps or lists | empty | Scheduling keys |
| `extraEnv` | list of EnvVar | `[]` | Added to all agent-image containers |
| `fetch.mirror` | string | `""` | Sets `MOORING_FETCH_MIRROR` |
| `modules.<name>.enabled` | bool | `false` | One entry per module |
| `modules.<name>.secret.name` | string | `""` | With `existingSecret`: Secret to mount |
| `modules.<name>.secret.key` | string | `token` | Key inside the Secret |
| `modules.<name>.secret.remoteKey` | string | `""` | With `externalSecrets`: remote key |
| `modules.claude-code.version` | string | tested version (Renovate) | Claude Code version to fetch |
| `modules.claude-code.signingKeyFingerprint` | string | Anthropic's fingerprint | Overridden only by the kind test |
| `modules.claude-code.settings` | map | `{}` | Merged into `/etc/claude-code/managed-settings.json` |
| `modules.claude-code.claudeMd` | string | `""` | Written to `~/.claude/CLAUDE.md` by `configure.sh` from `/etc/mooring/claude-code/CLAUDE.md` |
| `modules.mcp.servers` | map | `{}` | MCP servers, as today's `mcpServers` |
| `modules.repos.list` | list of `{repo, path?}` | `[]` | `repo` is `owner/name`; `path` defaults to `~/<name>` |
| `modules.skills.repo`, `.ref`, `.path` | strings | `""`, `main`, `~/.claude/skills` | |
| `modules.argocd.server` | string | `""` | Argo CD host |
| `modules.argocd.backend` | `{namespace, podLabels}` | empty | Cilium rule to the Argo CD server pods |
| `modules.openappa.policy` | string | `""` | OpenAPPA policy file |
| `modules.egm.*`, `modules.rex.*` | `enabled` only | | |

The Claude Code version is set only by `modules.claude-code.version`;
`modules/claude-code/module.yaml` has no `version` line.

#### C2. Module chart fragment

`chart/agent-mooring/modules/<name>.yaml` renders to a map with these keys;
all are optional except `kind`.

| Key | Shape | Use |
| --- | --- | --- |
| `kind` | `harness`, `plugin`, `integration`, `runtime` | Two enabled `harness` fragments cause a template `fail` |
| `fetch` | bool | Any `true` adds the `fetch` init container |
| `background` | bool | Any `true` adds the `background` sidecar |
| `env` | map name → string | Merged; the same name from two modules is a template `fail` |
| `egress` | list of `{host, ports}`; `host` is a name or `*.` pattern | Cilium `toFQDNs`; ports go to the plain NetworkPolicy |
| `files` | list of `{path, mode, content}`; `path` relative to `/etc/mooring/<name>/` | ConfigMap entries |
| `secrets` | list of `{name, key}` | Mounted at `/var/run/secrets/mooring/<name>/<key>` |
| `settings` | map | Deep-merged into Claude Code managed settings; later modules (name order) win on scalar conflicts |

`_helpers.tpl` loads each enabled fragment with
`.Files.Get (printf "modules/%s.yaml" $name)`, renders it with `tpl`, and
parses it with `fromYaml`. `.helmignore` must not exclude `modules/`.

Egress per module (from `32f6d35:chart/agent-mooring/templates/ciliumnetworkpolicy.yaml`):

| Module | Hosts (TCP 443 unless stated) |
| --- | --- |
| `claude-code` | `api.anthropic.com`, `claude.ai`, `claude.com`, `platform.claude.com`, `downloads.claude.ai`, `statsig.anthropic.com`, `mcp-proxy.anthropic.com`, `code.claude.com`, `raw.githubusercontent.com`, `*.frame.claudeusercontent.com`, `http-intake.logs.us5.datadoghq.com`, `browser-intake-us5-datadoghq.com` |
| `mcp` | `registry.npmjs.org` |
| `github`, `repos`, `skills` | `github.com` (443, 22), `api.github.com`, `*.githubusercontent.com`, `ghcr.io`, `pkg-containers.githubusercontent.com` |
| `rex` | `blob.superlogical.com` |
| `argocd` | `modules.argocd.server`, plus the backend pod rule and the `ingress` entity as today |
| `egm`, `openappa` | none at run time (downloaded at build time; `openappa` restores its bundle offline in phase 2) |

#### C3. Environment

Written by the chart as container env, then into `/tmp/mooring/env` by
phase 2 (no tokens).

| Variable | Set by | Format |
| --- | --- | --- |
| `MOORING_SESSION` | chart | `session` value |
| `MOORING_MODULES` | chart | enabled module names, space-separated, ordered so each module follows its `requires`, otherwise by name |
| `MOORING_<NAME>_VERSION` | chart, fetch modules with `chartVersion` | `<NAME>` is the module name upper-cased with `-` → `_` (`MOORING_CLAUDE_CODE_VERSION`) |
| `MOORING_CLAUDE_CODE_FINGERPRINT` | chart | from `signingKeyFingerprint` |
| `MOORING_SSHD_LISTEN` | chart | `host:port`; `127.0.0.1:2223` in `gateway` mode, `0.0.0.0:2222` otherwise; probes use the same port |
| `MOORING_SSH_DOMAIN` | chart | `<session>.<ingress.domain>`, empty outside `gateway` mode |
| `MOORING_FETCH_MIRROR` | chart, `fetch.mirror` | URL whose scheme and host replace those of every fetch URL; path kept |
| `MOORING_REPOS` | chart | one `owner/name` or `owner/name@path` per line |
| `MOORING_KUBERNETES_ACCESS` | chart | `none`, `read`, `write` |
| `MOORING_TOKEN_DIR` | image default `/var/run/secrets/mooring` | overridden only by tests |
| `MOORING_STATE_VERSION` | Dockerfile `ENV`, `1` | version 1 has no upgrade steps |
| `XDG_RUNTIME_DIR` | phase 2 | `/dev/shm/mooring` |

#### C4. Module manifests

`module.yaml` fields are those of the Technical Plan, plus `fetch.bin` (list
of file names in the fetched directory that `mooring-fetch` links into
`~/.local/bin/`) and the kind `runtime` (a session multiplexer).

| Module | `kind` | `requires` | `fetch` | `background.timeout` |
| --- | --- | --- | --- | --- |
| `claude-code` | harness | | `gpg-manifest`, `chartVersion: true`, `bin: [claude]`, `timeout: 600` | |
| `egm` | plugin (`for: claude-code`) | `claude-code` | | |
| `openappa` | plugin (`for: claude-code`) | `claude-code` | | |
| `mcp` | integration | `claude-code` | | |
| `skills` | integration | `github` | | 600 |
| `repos` | integration | `github` | | 600 |
| `github` | integration | | | 60 |
| `argocd` | integration | | | |
| `rex` | runtime | | `sha256`, `bin: [rex]`, `timeout: 300` | |

A fetched version directory is complete when it contains `.complete`,
written last.

#### C5. Tool pins

`tools/<name>.yaml`:

| Field | Meaning |
| --- | --- |
| `version` | Pinned version, `# renovate: datasource=… depName=…` on the line above |
| `url` | Template with `{version}` and `{arch}` |
| `arch` | Map from Docker architecture to the vendor's name, for example `{amd64: amd64, arm64: arm64}` or `{amd64: x86_64, arm64: aarch64}` |
| `verify` | `sha256-file` (URL template of a per-file checksum), `checksums-txt` (URL template and file-name pattern) or `gpg` (signature URL and fingerprint); fetched over HTTPS at build time, so the repository holds no hashes |
| `extract` | Path of the binary inside a tar or zip archive; absent for a bare binary |
| `install` | Target path; default `/usr/local/bin/<name>`; argocd uses `/usr/local/libexec/argocd` |

The renovate regex custom manager (both `modules/*/module.yaml` and
`tools/*.yaml`):

```
#\s*renovate:\s*datasource=(?<datasource>\S+)\s+depName=(?<depName>\S+)\s*\n\s*version:\s*"?(?<currentValue>[^"\s]+)"?(\s*\n\s*digest:\s*"?(?<currentDigest>[^"\s]+)"?)?
```

### PR 1: Plugin and session checks (no code shipped in the image)

Answers the design's two open questions the rest depends on: (a) whether
inline plugin directories work in a real Claude Code session, and
(b) whether OpenAPPA can be installed as a plugin directory.

#### 1. `scripts/spikes/inline-plugins.sh` (Create)

*   **Type / Scope**: Manual check script, not run in CI.
*   **Proposed Changes**: Builds a directory with two plugins (EGM and a
    minimal test plugin) behind `CLAUDE_CODE_PLUGIN_DIRS`, starts a real
    Claude Code session with `ANTHROPIC_API_KEY`, and checks that both
    plugins' skills and agents are listed and that a skill runs. Runs
    `appa plugin install claude-code` with a throwaway `HOME` and records
    which files it writes. If either answer is no, PR 4 does not start:
    the design's plugin section is reopened first.

#### 2. `docs/designs/agent-mooring-1.0.md` (Modify)

*   **Type / Scope**: Design record.
*   **Proposed Changes**: Open Questions (a) and (b) are replaced with
    PR 1's results and the Claude Code version they were measured on.

### PR 2: CI, release workflow and rulesets

#### 3. `.github/workflows/ci.yml` (Modify, rewrite)

*   **Type / Scope**: Pull-request CI, triggered on pull requests into
    `main` and `refactoring-for-v1`.
*   **Proposed Changes**: Jobs with the required names; each calls one
    `make` target (file 72), so local runs and CI match:
    *   `lint`: shellcheck, shfmt, hadolint, Mermaid parse of
        `docs/**/*.md` with `@mermaid-js/mermaid-cli`.
    *   `unit`: `bats tests/unit`.
    *   `modules`: `scripts/check-modules.sh` and `--docs` diff.
    *   `chart`: `helm lint --strict`, `helm unittest`, kubeconform over
        `ci/` and `examples/`, helm-docs diff of `docs/values.md`.
    *   `go`: `gofmt -l`, `go vet`, `go test -race ./...`.
    *   `image`: build the public image (amd64) and the `test` target,
        run `tests/image/run.sh`, Trivy on the `verify` output exported
        with `--output type=local`, `scripts/check-licenses.sh`.
    *   `e2e`: `tests/e2e/kind.sh`.
    Jobs whose inputs are added by a later PR pass with a skip message
    until those files exist. No path filters. Tool versions are workflow
    `env:` values with `# renovate:` comments: git-cliff, bats-core,
    shfmt, shellcheck, hadolint, helm, helm-unittest, helm-docs,
    kubeconform, kind, cosign, trivy.

#### 4. `cliff.toml` (Create)

*   **Type / Scope**: git-cliff configuration.
*   **Proposed Changes**: Conventional-commit parsing, no tag prefix.
    `!` or `BREAKING CHANGE` gives major; `feat` gives minor; every other
    type, including `fix`, `deps`, `chore`, `docs`, `ci`, `refactor`,
    `perf`, `test`, gives patch (`next-version.sh` decides whether a
    release happens at all). Release notes grouped by type.

#### 5. `.github/workflows/release.yml` (Modify, rewrite; live at cut-over)

*   **Type / Scope**: GitHub Actions workflow. On the integration branch it
    runs only by `workflow_dispatch` with `dry-run: true`; on `main` it
    replaces the 0.x workflow at cut-over.
*   **Proposed Changes**: Triggers: `push` to `main`, weekly `schedule`,
    `workflow_dispatch` with `dry-run`. The 0.x `version` and `force`
    inputs are removed on purpose; `dry-run` and a commit replace them.
    Concurrency group `release`, no cancellation. Environment: `IMAGE:
    ghcr.io/janwelker/agent-mooring`, `TLS_IMAGE:
    ghcr.io/janwelker/agent-mooring-tls-proxy`, `CHART_REGISTRY:
    oci://ghcr.io/janwelker/charts` (as today). Jobs:
    *   `plan` (`contents: read`): runs `scripts/release/next-version.sh`
        with `push` or `schedule`; outputs `version` and `ref`. Push:
        `ref` is the pushed commit. Schedule: `ref` is the latest semver
        tag; the job builds it to a scratch tag, runs
        `scripts/release/cve-improved.sh`, and outputs `skip` unless it
        reports `improved=yes`.
    *   `build` (`contents: read`, `packages: write`): matrix `amd64` on
        `ubuntu-24.04`, `arm64` on `ubuntu-24.04-arm`; checks out `ref`;
        builds both images with `--sbom=true --provenance=mode=max`;
        pushes by digest without tags; a join step creates one manifest
        list per image.
    *   `test` (`contents: read`, `packages: read`): `tests/image/run.sh`
        on amd64 and arm64, `tests/e2e/kind.sh` on amd64, against the
        digests.
    *   `scan` (`contents: read`, `packages: read`): for both images,
        Trivy gate (fixable CRITICAL fails) and Trivy JSON report (fixable
        HIGH and CRITICAL); `scripts/check-licenses.sh` on the agent
        image.
    *   `publish` (`contents: write`, `packages: write`, `id-token: write`,
        `attestations: write`; skipped when `dry-run`): cosign keyless
        signature of each manifest list; `cosign attest --type
        spdxjson` with the amd64 SBOM and `cosign attest --type vuln` with
        the Trivy JSON; `cosign verify` and `cosign verify-attestation`;
        tag each digest with the version; package the chart from a
        temporary copy whose `values.yaml` has `image.digest` and
        `tls.image.digest` filled in, `helm package --version <v>
        --app-version <v>`, push and sign it; then the git tag and GitHub
        release, with git-cliff notes and `scripts/release/package-diff.sh`
        output. Each step first checks whether its result exists and
        skips it.
    *   `notify` (`issues: write`): on any failure,
        `scripts/release/open-issue.sh`.

#### 6. `scripts/release/next-version.sh` (Create)

*   **Type / Scope**: Release helper.
*   **Proposed Changes**: `next-version.sh push|schedule`. Prints
    `version=<v>` or `version=skip` for `$GITHUB_OUTPUT`. `push`: `skip`
    unless a commit since the last semver tag changed a shipped path;
    otherwise `git-cliff --bumped-version`. `schedule`: next patch of the
    latest tag. With no semver tag present it prints `1.0.0`. Shipped
    paths: `Dockerfile`, `.dockerignore`, `go.mod`, `go.sum`, `cmd/**`,
    `rootfs/**`, `modules/**`, `tools/**`, `chart/agent-mooring/**`,
    `LICENSE`, `NOTICE`, excluding `**/*.md`, `**/test.sh` and
    `chart/agent-mooring/tests/**`.

#### 7. `scripts/release/cve-improved.sh` (Create)

*   **Type / Scope**: Release helper.
*   **Proposed Changes**: `cve-improved.sh <new-image> <last-version>`.
    Downloads the last release's `vuln` attestation with `cosign download
    attestation`, scans the new image with Trivy, compares the counts of
    fixable HIGH and CRITICAL findings, and prints `improved=yes` or
    `improved=no`. No previous release prints `improved=no`.

#### 8. `scripts/release/package-diff.sh` (Create)

*   **Type / Scope**: Release helper.
*   **Proposed Changes**: `package-diff.sh <new-image> <last-version>`.
    Downloads the last release's `spdxjson` attestation, compares it with
    the new image's SBOM, and prints added, removed and changed packages
    as a Markdown table. No previous release prints `Initial release.`

#### 9. `scripts/release/open-issue.sh` (Create)

*   **Type / Scope**: Release helper.
*   **Proposed Changes**: Opens, or comments on, the one open issue titled
    `Release failed` with the run URL, trigger and failed job.

#### 10. `scripts/release/delete-old-tags.sh` (Create)

*   **Type / Scope**: One-time maintenance script.
*   **Proposed Changes**: Lists the remote tags matching `chart-*` and
    `v*` (today 123, 42 and 78 of the forms `chart-N.N.N`, `vN.N.N`,
    `vN.N.N-N`). With `--apply`, deletes their GitHub releases, then the
    tags. GHCR images are untouched. Runs before the `release-tags`
    ruleset exists, because that ruleset blocks deletion.

#### 11. `.github/rulesets/main.json` and `.github/rulesets/release-tags.json` (Create)

*   **Type / Scope**: Repository rulesets as `gh api
    repos/{owner}/{repo}/rulesets` request bodies, following the
    "Required checks" section of `JanWelker/renovate-config` (checked
    against #20 and the live rulesets on 2026-12-06).
*   **Proposed Changes**:
    *   `main.json` is the existing ruleset `main: CI` (id 24467078),
        applied with `PUT .../rulesets/24467078`, not created, so the
        repository keeps one branch ruleset. It keeps the live settings:
        target `~DEFAULT_BRANCH`; rules `deletion`, `non_fast_forward`;
        `pull_request` with 0 required approvals (one writer, Renovate
        automerge), `allowed_merge_methods: [squash]`,
        `require_extra_approval_for_unattributed_changes: true`; bypass
        actor `RepositoryRole` 5 (admin) in `pull_request` mode. Changed:
        `required_status_checks` becomes `lint`, `unit`, `modules`,
        `chart`, `go`, `image`, `e2e`, each with `integration_id` 15368
        (GitHub Actions), `strict_required_status_checks_policy: false`.
    *   `release-tags.json` is created: target `tag`, include
        `refs/tags/[0-9]*`, rules `deletion`, `update`,
        `non_fast_forward`, no bypass actors (as `fest.wollbi.ch`'s
        `release tags`). If the API rejects the character class, use
        include `refs/tags/*` with exclude `refs/tags/chart-*`.

#### 12. `docs/release.md` (Create)

*   **Type / Scope**: Documentation.
*   **Proposed Changes**: The release flow with its Mermaid diagram, what
    triggers a release, how to read the notes, how to verify images and
    chart with cosign (certificate identity regex
    `^https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main$`,
    issuer `https://token.actions.githubusercontent.com`), how to re-run a
    failed release, how to apply the rulesets, and the cut-over steps.

#### 13. `Makefile` (Create)

*   **Type / Scope**: Developer and CI entry points.
*   **Proposed Changes**: Targets `lint`, `unit`, `modules`, `chart`,
    `go`, `image`, `e2e`, `docs`, `release-dry-run`. CI jobs call these
    targets.

#### 14. `.shellcheckrc`, `.editorconfig` (Create); `.hadolint.yaml`, `.gitignore` (Modify)

*   **Type / Scope**: Linter and repository configuration.
*   **Proposed Changes**: `.shellcheckrc`: `external-sources=true`,
    `source-path=SCRIPTDIR`. `.editorconfig`: shell files use 2-space
    indent and `switch_case_indent` (read by shfmt). `.hadolint.yaml`:
    drop the Debian-only DL3008 ignore. `.gitignore`: add `dist/` and
    `.cr-release-packages/`.

### PR 3: Tools list and shared runtime library

#### 15. `tools/kubectl.yaml`, `tools/helm.yaml`, `tools/argocd.yaml`, `tools/cilium.yaml`, `tools/bao.yaml` (Create)

*   **Type / Scope**: Tool pins, format C5.
*   **Proposed Changes**: Versions, URLs and verify sources taken from
    `32f6d35:Dockerfile` (tools stage). `yq` is not a pinned tool: it comes
    from Wolfi's `yq` package, used both by `tools/install.sh` and at run
    time.

#### 16. `tools/install.sh` (Create)

*   **Type / Scope**: Build-time installer.
*   **Proposed Changes**: For every `tools/*.yaml`: resolve `{arch}`,
    download, fetch the checksum or signature named in `verify`, verify,
    extract, install to `install`. Any mismatch fails the build.

#### 17. `tools/README.md`, `tools/EGM.md` (Create)

*   **Type / Scope**: Documentation and interface contract.
*   **Proposed Changes**: How to add a tool in one file; the tool table
    that `scripts/check-modules.sh --docs` keeps in sync; the C5 format.

#### 18. `rootfs/usr/local/lib/mooring/lib.sh` (Create)

*   **Type / Scope**: Shared shell library.
*   **Proposed Changes**: `log`, `warn`, `fail` (prefix `[<phase>]
    [<module>]`, stdout or stderr); `status_start <module> <phase>` and
    `status_end <module> <state> <exit> <message>` writing
    `/tmp/mooring/status/<module>.json` atomically (`state`, `phase`,
    `started`, `finished`, `exit`, `message`); `enabled_modules` from
    `MOORING_MODULES`; `module_field <module> <path>` reading
    `/opt/mooring/modules/<module>/module.yaml` with `yq`; `run_step
    <module> <phase> <seconds> <script>`, which wraps `timeout -k 5`,
    prefixes output and records status.

#### 19. `Dockerfile` (Modify, rewrite)

*   **Type / Scope**: Image build.
*   **Proposed Changes**: Stages:
    *   `base`: Wolfi digest; `WOLFI_REFRESH` argument and the
        `/etc/apk/world` unpin as today; packages: today's final-stage
        list (`bash ca-certificates-bundle curl gh git jq less nodejs-24
        npm openssh-client openssh-keygen openssh-server
        openssh-sftp-server procps python-3.14 ripgrep rsync shadow tini
        tmux`) plus `coreutils gnupg yq`; host-key removal, `/run/sshd`,
        group and user `agent` (1000:1000) as today.
    *   `tools`: `FROM base`, runs `tools/install.sh`.
    *   `modules`: `FROM base`; copies `tools` output, `lib.sh` and
        `modules/` to `/opt/mooring/modules/`; runs each
        `/opt/mooring/modules/*/install.sh` that exists, in name order.
    *   `verify` (CI only): runs `mooring-fetch` for every module with a
        `fetch` section into a scratch `HOME`, so pins are checked and the
        binaries can be scanned.
    *   `tls-proxy`: unchanged.
    *   final: `FROM base`; copies `tools` output (argocd to
        `/usr/local/libexec/argocd`), `/opt/mooring` from `modules`,
        `rootfs/`; appends `. /etc/profile.d/mooring-env.sh` to
        `/etc/bash.bashrc`; `chmod -R a-w /opt/mooring`. `MOORING_BAKE`
        (empty by default) copies the fetched files of the named modules
        from `verify` into `/opt/mooring/baked/<name>/`; the `verify`
        output is copied for those modules only. `ENV` as today minus
        `CLAUDE_CODE_EXECUTABLE` and `AGENT_EGM_VERSION`, plus
        `MOORING_STATE_VERSION=1`. `USER 1000:1000`, `WORKDIR
        /home/agent`, `EXPOSE 2222 2223`, labels with `VERSION` and
        `Apache-2.0`, entrypoint `tini -- /usr/local/bin/mooring-entrypoint`.
    *   `test` (CI only): final plus `MOORING_BAKE=claude-code,rex`;
        never pushed.

#### 20. `.dockerignore` (Create)

*   **Type / Scope**: Build context filter.
*   **Proposed Changes**: Excludes `.git`, `docs/`, `tests/`,
    `examples/`, `chart/`, `scripts/` and `**/*.md`. `modules/*/test.sh`
    stays in the context, because the image tests run it from
    `/opt/mooring/modules/`.

#### 21. `renovate.json` (Modify)

*   **Type / Scope**: Renovate configuration.
*   **Proposed Changes**: Add the C5 regex custom manager for
    `modules/*/module.yaml` and `tools/*.yaml`; add one for
    `chart/agent-mooring/values.yaml` `modules.claude-code.version` with
    datasource `npm`, depName `@anthropic-ai/claude-code`. Keep
    `customDatasources.rex`. Narrow the 0.x `ARG` manager's file patterns
    to `.github/workflows/*.yml` and keep it, so workflow tool pins
    (file 3) stay updated. Keep the shared preset and the
    `kubernetes-crds` catalog rule.

### PR 4: Start-up phases and modules

#### 22. `rootfs/usr/local/bin/mooring-entrypoint` (Create; replaces `entrypoint.sh`)

*   **Type / Scope**: Phase 2 entrypoint.
*   **Proposed Changes**: In order:
    1.  State version: read `~/.mooring/state-version`; missing → write
        `MOORING_STATE_VERSION`; older → run upgrade steps (none for 1);
        newer → log both versions, skip steps 6 and 7, go to step 8.
    2.  Create `/tmp/mooring/status/` and `XDG_RUNTIME_DIR`.
    3.  Host keys in `~/.ssh/host/`, generated once.
    4.  `authorized_keys` from `/etc/mooring/ssh/authorized_keys`.
    5.  Env file `/tmp/mooring/env` from the C3 variables.
    6.  sshd config `/tmp/mooring/sshd_config`: `ListenAddress` and `Port`
        from `MOORING_SSHD_LISTEN`, `HostKey` paths,
        `PasswordAuthentication no`, `KbdInteractiveAuthentication no`,
        `PubkeyAuthentication yes`, `StrictModes no`,
        `AllowTcpForwarding local`, `X11Forwarding no`,
        `PidFile /tmp/mooring/sshd.pid`, `AcceptEnv LANG LC_*`,
        `ForceCommand /usr/local/bin/mooring-shell`.
    7.  Each enabled module's `configure.sh` through `run_step` with 30 s.
    8.  Write `/tmp/mooring/ready`.
    9.  `mooring-session &` when a harness is enabled.
    10. `exec /usr/sbin/sshd -D -e -f /tmp/mooring/sshd_config`.
    `mooring-entrypoint check` runs steps 1-8 and then `sshd -t`.

#### 23. `rootfs/usr/local/bin/mooring-fetch` (Create; replaces `agent-rex-install`)

*   **Type / Scope**: Phase 1, init container command.
*   **Proposed Changes**: For each enabled module with a `fetch` section,
    in parallel: use `/opt/mooring/baked/<name>/` if present; otherwise
    resolve the version (`MOORING_<NAME>_VERSION` when `chartVersion`,
    else the pin), skip if
    `~/.local/share/mooring/fetch/<name>/<version>/.complete` exists,
    download into a temporary directory under the PVC, verify by
    `sha256` (from `/opt/mooring/modules/<name>/fetch.env`) or
    `gpg-manifest` (fingerprint from `MOORING_<NAME>_FINGERPRINT`, compared
    on the `VALIDSIG` primary key), write `.complete`, move into place,
    update `current`, link each `fetch.bin` entry into `~/.local/bin/`,
    delete other versions, write status. Honors `MOORING_FETCH_MIRROR`.
    Exits non-zero if any enabled module failed.

#### 24. `rootfs/usr/local/bin/mooring-background` (Create)

*   **Type / Scope**: Phase 3, sidecar command.
*   **Proposed Changes**: Waits up to 120 s for `/tmp/mooring/ready`; on
    timeout records each module with a `background.sh` as `failed` with
    `phase 2 did not finish` and goes to sleep. Otherwise sources the env
    file, runs every enabled module's `background.sh` through `run_step`
    in parallel with its `background.timeout` (default 180 s), waits, then
    `exec sleep infinity`. On SIGTERM stops running steps.

#### 25. `rootfs/usr/local/bin/mooring-session` (Create; replaces `agent-session` and `agent-multiplexer`)

*   **Type / Scope**: Harness launcher.
*   **Proposed Changes**:
    *   No argument: return if no harness is enabled or session `main`
        exists (in Rex or tmux). Wait up to 120 s for
        `/tmp/mooring/status/repos.json` to leave `running`. Working
        directory: the single cloned repository, else `$HOME`. If `rex`
        is enabled and `rex version` succeeds: `rex server start
        --restore=false`, then `rex session inspect main` or `rex new main
        --cwd <dir> -- <session.sh>`; if any of these fails, log a warning
        and use tmux. tmux: `tmux new-session -d -s main -c <dir>
        <session.sh>`. `<session.sh>` is the harness module's
        `/opt/mooring/modules/<name>/session.sh`.
    *   `--stop` (used by `preStop`): with `XDG_RUNTIME_DIR` from the env
        file, `rex server stop` if Rex is running, then `tmux
        kill-server`; errors ignored; finishes within 20 s.

#### 26. `rootfs/usr/local/bin/mooring-status` (Create)

*   **Type / Scope**: User command.
*   **Proposed Changes**: Table of module, phase, state, duration and
    message from `/tmp/mooring/status/*.json`, then the `kubectl logs -c
    <container>` command for details. `--failed` prints only failures
    (used at login). Exit 1 if any failed.

#### 27. `rootfs/usr/local/bin/mooring-session-start` (Create; replaces `agent-session-start`)

*   **Type / Scope**: Claude Code `SessionStart` hook.
*   **Proposed Changes**: Prints what the agent can reach, from
    `MOORING_MODULES`, the status files, the repository list and
    `MOORING_KUBERNETES_ACCESS` (same lines as
    `32f6d35:rootfs/usr/local/bin/agent-session-start`, without live
    calls), then runs each enabled module's `session-start.sh` with 10 s.
    Always exits 0.

#### 28. `rootfs/usr/local/bin/mooring-shell` (Create; replaces `agent-shell`)

*   **Type / Scope**: sshd `ForceCommand`.
*   **Proposed Changes**: Sources the env file, prints `mooring-status
    --failed`, runs `mooring-session` (restarts a dead session, as 0.x
    does), then: no command and session `main` in tmux → `exec tmux new
    -A -s main`; session in Rex → print `rex attach
    ssh://agent@$MOORING_SSH_DOMAIN main` and `exec bash -l`; no session
    → `exec bash -l`; with a command → `exec bash -c
    "$SSH_ORIGINAL_COMMAND"`.

#### 29. `rootfs/usr/local/bin/mooring-token` (Create; replaces `agent-token`)

*   **Type / Scope**: Token reader.
*   **Proposed Changes**: `mooring-token <module>` prints
    `$MOORING_TOKEN_DIR/<module>/token` with whitespace removed. Missing,
    empty, or whitespace-only: nothing on stdout, `no token for <module>`
    on stderr, exit 1.

#### 30. `rootfs/usr/local/bin/gh` and `rootfs/usr/local/bin/argocd` (Modify)

*   **Type / Scope**: Token wrappers.
*   **Proposed Changes**: Call `mooring-token github` and `mooring-token
    argocd`; on failure unset `GH_TOKEN` or `ARGOCD_AUTH_TOKEN` instead of
    keeping an inherited value. Then `exec` `/usr/bin/gh` or
    `/usr/local/libexec/argocd`.

#### 31. `rootfs/etc/profile.d/mooring-env.sh` (Create; replaces `agent-env.sh`)

*   **Type / Scope**: Shell hook, sourced by login shells and, through
    `/etc/bash.bashrc`, by tmux and Rex panes.
*   **Proposed Changes**: Sources `/tmp/mooring/env` once per shell tree
    (guard variable); exports no tokens.

#### 32. `rootfs/etc/tmux.conf` (Keep)

*   **Type / Scope**: tmux configuration; unchanged.

#### 33. Deleted 0.x files (Delete)

*   **Type / Scope**: Replaced scripts and removed feature.
*   **Proposed Changes**: Delete `rootfs/usr/local/bin/entrypoint.sh`,
    `rootfs/usr/local/bin/agent-claude`,
    `rootfs/usr/local/bin/agent-multiplexer`,
    `rootfs/usr/local/bin/agent-rex-install`,
    `rootfs/usr/local/bin/agent-session`,
    `rootfs/usr/local/bin/agent-session-start`,
    `rootfs/usr/local/bin/agent-shell`,
    `rootfs/usr/local/bin/agent-token`,
    `rootfs/etc/profile.d/agent-env.sh`, `acp/package.json`,
    `acp/package-lock.json` (ACP is out of scope for 1.0). Delete the
    untracked contracts `rootfs/EGM.md`, `rootfs/etc/EGM.md`,
    `rootfs/etc/profile.d/EGM.md`, `rootfs/usr/EGM.md`,
    `rootfs/usr/local/EGM.md`, `rootfs/usr/local/bin/EGM.md`; their
    content moves to the module READMEs and `docs/architecture.md`.

#### 34. `modules/claude-code/` (Create): `module.yaml`, `install.sh`, `configure.sh`, `session.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Harness module (C4).
*   **Proposed Changes**:
    *   `module.yaml`: `fetch` with the manifest URL
        `https://downloads.claude.ai/claude-code-releases/{version}/manifest.json`,
        its `.sig`, and the binary URL template from
        `32f6d35:Dockerfile`.
    *   `install.sh`: stores Anthropic's public key from
        `32f6d35:Dockerfile` (`CLAUDE_CODE_KEY`) in
        `/opt/mooring/modules/claude-code/key.asc`.
    *   `configure.sh`: if `fetch/claude-code/current` is missing, log
        `binary not fetched` and skip the binary-dependent steps (no
        failure). Trust `$HOME` and every `MOORING_REPOS` target directory
        in `~/.claude.json`, whether it exists yet or not. Write
        `~/.claude/CLAUDE.md` from `claudeMd`. Create
        `/run/mooring/plugins/` links for enabled plugin modules and
        export `CLAUDE_CODE_PLUGIN_DIRS` into the env file.
    *   `session.sh`: the loop of `32f6d35:rootfs/usr/local/bin/agent-claude`
        (Remote Control name `mooring-<session>`, renamed on purpose from
        `claude-<session>`; hold file `~/.mooring-hold`; backoff;
        `clappa` launcher when `openappa` is enabled).
    *   `statusline.sh`: Claude Code's status line (model, context,
        session and week limits, cost), the managed-settings default
        `statusLine` set by the chart's fragment; it needs only `jq`.
    *   `test.sh`: in the `test` image, checks the link, the plugin
        directory list, trust entries, the status line output and `claude
        doctor` on the managed settings.

#### 35. `modules/egm/` (Create): `module.yaml`, `install.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Plugin module.
*   **Proposed Changes**: `module.yaml` pins `version` (git tag) and
    `digest` (its commit) with `# renovate: datasource=github-tags
    depName=<EGM repository>`. `install.sh` downloads the tag's source
    archive, checks that the archive's commit matches `digest`, and unpacks
    the plugin to `/opt/mooring/plugins/egm/`. `test.sh` (in the `test`
    image): `claude --plugin-dir /opt/mooring/plugins/egm plugin list
    --json` lists `egm@inline`.

#### 36. `modules/openappa/` (Create): `module.yaml`, `install.sh`, `configure.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Plugin module.
*   **Proposed Changes**: `module.yaml` pins `appa` (`version`, URL with
    `{arch}` map `{amd64: x86_64, arm64: aarch64}`, `verify: sha256-file`).
    `install.sh` installs `appa` to `/usr/local/bin/appa`, runs `appa
    plugin install claude-code --revision v<version> --no-agent-yell` in a
    scratch `HOME`, and exports the result with `appa bundle` to
    `/opt/mooring/plugins/openappa/bundle.tar.gz` with its hash in
    `bundle.sha256` (PR 1 measured that OpenAPPA has no plugin directory
    and that this bundle installs without network). `configure.sh` runs
    `appa plugin install claude-code --from <bundle> --sha256 <hash>` when
    the installed release differs from the image's, then applies the chart
    policy (staged, `appa
    describe` check, `.bak`, as `32f6d35:rootfs/usr/local/bin/entrypoint.sh`)
    and adds `/appa-guide/` to the skills clone's `.git/info/exclude` when
    `skills` is enabled. `test.sh`: `appa describe` on a sample policy;
    after `configure.sh`, `clappa` exists and the hooks are registered.

#### 37. `modules/mcp/` (Create): `module.yaml`, `configure.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Integration module.
*   **Proposed Changes**: `configure.sh`: the MCP merge of
    `32f6d35:rootfs/usr/local/bin/entrypoint.sh` from
    `/etc/mooring/mcp/servers.json` (moved from
    `/etc/agent-mooring/mcp.json`) into `~/.claude.json`, with the record
    in `~/.claude/mooring-mcp-servers.json` (renamed from
    `agent-mcp-servers.json`); `~/.claude.json` is left unchanged on a
    `jq` failure.

#### 38. `modules/skills/` (Create): `module.yaml`, `background.sh`, `session-start.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Integration module.
*   **Proposed Changes**: `background.sh`: the skills clone, fast-forward
    and ref switch with set-aside copy of `32f6d35:rootfs/usr/local/bin/entrypoint.sh`.
    `session-start.sh`: `git pull --ff-only` within 10 s.

#### 39. `modules/repos/` (Create): `module.yaml`, `background.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Integration module.
*   **Proposed Changes**: `background.sh`: for each `MOORING_REPOS`
    entry, `gh repo clone <repo> <path>` if `<path>` does not exist; never
    pulls or resets.

#### 40. `modules/github/` (Create): `module.yaml`, `configure.sh`, `background.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Integration module.
*   **Proposed Changes**: `configure.sh`: git credential helper through
    the `gh` wrapper for `github.com` and `gist.github.com`, rewritten on
    every start, removed when `mooring-token github` fails.
    `background.sh`: sets `user.name` and `user.email` from `gh api user`
    when unset.

#### 41. `modules/argocd/` (Create): `module.yaml`, `configure.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Integration module.
*   **Proposed Changes**: `configure.sh` writes
    `ARGOCD_SERVER=<server>:443`, `ARGOCD_OPTS=--grpc-web` and
    `GRPC_ENFORCE_ALPN_ENABLED=false` into the env file.

#### 42. `modules/rex/` (Create): `module.yaml`, `install.sh`, `configure.sh`, `test.sh`, `README.md`

*   **Type / Scope**: Runtime module (C4).
*   **Proposed Changes**: `module.yaml`: `# renovate: datasource=custom.rex`
    pin. `install.sh`: the logic of `32f6d35:Dockerfile` (rex stage):
    query the release API, check that the stable version equals the pin,
    write `/opt/mooring/modules/rex/fetch.env` with `URL_AMD64`,
    `URL_ARM64`, `SHA256_AMD64`, `SHA256_ARM64`. `configure.sh`: when
    `claude-code` is also enabled and `rex version` succeeds, runs `rex
    --autostart=false skill setup --agent claude`, which writes the skill
    `~/.claude/skills/rex/` and a `SessionStart` hook into
    `~/.claude/settings.json` (offline and safe to repeat; measured with
    Rex 1.0.1). It passes `--session-naming` on the first setup in a
    `HOME` (when `rex skill status --json` reports the Claude skill as
    `missing`) and omits it afterwards, so the installed choice is kept.
    It adds `/rex/` to the skills clone's `.git/info/exclude`
    when `skills` is enabled. With `claude-code` disabled, or the binary
    not fetched, it logs that and does nothing. `test.sh` (in the `test`
    image): `rex version`, then `mooring-session` creates and `--stop`
    removes session `main`; with `claude-code` enabled, `rex skill status`
    reports the skill and the hook as `current`.

#### 43. `modules/EGM.md`, `modules/README.md` (Create)

*   **Type / Scope**: Interface contract and guide.
*   **Proposed Changes**: The module layout, C2 and C4, and how to write a
    module.

#### 44. `scripts/check-modules.sh` (Create)

*   **Type / Scope**: CI check.
*   **Proposed Changes**: For every `modules/<name>/`: `module.yaml` valid
    per C4; declared scripts executable; `test.sh` and `README.md`
    present; `chart/agent-mooring/modules/<name>.yaml` present;
    `modules.<name>` in `values.yaml` and `values.schema.json`; no `curl`,
    `wget`, `git clone`, `gh repo clone`, `npm` or `apk` in any
    `configure.sh`. `--docs` rewrites the tables in `docs/modules.md` and
    `tools/README.md`. Until PR 5 the chart checks are skipped when
    `chart/agent-mooring/modules/` does not exist.

#### 45. `scripts/check-licenses.sh` and `scripts/licenses-allowed.txt` (Create)

*   **Type / Scope**: CI check and data.
*   **Proposed Changes**: `check-licenses.sh <image>` reads the SPDX SBOM
    with `docker buildx imagetools inspect --format '{{json .SBOM}}'` and
    fails on a license outside `licenses-allowed.txt`; it runs `docker
    run --rm --entrypoint ls <image> /opt/mooring/baked` and fails if the
    directory exists (public builds never set `MOORING_BAKE`). Allowed:
    MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause, ISC, MPL-2.0,
    GPL-2.0-only, GPL-2.0-or-later, GPL-3.0-or-later, LGPL-2.1-or-later,
    Zlib, curl, OpenSSL, PSF-2.0, Unlicense.

#### 46. `scripts/EGM.md` (Create)

*   **Type / Scope**: Interface contract for `scripts/`.

### PR 5: Chart

#### 47. `chart/agent-mooring/Chart.yaml` (Modify)

*   **Type / Scope**: Chart metadata.
*   **Proposed Changes**: `version` and `appVersion` `0.0.0` in git (set
    by the release); description names Claude Code as the first harness,
    not the only one; `kubeVersion: ">=1.29.0-0"`; keyword `coding-agent`.

#### 48. `chart/agent-mooring/values.yaml` and `values.schema.json` (Modify, rewrite)

*   **Type / Scope**: Chart values and schema, exactly C1.
*   **Proposed Changes**: Comments in helm-docs format. Schema: the C1
    types and enums; `gateway` mode requires `ingress.domain`,
    `ingress.gateway.name` and the `tls.source` settings; `secrets.source:
    externalSecrets` requires the store. 0.x to 1.0 key mapping, for
    `docs/operations.md`: `repos` → `modules.repos.list`; `skills.*` →
    `modules.skills.*`; `kubernetes.access` → `rbac.access`; `argocd.*` →
    `modules.argocd.*`; `multiplexer: rex` → `modules.rex.enabled`;
    `appa.*` → `modules.openappa.*`; `egm.*` → `modules.egm.*`;
    `settings`, `claudeMd` → `modules.claude-code.*`; `mcpServers` →
    `modules.mcp.servers`; `secretStore` →
    `secrets.externalSecrets.store`; `extraEgressFQDNs` → `extraEgress`;
    `ssh.gateway`, `ssh.domain` → `ingress.gateway.*`, `ingress.domain`;
    `tls.issuerRef` → `tls.certManager.issuerRef`; `repo`, `acp` removed.

#### 49. `chart/agent-mooring/modules/claude-code.yaml`, `egm.yaml`, `openappa.yaml`, `mcp.yaml`, `skills.yaml`, `repos.yaml`, `github.yaml`, `argocd.yaml`, `rex.yaml` (Create)

*   **Type / Scope**: Module fragments, format C2, egress per C2's table.

#### 50. `chart/agent-mooring/templates/_helpers.tpl` (Modify, rewrite)

*   **Type / Scope**: Template helpers.
*   **Proposed Changes**: `mooring.modules` loads and merges the enabled
    fragments per C2, including the conflict and two-harness `fail`s;
    `mooring.env` (C3), `mooring.egress`, `mooring.files`,
    `mooring.secretMounts`, `mooring.settings`, `mooring.image`
    (digest over tag); names `mooring-<session>`; the managed-settings
    defaults move into the `claude-code` fragment.

#### 51. `chart/agent-mooring/templates/statefulset.yaml` (Modify, rewrite)

*   **Type / Scope**: Workload.
*   **Proposed Changes**:
    *   Containers: init container `fetch` (when any fragment has
        `fetch: true`); native sidecars `tls` (gateway mode; with its
        `startupProbe`, as today) and `background` (when any fragment has
        `background: true`); main container `agent`. All agent-image
        containers mount the PVC at `/home/agent`, one `emptyDir` at
        `/tmp` (`sizeLimit: 4Gi`), the ConfigMap at `/etc/mooring`, the
        managed settings at `/etc/claude-code`, and the module Secrets.
    *   Kept from 0.x: `terminationGracePeriodSeconds: 60`, pod
        `fsGroup: 1000` with `fsGroupChangePolicy: OnRootMismatch`,
        `seccompProfile: RuntimeDefault`, `enableServiceLinks: false`, the
        `checksum/config` annotation, each container's securityContext
        (uid 1000, read-only root, all capabilities dropped, no privilege
        escalation), `serviceAccountName`.
    *   `preStop`: `mooring-session --stop`.
    *   Probes: TCP to the `MOORING_SSHD_LISTEN` port (2223 in gateway
        mode, 2222 otherwise).

#### 52. `chart/agent-mooring/templates/networkpolicy.yaml` (Create)

*   **Type / Scope**: Plain NetworkPolicy, `networkPolicy.type:
    kubernetes`.
*   **Proposed Changes**: Ingress: TCP 2222 from anywhere. Egress: DNS
    (UDP and TCP 53) and, to any address, the union of ports in the merged
    egress (at least TCP 443 and 22), plus TCP 443 and 6443 when
    `rbac.access` is not `none`; a plain NetworkPolicy cannot match host
    names.

#### 53. `chart/agent-mooring/templates/ciliumnetworkpolicy.yaml` (Modify)

*   **Type / Scope**: Cilium policy, `networkPolicy.type: cilium`.
*   **Proposed Changes**: Egress: DNS with `matchPattern: "*"` as today;
    `toFQDNs` from the merged egress plus `extraEgress`; the
    kube-apiserver rule (443 and 6443) when `rbac.access` is not `none`;
    the Argo CD `ingress` entity and backend-pod rule when `argocd` is
    enabled. Ingress on TCP 2222: from the `ingress` entity in `gateway`
    mode, from `world` in `loadBalancer` mode, from `cluster` in `none`
    mode (port-forward).

#### 54. `chart/agent-mooring/templates/service.yaml`, `tlsroute.yaml`, `certificate.yaml` (Modify)

*   **Type / Scope**: Service and gateway resources.
*   **Proposed Changes**: Service `ClusterIP` for `none` and `gateway`,
    `LoadBalancer` with `ingress.loadBalancer.annotations` for
    `loadBalancer`; target port 2222 in all modes (tls-proxy in gateway
    mode, sshd otherwise). TLSRoute only in `gateway` mode; Certificate
    only in `gateway` mode with `tls.source: certManager`.

#### 55. `chart/agent-mooring/templates/externalsecrets.yaml` (Modify)

*   **Type / Scope**: Secrets.
*   **Proposed Changes**: Only with `secrets.source: externalSecrets`: one
    ExternalSecret per enabled module with a `secrets` entry, target
    `mooring-<session>-<module>`, remote key
    `modules.<name>.secret.remoteKey`. With `existingSecret` the
    statefulset mounts `modules.<name>.secret.name`.

#### 56. `chart/agent-mooring/templates/serviceaccount.yaml` (Modify), `role.yaml`, `rolebinding.yaml` (Create)

*   **Type / Scope**: RBAC; supersedes the brief's decision 12 (reader and
    writer ServiceAccounts created outside the chart).
*   **Proposed Changes**: With `rbac.create`, a ServiceAccount
    `mooring-<session>`, `automountServiceAccountToken: false` for `none`.
    For `read` and `write`, a Role in the release namespace and its
    RoleBinding. `read`: `get`, `list`, `watch` on `""` pods, pods/log,
    services, endpoints, configmaps, events, persistentvolumeclaims,
    serviceaccounts; `apps` deployments, statefulsets, daemonsets,
    replicasets; `batch` jobs, cronjobs; `networking.k8s.io` ingresses,
    networkpolicies; `gateway.networking.k8s.io` httproutes, tlsroutes.
    Secrets are never included. `write`: the same resources with
    `create`, `update`, `patch`, `delete` added, plus `create` on
    pods/exec and pods/portforward. No ClusterRole in 1.0.

#### 57. `chart/agent-mooring/templates/configmap.yaml`, `persistentvolumeclaim.yaml`, `NOTES.txt` (Modify)

*   **Type / Scope**: Remaining templates.
*   **Proposed Changes**: ConfigMap: `ssh/authorized_keys`, the managed
    settings, and the merged module `files`. PVC: skipped with
    `existingClaim`; keeps `helm.sh/resource-policy: keep` and
    `argocd.argoproj.io/sync-options: Prune=false`. NOTES: the connection
    command for the chosen `ingress.mode`; ACP text removed.

#### 58. `chart/agent-mooring/.helmignore` (Modify)

*   **Type / Scope**: Package filter.
*   **Proposed Changes**: Exclude `tests/` and `README.md.gotmpl`; keep
    `modules/`.

#### 59. `chart/agent-mooring/README.md.gotmpl` (Create)

*   **Type / Scope**: helm-docs template.
*   **Proposed Changes**: Renders the values table; `make docs` writes it
    to `docs/values.md`.

#### 60. `chart/agent-mooring/ci/` (Modify)

*   **Type / Scope**: CI values.
*   **Proposed Changes**: Delete `full-values.yaml`, `minimal-values.yaml`,
    `repos-values.yaml`, `skills-values.yaml`, `tls-values.yaml`. Create
    `default-values.yaml` (`session` and `ssh.authorizedKeys` only),
    `gateway-values.yaml` (gateway, cert-manager, Cilium) and
    `all-modules-values.yaml`.

#### 61. `chart/agent-mooring/tests/` (Create)

*   **Type / Scope**: helm-unittest suites.
*   **Proposed Changes**: Files and their cases:
    *   `ingress_test.yaml`: each mode renders the right Service type,
        `tls` sidecar, TLSRoute and Certificate.
    *   `networkpolicy_test.yaml`: each `networkPolicy.type`; egress from
        two modules merged; apiserver rule with `rbac.access: read`.
    *   `rbac_test.yaml`: `none` has no Role and no token automount;
        `read` and `write` rules; no `secrets` resource in any rule.
    *   `secrets_test.yaml`: both sources.
    *   `statefulset_test.yaml`: default values have no `fetch` and no
        `background`; `claude-code` adds `fetch`; `repos` adds
        `background`; probe ports per mode; kept 0.x fields.
    *   `modules_test.yaml`: one case per module for env, egress, files.
    *   `schema_test.yaml`: rejects a bad enum, `gateway` without domain,
        `session: Bad_Name`; with `tests/fixtures/second-harness.yaml`
        loaded as an extra fragment, two harnesses `fail`.
    *   `tests/fixtures/second-harness.yaml`: a dummy harness fragment.

#### 62. `examples/homelab-values.yaml` (Create)

*   **Type / Scope**: Example values.
*   **Proposed Changes**: Cilium, gateway mode with `apps-gateway`,
    cert-manager `letsencrypt-prod`, ExternalSecrets with the `openbao`
    store, `rook-ceph-block`, and the modules the maintainer's sessions
    use: `claude-code`, `egm`, `openappa`, `mcp`, `skills`, `repos`,
    `github`, `argocd`, `rex`.

### PR 6: Tests

#### 63. `tests/unit/` (Create)

*   **Type / Scope**: bats suites, one file per subject, each listing its
    cases with the expected outcome.
*   **Proposed Changes**: Suites: `fetch.bats`, `entrypoint.bats`,
    `background.bats`, `session.bats`, `shell.bats`,
    `session-start.bats`, `status.bats`, `token.bats`, `lib.bats`,
    `tools-install.bats`, `check-modules.bats`, `check-licenses.bats`,
    `release-next-version.bats`, `release-package-diff.bats`,
    `release-cve-improved.bats`, `release-open-issue.bats`,
    `delete-old-tags.bats`, and `module-<name>.bats` for each of the nine
    modules. Required cases include: cache hit, sha256 mismatch, bad
    signature, wrong fingerprint, mirror, baked copy, prune (fetch); state
    version newer, older, missing, configure failure recorded and the loop
    continuing, `check` (entrypoint); missing ready marker (background);
    Rex failure falls back to tmux, `--stop` (session); whitespace-only
    token, removed token unsets the variable (token); first release
    without a tag prints `1.0.0` (next-version). Stubs in
    `tests/unit/stubs/`: `curl`, `gpg`, `gh`, `git`, `claude`, `tmux`,
    `rex`, `sshd`, `cosign`, `trivy`; each appends its arguments to
    `$STUB_LOG` and returns `$STUB_<NAME>_OUT` and `$STUB_<NAME>_EXIT`.
    `tests/unit/helpers.bash` sets `MOORING_TOKEN_DIR`, `HOME` and `PATH`
    to temporary directories.

#### 64. `tests/image/run.sh` (Create)

*   **Type / Scope**: Image tests.
*   **Proposed Changes**: `run.sh <public-image> <test-image>`. Public
    image: empty pod (no harness, sshd answers, `mooring-status` clean);
    phase 2 with `--network none` and every module enabled; every tool's
    `--version`; `/opt/mooring` read-only; no `claude`, Rex or Agent SDK
    files. Test image: each module's `test.sh` with only that module and
    its `requires` enabled.

#### 65. `tests/e2e/kind.sh`, `tests/e2e/kind-config.yaml`, `tests/e2e/make-fake-downloads.sh`, `tests/e2e/fake-downloads.yaml` (Create)

*   **Type / Scope**: End-to-end test.
*   **Proposed Changes**: `kind.sh <agent-image> <tls-image>` creates a
    kind cluster (node image pinned to Kubernetes 1.29), loads both
    images, and sets `image.repository` and `image.digest` (or `tag`).
    Install 1: default values; waits for Ready; connects with `kubectl
    port-forward` and a generated key; runs `mooring-status`. Install 2:
    `claude-code` enabled, `fetch.mirror` pointing at the fake server,
    `modules.claude-code.signingKeyFingerprint` set to the test key;
    checks a successful fetch, then replaces the binary and checks the pod
    stays in `Init`. Install 3: `gateway` mode with `tls.source:
    existingSecret` and a self-signed certificate; connects with `openssl
    s_client` through port-forward to the `tls` sidecar on 2222; rotates
    the GitHub token Secret and checks `gh auth status` follows.
    `make-fake-downloads.sh` generates a throwaway GPG key, a stub
    binary, a manifest and its signature at test time, in the URL layout
    of `downloads.claude.ai`, into a ConfigMap; `fake-downloads.yaml`
    serves it with the Wolfi `nginx` image. No private key is committed.

### PR 7: Documentation

#### 66. `README.md` (Modify, rewrite)

*   **Type / Scope**: Quick start.
*   **Proposed Changes**: What it is, the empty-pod install from CUJ 1,
    enabling Claude Code, links to `docs/`; keeps the Trademarks and
    License sections; removes ACP and `AGENT_*` references.

#### 67. `docs/index.md`, `docs/architecture.md`, `docs/modules.md`, `docs/operations.md`, `docs/security.md`, `docs/glossary.md`, `docs/values.md` (Create)

*   **Type / Scope**: Documentation.
*   **Proposed Changes**: Architecture with the pod, start-up and image
    diagrams; modules page with the generated table and a guide to
    writing a module; operations (status, logs, upgrades, the 0.x to 1.0
    key mapping, PVC snapshots, offline mirror, baking); security and
    threat model with a trust-boundary diagram; glossary (session,
    module, harness, plugin, runtime, tool, phase, empty pod); values
    reference generated by helm-docs.

#### 68. `CONTRIBUTING.md`, `SECURITY.md` (Create)

*   **Type / Scope**: Project documentation.
*   **Proposed Changes**: Building and testing with `make`, commit
    conventions (they drive versions), adding a module or tool; reporting
    a vulnerability.

#### 69. `EGM.md` (Modify); `cmd/EGM.md`, `cmd/tls-proxy/EGM.md` (Keep unchanged)

*   **Type / Scope**: Interface contracts.
*   **Proposed Changes**: Root contract rewritten for the new layout
    (modules, tools, scripts, phases, chart switches), linking
    `modules/EGM.md`, `tools/EGM.md` and `scripts/EGM.md`.

### Cut-over

Done by the maintainer once PRs 1-7 are merged into `refactoring-for-v1`:

1.  Dry-run release from the branch (`workflow_dispatch`, `dry-run:
    true`) passes.
2.  `scripts/release/delete-old-tags.sh --apply`.
3.  Apply `.github/rulesets/main.json` (`PUT` on ruleset 24467078) and
    create `release-tags.json` with `gh api`. From here until step 4,
    pull requests on `main` wait for the new checks, so step 4 follows
    at once.
4.  Merge `refactoring-for-v1` into `main` as one squash commit titled
    `feat!: agent-mooring 1.0`. Its push runs the new `release.yml`; with
    no semver tag left, `next-version.sh` prints `1.0.0`.

### Verification Plan

*   **Compilation/Build**: `docker buildx build` for the default, `verify`
    and `test` targets on amd64 and arm64; `go build ./...`; `helm
    package chart/agent-mooring`.
*   **Unit Tests**: `make unit` (bats); `go test -race ./...`; `helm
    unittest chart/agent-mooring`.
*   **Static Analysis & Linting**: `make lint` (shellcheck, shfmt,
    hadolint, Mermaid); `helm lint --strict` over `ci/` and `examples/`;
    kubeconform; `scripts/check-modules.sh`; `scripts/check-licenses.sh`;
    helm-docs diff.
*   **Test Coverage Requirement**: every suite in file 63 exists and
    covers its listed cases; every chart switch value and every module has
    a case in file 61.
*   **E2E/Integration**: `tests/image/run.sh`; `tests/e2e/kind.sh` (three
    installs); PR 1's real-session check repeated before the cut-over; the
    dry-run release of the cut-over.

--------------------------------------------------------------------------------

<!-- Provenance: Indicates initial structural drafting via EGM. -->

*Drafted with EGM*
