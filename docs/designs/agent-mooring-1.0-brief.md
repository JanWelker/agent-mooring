# agent-mooring 1.0: modular, production-ready open-source release

* **Author:** Jan Welker
* **Date:** 2026-12-06

## Overview

agent-mooring runs a coding agent as a long-running Kubernetes pod that you
reach over SSH through a TLS sidecar. Today it is a personal prototype. It
works, but every feature is spread across the Dockerfile, a 314-line
`entrypoint.sh`, the chart values, schema and templates, CI, and the README,
which makes it hard to see what is there and hard to add things.

The goal is a 1.0 that anyone can install, while keeping the parts that work:

- **One Helm release is one isolated session**: its own pod, PVC, network
  policy and secrets. Making new sessions easy to create (each with its own
  config, repositories and secrets) is the main use case. Running several
  sessions inside one pod is not.
- **Everything open source ships in one signed image.** CLIs (kubectl, helm,
  bao, ...), open-source harnesses (OpenCode and Pi later), skills and plugins
  (EGM, OpenAPPA) are baked in at build time. The chart only turns them on and
  configures them.
- **Software we may not redistribute follows the Rex pattern.** That covers the
  Claude Code binary, Rex and `@anthropic-ai/claude-agent-sdk`. The image
  carries a pin and a verification method, never the software. An enabled
  module fetches the pinned version once into the PVC, checks it, and links it
  into `PATH`. A build argument bakes it in instead for private registries.
  Claude Code is checked against its GPG-signed release manifest, so only the
  signing key's fingerprint is pinned in the image, and the Claude Code
  version can be a chart value.
- **The repository is licensed Apache-2.0** (changed from MIT, with a
  `NOTICE` file).
- **Each tool or harness is a module**: a self-contained unit with an install
  step, an optional start-up step, a test, and documentation. Harnesses do not
  share an abstraction; each one is configured on its own.
- **An empty pod is the default.** With nothing enabled, the pod gives SSH and
  the CLIs and starts no harness.
- **Releases use the project's own semver without a `v` prefix** (`1.0.0`),
  keeping the existing smoke test, Trivy gate, cosign signing, SBOM and
  provenance. Required checks are listed in the `main` ruleset, and a
  release-tags ruleset protects `refs/tags/[0-9]*`.
- **Breaking chart changes are allowed** and existing sessions get no
  migration path. The general config concepts stay: SSH keys, repos, skills,
  MCP, network policy and resources.
- **Success means** tests for every major component, an automatic and
  repeatable release workflow, and docs with Mermaid diagrams.

## Analysis

Seven Goldfish reviewers looked at the concept: design, codebase details,
zoom-out, comprehension, implementation readiness, structure, and inventive
catalyst. The main context checked their key claims against the code. Findings
below are ordered by how much they block the plan.

### Ideal Final Result

One signed image whose contents are declared once. Adding a tool or harness
means adding **one directory** and editing no shared file. A disabled module
costs nothing at run time. Nothing is downloaded during start-up. An empty pod
always accepts SSH, whatever any module does.

### Contradictions between the goals and today's code

1. **"Nothing installed at run time" is not true today.** Start-up currently
   installs or fetches:
   - the OpenAPPA plugin (`appa plugin install`, up to 300 s);
   - the EGM plugin from GitHub (`claude plugin marketplace add`, up to
     2 x 180 s);
   - the skills repository (clone and pull);
   - Rex (downloaded from `blob.superlogical.com` into the PVC).

   Much of the GitHub and ghcr.io egress in the network policy exists only for
   these steps. The goal itself has been refined: **nothing unpinned or
   unverified is downloaded at start-up**, and software we may not
   redistribute is fetched on purpose, following the Rex pattern. For
   everything else, plugins have to be installed into a
   read-only path during the image build, with start-up doing nothing but
   register them. That depends on an unverified assumption: that Claude Code
   accepts a plugin directory it cannot write to. A short spike has to confirm
   it. Rex keeps its existing pin-and-fetch handling, which becomes the
   general pattern for software that cannot be redistributed. Cloning
   the user's repos and skills is user data, a legitimate exception, but it
   must never block SSH.

