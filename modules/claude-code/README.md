# claude-code

The harness module: [Claude Code](https://code.claude.com) runs in the
session `main` with Remote Control, named `mooring-<session>`, and restarts
whenever it exits.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Stores Anthropic's release signing key (`key.asc`), its fingerprint and the stable version at build time (`default-version`) in `/opt/mooring/modules/claude-code/` |
| 1, fetch | `mooring-fetch` | Downloads `manifest.json` and its signature for `modules.claude-code.version`, checks that the signature's primary key is the pinned fingerprint, then checks the binary against the manifest's sha256. On later starts it checks the stored manifest's signature and the cached binary again, and downloads again when either fails |
| 2, configure | `configure.sh` | Links `~/.local/bin/claude`, marks `$HOME` and every repository directory trusted in `~/.claude.json`, writes `~/.claude/CLAUDE.md` from `claudeMd`, links the enabled plugin modules into `/run/mooring/plugins/` and sets `CLAUDE_CODE_PLUGIN_DIRS`. With `mcp` off, removes the MCP servers that module registered earlier (see [mcp](../mcp/README.md#names-in-use-and-turning-the-module-off)) |
| session | `statusline.sh` | Claude Code's status line (the chart's managed-settings default `statusLine`) |
| session | `session.sh` | `claude --remote-control mooring-<session> --continue` in a restart loop with backoff (5 s doubling to 5 min); under `clappa` when `openappa` is enabled; not at all when OpenAPPA rejected the policy on this start (see [openappa](../openappa/README.md#a-rejected-policy)) |

Claude Code is not part of the image, because its license does not allow
redistribution. The binary lives on the PVC; a restart with the same version
does not download it again.

## Status line

The chart sets `statusLine` in the managed settings to
`/opt/mooring/modules/claude-code/statusline.sh`, which prints for example:

```text
Model: Opus 5.5 | Context: 36% | Session: 17% (resets 19:50) | Week: 9% (resets Thu 18:00) | Cost: $3.22
```

A part whose data is absent is left out: the session and week limits exist
only for subscription logins, after the first reply. Times are in the pod's
time zone, UTC unless `TZ` is set with `extraEnv`. Set
`modules.claude-code.settings.statusLine` to use another command. The script
needs only `jq` and does not source the shared library, because Claude Code
runs it on every refresh.

## Hooks with workers

When `workers.names` is set, the managed settings also hold Claude Code hooks
that say whether Claude is working, so a [worker](../../docs/workers.md) is not
stopped as idle while it works:

| Hook | Command |
| --- | --- |
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse` | `mooring-busy start` |
| `Stop`, `Notification`, `SessionEnd` | `mooring-busy stop` |

`mooring-busy` keeps one marker per Claude Code session in
`/tmp/mooring/busy`; a marker nobody refreshed for 3600 seconds is stale. On a
worker, `mooring-keepalive` sends a hold to the activator every 60 seconds
while a marker counts. Only a Claude Code turn counts as busy. Your own
`modules.claude-code.settings.hooks` for these events replace the chart's.

## Values

| Key | Meaning |
| --- | --- |
| `modules.claude-code.enabled` | Turns the module on |
| `modules.claude-code.version` | Version to fetch; Renovate bumps the default |
| `modules.claude-code.signingKeyFingerprint` | Overridden only by tests |
| `modules.claude-code.settings` | Merged into `/etc/claude-code/managed-settings.json` |
| `agentsMd` | Shared session instructions, written to `~/.claude/CLAUDE.md` on start |
| `modules.claude-code.claudeMd` | Optional Claude Code override. `null` uses `agentsMd`, `""` leaves the file alone |

## Default CLAUDE.md

The default `agentsMd` in [`values.yaml`](../../chart/agent-mooring/values.yaml)
points to the project's `AGENTS.md` and skills. It describes when to delegate
and how to choose a model by task. To share custom instructions with OpenCode,
move your text to `agentsMd` and omit `modules.claude-code.claudeMd`.

An explicit `claudeMd` still wins. A nonempty guide replaces the file on
every start, so put edits in the chart values. Empty text leaves any existing
file on the volume in place.

## Egress

`api.anthropic.com`, `claude.ai`, `claude.com`, `platform.claude.com`,
`downloads.claude.ai`, `statsig.anthropic.com`, `mcp-proxy.anthropic.com`,
`code.claude.com`, `raw.githubusercontent.com`, `*.frame.claudeusercontent.com`
and Claude Code's telemetry hosts, all TCP 443.

## State on the PVC

| Path | Content |
| --- | --- |
| `~/.local/share/mooring/fetch/claude-code/<version>/` | The verified binary, the manifest and its signature, checked again on every start; `current` links to it |
| `~/.local/bin/claude` | Link to the binary |
| `~/.claude.json`, `~/.claude/` | Claude Code's own state, login and conversations; trust entries |
| `~/.mooring-hold` | Created by you: `session.sh` stops restarting Claude and leaves a shell |

To remove the module's state, delete `~/.local/share/mooring/fetch/claude-code`
and `~/.local/bin/claude`. `~/.claude*` holds your login and conversations.

## Session

`Ctrl-C` during the restart pause, or `touch ~/.mooring-hold`, leaves a shell
in the pane. Remove the file and run
`/opt/mooring/modules/claude-code/session.sh` to start Claude again.
