# openappa

[OpenAPPA](https://openappa.com) checks tool calls against a policy for the
selected harness. Policies name different tools on each harness. Check
`modules.openappa.policy` before changing harnesses.

## Claude Code

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Installs `appa` (checked against the release's `SHA256SUMS`) to `/usr/local/bin/appa`, runs `appa plugin install claude-code` for the same release in a scratch `HOME`, and exports it with `appa bundle` to `/opt/mooring/plugins/openappa/bundle.tar.gz` (plus `bundle.sha256` and `release`) |
| 2, configure | `configure.sh` | When the release in `~/.config/appa/.appa/appa.toml/active.json` differs from the image's, or `clappa` is missing: `appa plugin install claude-code --from <bundle> --sha256 <hash>`, offline. Then installs `modules.openappa.policy` if `appa describe` reports it loadable (the old policy is kept as `appa.toml.bak`), and adds `/appa-guide/` to the skills clone's `.git/info/exclude` when `skills` is on |
| session | `claude-code`'s `session.sh` | Starts `~/.local/bin/clappa` instead of `claude`, unless the policy was rejected (see [A rejected policy](#a-rejected-policy)) |

OpenAPPA has no Claude Code plugin directory, so it is not linked into
`/run/mooring/plugins`. The install runs `claude mcp add-json` and needs the
fetched Claude Code binary.

## OpenCode

The image extracts the [AppenCode adapter](https://github.com/archestra-ai/OpenAPPA/tree/v0.52.0/integrations/opencode)
and its batteries from the verified bundle. At startup, Mooring checks the
policy with `appa describe --adapter opencode --check`. It uses the adapter's
default on first launch when no policy is supplied. A rejected policy is
handled as described in [A rejected policy](#a-rejected-policy).

The adapter and the `appa` MCP server are registered in the temporary service
config. The policy runtime listens on `127.0.0.1:8789`. Keep this listener
private. Its hooks trust local callers. The managed session waits for the
runtime and stops the server if that runtime exits. MCP tools in the generated
configuration are exposed directly (`codemode: false`) for policy checks.
The default policy refuses the `skill` tool and undeclared MCP tools. To
allow specific skills, take the full contents of
`/opt/mooring/plugins/openappa/marketplace/plugins/opencode/default.appa.toml`
as `modules.openappa.policy` and append rules like these:

```toml
[[policy.tool]]
name = "host/opencode/skill(id:egm-review)"

[[policy.tool]]
name = "host/opencode/skill(id:impeccable)"
```

These rules authorize loading the skills. Their tool calls are still subject
to the policy. Only authorize skill IDs you trust in the project, since a
project can provide its own definition under the same ID.

AppenCode replaces native shell commands with `appa_safebash`. The image
includes the pinned sandbox runtime, bubblewrap, socat and ripgrep. **Shell
commands require unprivileged user namespaces.** Clusters that block these
will refuse sandboxed commands. There is no unsandboxed fallback. The
Claude-specific `clappa` launcher and `/appa-guide` skill are not installed
for OpenCode.

## A rejected policy

Both harnesses handle a `modules.openappa.policy` that does not load in the
same way:

- The policy on the volume is not replaced. The last valid policy stays,
  and so does its `.bak`.
- The module's status is `failed`, and `mooring-status` shows the reason.
- The managed session does not start. The session pane explains why. Claude
  Code starts neither `clappa` nor `claude`. OpenCode starts neither the
  policy runtime nor the server.
- SSH stays available, so you can inspect the policy. A `claude` or `appa`
  that you start yourself uses the last valid policy.

Fix the value and restart the pod. The next start checks the policy again.
The decision is made on every start and kept in `/tmp/mooring/openappa.rejected`.
Each start removes the file before it checks the policy. A check that does
not finish within the configure timeout counts as rejected. When OpenCode
has no chart policy, the same applies to the policy already on the volume.

## Values

| Key | Meaning |
| --- | --- |
| `modules.openappa.enabled` | Turns the module on; needs `claude-code` or `opencode` |
| `modules.openappa.policy` | Root policy (TOML) for the chosen adapter. Empty keeps its existing policy |

## Egress

None at run time.

## State on the PVC

| Path | Content |
| --- | --- |
| `~/.config/appa/` | Policy, batteries and install record |
| `~/.config/appa/opencode/` | OpenCode policy (`appa.toml`), backup and runtime database (`appa.db`) |
| `~/.local/share/appa/` | Runtime and its database |
| `~/.local/bin/clappa` | Launcher |
| `~/.claude/settings.json`, `~/.claude.json`, `~/.claude/skills/appa-guide/` | Hooks, the `appa` MCP server and the skill |

Turning the module off removes the OpenCode registration at the next boot
and leaves the data in place. Remove the Claude Code registration with
`~/.local/share/appa/bin/appa plugin remove claude-code`. Keep the other
harness's policy and data when cleaning up a shared volume.