2. **A "self-contained module" versus a feature spread over about eight
   files.** OpenAPPA today touches: a Dockerfile `ARG` and the tools stage, a
   block in `entrypoint.sh`, `values.yaml`, the schema, an environment
   variable in the StatefulSet, a ConfigMap entry, a network policy egress
   rule, `agent-claude`, and a CI check. The fix is to make the module
   directory the single source of truth (see the patterns below).

3. **"Empty pod" versus Claude being the session itself.** Today:
   - `entrypoint.sh` always runs `agent-session`;
   - `agent-shell` attaches to a tmux session named `main` on every login;
   - `agent-claude` hard-codes `--remote-control`, `--continue` and `clappa`;
   - the `preStop` hook stops tmux and Rex;
   - CI checks for the `main` session;
   - the chart wires a Claude `SessionStart` hook into managed settings.

   "No harness" cannot be expressed in the current code. The session and
   multiplexer logic has to become harness-neutral, and everything specific
   to Claude has to move into the Claude Code module.

4. **One image versus size, CVE surface and rebuild churn.** Anything on disk
   is in the CVE scan whether it is enabled or not. Hiding a binary from
   `PATH` is not a security boundary. Every new harness grows the image, adds
   upstream releases that trigger rebuilds, and adds Trivy findings, and one
   module's fixable CRITICAL finding blocks releases for all of them. The
   docs have to say "disabled means not started and not configured", not
   "isolated".

5. **Semver versus rebuilds driven by upstream releases (eased by the Rex
   pattern).** Once Claude Code is fetched and checked against its signature
   at start-up, a Claude Code release no longer forces a new image. Today an hourly
   cron job checks npm and tags the image with the Claude Code version plus a
   build suffix. With three harnesses there are three upstream triggers, and
   no single upstream version can name the image. The semver has to describe
   the project's contract (chart values, module layout, environment, PVC
   layout), not any harness. Harness versions go into OCI labels, an in-image
   contents list, and the release notes.

6. **Ordered start-up versus "SSH is always available".** `entrypoint.sh`
   runs everything in sequence and starts sshd last.
   - `gh api user`, the work-repo clones and `claude plugin list` have no
     timeout.
   - The timeouts that do exist add up to roughly 15 minutes in the worst
     case.
   - The agent container's `startupProbe` gives up after 300 s (5 s x 60).
     So a slow GitHub or plugin source can make the kubelet restart the
     container in a loop before SSH ever starts, leaving no way in to debug.
   - `set -euo pipefail` with unguarded `jq` calls can also abort before
     sshd.
   - The README's claim that "network steps run under timeout, so sshd always
     starts" does not match the code.

7. **Homelab defaults versus installing on a stranger's cluster (resolved:
   see "Chart portability switches (decided)").** The chart
   requires:
   - a Cilium network policy with FQDN egress;
   - a Gateway API `TLSRoute`, which is in Gateway API's experimental channel;
   - cert-manager, unless `tls.existingSecret` is set;
   - ExternalSecrets as the only way to deliver the GitHub and Argo CD tokens.

   Its defaults point at `wlkr.ch`, `apps-gateway`, `rook-ceph-block`,
   `letsencrypt-prod` and `openbao`. The `claude-reader` and `claude-writer`
   service accounts are assumed to exist, but the chart does not create them.

### Top risks and objections

