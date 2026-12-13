# Documentation

This is the map of the agent-mooring documentation. Start with the README for
the quick start, then pick the page that matches what you want to do.

## I want to

| Goal | Read |
| --- | --- |
| Try it on a cluster | [README](../README.md) |
| Know what runs in the pod and in which order | [Architecture](architecture.md) |
| Turn a feature on, or write a new one | [Modules](modules.md) |
| Find out why a module failed, upgrade, back up or move from 0.x | [Operations](operations.md) |
| Spread parallel work over more pods | [Workers](workers.md) |
| Judge the risk, or decide what to restrict | [Security](security.md) |
| Look up a chart value | [Values](values.md) |
| See how a release is made, or verify one | [Releases](release.md) |
| Understand a word | [Glossary](glossary.md) |
| Send a change | [Contributing](../CONTRIBUTING.md) |
| Report a vulnerability | [Security policy](../SECURITY.md) |

## Pages

- [Architecture](architecture.md): the pod's containers, the three start-up
  phases, the workers' objects and the image's build stages, with diagrams.
- [Modules](modules.md): the table of modules, generated from the
  manifests, and a short guide to writing one. Each module's directory under
  [`modules/`](../modules/) has its own README with values, egress and the
  state it leaves on the volume.
- [Operations](operations.md): `mooring-status`, logs per container,
  upgrades and the state version, volume snapshots, an offline mirror,
  baking software into the image, token rotation, workers and the time zone, plus the
  table that maps 0.x chart values to 1.0.
- [Workers](workers.md): extra pods of a session that sleep until used, the
  activator that wakes them, and how to dispatch work to them.
- [Security](security.md): the threat model, the controls and their limits.
- [Values](values.md): every chart value with its default, generated from
  `values.yaml`.
- [Releases](release.md): the release workflow, version rules and how to
  verify signatures.
- [Glossary](glossary.md): session, module, harness, plugin, integration,
  runtime, tool, phase, empty pod, fragment, worker, activator and hold.

## Conventions

- Commands run on your workstation with `kubectl` access to the namespace,
  unless the text says "in the pod".
- `<session>` stands for the `session` value. The pod is
  `mooring-<session>-0`.
- Time stamps in status files are UTC.
