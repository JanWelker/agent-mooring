# cmd

## Overview
Go `main` packages of the module `github.com/JanWelker/agent-mooring` ([go.mod](../go.mod)). The Dockerfile's `tls-proxy-build` stage copies this directory and builds `./cmd/tls-proxy` into the TLS sidecar image (`--target tls-proxy`).

## Subdirectories & Boundaries
- tls-proxy: [./tls-proxy/EGM.md](./tls-proxy/EGM.md) - TLS sidecar binary: terminates TLS (min 1.2) on `:TLS_PORT` (default 2222) with a hot-reloaded certificate and forwards each connection as plain TCP to sshd at `SSHD_ADDRESS` (default `127.0.0.1:2223`), capped at `TLS_MAX_CONNECTIONS` in flight. `tls-proxy activator` is the workers' activator: it reads the TLS server name, scales that worker's StatefulSet to one, passes the stream through and scales idle workers to zero.