1. **Release identity (resolved: release on every merge).** The author's goal
   is to never be involved while the software stays current. Decided:
   - **Trigger.** A workflow on every push to `main` computes the next
     version from the conventional commits since the last tag (`fix` and
     `deps` give a patch, `feat` a minor, `!` a major) with `git-cliff
     --bumped-version` or `svu`. It releases when anything that ships changed,
     and skips docs- or CI-only merges.
   - **Freshness comes from Renovate, not a cron job.** Renovate bumps and
     automerges the Wolfi base digest, the CLI pins, the OpenCode and Pi pins,
     and the Claude Code pin (through a custom datasource; the init container
     fetches it). The chart default is always a version CI has tested. Majors
     stay manual, as in the shared preset.
   - **CVE refresh.** Base packages change without a digest bump. A weekly
     scheduled job rebuilds the image and, if Trivy finds fewer fixable HIGH or
     CRITICAL issues than in the last release, commits a `fix(deps)` change
     that flows through the same path.
   - **The tests are the only check, so they have to be enough.** The `main`
     ruleset requires the full checks before any automerge: smoke test, chart
     tests and the kind end-to-end test.
   - **Re-runnable workflow.** Build once, smoke-test, scan, sign and attest
     one digest, push the chart, and create the git tag and GitHub release
     last, so a re-run after a partial failure finishes the job. A failed
     release or scheduled run opens a GitHub issue; that is the only time the
     author is involved.
   - **One version** for the agent image, the tls-proxy image and the chart
     (`appVersion` = chart version; no `chart-*` track). homelab-apps picks
     up each release through its own Renovate.
   - **Tags and identity.** Plain semver, no `v`. The release-tags ruleset
     blocks deletion, update and force-push but not creation, as in
     flowscape's, so the workflow's own `GITHUB_TOKEN` can create tags and no
     bypass actor is needed. Because a tag pushed with `GITHUB_TOKEN` does not
     start other workflows, everything happens in the one release workflow.
     Counting tags with `git ls-remote` goes away; a concurrency group
     serialises release runs.
   - **Old tags.** Delete the 241 old git tags (`chart-*`, bare `2.1.289`
     style, suffixed `2.1.337-5` style) and their GitHub releases before
     `1.0.0`, so the new line does not sort below them. Keep the old GHCR
     images until existing sessions have moved, because their values files
     pin those tags.
   - **Signing.** The identity in `cosign verify` and its documentation are
     updated for the new tags.
2. **Licensing of what the public image ships (resolved in direction).** A
   license audit found three pieces that are not open source:
   - the Claude Code binary (408 MB, from `downloads.claude.ai`);
   - Rex;
   - `@anthropic-ai/claude-agent-sdk`, which `claude-agent-acp` needs (its
     license says "SEE LICENSE IN README.md").

   Everything else is MIT, Apache-2.0, ISC or BSD, including OpenAPPA (MIT)
   and EGM (Apache-2.0). Decision: these three follow the Rex pattern and are
   fetched by the user's pod from the official source, never shipped in the
   public image. Costs:
   - the first start and each version change need network access to the
     source;
   - the image's Trivy scan does not cover fetched binaries, so CI scans and
     smoke-tests them in the build stage that verifies the pin;
   - a chart-selected Claude Code version may not have been tested with that
     image, so release notes name the tested version and the chart defaults
     to it;
   - the PVC holds about 400 MB per cached Claude Code version, and only the
     current one is kept;
   - offline clusters need a mirror URL or the bake-in build argument.

   The fetch step runs in the background after sshd starts. The repository
   license is now Apache-2.0 with a `NOTICE` file, and the image labels match.
   This is not legal advice: whether a user-triggered download from the
   vendor's own URL meets Anthropic's terms should be checked once.
3. **The module contract (partly resolved).** The definition, the split
   between modules and CLIs, and the meaning of `enabled: false` are decided;
   see "Tools versus modules (decided)" under "Suggested patterns". Still
   needed:
   - the manifest fields;
   - ordering between modules;
   - failure behaviour per step (fatal, warn, or retry), a timeout per step,
     and a total start-up budget;
   - idempotency and a disable or cleanup hook;
   - where module state lives;
   - a conformance check that rejects incomplete modules.

   OpenAPPA and EGM each hand-roll the same "desired version vs marker vs
   uninstall" logic, which should become one shared helper.
4. **PVC state survives "no migration".** Host keys, `~/.claude.json`, the MCP
   state file, the EGM marker, OpenAPPA under `~/.local`, the Rex binary and
   the skills clone all persist across upgrades. Concrete hazard: when
   `AGENT_APPA` is unset and `clappa` exists, `entrypoint.sh` removes
   OpenAPPA's registration. With "nothing enabled by default", every upgraded
   session would silently lose it. Needed:
   - a state-version file on the PVC, with a warning or a refusal when the
     state is newer than the image knows;
   - a stated policy for state that no module owns any more;
   - `persistence.existingClaim` for any rename of resources.
5. **Start-up blocks SSH (resolved: three-phase model).** All reviewers
   agreed that slow and network-bound work must not stand between the pod and
   sshd. The author chose the three-phase model described under "Suggested
   patterns": pinned downloads in an init container, offline configuration
   before sshd, and best-effort steps in the background after sshd. The
   trade-off: the first login can come before a harness is ready, so harness
   launchers wait for their module's status or fail with a clear message.
