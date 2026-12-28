# skills

A shared Agent Skills repository. Put each runbook at `<name>/SKILL.md`
with a `name` and `description` in YAML front matter.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| 3, background | `background.sh` | First start: clones the repository at the ref beside the target and moves it into place; an existing directory that is not a clone is moved to `<path>.local-<timestamp>`. Later starts: switches to a changed ref when the checkout is clean, then `git pull --ff-only`. Never resets or merges |
| session start | `session-start.sh` | `git pull --ff-only` within 10 s at Claude Code's `SessionStart` or on the first prompt of an OpenCode conversation |

Clones use the `gh` wrapper and need the `github` module's token.
The first clone keeps the Rex skill and Claude Code's OpenAPPA guide if
they were installed in that directory and the repository does not supply
them. Their directories go in `.git/info/exclude` so they do not block
a ref switch.

## Values

| Key | Meaning |
| --- | --- |
| `modules.skills.enabled` | Turns the module on; needs `github` |
| `modules.skills.repo` | `owner/name` |
| `modules.skills.ref` | Branch, default `main` |
| `modules.skills.path` | Optional checkout path. Empty selects the directory at startup. |

New OpenCode and SSH-only sessions use `~/.agents/skills`. Claude Code
uses `~/.claude/skills` for native discovery. With an existing home volume,
OpenCode and SSH-only sessions reuse a checkout in `~/.claude/skills` if
there is no checkout in `~/.agents/skills`. OpenCode reads both locations.
No migration is needed. An explicit path always wins; set it to keep using
a particular checkout when switching clients. OpenCode registers a custom
checkout as a skill source and reloads skills after the session update.

## Egress

GitHub: `github.com` (443, 22), `api.github.com`, `*.githubusercontent.com`.

## State on the PVC

The clone at the path, and `<path>.local-<timestamp>` set-asides. Delete them
to remove the module's state.
