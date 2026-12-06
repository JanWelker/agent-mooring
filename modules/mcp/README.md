# mcp

User-scope MCP servers for Claude Code, set in the chart.

## What it does

`configure.sh` (phase 2, offline) merges `/etc/mooring/mcp/servers.json`
(`{"mcpServers": {...}}`, rendered from `modules.mcp.servers`) into
`~/.claude.json` before Claude Code starts. It records the names it set in
`~/.claude/mooring-mcp-servers.json`, so a server removed from the chart is
removed from `~/.claude.json` on the next start, while servers you added by
hand stay. If the merge fails, `~/.claude.json` is left unchanged and the
module's status is `failed`.

## Values

| Key | Meaning |
| --- | --- |
| `modules.mcp.enabled` | Turns the module on; needs `claude-code` |
| `modules.mcp.servers` | Map of server name to Claude Code's MCP server definition. Stored in a plain ConfigMap: no secrets in it |
| `modules.mcp.secretEnv` | Names of variables whose values come from the module's Secret (`modules.mcp.secret`); files under `/var/run/secrets/mooring/mcp/`, exported to the Claude Code session only. Use `${NAME}` in `servers`. Default: none |

## Egress

`registry.npmjs.org` (TCP 443), for servers started with `npx`. Add the hosts
your servers reach with `extraEgress`.

## State on the PVC

`~/.claude.json` (`mcpServers`) and `~/.claude/mooring-mcp-servers.json`.
Sessions from 0.x kept the record in `~/.claude/agent-mcp-servers.json`;
delete it. To remove the module's servers, set `modules.mcp.servers: {}` and
restart once before turning the module off.