6. **Test gaps.** Covered today:
   - Go tests for tls-proxy;
   - an image smoke test (tools run, `sshd -t`, `claude doctor`, SSH through
     TLS, token rotation, Rex);
   - `helm lint` and `kubeconform` over the CI values files;
   - one negative schema test.

   Not covered:
   - skills clone and switch;
   - OpenAPPA and EGM install, removal and re-runs;
   - the MCP merge;
   - repo clones;
   - disable paths;
   - upgrades from an older PVC;
   - network policy and TLSRoute behaviour;
   - arm64;
   - any cluster test.

   Also, `ci.yml` and `release.yml` build the image separately, so what gets
   tested is not exactly what ships.
7. **Release workflow robustness.**
   - The SBOM and provenance are generated but neither attested with cosign
     nor verified.
   - A release can half-succeed: images tagged and signed, chart not pushed,
     no git tag.
   - The Trivy HIGH report is allowed to fail silently.
   - Logic is inline bash in the workflow, which cannot be tested.
   - arm64 builds run under QEMU.
   - Nothing alerts when the scheduled run fails.
8. **Observability.** Failures go to stderr and `/tmp/agent/*.log` on an
   emptyDir, which is lost when the container restarts. The pod stays Ready
   when a harness or plugin failed, or when `agent-claude` keeps restarting
   (with up to 300 s backoff). There is no in-image list of contents and no
   `agent-doctor`. tls-proxy exposes no metrics and does not log rejected
   connections, so probes can fill its 64 slots without anyone noticing.
9. **Vocabulary.**
   - "Session" means four things: a Helm release, a tmux or Rex session, a
     Claude conversation, and a Remote Control name.
   - "Plugin" means a Claude Code plugin, a module, or an OpenAPPA plugin.
   - "Enabled" behaves differently from key to key.
   - Resource names (`claude-<session>`), service accounts and `AGENT_*`
     variables hard-code one harness.
   - Chart keys such as `appa.*`, `egm.*`, `settings`, `claudeMd` and
     `mcpServers` are Claude concepts presented as pod-wide.

   Breaking changes are allowed, so 1.0 is the time to rename.
10. **Security posture needs stating, not only hardening.** The hardening is
    in place: non-root, read-only root filesystem, all capabilities dropped,
    seccomp. What the docs should state:
    - `AllowTcpForwarding local` and `StrictModes no` are set;
    - the GitHub egress wildcards could be used to exfiltrate data if the
      token allows it, and the DNS rule `matchPattern: "*"` allows DNS
      tunnelling;
    - `/tmp/agent/env` holds every environment variable, including anything
      put in `extraEnv`;
    - the agent, its GitHub token and an optional write role on the cluster
      share one boundary, which makes them a prompt-injection target;
    - per-session Let's Encrypt certificates publish session names in
      Certificate Transparency logs;
    - `mergeOverwrite` on `settings` replaces whole arrays such as
      `permissions.allow`.

    Add `SECURITY.md` and a threat model with a Mermaid trust-boundary
    diagram that says what is **not** isolated.
11. **The cure can become the disease.** Helm cannot merge schema fragments,
    so a manifest-driven design needs a generator plus a
    `generate && git diff --exit-code` drift check. That generator is a new
    thing to maintain. Keep it small, about 300 lines at most, and generate
    only what drifts.

### Suggested patterns

- **Middle-path module layout (recommended starting point).**
  `modules/<name>/` contains `module.yaml`, `install.sh`, an optional
  `start.sh`, `test.sh` and `README.md`. The Dockerfile stays static and loops
  over the modules, with one build stage per module so BuildKit caching and
  Renovate pins stay independent. `module.yaml` holds only what a machine has
  to read:
  - the version, with its Renovate hint;
  - egress FQDNs and environment;
  - the default for `enabled`;
  - the values-schema fragment.

  The generator emits only `values.schema.json`, the network policy's egress
  data, the CI matrix and the README's module table. The rest stays
  hand-written. Grow the generator only when drift actually hurts.
