# github

A GitHub token for `gh` and for git over HTTPS, plus the git identity of the
token's user.

## What it does

| Phase | Script | Effect |
| --- | --- | --- |
| 2, configure | `configure.sh` | With a token: sets git's credential helper for `github.com` and `gist.github.com` to `/usr/local/bin/gh auth git-credential`; rewritten on every start. Without one: removes it and records `failed` |
| 3, background | `background.sh` | Sets `user.name` and `user.email` (`<id>+<login>@users.noreply.github.com`) from `gh api user` when `user.email` is not set |

`/usr/local/bin/gh` reads `/var/run/secrets/mooring/github/token` through
`mooring-token` on every call, so a rotated token needs no restart. It drops
any inherited `GH_TOKEN`, `GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN` and
`GITHUB_ENTERPRISE_TOKEN`, then sets `GH_TOKEN` and `GITHUB_TOKEN` to the
mounted token; a missing or blank file leaves all four unset. The token is
never written to the PVC or the env file. The `background` sidecar mounts
only this token, because the fragments of `github`, `repos` and `skills`
name it in `backgroundSecrets`.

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
