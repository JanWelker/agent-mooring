# Releases

agent-mooring releases itself. Every merge to `main` that changes something
the image or the chart ships becomes a release, and a weekly run rebuilds
the latest release when that removes known vulnerabilities. Nobody tags or
bumps a version by hand. Because a merge is a release, Renovate does not
automerge an update to a shipped path or to a workflow
(`renovate.json`); those wait for a human merge. The workflow is
[`.github/workflows/release.yml`](../.github/workflows/release.yml); the
helpers it calls are in [`scripts/release/`](../scripts/release/).

## Flow

```mermaid
flowchart TB
  push["push to main"] --> plan
  weekly["weekly schedule"] --> plan
  dispatch["workflow_dispatch<br/>(dry run)"] --> plan
  plan["plan<br/>next-version.sh; weekly: rebuild and cve-improved.sh"]
  plan -- "version=skip or no improvement" --> stop["no release"]
  plan --> build["build<br/>amd64 and arm64 on native runners<br/>push by digest, no tag"]
  build --> manifest["manifest<br/>one manifest list per image, by digest"]
  manifest --> test["test<br/>image tests on both architectures<br/>kind end-to-end on amd64"]
  manifest --> scan["scan<br/>Trivy gate per platform, Trivy report<br/>license check"]
  test --> publish
  scan --> publish
  publish["publish (skipped in a dry run)<br/>sign, attest, verify<br/>tag images, push and sign the chart<br/>git tag and GitHub release last"]
  build -. failure .-> notify["notify<br/>open or update the 'Release failed' issue"]
  test -. failure .-> notify
  scan -. failure .-> notify
  publish -. failure .-> notify
```

## What triggers a release

| Trigger | Ref built | Version | Released when |
| --- | --- | --- | --- |
| Push to `main` | the pushed commit | `git-cliff --bumped-version`, at least the next patch | a commit since the last release changed a shipped path |
| Weekly schedule (Monday) | the latest release tag | next patch of the latest release | the rebuild has fewer fixable HIGH and CRITICAL findings than the last release |
| `workflow_dispatch` | the selected branch | as for a push | never on its own: `dry-run` is on by default and always on outside `main` |

Shipped paths are `Dockerfile`, `.dockerignore`, `go.mod`, `go.sum`,
`cmd/`, `rootfs/`, `modules/`, `tools/`, `chart/agent-mooring/`, `LICENSE`
and `NOTICE`, except Markdown files, module `test.sh` files and
`chart/agent-mooring/tests/`. A merge that only changes documentation, tests
or CI does not release.

The last release is the highest semver git tag whose agent image
(`ghcr.io/janwelker/agent-mooring:<tag>`) `cosign verify` accepts against the
workflow's identity. The publish job signs the image before it creates the
git tag, so every real release passes. A semver tag without such an image, for
example one pushed by mistake, is ignored, also when git-cliff computes the
bump. A version is used only when neither a git tag nor an image tag of it
exists; otherwise the next patch is tried, so a published version is never
tagged again.

The version follows the conventional commit types since the last release: a
`!` or a `BREAKING CHANGE` footer gives a major release, `feat` a minor one,
and every other type a patch. The configuration is
[`cliff.toml`](../cliff.toml). With no release tag yet, the version is
`1.0.0`.

The agent image, the tls-proxy image and the chart share the version, and
the chart's `appVersion` equals it. Tags are plain semver without a `v`.
Only exact tags exist; there is no `latest` and no `1` or `1.4`.

## Reading the release notes

Each GitHub release has three parts:

- The changes, grouped by commit type, from the commit subjects.
- The package changes: packages added, removed or changed in the agent
  image since the last release, compared from the two releases' SBOMs.
  Wolfi packages move between releases even when no commit changed them.
- The artifacts: both images with tag and digest, and the chart with its
  digest.

A weekly rebuild's notes say which release it rebuilt; its changes are
the package changes.

## Verifying images and chart

Every image and the chart are signed with cosign, keyless, by the release
workflow on `main`. The images also carry an SPDX SBOM attestation and a
vulnerability attestation (the Trivy report of fixable HIGH and CRITICAL
findings at release time). Both attestations are attached to the multi-arch
index and describe the amd64 image only; the arm64 image has none of its own. Build provenance is attached by BuildKit
(`mode=max`).

```bash
identity='^https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main$'
issuer='https://token.actions.githubusercontent.com'

cosign verify ghcr.io/janwelker/agent-mooring:1.0.0 \
  --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer"
cosign verify ghcr.io/janwelker/agent-mooring-tls-proxy:1.0.0 \
  --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer"
cosign verify ghcr.io/janwelker/charts/agent-mooring:1.0.0 \
  --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer"

# The SBOM and the vulnerability report
cosign verify-attestation --type spdxjson ghcr.io/janwelker/agent-mooring:1.0.0 \
  --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer"
cosign verify-attestation --type vuln ghcr.io/janwelker/agent-mooring:1.0.0 \
  --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer"
```

