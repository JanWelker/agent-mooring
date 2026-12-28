# syntax=docker/dockerfile:1@sha256:4edf897a3ffa55b89f906fc8cc78afdb3f1834cc9c7083565e611a8a7d5fe99e

# The release workflow passes the version it builds; this default is for local builds.
ARG VERSION=dev

# Wolfi publishes only `latest`; the digest is the pin and Renovate moves it.
FROM cgr.dev/chainguard/wolfi-base:latest@sha256:88a20e2d017bd20cdc0cb3910de603e7bea9512a6c351a8dd3c9df212ab03d73 AS base

# The release workflow passes the build day, so the package layers refresh
# daily instead of staying cached until the base digest moves. wolfi-base pins
# its own packages to exact versions in /etc/apk/world; without the pins the
# upgrade takes the fixes released since the digest. The package names carry
# the Node.js and Python majors; everything else follows Wolfi at build time.
ARG WOLFI_REFRESH

# hadolint ignore=DL3018
RUN sed -i 's/[=~<>].*//' /etc/apk/world \
 && apk upgrade --no-cache \
 && apk add --no-cache \
      actionlint bash bats bubblewrap ca-certificates-bundle coreutils curl gh git gpg gpg-agent \
      helm-docs jq less make nodejs-24 npm \
      openssh-client openssh-keygen openssh-server openssh-sftp-server openssl procps \
      python-3.14 ripgrep rsync shadow shfmt socat tini tmux tzdata util-linux-misc yq \
 && rm -f /etc/ssh/ssh_host_* \
 && install -d -m 0755 /run/sshd \
 && groupadd -g 1000 agent \
 && useradd -u 1000 -g 1000 -m -d /home/agent -s /bin/bash agent \
 && usermod -p '*' agent

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Plain CLIs: tools/install.sh downloads and verifies every tools/*.yaml into
# /out, laid out as under /.
FROM base AS tools
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG TARGETARCH
COPY tools/ /tools/
RUN DESTDIR=/out /tools/install.sh

# Modules: each modules/<name>/install.sh that exists runs here, in name
# order. It writes to /opt/mooring/modules/<name>/, /opt/mooring/plugins/<name>/
# and, for openappa, /usr/local/bin/appa. /export holds what the final image
# takes from this stage: /opt/mooring and /usr/local/bin/appa when present.
FROM base AS modules
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG TARGETARCH
COPY rootfs/usr/local/lib/mooring/lib.sh /usr/local/lib/mooring/lib.sh
COPY modules/ /opt/mooring/modules/
RUN rm -f /opt/mooring/modules/.gitkeep \
 && for script in /opt/mooring/modules/*/install.sh; do \
      [ -e "$script" ] || continue; \
      echo "install: $script"; \
      bash "$script" || exit 1; \
    done \
 && mkdir -p /opt/mooring/modules /opt/mooring/plugins /export/opt /export/usr/local/bin \
 && cp -a /opt/mooring /export/opt/ \
 && if [ -e /usr/local/bin/appa ]; then cp -a /usr/local/bin/appa /export/usr/local/bin/appa; fi

