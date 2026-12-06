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

*   **One directory per module.** Adding or changing a harness, plugin or
    other feature the chart can turn on touches only `modules/<name>/`. CI
    rejects a module directory that lacks its manifest, test or README.
*   **One line per CLI.** Adding a plain command-line tool is one entry in the
    `tools/` list, with its version, Renovate hint and checksum method.
*   **Empty pod by default.** With no module enabled, the pod provides SSH and
    the CLIs, and starts no harness. A CI image test checks this.
*   **SSH never waits on the network.** sshd starts after offline
    configuration only. In CI, phase 2 runs with networking turned off
    (`--network none`) and sshd still starts. A failed or slow module never
    makes the pod unready or unreachable.
*   **Visible failures.** Every module step leaves a status that the
    `agent-status` command and the login message show. A failed download
    shows in `kubectl describe` and `kubectl logs`.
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

*   **Plugin loading**: can Claude Code load plugins from a read-only
    directory baked into the image? A spike is running; its result decides
    whether phase 1 must copy plugins to the PVC.
*   **Fetch helper**: one helper for both a sha256 pin (Rex) and a signed
    manifest (Claude Code); mirror URL override for offline clusters; the
    bake-in build argument; how CI scans fetched binaries.
*   **Claude Code version**: a chart value checked against the signed
    manifest at start-up, or an image pin bumped by Renovate (the brief
    leans to the pin, so the chart default is always a tested version).
*   **Anthropic's terms**: a one-time check that a download triggered by the
    user's pod from Anthropic's URL is permitted.
*   **Version tooling**: `git-cliff` or `svu`; which paths count as "shipped";
    floating tags (`1`, `1.2`, `latest`) or digest-only use; when to prune old
    GHCR images.
*   **Module manifest**: the exact fields; the explicit uninstall action;
    what is generated and in which language.
*   **Start-up budgets**: time limits for the `fetch` init container and for
    each phase-3 step; a phase-3 supervisor in bash or Go; how harness
    launchers wait for their module's status.
*   **sshd hardening** for `loadBalancer` mode (rate limits, `MaxStartups`).
*   **Glossary wording** and the names of the docs pages.
