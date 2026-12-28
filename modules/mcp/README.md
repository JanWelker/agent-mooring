# mcp

MCP servers for Claude Code and OpenCode, set in the chart.

## What it does

`configure.sh` (phase 2, offline) merges `/etc/mooring/mcp/servers.json`
(`{"mcpServers": {...}}`, rendered from `modules.mcp.servers`) into
`~/.claude.json` before Claude Code starts. It records the names it set in
`~/.claude/mooring-mcp-servers.json`, so a server removed from the chart is
removed from `~/.claude.json` on the next start, while servers you added by
hand stay. If the merge fails, `~/.claude.json` is left unchanged and the
module's status is `failed`.

For OpenCode the same file adds entries to `mcp.servers` in the temporary
service configuration. Use `command`, `args` and `env` for a local server,
or `url` and `headers` for Streamable HTTP (`type: http`). OpenCode cannot
connect to a legacy SSE-only endpoint. The module converts `${NAME}` to
OpenCode's `{env:NAME}` before launch. An `Authorization` header turns off
automatic OAuth unless you explicitly set `oauth`. Restart the pod after
rotating a credential.

## Values

| Key | Meaning |
| --- | --- |
| `modules.mcp.enabled` | Turns the module on; needs `claude-code` or `opencode` |
| `modules.mcp.servers` | Map of server name to MCP server definition. Stored in a plain ConfigMap: no secrets in it. The name `appa` is reserved when `modules.openappa` is on |
| `modules.mcp.secretEnv` | Variables from the module's Secret (`modules.mcp.secret`); files under `/var/run/secrets/mooring/mcp/`, exported to the harness at launch. Use `${NAME}` in `servers`. A name may not be one the chart or another module sets, start with `MOORING_` or be in `extraEnv`. Default: none |

## Egress

`registry.npmjs.org` (TCP 443), for servers started with `npx`. Add the hosts
your servers reach with `extraEgress`.

## State on the PVC

OpenCode registrations disappear on the next pod start when removed from
the chart. Claude Code uses `~/.claude.json` (`mcpServers`) and
`~/.claude/mooring-mcp-servers.json`.
Sessions from 0.x kept the record in `~/.claude/agent-mcp-servers.json`;
delete it. To remove the module's servers, set `modules.mcp.servers: {}` and
restart once before turning the module off.
