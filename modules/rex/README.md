# rex

[Rex](https://www.superlogical.com/rex) runs the harness session `main`
instead of tmux. Rex clients attach to it over SSH.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Reads the sha256 sums for amd64 and arm64 (glibc builds) from the `SHA256SUMS` of the pinned build commit (`digest`) and writes them with the URLs of that build to `/opt/mooring/modules/rex/fetch.env`. An older pin builds without a matching stable release. The binary is not in the image: Rex publishes no redistribution terms |
| 1, fetch | `mooring-fetch` | Downloads the archive for this architecture, checks its sha256, unpacks `rex`, keeps the archive and links `~/.local/bin/rex`. On later starts it checks the kept archive against the pinned sha256 and `rex` against the archive, and downloads again when either differs |
| 2, configure | `configure.sh` | Runs `rex skill setup --agent claude` or `--agent opencode` for the selected harness when `rex version` works. The first setup enables session naming. Later starts keep the installed choice. If the skill lands in the skills clone, `/rex/` goes in `.git/info/exclude` |
| session | `mooring-session` | `rex server start --restore=false`, then `rex new main` with the harness's `session.sh`; on any Rex failure the session runs in tmux for this start |

To turn session naming off for good, run
`rex skill setup --agent claude --session-naming=false` once; later starts
keep it off.

With [workers](../../docs/workers.md) and their dispatch key, `mooring-session`
adds each worker as a Rex host under its name, once the session runs in Rex,
so `rex -S <name> run -- <command>` works in the session. A host that exists
is left alone. Busy state is the same in Rex and in tmux.

At login without a command, `mooring-shell` prints
`rex attach ssh://agent@<host> main` and opens a shell, because Rex has no
in-terminal attach. The pod's `preStop` hook runs `mooring-session --stop`.

## Values

| Key | Meaning |
| --- | --- |
| `modules.rex.enabled` | Turns the module on |

The version is the image's `module.yaml` pin: `version` and the build
commit `digest`, bumped together by Renovate (`datasource=custom.rex`). An
image built with `MOORING_BAKE=rex` carries the binary and downloads
nothing.

## Egress

`blob.superlogical.com` (TCP 443).

## State on the PVC

| Path | Content |
| --- | --- |
| `~/.local/share/mooring/fetch/rex/<version>/` | The verified binary and its archive (`.archive`); `current` links to it |
| `~/.local/bin/rex` | Link to the binary |
| `~/.claude/skills/rex/`, `~/.claude/settings.json` | Claude Code skill and hook |
| `~/.agents/skills/rex/` | OpenCode skill |

Delete these to remove the module's state; 0.x kept the binary in
`~/.local/share/agent-mooring/rex/`.