- **Tools versus modules (decided).**
  - **A module** is a directory `modules/<name>/` for anything the chart can
    turn on, with its own configuration and start-up behaviour. It holds a
    manifest, an install step, an optional fetch pin (phase 1), optional
    phase-2 and phase-3 steps, a test and a README. Claude Code, OpenCode,
    Pi, OpenAPPA, EGM, MCP, skills and Rex are modules. Because Claude Code
    is a module, the empty pod really has no harness.
  - **Plain CLIs are a tools list, not modules.** kubectl, helm, argocd,
    cilium, bao and gh are one entry each in `tools/`: version, Renovate
    hint and checksum method. A shared fetch-and-verify helper installs them
    and replaces today's duplicated `curl` and checksum blocks. A
    `--version` loop tests them and a generated table documents them. They
    are always on `PATH` and have no chart switch.
  - **A CLI that needs configuration or secrets** keeps its binary in the
    tools list and gets a small module for the rest: `argocd` (token wrapper,
    `server`) and `github` (gh token wrapper, git credential helper,
    identity).
  - **`enabled: false` guarantees:**
    - no phase-1 fetch, no phase-2 configuration, no phase-3 start;
    - no egress added to the network policy for the module;
    - no chart resources for it;
    - state the module left on the PVC is kept, never deleted silently, and
      its README says how to remove it.

    It does not guarantee that the module's files are absent from the image.
    That also removes the OpenAPPA hazard in risk 4: turning a module off no
    longer runs its uninstall.
- **Start-up in three phases (decided).**

  | Phase | Runs in | What | Failure means |
  | --- | --- | --- | --- |
  | 1. Install | init container `fetch`, same image, different command | Download and check the pinned software we may not redistribute (Claude Code, Rex, Claude Agent SDK) into the PVC. Skip versions already cached; prune old ones | Pod stays in `Init`; visible through `kubectl describe` and `kubectl logs -c fetch`; no SSH |
  | 2. Configure | main container, before sshd | Offline only: host keys, `authorized_keys`, sshd config, module config (MCP, settings, plugin registration) | A bug in our code; covered by tests |
  | 3. Best effort | main container, after sshd, in the background | Repo and skills clones, `gh api user`, starting the harness. Each step runs under `timeout` and writes `/run/mooring/modules/<name>.status` | Pod stays reachable; `agent-status` and the login message show the failure |

  Why an init container for phase 1:
  - `startupProbe` does not run during init containers, so a slow first
    download no longer gets the container killed and restarted.
  - Failures are visible from outside and their logs survive.
  - The main container's start-up becomes short and offline.
  - Running the same image keeps one image to sign and pull.
  - After the first start, the cached versions make restarts cost seconds.

  Its limits:
  - When the init container fails, the pod never starts and there is no SSH,
    so debugging happens from outside with `kubectl logs` and `describe`.
    This is acceptable for pinned software, because a module whose binary is
    missing cannot work anyway.
  - Network policies apply to the whole pod, so moving downloads into an init
    container does not remove their egress from the agent container.
  - Init containers run one after another, so a single `fetch` container
    downloads in parallel when there are several items.

  Clones of repos and skills stay in phase 3 on purpose. They are user data
  that depends on GitHub and a token that may be rotating, and a bad repo
  name or an expired token must not keep the session down.

  Other rules:
  - Readiness means sshd answers. A failed phase-3 module never marks the
    pod as not ready.
  - Supervisor for phase 3: bash is simplest. A small Go supervisor next to
    tls-proxy is more reliable but is more code.
  - A lint check rejects phase-2 and phase-3 scripts that download software;
    only phase 1 fetches, and only the documented user-data clones run in
    phase 3.
- **Baked plugin layer.** EGM and OpenAPPA are installed into
  `/opt/mooring/...` during the image build, and start-up only registers them
  from that local path. A plugin update then needs an image release, which is
  intended. This depends on the read-only-path spike.
- **Reachability through `PATH`.** Each module installs into
  `/opt/mooring/modules/<name>/`, and only enabled modules are linked into
  the run-time `PATH`. This controls what users see, but it is not security.
  A `slim` image variant is the only way to make a binary truly absent.
