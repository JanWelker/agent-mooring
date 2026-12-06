# agent-mooring 1.0: modular, production-ready open-source release

*   **Author:** Jan Welker
*   **Status:** Draft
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

*   **Plugin directory list format**: `CLAUDE_CODE_PLUGIN_DIRS` loads a
    directory of plugins, and the spike loaded one plugin through it. The
    separator for several directories is undocumented. The plan avoids the
    question by pointing it at one parent directory, `/run/mooring/plugins`,
    which holds a link per enabled plugin; this must be confirmed with two
    plugins.
*   **Inline plugins in a real session**: the spike verified loading with
    `claude plugin list` only. EGM's skills and agents must be checked in a
    real session under the `egm@inline` identity, including how workspace
    trust treats inline plugins. This needs an API call, so it runs once by
    hand and then as an optional CI job with a secret.
*   **OpenAPPA as an inline plugin**: today `appa plugin install claude-code`
    writes hooks, an MCP server, a skill and the `clappa` launcher into the
    PVC. Whether OpenAPPA can produce a plugin directory at image build time,
    or whether its module must keep a phase-2 install step, is unknown.
*   **Anthropic's terms**: a one-time check that a download triggered by the
    user's pod from Anthropic's URL is permitted.
*   **More than one harness**: 1.0 allows at most one enabled harness module
    (the schema enforces it). How several harnesses share the pod in 1.1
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
| `tls` | main container, only when `ingress.mode: gateway` | tls-proxy image | Terminates TLS and forwards to sshd |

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

In `loadBalancer` and `none` modes there is no `tls` container: sshd listens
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
    B->>B: each enabled module's background.sh<br/>under timeout, in parallel; write status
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
  install.sh         # build time: install into /opt/mooring/modules/<name>/ (and /opt/mooring/plugins/<name>/ for plugins)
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
| `kind` | `harness`, `plugin` or `integration` |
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
into `/usr/local/bin`. In 1.0: kubectl, helm, argocd, cilium, bao, gh, plus
`yq` for the runtime scripts. `appa` moves into the `openappa` module.
Wolfi packages (git, tmux, openssh, jq, ripgrep, rsync, python, nodejs,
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
    not creation). The 241 old tags and their GitHub releases are deleted
    once, before `1.0.0`; old GHCR images stay until the maintainer's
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
brainstorm come from `concepts_brief.md`; the rest were weighed while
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
