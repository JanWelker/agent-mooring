# agent-mooring

Read the [architecture and invariants](EGM.md), then the `EGM.md` for the
directory you are changing. These are Markdown contracts; they can be read
without a plugin. Update the relevant contract with any interface change.

Work from the repository root. [CONTRIBUTING.md](CONTRIBUTING.md) lists
the checks, test isolation requirements and release rules. Run `make docs`
after changing module descriptions or chart values. Keep client-specific
settings in their module. Shared integrations must work with either client
and in an SSH-only session.
