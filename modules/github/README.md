# github

A GitHub token for `gh` and for git over HTTPS, plus the git identity of the
token's user.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| 2, configure | `configure.sh` | With a token: sets git's credential helper for `github.com` and `gist.github.com` to `/usr/local/bin/gh auth git-credential`; rewritten on every start. Without one: removes it and records `failed` |
| 3, background | `background.sh` | Sets `user.name` and `user.email` (`<id>+<login>@users.noreply.github.com`) from `gh api user` when `user.email` is not set |

`/usr/local/bin/gh` reads `/var/run/secrets/mooring/github/token` through
`mooring-token` on every call, so a rotated token needs no restart, and
drops an inherited `GH_TOKEN` when the file is gone. The token is never
written to the PVC or the env file.

## Values

| Key | Meaning |
| --- | --- |
| `modules.github.enabled` | Turns the module on |
| `modules.github.secret.name`, `.key`, `.remoteKey` | Where the token comes from (`existingSecret` or `externalSecrets`) |

`repos` and `skills` need this module.

## Egress

`github.com` (443, 22), `api.github.com`, `*.githubusercontent.com`,
`ghcr.io`, `pkg-containers.githubusercontent.com`.

## State on the PVC

`~/.gitconfig`: the credential helper and the identity. Remove them with
`git config --global --unset-all credential.https://github.com.helper` (and
the same for `gist.github.com`).
