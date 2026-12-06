# openappa

[OpenAPPA](https://openappa.com) enforces a tool-use policy on Claude Code
through hooks. With the module on, the session runs under `clappa`, which
turns the hooks on; without `clappa` the session does not start
unprotected.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Installs `appa` (checked against the release's `SHA256SUMS`) to `/usr/local/bin/appa`, runs `appa plugin install claude-code` for the same release in a scratch `HOME`, and exports it with `appa bundle` to `/opt/mooring/plugins/openappa/bundle.tar.gz` (plus `bundle.sha256` and `release`) |
| 2, configure | `configure.sh` | When the release in `~/.config/appa/.appa/appa.toml/active.json` differs from the image's, or `clappa` is missing: `appa plugin install claude-code --from <bundle> --sha256 <hash>`, offline. Then installs `modules.openappa.policy` if `appa describe` reports it loadable (the old policy is kept as `appa.toml.bak`), and adds `/appa-guide/` to the skills clone's `.git/info/exclude` when `skills` is on |
| session | `claude-code`'s `session.sh` | Starts `~/.local/bin/clappa` instead of `claude` |

OpenAPPA has no Claude Code plugin directory, so it is not linked into
`/run/mooring/plugins`. The install runs `claude mcp add-json` and needs the
fetched Claude Code binary.

## Values

| Key | Meaning |
| --- | --- |
| `modules.openappa.enabled` | Turns the module on; needs `claude-code` |
| `modules.openappa.policy` | Policy file (TOML) that replaces `~/.config/appa/appa.toml`; empty keeps the current one |

## Egress

None at run time.

## State on the PVC

| Path | Content |
| --- | --- |
| `~/.config/appa/` | Policy, batteries and install record |
| `~/.local/share/appa/` | Runtime and its database |
| `~/.local/bin/clappa` | Launcher |
| `~/.claude/settings.json`, `~/.claude.json`, `~/.claude/skills/appa-guide/` | Hooks, the `appa` MCP server and the skill |

Turning the module off does not remove these. To remove the registration:
`~/.local/share/appa/bin/appa plugin remove claude-code`; then delete
`~/.config/appa` and `~/.local/share/appa` to drop policy and data.
