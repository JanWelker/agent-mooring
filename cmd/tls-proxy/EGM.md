# tls-proxy

## Overview

`tls-proxy` is the TLS sidecar binary (`package main`). It terminates TLS on a
public port (default `:2222`) using the session's certificate and forwards each
connection as plain TCP to sshd on loopback (default `127.0.0.1:2223`). It
re-reads the certificate files on a fixed interval. A cert-manager renewal
therefore reaches the next handshake without a restart. It also caps the number
of connections in flight, because the listener is public and each handshake
uses memory before any authentication happens. `tls-proxy probe` is the
liveness check of the chart's `tls` sidecar.

## Interface

This is a command, not a library: none of its symbols are exported. Its
contract is its environment configuration, its network behaviour and one
argument: `tls-proxy probe` completes a TLS handshake with `127.0.0.1:TLS_PORT`
within 5 seconds and exits 0, or logs the error and exits 1. It loads no
certificate and does not verify the server's [main.go:main, main.go:probe].

| Environment variable | Default | Meaning |
| --- | --- | --- |
| `TLS_CERT` | `/tls/tls.crt` | PEM certificate file [main.go:main] |
| `TLS_KEY` | `/tls/tls.key` | PEM private key file [main.go:main] |
| `TLS_PORT` | `2222` | TCP port of the TLS listener, bound on all interfaces (`":"+port`) [main.go:main] |
| `SSHD_ADDRESS` | `127.0.0.1:2223` | TCP address that decrypted traffic is forwarded to [main.go:main] |
| `TLS_RELOAD_INTERVAL` | `60` | Seconds between certificate reload checks; must be an integer `>= 1` [main.go:main] |
| `TLS_MAX_CONNECTIONS` | `64` | Maximum connections in flight, handshakes included; must be an integer `>= 1` [main.go:main] |

Unexported internals (`main_test.go` exercises `newCertStore`, `reload`, `serve` and `probe`, and through `serve` also `forward` and `get`):

- `env(name, fallback string) string`: returns the variable, or `fallback` when it is unset or empty [main.go:env].
- `serve(ln net.Listener, target string, limit int)`: accept loop with a `limit`-sized slot semaphore. It returns only when the listener is closed (`net.ErrClosed`) [main.go:serve].
- `forward(c net.Conn, target string)`: completes the TLS handshake, dials `target`, and copies both ways, passing half-closes through [main.go:forward].
- `probe(addr string) error`: TLS handshake with `addr`, certificate unchecked, 5-second timeout [main.go:probe].
- `certStore` with `newCertStore(certFile, keyFile)`, `get` (a `tls.Config.GetCertificate` callback), `reload() (changed bool, err error)` and `watch(every time.Duration)` [main.go:certStore].

## Invariants

- Startup fails (`log.Fatal`) if `TLS_RELOAD_INTERVAL` or `TLS_MAX_CONNECTIONS` is not a positive integer, if the initial certificate and key cannot be read or parsed, or if the listener cannot bind [main.go:main, main.go:newCertStore].
- The TLS listener requires TLS 1.2 or newer (`MinVersion: tls.VersionTLS12`) and gets its certificate per handshake through `certStore.get` [main.go:main].
- No more than `limit` connections are in flight at once, handshakes included. A connection accepted while all slots are taken is closed immediately and is not queued [main.go:serve].
- A TLS connection has a 10-second deadline for the handshake, which is cleared after success. A probe or failed handshake returns without dialling sshd, and handshake errors are not logged. The deadline and handshake run only when the accepted connection is a `*tls.Conn`; `serve` on a plain listener dials the target at once. `main` always passes a TLS listener [main.go:forward, main.go:main].
- Dialling the target has a 10-second timeout [main.go:forward].
- Half-close is propagated in both directions: client EOF calls `CloseWrite` on the TCP connection to the target, and target EOF calls `CloseWrite` on the TLS connection [main.go:forward].
- After the handshake there is no idle timeout; sshd's `ClientAlive` ends dead sessions. Once either copy direction ends, both connections get a deadline of `closeGrace` (5 seconds) and are then closed, so a client that stays silent after sshd closed frees its slot [main.go:forward].
- A connection over the limit is closed before the handshake, so `probe` fails while every slot is taken [main.go:serve, main.go:probe].
- `reload` swaps the certificate only when the concatenated cert+key bytes differ from the last pair that loaded successfully. A missing or unreadable file, or a pair that does not parse (for example, during a Secret update), keeps the current certificate; the error is logged on each tick until it clears. Only the initial load is fatal [main.go:certStore.reload, main.go:certStore.watch, main.go:main].
- Every client gets the same certificate whatever its SNI (`get` ignores the `ClientHelloInfo`), and there is no client authentication and no ALPN, so any client that completes a TLS handshake reaches sshd, which does the authentication [main.go:certStore.get, main.go:main].
- Open connections keep the certificate they negotiated; only new handshakes see a reloaded certificate [main.go:certStore.get].
- `certStore` fields `cert` and `loaded` are guarded by `mu` (RWMutex) [main.go:certStore].
- Transient `Accept` errors are logged and retried after 100 ms [main.go:serve].

## Side Effects

- Network: listens on TCP `:${TLS_PORT}` (TLS) and opens one outbound TCP connection to `SSHD_ADDRESS` per successfully handshaken client [main.go:main, main.go:forward].
- Disk: reads `TLS_CERT` and `TLS_KEY` at startup and every `TLS_RELOAD_INTERVAL` seconds in a background goroutine that runs for the life of the process [main.go:certStore.reload, main.go:certStore.watch].
- Process: on `SIGTERM` or `SIGINT` it calls `os.Exit(0)` immediately, without draining open connections. If the listener is closed, `serve` returns and the process also exits 0 [main.go:main, main.go:serve].
- Logging: writes to stderr with prefix `tls-proxy: ` (accept errors, dial failures, certificate reload failures or changes) [main.go:main, main.go:serve, main.go:forward, main.go:certStore.watch].

## Verification

- Run: `go test ./cmd/tls-proxy/...` (repository-wide: `go test ./...`; CI runs `go test -race ./...`). Tests: `TestForwardAndReload`, `TestConnectionLimit`, `TestSlotFreedWhenBackendCloses`, `TestHalfCloseAnswerAfterClientEOF` in `main_test.go`.
