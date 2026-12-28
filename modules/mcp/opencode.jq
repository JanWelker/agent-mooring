# Convert the chart's portable format without reading any Secret. OpenCode
# expands {env:NAME} at launch, after the harness has exported the values.
def server:
  if .type == "local" or .type == "remote" then .
  elif (.type == "stdio" or .type == null) and (.command | type) == "string" then
    {type: "local", command: ([.command] + (.args // [])), environment: (.env // {})}
  elif .type == "sse" then
    error("OpenCode requires a Streamable HTTP endpoint; use type: http instead of legacy SSE")
  elif (.type == "http" or .type == null) and (.url | type) == "string" then
    {type: "remote", url, headers: (.headers // {})}
    + (if has("oauth") then {oauth}
       elif any((.headers // {}) | keys[]; ascii_downcase == "authorization") then {oauth: false}
       else {} end)
  else error("expected an MCP command or URL")
  end
  | walk(if type == "string" then
      gsub("\\$\\{(?<key>[A-Za-z_][A-Za-z0-9_]*)\\}"; "{env:\(.key)}")
    else . end);

.mcp.servers = ((.mcp.servers // {}) + ($servers[0].mcpServers | map_values(server)))