Registry tags are not immutable. The refusal to retag a version is in the
release workflow, and GHCR itself would let any workflow with `packages:
write` move a tag. A tag you pulled without `cosign verify` can therefore
point at other content. Verify the signature against the identity above (the
workflow `release.yml` on `refs/heads/main`), or pin by digest:
`ghcr.io/janwelker/agent-mooring@sha256:...`. The digests of a release are in
its GitHub release notes, and `cosign verify` prints the digest it checked.

The packaged chart's `values.yaml` sets `image.digest` and
`tls.image.digest` to the released digests, so a chart version always runs
the images it was released with.

## Re-running a failed release

A failed run opens an issue titled `Release failed`, or comments on the one
already open, with the run link, the trigger and the failed jobs.

Re-run the failed jobs from the run page. Every publish step first checks
whether its result exists (signature, attestation, image tag, chart version,
chart signature, git tag, GitHub release) and skips it, so a re-run
finishes a release that stopped halfway. The git tag and the GitHub release
come last. A concurrency group runs one release at a time.

If a run stopped after "Tag the images" and is not re-run (or the commit was
superseded), the next push finds the image tag without a git tag. It does not
fail on "exists as X, not Y": the version is taken, and the release goes to
the next free patch. The abandoned version has images and perhaps a chart but
no git tag and no GitHub release.

A semver git tag created by hand is ignored by the next run as long as its
image does not exist. Delete it if the tag is not protected, or leave it: the
version it names is skipped.

If the cause was in the code, merge a fix instead: the next push releases.
Close the issue once a release passes.

To see locally what a push would release, with the tags fetched:

```bash
git fetch --tags
make release-dry-run
```

The dry run verifies tags with `cosign` and looks up image tags in GHCR. Set
`VERIFY_RELEASE_TAGS=0` to run it without both.

## Rulesets

The repository rulesets are stored as `gh api` request bodies in
[`.github/rulesets/`](../.github/rulesets/) and applied by the maintainer:

- `main.json` is the existing branch ruleset `main: CI` (id 24467078). It
  requires a squash-merged pull request and the CI checks `lint`, `unit`,
  `modules`, `chart`, `go`, `image` and `e2e`.
- `release-tags.json` protects release tags (`refs/tags/[0-9]*`) from
  deletion, update and force-push. Creating a tag stays allowed, so the
  workflow's `GITHUB_TOKEN` can create it. A `creation` rule would stop a
  mistaken tag at the source, but the workflow pushes the tag as
  `GITHUB_TOKEN` (the `github-actions` app), which cannot be named as a
  bypass actor of a ruleset, so the rule would block every release. The file
  therefore has no `creation` rule. `next-version.sh` ignores unverified tags
  instead (see [What triggers a release](#what-triggers-a-release)). To
  restrict creation, push the tag with a GitHub App token and add that app as
  a bypass actor first.

```bash
gh api --method PUT repos/JanWelker/agent-mooring/rulesets/24467078 \
  --input .github/rulesets/main.json
gh api --method POST repos/JanWelker/agent-mooring/rulesets \
  --input .github/rulesets/release-tags.json
```

If the API rejects the `[0-9]*` pattern, change the include to
`refs/tags/*` and add the exclude `refs/tags/chart-*`.

Changing a job name in `ci.yml` needs the same change in `main.json`, applied
again, or pull requests wait for a check that never reports.

## Cut-over to 1.0

Until the cut-over, `main` keeps the 0.x `ci.yml` and `release.yml`, and the
1.0 work lands on `refactoring-for-v1`. There the release workflow runs only
by `workflow_dispatch`, as a dry run. Once all 1.0 pull requests are merged
into `refactoring-for-v1`, the maintainer:

1.  Runs the release workflow on `refactoring-for-v1` by
    `workflow_dispatch` with `dry-run` on, and checks that it passes.
2.  Deletes the 243 old `chart-*` and `v*` tags and their GitHub releases.
    GHCR images stay.

    ```bash
    scripts/release/delete-old-tags.sh           # lists and counts them
    scripts/release/delete-old-tags.sh --apply
    ```

3.  Applies `main.json` and creates `release-tags.json` (see
    [Rulesets](#rulesets)). From here, pull requests on `main` wait for the
    new checks, so step 4 follows at once.
4.  Merges `refactoring-for-v1` into `main` as one squash commit titled
    `feat!: agent-mooring 1.0`. Its push runs the new `release.yml`; with no
    release tag left, the version is `1.0.0`.