- **Chart portability switches (decided).**

  | Value | Options | Default | Notes |
  | --- | --- | --- | --- |
  | `networkPolicy.type` | `cilium`, `kubernetes`, `none` | `kubernetes` | A plain NetworkPolicy cannot filter egress by FQDN, so it only guarantees "no ingress except the SSH path"; the docs say so. `cilium` keeps the FQDN allowlist, built from the enabled modules' egress |
  | `ingress.mode` | `gateway`, `loadBalancer`, `none` | `none` | With `none` the user connects through `kubectl port-forward`. The TLS sidecar runs only in `gateway` mode, where SNI routing is the point; `loadBalancer` and `none` expose plain SSH |
  | `tls.source` | `certManager`, `existingSecret` | — | Only used in `gateway` mode |
  | `secrets.source` | `existingSecret`, `externalSecrets` | `existingSecret` | A plain Secret the user creates; ExternalSecrets is opt-in |

  - No homelab defaults: domain, gateway, storage class and issuer are empty
    or required.
  - The author's setup becomes `examples/homelab-values.yaml`, rendered and
    linted in CI.
  - Tested setups: the default (kind, plain NetworkPolicy, port-forward) is a
    required check; Cilium with Gateway API is the documented full setup and
    is covered by `helm template` and kubeconform with the example values.
  - Trade-off: outside `gateway` mode the SSH path no longer goes through
    TLS, so sshd's own host-key check is the only server authentication, and
    a `loadBalancer` exposes sshd's port directly. The docs and the threat
    model say so.

- **Repository layout.**
  - `modules/`;
  - `tests/{unit,chart,image,e2e}`;
  - `docs/` with architecture, modules (generated), operations, security and
    release pages using inline Mermaid;
  - `scripts/release/*.sh`;
  - `.github/rulesets/*.json`;
  - a README cut down to a quick start plus links, with a values reference
    generated by helm-docs.

  Diagrams worth having:
  - the request path and trust boundaries;
  - a map of the pod and chart resources (PVC, emptyDir, ConfigMap, Secret);
  - start-up phases and the module lifecycle;
  - the release pipeline with its gates;
  - how to write a module.

### Secondary trade-offs

- **Generated files:** committing them keeps `helm install` from a git
  checkout working, at the cost of noisy diffs.
- **Checksums:** committing them in `module.yaml` is stronger, but every
  Renovate bump changes two fields.
- **Cluster tests:** a kind end-to-end test as a required check is slow and
  can be flaky. As a nightly job, it lets breakage reach `main`.
- **The two meanings of "EGM" in this repo**, the contract files and the
  `egm.enabled` plugin, need names that tell them apart.

## Goals vs. Non-Goals

* **In-Scope Goals:**
  * One Helm release = one isolated session; easy to create new sessions with
    their own config, repos and secrets.
  * One signed image containing all CLIs, harnesses, skills and plugins, built
    from self-contained modules (install, start-up step, test, docs).
  * Chart switches modules on and off and configures them; the default is an
    empty pod (SSH plus CLIs, no harness).
  * Each harness configured separately: Claude Code in 1.0, OpenCode and Pi
    in 1.1.
  * SSH available whatever a module does.
  * Project semver without `v` prefix; existing smoke, Trivy, cosign, SBOM and
    provenance gates kept; required checks in the `main` ruleset;
    release-tags ruleset on `refs/tags/[0-9]*`.
  * Tests for every major component; docs with Mermaid diagrams.
  * The chart installable on a cluster without this homelab's stack.
* **Out-of-Scope Non-Goals:**
  * Several sessions inside one pod or release.
  * Installing tools or harnesses at run time through the chart.
  * A shared harness abstraction.
  * Migration of existing sessions or their values files.
  * Session-creation flows outside the repo: the GitOps repo, OpenBao paths,
    creating GitHub tokens.
  * Headless or scripted agent runs; CLI-only means an interactive pod with
    tools and SSH.
  * ACP (`claude-agent-acp`, used from Zed) in 1.0.

## Alternatives Weighed

* **Chart installs tools and harnesses at start-up** (pinned downloads or OCI
  image volumes). Rejected by author: it breaks the single scanned and signed
  image, makes start-up depend on the network, and moves the line of what
  runs from one image to whatever the values file says.
* **Several sessions in one pod.** Rejected by author: isolation per release
  is the core concept.
* **A shared harness interface.** Rejected by author: each harness is
  configured separately. The reviewers agree that such an interface would
  shrink to "start a process" while the value lives in the parts that differ.
* **A migration path for existing sessions.** Rejected by author: only the
  general config concepts are kept.
* **`v`-prefixed semver tags.** Rejected by author: plain `1.0.0`, matching
  the existing image tag style.
* **An aggregate CI-OK check.** Rejected by author: removed from the shared
  config in renovate-config #20. Each repo's ruleset lists its required
  checks. One reviewer suggested reintroducing it so that adding a module
  needs no ruleset edit; that is the trade-off accepted.
