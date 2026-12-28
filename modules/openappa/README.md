# openappa

[OpenAPPA](https://openappa.com) checks tool calls against a policy for the
selected harness. Policies name different tools on each harness. Check
`modules.openappa.policy` before changing harnesses.

## Claude Code

| Phase | Script | Effect |
| --- | --- | --- |
| build | `install.sh` | Installs `appa` (checked against the release's `SHA256SUMS`) to `/usr/local/bin/appa`, runs `appa plugin install claude-code` for the same release in a scratch `HOME`, and exports it with `appa bundle` to `/opt/mooring/plugins/openappa/bundle.tar.gz` (plus `bundle.sha256` and `release`) |
| 2, configure | `configure.sh` | When the release in `~/.config/appa/.appa/appa.toml/active.json` differs from the image's, or `clappa` is missing: `appa plugin install claude-code --from <bundle> --sha256 <hash>`, offline. Then installs `modules.openappa.policy` if `appa describe` reports it loadable (the old policy is kept as `appa.toml.bak`), and adds `/appa-guide/` to the skills clone's `.git/info/exclude` when `skills` is on |
| session | `claude-code`'s `session.sh` | Starts `~/.local/bin/clappa` instead of `claude` |

OpenAPPA has no Claude Code plugin directory, so it is not linked into
`/run/mooring/plugins`. The install runs `claude mcp add-json` and needs the
fetched Claude Code binary.

## OpenCode

The image extracts the [AppenCode adapter](https://github.com/archestra-ai/OpenAPPA/tree/v0.52.0/integrations/opencode)
and its batteries from the verified bundle. At startup, Mooring checks the
policy with `appa describe --adapter opencode --check`. It uses the adapter's
default on first launch when no policy is supplied. A rejected policy leaves
the previous file intact and stops the managed session from starting.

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

## Sandbox advisories

`sandbox/package-lock.json` pins the sandbox runtime and its dependencies for
the image. The `Sandbox audit` workflow, or `make sandbox-audit` locally,
runs `npm audit` on that lockfile and fails on every advisory that
`sandbox/audit-exceptions.json` does not except. It runs when the sandbox
changes and every Monday, because advisories appear after a commit. A failure
reads `FAIL: <GHSA> <package>@<version>`. Fix it in this order:

1. Update within the ranges the runtime allows, in a copy first:
   `npm update <package> --package-lock-only` in `modules/openappa/sandbox`,
   then `make sandbox-audit`. Renovate normally proposes this.
2. If no compatible release is fixed, add an exception to
   `audit-exceptions.json`: the advisory id, package, exact locked version,
   a reason that names the affected input paths, and an `expires` date no more
   than a quarter away.
3. An exception fails the check once its date passes, its version changes or
   the advisory no longer applies. Delete the entry then; do not extend the
   date without a new assessment. Retiring one needs no other change.

`GHSA-mrhx-c7xc-m3w5` (zod, high) is excepted until 2027-03-31:

- **Affected code.** The advisory is for Zod 4's array parser
  (`handleArrayResult` in `zod/v4/core`), which collects an issue for every
  failing element. The runtime imports only `zod/v3`, which has a different
  array implementation, so that code never loads. The advisory database lists
  every version before 4.6.6, so the lockfile's 3.25.76 is flagged although
  Zod 3 has no patched release.
- **Input paths.** The runtime validates two inputs with Zod arrays: its
  settings file (`loadConfig`, written by Mooring and the adapter) and the
  messages of the external request decider on a local socket. Both are local
  inputs from Mooring or the adapter, not a network service's request body.
- **Update.** `@anthropic-ai/sandbox-runtime` 0.0.84, the latest, still
  requires `zod ^3.25`, so no compatible update exists. Forcing Zod 4.6.7 with
  an npm `override` installs, passes `npm audit` and loads, and the runtime
  names `zod/v3` under Zod 4 as supported. It is a major version nobody has
  tested with the sandbox, so it is not applied. To adopt it, test shell
  commands through the AppenCode adapter in the `test` image first.
- **Retire** when a runtime release depends on `zod >=4.6.6`: Renovate bumps
  `package.json`, then delete the entry.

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
