# rex

[Rex](https://www.superlogical.com/rex) runs the harness session `main`
instead of tmux. Rex clients attach to it over SSH.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Checks that Rex's stable release is the pinned `version` and writes the pinned URLs and sha256 sums for amd64 and arm64 (glibc builds) to `/opt/mooring/modules/rex/fetch.env`. The binary is not in the image: Rex publishes no redistribution terms |
| 1, fetch | `mooring-fetch` | Downloads the archive for this architecture, checks its sha256, unpacks `rex`, keeps the archive and links `~/.local/bin/rex`. On later starts it checks the kept archive against the pinned sha256 and `rex` against the archive, and downloads again when either differs |
| 2, configure | `configure.sh` | With `claude-code` enabled and `rex version` working: `rex skill setup --agent claude`, which writes the skill `~/.claude/skills/rex/` and a `SessionStart` hook in `~/.claude/settings.json`. The first setup in a `HOME` passes `--session-naming`, so Claude names the Rex session after its task; later starts run setup without the flag and keep the installed choice. With `skills` enabled, adds `/rex/` to the skills clone's `.git/info/exclude` |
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

The version is the image's `module.yaml` pin, bumped by Renovate
(`datasource=custom.rex`). An image built with `MOORING_BAKE=rex` carries
the binary and downloads nothing.

## Egress

`blob.superlogical.com` (TCP 443).

## State on the PVC

| Path | Content |
| --- | --- |
| `~/.local/share/mooring/fetch/rex/<version>/` | The verified binary and its archive (`.archive`); `current` links to it |
| `~/.local/bin/rex` | Link to the binary |
| `~/.claude/skills/rex/`, `~/.claude/settings.json` | Skill and hook |

Delete these to remove the module's state; 0.x kept the binary in
`~/.local/share/agent-mooring/rex/`.