* **Copying fest.wollbi.ch's release workflow.** Rejected: it has no smoke
  test, scan, signing, SBOM or provenance, so it is weaker than the current
  `release.yml`. Only plain semver tags carry over.
* **Baking Claude Code into the public image.** Rejected by author: Claude
  Code, Rex and the Claude Agent SDK are not open source. They follow the Rex
  pattern instead (pin in the image, fetch and check into the PVC, optional
  bake-in build argument).
* **Keeping ACP.** Rejected by author: it pulls in the proprietary Claude
  Agent SDK and serves only Zed; it can return later as a module.
* **OpenCode and Pi in 1.0.** Deferred by author to 1.1, so the module
  contract is proven on Claude Code first and the new harnesses then test
  that a module really is one directory.
* **MIT license.** Replaced by author with Apache-2.0.
* **Debian trixie-slim or Ubuntu 24.04 LTS as base image.** Rejected by
  author in favour of Wolfi: fewer CVEs and current runtimes outweigh the
  predictability of a stable release and the familiarity of `apt`.
* **One image per harness.** Rejected by reviewers: it breaks the
  one-signed-image goal and multiplies the Trivy, cosign and test matrix.
* **Keeping the hourly "build whatever is latest" job.** Rejected by
  reviewers: it conflicts with semver as a stability promise. Releases follow
  merged pin bumps, and CVE-only rebuilds come from the weekly CVE-refresh
  job.
* **release-please.** Rejected by author's goal: its release PR needs a merge
  (or a second bot loop to automerge it) and adds nothing when no human
  reviews it.
* **A nightly batch release.** Rejected: up to a day of lag, and a broken
  night is noticed later. Release on every merge gives the same hands-off
  result without the lag.

## Key Decisions & Staging for Next Steps

Decided during ideation:

1. Keep one release = one isolated session; everything open source baked into
   one image; chart toggles only; empty pod by default; each harness separate.
2. Plain semver tags (`1.0.0`); required checks listed in the `main` ruleset;
   release-tags ruleset on `refs/tags/[0-9]*`.
3. Breaking changes allowed, no migration, general config concepts kept.
4. Repository license is Apache-2.0 (done in the working tree: `LICENSE`,
   `NOTICE`, Dockerfile labels, README section).
5. Non-open-source software (Claude Code, Rex, Claude Agent SDK) is never
   shipped in the public image; it follows the Rex pin-and-fetch pattern.
6. Start-up uses three phases: an init container fetches pinned software into
   the PVC; the main container configures offline and then starts sshd; repo
   and skills clones and harness start run in the background with a status
   file. Readiness means sshd answers.
7. Releases are cut automatically on every merge to `main` that changes what
   ships, with the version computed from conventional commits; Renovate
   automerge keeps pins current, a weekly job picks up CVE fixes, and failures
   open an issue. One version for both images and the chart. Old git tags and
   releases are deleted; old GHCR images stay until sessions move.
8. A module is a `modules/<name>/` directory for anything the chart turns on
   (harnesses, OpenAPPA, EGM, MCP, skills, Rex, and the config parts of
   argocd and GitHub). Plain CLIs are a `tools/` list, always on `PATH`, with
   no switch. `enabled: false` means not fetched, configured, started or
   given egress; PVC state is kept; files may still be in the image.
9. The chart is portable through four switches: `networkPolicy.type`
   (default `kubernetes`), `ingress.mode` (default `none`, port-forward; the
   TLS sidecar only in `gateway` mode), `tls.source` (gateway only) and
   `secrets.source` (default `existingSecret`). No homelab defaults; the
   author's setup is `examples/homelab-values.yaml`. kind with the defaults is
   the required test setup.
10. **Plugin spike** is the first task of `/egm-draft`: install EGM and
    OpenAPPA into `/opt/mooring/plugins` at build time and test whether
    Claude Code loads them read-only. If not, phase 1 copies them to the PVC.
11. **Scope of 1.0.** Modules: Claude Code, OpenAPPA, EGM, MCP, skills,
    `repos`, `github`, `argocd` and Rex. ACP (`claude-agent-acp` and the
    proprietary Claude Agent SDK) is dropped. The pre-0.2.0 `repo` alias is
    dropped. `settings`, `claudeMd` and `mcpServers` move under
    `modules.claude-code`. OpenCode and Pi come in 1.1 as proof that a new
    module is one directory.
