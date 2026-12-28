# egm

The [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model)
skills and review agents for design documents and code.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Downloads the source archive of the pinned tag, checks it was made from the pinned commit, and unpacks it to `/opt/mooring/plugins/egm/` (read-only) |
| 2, configure | `claude-code`'s `configure.sh` | Links `/run/mooring/plugins/egm` to it; Claude Code loads it as `egm@inline` |
| 2, configure | `opencode`'s `configure.sh` | Loads the eight skills, matching slash commands and ten subagents generated at build time from EGM's Markdown. The eight reviewers have read and glob permissions; the coordinators can also delegate and write reports subject to your permissions |

Start a review with `/egm-review docs/design.md` in OpenCode or
`/egm:egm-review docs/design.md` in Claude Code.
Use a file path for untrusted material: command arguments can contain shell
expansions. This image targets OpenCode V2; the upstream installer targets
V1. Disabling the module drops the registrations on the next pod start.

## Values

| Key | Meaning |
| --- | --- |
| `modules.egm.enabled` | Turns the module on; needs `claude-code` or `opencode` |

The version is the image's: `version` and `digest` in `module.yaml`, kept
current by Renovate.

## Egress

None.

## State on the PVC

None. Sessions from 0.x installed EGM from a marketplace; remove that copy
with `claude plugin marketplace remove egm` and `rm ~/.claude/agent-egm`.
