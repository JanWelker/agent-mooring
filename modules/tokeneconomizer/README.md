# tokeneconomizer

[TokenEconomizer](https://github.com/microsoft/TokenEconomizer) tracks
usage by repository and can intervene when an agent repeats a failing
action. The plugin can make additional model calls through your account.
Review [what it sends](https://github.com/microsoft/TokenEconomizer/blob/main/plugin/README.md#model-calls-and-api-keys)
before enabling it. Learning repository facts is off by default.

## Values

Set `modules.tokeneconomizer.enabled: true` with either harness. The image
build fetches the pinned commit with git, checks that upstream `main`
contains it, and builds upstream's self-contained Python bundle. Claude Code loads the inline plugin and its hooks. OpenCode loads
the experimental V2 adapter, which does not support tool pruning.

Check usage in the repository with `/tokeneconomizer:status` in Claude Code
or `/tokeneconomizer/status` in OpenCode. For a local check without a model
turn, run `/opt/mooring/plugins/tokeneconomizer/scripts/te --host opencode status`
or use `--host claude`.

## Egress and state

The module grants no extra network access. It uses the harness's provider.
State, including session data and any learned facts, lives under
`~/.tokeneconomizer` on the home volume. Disabling the module stops its
hooks on the next pod start. Remove that directory to discard its data.