12. **Renaming.** `claude-<session>` resources become `mooring-<session>`,
    `AGENT_*` variables become `MOORING_*`, and the chart creates its own
    reader and writer service accounts (`rbac.create`, default `true`).
13. **PVC policy.** A `~/.mooring/state-version` file; phase 2 refuses to
    start against state newer than it knows, so there is no silent
    downgrade. State left by a disabled or removed module is kept. Host keys
    are always kept. Backups are documented as PVC snapshots through
    VolumeSnapshot.
14. **Tests and CI.** shellcheck and bats with stubbed binaries for scripts;
    helm-unittest per module; one image test that asserts the empty pod and
    runs phase 2 with `--network none`; kind end-to-end as a required check;
    native arm64 runners; build once and promote the same digest; SBOM and
    provenance attested with cosign; rulesets stored as JSON in the repo.
15. **Docs.** `docs/` in the repo with architecture, modules (generated),
    operations, security and threat model, and release pages; inline Mermaid
    checked in CI; helm-docs for the values reference; a glossary that
    settles "session", "module", "harness" and "plugin"; the README becomes a
    short quick start with links.
16. **Base image stays Wolfi** (`cgr.dev/chainguard/wolfi-base`, pinned by
    digest), chosen over Debian trixie-slim and Ubuntu 24.04 LTS for the
    lowest CVE count and current Node.js and Python packages. Accepted risks:
    packages change continuously between builds, so automatic releases can
    carry many package changes, and the project depends on Chainguard keeping
    `wolfi-base` and its package repository free. The tls-proxy image stays on
    distroless static.
17. **Plugin spike result.** A read-only plugin directory baked into the image
    loads through `CLAUDE_CODE_PLUGIN_DIRS` or `--plugin-dir` with no writes
    and no network (tested offline with Claude Code 2.1.337 and EGM 0.2.0).
    The plugin then appears as `egm@inline` instead of `egm@egm`; whether its
    skills and agents behave the same in a real session is not yet tested.
    The fallback, `claude plugin marketplace add <local dir>` plus `plugin
    install`, also works offline but copies about 4.4 MB into a writable
    `~/.claude/plugins`. Settings-only registration (`extraKnownMarketplaces`)
    and `CLAUDE_CODE_PLUGIN_SEED_DIR` could not be verified without a
    session.

Open details for `/egm-draft`:

1. **Fetched-module contract:**
   - generalise `agent-rex-install` into one fetch helper with a sha256 pin
     or a signed-manifest method;
   - whether the Claude Code version is a chart value or an image pin;
   - a mirror URL override for offline clusters;
   - the bake-in build argument;
   - CI scanning of fetched binaries;
   - a one-time check of Anthropic's terms for user-triggered downloads.
2. **Version contract details:**
   - `git-cliff` or `svu` for computing the version;
   - which paths count as "shipped" for the skip rule;
   - floating tags (`1`, `1.2`, `latest`) or digest-only consumption;
   - when to prune the old GHCR images.
3. **Module contract details:**
   - the manifest fields;
   - the explicit uninstall action (for example a chart value or a
     `mooring module remove <name>` command), since disabling no longer
     cleans up;
   - how much is generated, and in which language.
4. **Start-up details:**
   - the time budget for the `fetch` init container and for each phase-3
     step;
   - a phase-3 supervisor in bash or in Go;
   - how harness launchers wait for their module's status.
5. **sshd hardening for `loadBalancer` mode** (rate limits, `MaxStartups`).
6. **Docs glossary wording** and the names of the docs pages.

Suggested build order:

1. Run the plugin spike; settle the fetched-module contract.
2. Delete the old tags and set up the release-on-merge workflow.
3. Build the module contract, the `tools/` list and the three-phase start-up,
   porting Claude Code, EGM and OpenAPPA first, with kubectl as the pilot
   tool.
4. Rename resources and variables; add the chart portability switches and
   RBAC; add the PVC state-version file.
5. Add the test tiers and restructure the release workflow.
6. Write docs and diagrams as modules land; cut `1.0.0`.
7. Add OpenCode and Pi in 1.1, as proof that a new module is one directory.
