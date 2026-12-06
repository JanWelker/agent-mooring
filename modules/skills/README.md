# skills

A shared skills repository, cloned into `~/.claude/skills` (or another path)
and kept current, so every session has the same Claude Code skills.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| 3, background | `background.sh` | First start: clones the repository at the ref beside the target and moves it into place; an existing directory that is not a clone is moved to `<path>.local-<timestamp>`. Later starts: switches to a changed ref when the checkout is clean, then `git pull --ff-only`. Never resets or merges |
| session start | `session-start.sh` | `git pull --ff-only` within 10 s whenever a Claude Code session starts |

Clones use the `gh` wrapper and need the `github` module's token.
`openappa` and `rex` add their skill directories to the clone's
`.git/info/exclude`, so they do not block a ref switch.

## Values

| Key | Meaning |
| --- | --- |
| `modules.skills.enabled` | Turns the module on; needs `github` |
| `modules.skills.repo` | `owner/name` |
| `modules.skills.ref` | Branch, default `main` |
| `modules.skills.path` | Target, default `~/.claude/skills` |

## Egress

GitHub: `github.com` (443, 22), `api.github.com`, `*.githubusercontent.com`.

## State on the PVC

The clone at the path, and `<path>.local-<timestamp>` set-asides. Delete them
to remove the module's state.
