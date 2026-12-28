# scripts

## Overview

Scripts that run outside the agent image: in CI, in the release workflow,
and by hand. None of them is copied into the image (`.dockerignore`
excludes `scripts/`), and none sources `rootfs/usr/local/lib/mooring/lib.sh`.
Each is bash with `set -euo pipefail` and documents its usage in its header.

## Interface

| Script | Run by | Purpose |
| --- | --- | --- |
| `check-modules.sh [--docs]` | `make modules` | Checks every `modules/<name>/` against contracts C2 and C4; `--docs` rewrites the tables in `tools/README.md` and `docs/modules.md` [check-modules.sh] |
| `check-licenses.sh <image>` | `make image` | Fails on an SBOM license outside `licenses-allowed.txt` and on `/opt/mooring/baked` in the image [check-licenses.sh] |
| `check-sandbox-audit.sh [--report <json>] [<dir>]` | `make sandbox-audit`, `Sandbox audit` workflow | Fails on an `npm audit` advisory of `modules/openappa/sandbox/package-lock.json` that has no unexpired exception in `audit-exceptions.json`, on an expired exception and on one that matches nothing [check-sandbox-audit.sh] |
| `licenses-allowed.txt` | `check-licenses.sh` | SPDX identifiers or exact `package version license` entries, one per line |
| `fetch-release-asset.sh <repo> <tag> <asset> [<dir>]` | CI and release workflows | Downloads a GitHub release asset to `<dir>` (default `$RUNNER_TEMP`) and checks GitHub's recorded SHA-256 digest; prints the path [fetch-release-asset.sh] |
| `release/dry-run.sh` | release workflow, `plan` and `notify` | `dry-run=false` only on `refs/heads/main` for push, schedule or a dispatch with input `false`; `dry-run=true` otherwise [release/dry-run.sh] |
| `release/next-version.sh push\|schedule` | release workflow | Version to release or `skip`; the last release is the highest tag whose image `cosign verify` accepts [release/next-version.sh] |
| `release/cve-improved.sh <image> <last>` | release workflow, weekly | Whether a rebuild has fewer fixable HIGH and CRITICAL findings than the published image, both scanned now [release/cve-improved.sh] |
| `release/vuln-report.sh check\|count\|predicate <report>`, `verify <ref> [<report>]` | release workflow | Checks a Trivy JSON report, wraps it in Cosign's `vuln` predicate, verifies an attested one [release/vuln-report.sh] |
| `release/publish.sh <step> ...` | release workflow, publish job | Signs, attests, tags the images, pushes the chart, pushes the git tag and creates the GitHub release, each keeping a matching existing result [release/publish.sh] |
| `release/registry.sh` | sourced by next-version, vuln-report and publish | Lookups that distinguish confirmed absence (1) from a failed lookup (3) [release/registry.sh] |
| `release/package-diff.sh <image> <last>` | release workflow | Package changes between SBOMs, for the notes [release/package-diff.sh] |
| `release/open-issue.sh <url> <trigger> <jobs>` | release workflow | Opens or updates the "Release failed" issue [release/open-issue.sh] |
| `release/delete-old-tags.sh [--apply]` | maintainer, once | Deletes the 0.x tags and releases [release/delete-old-tags.sh] |
| `spikes/inline-plugins.sh` | maintainer, by hand | The plugin measurements behind the 1.0 design [spikes/inline-plugins.sh] |

Exit status: 0 on success, 1 on a finding or failure, 2 on a usage error.

`check-modules.sh` reads `ROOT` (default: the repository root) and needs
`helm`, `yq` and `jq` (`--docs`: `yq`). It renders each fragment in
`chart/agent-mooring/modules/` with `helm` and compares `kind`, `requires`,
`fetch` and `background` with `module.yaml`. No modules, no
`chart/agent-mooring/modules/`, a fragment that does not render (helm's
error is printed) and, with `--docs`, a missing `tools/README.md` or
`docs/modules.md` are findings.

## Invariants

- `check-sandbox-audit.sh` matches an exception by advisory ID, package and
  exact locked version. A version bump, a past expiry date or a resolved
  advisory fails the check [check-sandbox-audit.sh].
- `check-modules.sh --docs` reproduces `tools/README.md` and
  `docs/modules.md` byte for byte when no pin or module changed; `make
  modules` fails on a difference [check-modules.sh:docs].
- `check-modules.sh` rejects `curl`, `wget`, `git clone`, `gh repo clone`,
  `npm` and `apk` outside comments in any `configure.sh`, because phase 2 is
  offline [check-modules.sh:check_files].
- A `vuln` attestation counts only when its signed payload's
  `predicate.scanner.result` is a Trivy JSON report (SchemaVersion 2);
  `cosign attest --type vuln` gets the predicate from `vuln-report.sh
  predicate`, never the raw report [release/vuln-report.sh:verify].
- `cve-improved.sh` compares two scans made with one Trivy database, one
  platform and the same filters, and never reads the attestation
  [release/cve-improved.sh:main].
- Release lookups are tri-state: exists, confirmed absent (the registry's
  "not found" or cosign's "no signatures found"), failed. `next-version.sh`
  and `publish.sh` stop on a failed lookup; they never treat it as absent
  [release/registry.sh].
- `publish.sh` never moves an existing image tag, chart version or git tag:
  each must already match the run's digest, package contents (ignoring tar
  timestamps), version, image pins or commit [release/publish.sh].
- `next-version.sh` prints a version above the last release
  [release/next-version.sh:bumped_version].
- `release/dry-run.sh` fails closed: an empty or unknown event, ref or input
  is a dry run [release/dry-run.sh:decide].
- `release/next-version.sh` counts no path as shipped that
  `chart/agent-mooring/.helmignore` keeps out of the chart package
  [release/next-version.sh:is_shipped].
- `check-licenses.sh` counts packages without a license (`NOASSERTION`) but
  does not fail on them; `X WITH exception` counts as `X`
  [check-licenses.sh:satisfied].
