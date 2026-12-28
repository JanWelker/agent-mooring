# agent-mooring documentation

**First session?** Follow the [quick start](../README.md#quick-start) to
install the chart and test SSH. You can start with a shell, run
[Claude Code](../README.md#run-claude-code) in the pod, or connect a client
to the [OpenCode server](../README.md#run-the-opencode-server).

**Already running?** Jump to [status and logs](operations.md#status-and-logs),
the [chart values](values.md) or the [glossary](glossary.md).

## Set up a session

| Task | Guide |
| --- | --- |
| Choose how to reach the pod | [Port forward, LoadBalancer or Gateway](connect.md) |
| Give the agent a checkout | [Clone a GitHub repository](modules.md#clone-a-github-repository) |
| Add plugins, integrations or Rex | [Module dependencies and settings](modules.md) |
| Decide what the agent can access | [Tokens](security.md#tokens), [network policy](security.md#network-policy) and [RBAC](security.md#rbac) |
| Run parallel jobs in separate pods | [Set up workers](workers.md#set-up) and [dispatch work](workers.md#dispatch-from-the-session) |
| See a complete values file | [Homelab example](../examples/homelab-values.yaml) with Cilium, Gateway API, cert-manager and External Secrets |

## Operate and troubleshoot

| Symptom or task | Where to start |
| --- | --- |
| The pod is stuck in `Init`, or SSH works but the agent doesn't | [Find the failing step](operations.md#status-and-logs) |
| A worker won't wake or stops too soon | [Worker troubleshooting](workers.md#troubleshooting) |
| The cluster can't reach a download host | [Mirror or bake the binaries](operations.md#offline-mirror-and-baking) |
| A credential is expiring | [Rotate a token](operations.md#token-rotation) or [replace SSH host keys](operations.md#ssh-host-keys-from-a-secret) |
| Change the chart or image version | [Verify signatures](release.md#verifying-images-and-chart), [take a snapshot](operations.md#volume-snapshots), then [upgrade](operations.md#upgrades-and-the-state-version) |
| Reuse a 0.x installation | [Map the old values and volume](operations.md#moving-a-0x-values-file-to-10) |

## Understand or change the project

- [Architecture](architecture.md): follow [start-up](architecture.md#start-up-phases),
  see [what survives a restart](architecture.md#where-state-lives) or trace
  the [image build](architecture.md#the-image).
- [Security](security.md): review the trust boundaries and the limits of
  each control. [Report a vulnerability privately](../SECURITY.md).
- [Contributing](../CONTRIBUTING.md): run the checks, [write a module](modules.md#write-a-module)
  or [add a CLI tool](../CONTRIBUTING.md#add-a-tool).
- [Releases](release.md): see which changes trigger a release and how the
  workflow tests, signs and publishes it.

## Reading the examples

Run commands on your workstation in the release namespace unless the guide
says “in the pod”. Replace angle brackets and their contents before running
a command. Status files use UTC.

| Placeholder | Meaning | Quick start |
| --- | --- | --- |
| `<release>` | Name passed to Helm | `demo` |
| `<session>` | `session` in `values.yaml`; determines resource names | `demo` |
| `mooring-<session>` | StatefulSet, Service and default home volume claim | `mooring-demo` |
| `mooring-<session>-0` | Session pod | `mooring-demo-0` |
