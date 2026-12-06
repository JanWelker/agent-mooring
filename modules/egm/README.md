# egm

The [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model)
plugin for Claude Code: review agents and skills for design documents and
code.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Downloads the source archive of the pinned tag, checks it was made from the pinned commit, and unpacks it to `/opt/mooring/plugins/egm/` (read-only) |
| 2, configure | `claude-code`'s `configure.sh` | Links `/run/mooring/plugins/egm` to it; Claude Code loads it as `egm@inline` |

Nothing is installed into the PVC, and nothing is downloaded at run time.
A disabled module has no link, so the plugin is not loaded.

## Values

| Key | Meaning |
| --- | --- |
| `modules.egm.enabled` | Turns the module on; needs `claude-code` |

The version is the image's: `version` and `digest` in `module.yaml`, kept
current by Renovate.

## Egress

None.

## State on the PVC

None. Sessions from 0.x installed EGM from a marketplace; remove that copy
with `claude plugin marketplace remove egm` and `rm ~/.claude/agent-egm`.
