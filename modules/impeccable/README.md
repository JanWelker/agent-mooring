# impeccable

[Impeccable](https://github.com/pbakaus/impeccable) adds a frontend design
skill and a local engine for inspecting UI code. Try a design audit with
`/impeccable audit` in OpenCode or `/impeccable:impeccable audit` in Claude
Code.

## Values

Set `modules.impeccable.enabled: true` with either harness. The image build
fetches the pinned commit with git, checks that the source tag names it, and
checks the Linux engine against the SHA-256 in that release. Both skill
launchers share the same binary.
Claude Code loads the upstream inline plugin, including its hooks. These
can scan edited UI files automatically, outside the model's command approval
flow. OpenCode loads the upstream OpenCode skill and a V2 slash command.

## Egress and state

The chart allows `impeccable.style` on TCP 443 for the design catalog.
The engine is available offline. The skill can create project files such
as `DESIGN.md` and keep preferences under `~/.impeccable`. Disabling the
module removes its registration and leaves those files in place.
