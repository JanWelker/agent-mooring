# Reviewers only read and glob. The two coordinators also delegate and
# write reports; leave their permissions subject to the user's own rules.
def reviewer:
  [
    {action: "*", resource: "*", effect: "deny"},
    {action: "external_directory", resource: "\($root)/*", effect: "allow"},
    {action: "read", resource: "*", effect: "allow"},
    {action: "read", resource: "*.env*", effect: "deny"},
    {action: "read", resource: "mcp:*", effect: "deny"},
    {action: "glob", resource: "*", effect: "allow"}
  ];

{
  skills: ["\($root)/skills"],
  commands: ($skills | map({
    key: .name,
    value: {
      description,
      template: "Call skill({ id: \"\(.name)\" }) and follow its instructions. Resolve agents, resources and docs from \($root) and references from \($root)/skills/\(.name). Delegate to fresh named reviewer subagents with absolute paths and no parent history. If nesting is unavailable, dispatch directly and synthesize in the parent. Stop on missing reviewers, reads or approvals. Never simulate a reviewer.\nRequest: $ARGUMENTS"
    }
  }) | from_entries),
  agents: ($agents | map({
    key: .name,
    value: ({
      mode: "subagent",
      description,
      system: "Resolve bundled EGM paths from \($root).\n\(.body)"
    } + if .name == "egm-bootstrap-orchestrator" or .name == "egm-synthesizer"
        then {} else {permissions: reviewer} end)
  }) | from_entries)
}
