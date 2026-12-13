# Tools

Plain command-line tools in the agent image are not modules. Each is one file
`tools/<name>.yaml`. `tools/install.sh` downloads, verifies and installs all of
them in the `tools` stage of the Dockerfile. `yq` is not listed: it comes from
Wolfi's `yq` package and is used by `tools/install.sh` and by the runtime
scripts. The development tools `shfmt`, `bats`, `make`, `actionlint`,
`helm-docs` and `column` are Wolfi packages too. `appa` is installed by the `openappa` module.

## Installed tools

<!-- tools:begin -->
| Tool | Pin | Verify | Install path |
| --- | --- | --- | --- |
| `argocd` | [`argocd.yaml`](argocd.yaml) | checksums-txt | `/usr/local/libexec/argocd` |
| `bao` | [`bao.yaml`](bao.yaml) | checksums-txt | `/usr/local/bin/bao` |
| `cilium` | [`cilium.yaml`](cilium.yaml) | sha256-file | `/usr/local/bin/cilium` |
| `git-cliff` | [`git-cliff.yaml`](git-cliff.yaml) | sha512-file | `/usr/local/bin/git-cliff` |
| `hadolint` | [`hadolint.yaml`](hadolint.yaml) | checksums-txt | `/usr/local/bin/hadolint` |
| `helm` | [`helm.yaml`](helm.yaml) | sha256-file | `/usr/local/bin/helm` |
| `kubeconform` | [`kubeconform.yaml`](kubeconform.yaml) | checksums-txt | `/usr/local/bin/kubeconform` |
| `kubectl` | [`kubectl.yaml`](kubectl.yaml) | sha256-file | `/usr/local/bin/kubectl` |
<!-- tools:end -->

The table is generated from `tools/*.yaml` by `scripts/check-modules.sh --docs`.
Do not edit it by hand. It holds no versions, so a version bump does not
change it: the pinned version is in each tool's file.

## Add a tool

Create `tools/<name>.yaml`. Nothing else changes: the Dockerfile and the
installer pick it up, Renovate keeps the version current, and CI runs
`<name> --version`.

```yaml
# renovate: datasource=github-releases depName=owner/repo
version: 1.2.3
url: https://github.com/owner/repo/releases/download/v{version}/tool-linux-{arch}.tar.gz
arch: {amd64: amd64, arm64: arm64}
verify:
  method: checksums-txt
  url: https://github.com/owner/repo/releases/download/v{version}/checksums.txt
extract: tool
```

## File format

| Field | Meaning |
| --- | --- |
| `version` | Pinned version without a leading `v`. The line above is `# renovate: datasource=… depName=…` |
| `url` | Download URL template; `{version}` and `{arch}` are replaced |
| `arch` | Docker architecture (`amd64`, `arm64`) to the vendor's name, for example `{amd64: x86_64, arm64: aarch64}` |
| `verify` | How the download is checked; see below. The checksum or signature is fetched over HTTPS at build time, so the repository holds no hashes |
| `extract` | Path of the binary inside a `.tar.gz` archive; `{version}` and `{arch}` are replaced. Absent for a bare binary |
| `install` | Target path; default `/usr/local/bin/<name>`. argocd uses `/usr/local/libexec/argocd` |

`verify.method` is one of:

| Method | Other keys | Check |
| --- | --- | --- |
| `sha256-file` | `url` | The first field of the file at `url` equals the sha256 of the download. Works for a bare hash and for `<hash>  <name>` |
| `sha512-file` | `url` | As `sha256-file`, with sha512 |
| `checksums-txt` | `url`, `file` | The file at `url` lists `<hash>  <file>`; `file` defaults to the download's file name |
| `gpg` | `url`, `key`, `fingerprint` | The detached signature at `url` is valid for the download, made by the key with the primary fingerprint, imported from `key` |

Any mismatch, missing file or failed download fails the build.

## Run the installer

```sh
DESTDIR=/tmp/root TARGETARCH=amd64 tools/install.sh [name ...]
```

`TARGETARCH` defaults to the host's. `TOOLS_DIR` selects another directory of
`*.yaml` files. The installer needs `bash`, `curl`, `yq` (mikefarah v4),
`tar`, `sha256sum` and, for `gpg` pins, `gpg`.
