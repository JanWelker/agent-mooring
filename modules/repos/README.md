# repos

The repositories the agent works on, cloned once into the PVC.

## What it does

`background.sh` (phase 3) runs `gh repo clone <repo> <path>` for each entry
whose path does not exist yet. It never pulls, resets or replaces an
existing directory: the clones are yours and the agent's. A failed clone is
reported in `mooring-status` and retried at the next pod start.

The harness session waits up to 120 s for this step, then starts in the
single cloned repository, or in `$HOME` when there are several. The
`claude-code` module marks every path trusted, whether it is cloned yet or
not.

## Values

| Key | Meaning |
| --- | --- |
| `modules.repos.enabled` | Turns the module on; needs `github` |
| `modules.repos.list` | List of `{repo, path?}`; `repo` is `owner/name`, `path` defaults to `~/<name>` |

The chart passes the list as `MOORING_REPOS`, one `owner/name` or
`owner/name@path` per line.

## Egress

GitHub: `github.com` (443, 22), `api.github.com`, `*.githubusercontent.com`.

## State on the PVC

The clones. Turning the module off leaves them; delete them by hand.