# CI only (--target verify): fetches the pinned software of every module with
# a `fetch` section with the code of the init container, so the pins are
# checked and the binaries can be scanned. Nothing from here is copied into a
# published image. The files land in
# $HOME/.local/share/mooring/fetch/<name>/<version>/, with a `current` link.
# Claude Code's version comes from the chart; pass it as CLAUDE_CODE_VERSION.
FROM modules AS verify-fetch
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG CLAUDE_CODE_VERSION=""
COPY rootfs/ /
RUN set -e; \
    mkdir -p /scratch; \
    if [ ! -x /usr/local/bin/mooring-fetch ]; then \
      echo "mooring-fetch is not in this tree; nothing to verify"; exit 0; \
    fi; \
    list=""; \
    for f in /opt/mooring/modules/*/module.yaml; do \
      if yq -e '.fetch' "$f" >/dev/null 2>&1; then \
        list="$list $(basename "$(dirname "$f")")"; \
      fi; \
    done; \
    export HOME=/scratch MOORING_MODULES="$list"; \
    if [ -n "$CLAUDE_CODE_VERSION" ]; then export MOORING_CLAUDE_CODE_VERSION="$CLAUDE_CODE_VERSION"; fi; \
    mkdir -p "$HOME"; \
    mooring-fetch

# The fetched files alone, so `--target verify --output type=local` exports
# them for scanning. Exporting a whole root filesystem fails on its device
# nodes.
FROM scratch AS verify
COPY --from=verify-fetch /scratch/ /

# MOORING_BAKE: comma-separated modules whose pinned software is fetched at
# build time into /opt/mooring/baked/<name>/ of the image, for clusters
# without access to the vendors. /opt/mooring/baked/<name>/ holds the files of
# one fetched version (the target of `current`, `.complete` included).
# Empty, the default, bakes nothing and creates no /opt/mooring/baked. This
# stage selects the directories with a shell loop, so the final stage needs
# only one unconditional COPY, and it does not depend on `verify`, so builds
# without MOORING_BAKE download nothing.
FROM modules AS bake
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG MOORING_BAKE=""
ARG CLAUDE_CODE_VERSION=""
COPY rootfs/ /
RUN set -e; \
    mkdir -p /out; \
    list="$(printf '%s' "$MOORING_BAKE" | tr ',' ' ')"; \
    case "$list" in *[![:space:]]*) ;; *) exit 0 ;; esac; \
    if [ ! -x /usr/local/bin/mooring-fetch ]; then \
      echo "mooring-fetch is not in this tree; nothing baked"; exit 0; \
    fi; \
    export HOME=/scratch MOORING_MODULES="$list"; \
    if [ -n "$CLAUDE_CODE_VERSION" ]; then export MOORING_CLAUDE_CODE_VERSION="$CLAUDE_CODE_VERSION"; fi; \
    mkdir -p "$HOME"; \
    mooring-fetch; \
    for m in $list; do \
      dir="$HOME/.local/share/mooring/fetch/$m/current"; \
      [ -d "$dir" ] || { echo "no fetched files for $m" >&2; exit 1; }; \
      mkdir -p "/out/mooring/baked/$m"; \
      cp -aL "$dir/." "/out/mooring/baked/$m/"; \
      rm -f "/out/mooring/baked/$m/.archive"; \
    done; \
    chmod -R a+rX,a-w /out/mooring/baked

# The same for the `test` target, which always bakes Claude Code, OpenCode
# and Rex.
FROM modules AS bake-test
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG CLAUDE_CODE_VERSION=""
COPY rootfs/ /
RUN set -e; \
    mkdir -p /out; \
    list="claude-code opencode rex"; \
    if [ ! -x /usr/local/bin/mooring-fetch ]; then \
      echo "mooring-fetch is not in this tree; nothing baked"; exit 0; \
    fi; \
    export HOME=/scratch MOORING_MODULES="$list"; \
    if [ -n "$CLAUDE_CODE_VERSION" ]; then export MOORING_CLAUDE_CODE_VERSION="$CLAUDE_CODE_VERSION"; fi; \
    mkdir -p "$HOME"; \
    mooring-fetch; \
    for m in $list; do \
      dir="$HOME/.local/share/mooring/fetch/$m/current"; \
      [ -d "$dir" ] || { echo "no fetched files for $m" >&2; exit 1; }; \
      mkdir -p "/out/mooring/baked/$m"; \
      cp -aL "$dir/." "/out/mooring/baked/$m/"; \
      rm -f "/out/mooring/baked/$m/.archive"; \
    done; \
    chmod -R a+rX,a-w /out/mooring/baked

FROM --platform=$BUILDPLATFORM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS tls-proxy-build

ARG TARGETOS TARGETARCH
WORKDIR /src
COPY go.mod ./
COPY cmd/ cmd/
RUN CGO_ENABLED=0 GOOS="$TARGETOS" GOARCH="$TARGETARCH" \
    go build -trimpath -ldflags='-s -w' -o /out/tls-proxy ./cmd/tls-proxy

# The chart's TLS sidecar, built with --target tls-proxy: one static binary,
# no shell, so it carries none of the agent image's packages.
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5 AS tls-proxy

LABEL org.opencontainers.image.source="https://github.com/JanWelker/agent-mooring" \
      org.opencontainers.image.description="TLS sidecar of agent-mooring: terminates TLS and forwards to sshd" \
      org.opencontainers.image.licenses="Apache-2.0"

COPY --from=tls-proxy-build /out/tls-proxy /tls-proxy
EXPOSE 2222
ENTRYPOINT ["/tls-proxy"]

# Everything of the agent image except the baked files.
FROM base AS image
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# AppenCode needs the sandbox even on a pod with no registry access.
COPY modules/openappa/sandbox/ /opt/mooring/plugins/openappa/sandbox/
RUN npm ci --prefix /opt/mooring/plugins/openappa/sandbox --ignore-scripts --no-audit --no-fund \
 && npm cache clean --force

ARG VERSION
LABEL org.opencontainers.image.source="https://github.com/JanWelker/agent-mooring" \
      org.opencontainers.image.description="A long-running coding agent behind sshd, configured by modules" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.version="${VERSION}"

# The tools, with argocd at /usr/local/libexec/argocd behind the token wrapper
# of rootfs/, then the modules and plugins, then the runtime scripts.
COPY --from=tools /out/ /
COPY --from=modules /export/ /
COPY rootfs/ /

# Interactive non-login shells (tmux panes) read bash.bashrc, not profile.d.
RUN echo 'if [ -r /etc/profile.d/mooring-env.sh ]; then . /etc/profile.d/mooring-env.sh; fi' >> /etc/bash.bashrc \
 && chmod -R a-w /opt/mooring

# PATH holds the system directories only: the home volume, ~/.local/bin
# included, is writable by the agent. Interactive shells and the harness
# session add ~/.local/bin after them (profile.d, mooring-shell,
# mooring-session).
ENV HOME=/home/agent \
    LANG=C.UTF-8 \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    DISABLE_AUTOUPDATER=1 \
    NPM_CONFIG_PREFIX=/home/agent/.local \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    MOORING_STATE_VERSION=1

USER 1000:1000
WORKDIR /home/agent
EXPOSE 2222 2223

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/mooring-entrypoint"]

# CI only (--target test): the image with Claude Code, OpenCode and Rex baked
# in. It is never pushed.
FROM image AS test
COPY --from=bake-test /out/ /opt/

# The agent image; the last stage, so it is the default target.
FROM image AS final
COPY --from=bake /out/ /opt/
