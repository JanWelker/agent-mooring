# Releases

The chart, agent image and TLS sidecar share a version. To install a
specific release, find its version in the [release notes](https://github.com/JanWelker/agent-mooring/releases),
[verify the signatures](#verifying-images-and-chart) and
[upgrade with Helm](operations.md#upgrades-and-the-state-version).

## Flow

The [release workflow](../.github/workflows/release.yml) computes the next
version with [these scripts](../scripts/release/). It tests and scans the
images by digest before assigning version tags. Changes to shipped paths
and workflows require a human merge under the [Renovate configuration](../renovate.json).

```mermaid
flowchart TB
  accTitle: How a release reaches GitHub
  accDescr: A push, weekly rebuild or manual run starts planning. If a release is due, a dry run builds, tests and scans with the make targets against a registry that lives only for the job. A real release builds both architectures and pushes them by digest. Tests and scans must both pass before publishing.
  push["Push to main"] --> plan
  weekly["Weekly rebuild"] --> plan
  manual["Manual run"] --> plan
  plan{"Release due?"} -->|No| stop["Skip"]
  plan -->|Dry run| dry["make image and make e2e<br/>job-local registry"]
  plan -->|Yes| build["Build and push<br/>by digest"]
  build --> manifest["Assemble image<br/>indexes"]
  manifest --> test["Image and<br/>kind tests"]
  manifest --> scan["Trivy and<br/>license checks"]
  test --> passed["Both passed"]
  scan --> passed
  passed --> sign["Sign images<br/>Attest and verify"]
  sign --> chart["Tag images, push<br/>and sign chart"]
  chart --> release["Git tag and<br/>GitHub release"]
```

Builds and image tests run on native amd64 and arm64 runners. The kind
end-to-end test runs on amd64. A failed release opens or updates a
[`Release failed` issue](#re-running-a-failed-release); a failed
[dry run](#dry-runs) does not.

A release keeps temporary results in two places until it publishes: the
images in GHCR by digest, without a tag, and workflow artifacts (the digest
list for 7 days, the Trivy reports for 30). A release that stops before
publishing leaves its untagged images in GHCR.

## What triggers a release

| Trigger | Ref built | Version | Released when |
| --- | --- | --- | --- |
| Push to `main` | the pushed commit | `git-cliff --bumped-version`, at least the next patch | a commit since the last release changed a shipped path |
| Weekly schedule (Monday) | the latest release tag | next patch of the latest release | the rebuild has fewer fixable HIGH and CRITICAL findings than the last release ([how they are compared](#the-weekly-comparison)) |
| `workflow_dispatch` | the selected branch | as for a push | only on `main` when a shipped path changed and you explicitly turn off `dry-run` |

Shipped paths are `Dockerfile`, `.dockerignore`, `go.mod`, `go.sum`,
`cmd/`, `rootfs/`, `modules/`, `tools/`, `chart/agent-mooring/`, `LICENSE`
and `NOTICE`, except Markdown files, module `test.sh` files and what
`chart/agent-mooring/.helmignore` keeps out of the chart package
(`ci/`, `tests/`, `README.md.gotmpl`, `*.tgz`, `.DS_Store`). A merge that
only changes documentation, tests, CI values files or CI does not release.
A unit test fails when a `.helmignore` pattern names a shipped path.

The last release is the highest semver git tag whose agent image
(`ghcr.io/janwelker/agent-mooring:<tag>`) `cosign verify` accepts against the
workflow's identity. The publish job signs the image before it creates the
git tag, so every real release passes. A semver tag without such an image, for
example one pushed by mistake, is ignored, also when git-cliff computes the
bump. So is a tag whose image the registry reports as missing. A version is
used only when neither a git tag nor an image tag of it exists; otherwise
the next patch is tried, so a published version is never tagged again. When
the registry or cosign fails in any other way (network, authentication, rate
limit, a verification error), planning stops instead of guessing: re-run it
once the registry answers.

The version follows the conventional commit types since the last release: a
`!` or a `BREAKING CHANGE` footer gives a major release, `feat` a minor one,
and every other type a patch. A version from git-cliff that is not above the
last release becomes the next patch. The configuration is
[`cliff.toml`](../cliff.toml). With no release tag yet, the version is
`1.0.0`.

The agent image, the tls-proxy image and the chart share the version, and
the chart's `appVersion` equals it. Tags are plain semver without a `v`.
Only exact tags exist; there is no `latest` and no `1` or `1.4`.

### The weekly comparison

The weekly run builds the latest release tag for `linux/amd64` with the
day's Wolfi packages. [`cve-improved.sh`](../scripts/release/cve-improved.sh)
then scans two images: the published agent image, by the digest that
`cosign verify` accepts for its tag, and the rebuild. Both scans use one downloaded Trivy database, the same platform
and the same filters (`--scanners vuln --severity HIGH,CRITICAL
--ignore-unfixed`). A lower count of distinct fixable findings in the
rebuild releases a patch. The previous attestation may use an older
database or [lack a report](#verifying-images-and-chart).

Outside dry runs, the plan job opens the `Release failed` issue when a script
fails or a decision is missing: no version from `next-version.sh`, or no
`improved` result on a scheduled run. A scheduled run without a release to
rebuild and a push without a shipped change are skipped without failing.
The publication gate in the scan job is separate and still scans
`linux/amd64` and `linux/arm64`.

## Dry runs

[`scripts/release/dry-run.sh`](../scripts/release/dry-run.sh) decides. A run
publishes only on `main`, for a push, the weekly schedule, or a manual run
with `dry-run` unticked. Every other run is a dry run: a manual run with the
default input, any run on another branch, and any unexpected event or input.

A dry run plans as a release would, then runs the `dry-run` job instead of
`build`: on native amd64 and arm64 runners, `make image` builds both images
for the planned ref, pushes them with their SBOMs to a `registry:3` service
of the job, scans them, builds the test image with the chart's Claude Code
pin and runs the image tests and the license check. On amd64, `make e2e`
runs the kind test. The registry, its images and the runner end with the
job. A dry run pushes nothing to GHCR, signs nothing, creates no tag or
release and opens no `Release failed` issue, also when planning fails.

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
vulnerability attestation. Both attestations are attached to the multi-arch
index and describe the amd64 image only. BuildKit attaches build provenance
with `mode=max`.

The vulnerability attestation has the predicate type
`https://cosign.sigstore.dev/attestation/vuln/v1`. Its `scanner.result` is
the Trivy JSON report of fixable HIGH and CRITICAL findings at release time.
`scanner.version` and `scanner.db.version` give the Trivy and database
versions, and `metadata.scanStartedOn` gives the scan time. A report without
findings can omit `Results` or have an empty array. Workflows through
2.4.0 passed raw reports to Cosign. If an older attestation shows
`scanner.result: null`, the scan result is unknown. The publish job checks the signed
payload before it reuses an attestation and after it creates one. When the
payload has no report, the job adds a new attestation.

Set `version` to the exact release you intend to use. This example verifies
all three signatures and the agent image's two attestations:

```bash
version=2.2.1
identity='https://github.com/JanWelker/agent-mooring/.github/workflows/release.yml@refs/heads/main'
issuer='https://token.actions.githubusercontent.com'

cosign verify "ghcr.io/janwelker/agent-mooring:$version" \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer"
cosign verify "ghcr.io/janwelker/agent-mooring-tls-proxy:$version" \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer"
cosign verify "ghcr.io/janwelker/charts/agent-mooring:$version" \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer"

# The SBOM and the vulnerability report
cosign verify-attestation --type spdxjson "ghcr.io/janwelker/agent-mooring:$version" \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer"
cosign verify-attestation --type vuln "ghcr.io/janwelker/agent-mooring:$version" \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer"

# The Trivy report in each vulnerability attestation (null in older releases)
cosign verify-attestation --type vuln "ghcr.io/janwelker/agent-mooring:$version" \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer" 2>/dev/null |
  jq '.payload | @base64d | fromjson | .predicate.scanner.result'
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

A failed run outside dry-run mode opens an issue titled `Release failed`,
or comments on the one already open, with the run link, the trigger and
the failed jobs. The `notify` job decides with `dry-run.sh` itself, so a
dry run whose planning failed opens no issue either.

Re-run the failed jobs from the run page, not the whole workflow: a
re-run of the failed jobs keeps the planned version and the built digests.
Every publish step ([`publish.sh`](../scripts/release/publish.sh)) first
looks up its result (signature, attestation, image tag, chart version,
chart signature, git tag, GitHub release):

- Exists and matches this run: kept. An image tag must point at the run's
  digest, the git tag at the run's commit, and an existing chart version
  must hold the same files as the run's package (contents compared, tar
  timestamps ignored), with this version and both image digests pinned. Only
  then is the chart signed.
- Confirmed absent: created, then looked up again and checked.
- Exists with other content, or the lookup fails: the step stops and
  changes nothing. A failed lookup is usually transient; re-run the failed
  jobs again. A mismatch needs a person: the version is taken by other
  content, and the next push releases the next free patch.

The git tag and the GitHub release come last. A concurrency group runs one
release at a time.

If a run stopped after "Tag the images" and is not re-run (or the commit was
superseded, or the whole workflow was re-run), the next plan finds the image
tag without a git tag. It does not fail on "exists as X, not Y": the version
is taken, and the release goes to the next free patch. The abandoned version has images and perhaps a chart but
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

The [1.0 release](https://github.com/JanWelker/agent-mooring/releases/tag/1.0.0)
introduced the shared version and plain semver tags. If you still use a
0.x chart, follow the [values and volume migration guide](operations.md#moving-a-0x-values-file-to-10).
