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
An existing checkout is always reused instead of cloning a second one: if
Claude Code is enabled and only `~/.agents/skills` holds a checkout, that
checkout stays the managed one and its skills are linked into
`~/.claude/skills` (only missing names; your own and the Rex and OpenAPPA
skills are never replaced). No migration is needed. An explicit path always wins; set it to keep using
a particular checkout when switching clients. OpenCode registers a custom
checkout as a skill source and reloads skills after the session update.

## Checkout identity

Before each refresh (the background step and the session start) the module
checks that `origin` is `modules.skills.repo` and that the checkout is on
`modules.skills.ref`. A checkout of another repository is not fetched,
pulled, switched or moved: the step fails and `mooring-status` and the
session start say so. To keep it, set `modules.skills.repo` to its
repository; to replace it, `mv` it aside and the next start clones the
configured one. A clean checkout on another branch is switched to the ref;
one with local changes stays where it is.

## Egress

GitHub: `github.com` (443, 22), `api.github.com`, `*.githubusercontent.com`.

## State on the PVC

The clone at the path, and `<path>.local-<timestamp>` set-asides. Delete them
to remove the module's state.
