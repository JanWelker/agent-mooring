# Security policy

## Reporting a vulnerability

Report vulnerabilities through GitHub's private vulnerability reporting:
open the repository's **Security** tab and choose **Report a vulnerability**,
or go to
<https://github.com/JanWelker/agent-mooring/security/advisories/new>.

Do not open a public issue or pull request for a vulnerability.

Please include:

- what the problem is and which component it is in (image, chart, a module,
  the TLS sidecar, the release workflow);
- the version, from `helm list` or the image tag;
- steps to reproduce, and what an attacker gains.

You get an answer within a few days. This is a project maintained by one
person, so there is no service level. A confirmed problem is fixed in a new
release and credited in the advisory, unless you prefer otherwise.

## Supported versions

Only the latest release gets fixes. Releases are made on every change that
ships, and weekly for base package fixes, so upgrading to the latest version
is the way to get a fix. See [Releases](docs/release.md).

## Scope

In scope: the container images, the Helm chart, the module and runtime scripts,
the TLS sidecar and the release workflow.

Out of scope: weaknesses in Claude Code, OpenCode, Rex, OpenAPPA or another upstream
project (report those upstream), and the limits that
[docs/security.md](docs/security.md) already describes, such as the deny
rules being a guard and not a boundary.

## No bounty

There is no bug bounty.
