# Reconcile the chart's servers with ~/.claude.json (the input). Output:
# {state: the new ~/.claude.json, record: the new managed record, shadowed:
# names whose own definition is set aside}.
#
# $servers[0].mcpServers: the chart's servers ({} releases all of them).
# $prev[0]: the record ~/.claude/mooring-mcp-servers.json, either
# {managed: [names], shadowed: {name: definition}} or, from older images, a
# list of names. A name in `managed` is the chart's. A definition that was in
# ~/.claude.json under a name before the chart took it is kept in `shadowed`
# and put back when the chart drops the name; the chart's definition wins
# while it has the name.
(($prev[0] // []) | if type == "array" then {managed: ., shadowed: {}}
  else {managed: (.managed // []), shadowed: (.shadowed // {})} end) as $rec
| ($servers[0].mcpServers // {}) as $new
| ((.mcpServers // {})
    | with_entries(select(.key as $k | ($rec.managed | index($k)) == null))
    | . + ($rec.shadowed | with_entries(select(.key as $k | $rec.managed | index($k) != null))))
  as $own
| ($own | with_entries(select(.key as $k | $new | has($k)))) as $shadowed
| {state: (.mcpServers = ($own + $new)),
   record: {managed: ($new | keys), shadowed: $shadowed},
   shadowed: ($shadowed | keys)}
