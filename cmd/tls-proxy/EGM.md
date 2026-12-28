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

`tls-proxy activator` is a second program in the same binary and image: the
activator of a session's workers (see [docs/workers.md](../../docs/workers.md)).
Workers sleep at zero replicas. The activator reads the TLS server name of a
connection without ending TLS, scales that worker's StatefulSet from 0 to 1
through the Kubernetes `scale` subresource, waits until the worker's Service
answers, and passes the stream through, ClientHello first. A worker with no
open connection and no hold for `ACTIVATOR_IDLE_TIMEOUT` is scaled to 0.

## Interface

This is a command, not a library: none of its symbols are exported. Its
contract is its environment configuration, its network behaviour and one
argument: `tls-proxy probe` completes a TLS handshake with `127.0.0.1:TLS_PORT`
within 5 seconds and exits 0, or logs the error and exits 1. It loads no
certificate and does not verify the server's [main.go:main, main.go:probe].
`tls-proxy activator` (exactly one argument) runs the activator described
below; `probe` is described above, and any other arguments run the TLS sidecar [main.go:main].

| Environment variable | Default | Meaning |
| --- | --- | --- |
| `TLS_CERT` | `/tls/tls.crt` | PEM certificate file [main.go:main] |
| `TLS_KEY` | `/tls/tls.key` | PEM private key file [main.go:main] |
| `TLS_PORT` | `2222` | TCP port of the TLS listener, bound on all interfaces (`":"+port`) [main.go:main] |
| `SSHD_ADDRESS` | `127.0.0.1:2223` | TCP address that decrypted traffic is forwarded to [main.go:main] |
| `HTTP_ADDRESS` | empty | `host:port` of an HTTP server. When set, the listener offers the ALPN protocol `http/1.1`, and a connection that negotiated it, or that offered no ALPN and whose first four bytes are not `SSH-`, is forwarded here instead of to `SSHD_ADDRESS` [main.go:main, main.go:tlsConfig, main.go:forward, main.go:sniff] |
| `TLS_RELOAD_INTERVAL` | `60` | Seconds between certificate reload checks; must be an integer `>= 1` [main.go:main] |
| `TLS_MAX_CONNECTIONS` | `64` | Maximum connections in flight, handshakes included; must be an integer `>= 1` [main.go:main] |

Environment of `tls-proxy activator`:

| Environment variable | Default | Meaning |
| --- | --- | --- |
| `ACTIVATOR_ROUTES` | none, required | `host=statefulset` pairs separated by commas. The backend is the Service named like the StatefulSet on port 2222; the hold name is the host's first label [activator.go:parseRoutes] |
| `ACTIVATOR_IDLE_TIMEOUT` | `1800` | Seconds without a connection or hold before a worker is scaled to 0; `0` never scales down. An integer `>= 0` [activator.go:runActivator] |
| `ACTIVATOR_WAKE_TIMEOUT` | `300` | Seconds a connection waits for its worker's Service; an integer `>= 0` [activator.go:runActivator] |
| `ACTIVATOR_PORT` | `2222` | TCP port of the passthrough listener, on all interfaces [activator.go:runActivator] |
| `ACTIVATOR_HOLD_PORT` | `8080` | TCP port of the plain HTTP server: `POST /hold/<name>` and `GET /healthz` [activator.go:runActivator, activator.go:holdHandler] |
| `ACTIVATOR_MAX_CONNECTIONS` | `256` | Maximum connections in flight; an integer `>= 1` [activator.go:runActivator] |
| `ACTIVATOR_SERVICEACCOUNT_DIR` | `/var/run/secrets/kubernetes.io/serviceaccount` | Directory with `token`, `ca.crt` and `namespace` [activator.go:newKubeScaler] |
| `KUBERNETES_SERVICE_HOST`, `KUBERNETES_SERVICE_PORT` | set by Kubernetes | The API server; both must be set [activator.go:newKubeScaler] |

Unexported internals (`main_test.go` exercises `newCertStore`, `reload`, `serve` and `probe`, and through `serve` also `forward`, `splice` and `get`; `activator_test.go` exercises the activator):

- `env(name, fallback string) string`: returns the variable, or `fallback` when it is unset or empty [main.go:env].
- `serve(ln net.Listener, target, httpTarget string, limit int)`: `serveFunc` with `forward` to `target` and `httpTarget` as the handler [main.go:serve].
- `tlsConfig(store *certStore, withHTTP bool) *tls.Config`: the listener's configuration; with `withHTTP` its `NextProtos` is `http/1.1` [main.go:tlsConfig].
- `serveFunc(ln net.Listener, limit int, handle func(net.Conn))`: accept loop with a `limit`-sized slot semaphore, running `handle` for each connection that got a slot. It returns only when the listener is closed (`net.ErrClosed`) [main.go:serveFunc].
- `forward(c net.Conn, target, httpTarget string)`: completes the TLS handshake, dials `httpTarget` when it is set and the connection negotiated `http/1.1` or, without ALPN, `sniff` returned four bytes other than `SSH-`, else `target`, writes the sniffed bytes to it and hands both connections to `splice` [main.go:forward].
- `sniff(c net.Conn) []byte`: reads up to four bytes with a read deadline of `sniffWait` and returns what arrived [main.go:sniff].
- `splice(c, b net.Conn)`: copies both ways, passes a half-close on to any side that has `CloseWrite`, and gives both connections `closeGrace` once one direction ended [main.go:splice].
- `probe(addr string) error`: TLS handshake with `addr`, certificate unchecked, 5-second timeout [main.go:probe].
- `certStore` with `newCertStore(certFile, keyFile)`, `get` (a `tls.Config.GetCertificate` callback), `reload() (changed bool, err error)` and `watch(every time.Duration)` [main.go:certStore].
- `runActivator()`: reads the activator's environment, starts the listeners and the reaper, and serves with `serveFunc(ln, limit, a.handle)` [activator.go:runActivator].
- `activator` with `newActivator`, `handle(c)` (one client: server name, wake, pass through), `acquire` and `release` (a connection's count and last use), `connect` (wake and dial), `ensureUp` (one shared wake, returning a `wakeOutcome`), `wakeOnce`, `reap`, `reapOne`, `idleNow` and `holdHandler`; `route` (one worker), `wakeCall` (a wake in flight) and `parseRoutes(s, now)` [activator.go:activator, activator.go:route, activator.go:wakeCall, activator.go:parseRoutes].
- `peekClientHello(c) (name string, hello []byte, err error)`: parses a ClientHello with `crypto/tls`, whose writes are dropped, and returns the server name and the bytes read [activator.go:peekClientHello].
- `scaler` (`Replicas`, `Scale`) and `kubeScaler`, its implementation on the `scale` subresource; an answer other than 200 is a `statusError`, and `refused(err)` says whether it is final [activator.go:scaler, activator.go:kubeScaler, activator.go:statusError, activator.go:refused].

## Invariants

- Startup fails (`log.Fatal`) if `HTTP_ADDRESS` is set and is not `host:port`, if `TLS_RELOAD_INTERVAL` or `TLS_MAX_CONNECTIONS` is not a positive integer, if the initial certificate and key cannot be read or parsed, or if the listener cannot bind [main.go:main, main.go:newCertStore].
- The TLS listener requires TLS 1.2 or newer (`MinVersion: tls.VersionTLS12`) and gets its certificate per handshake through `certStore.get` [main.go:main].
- No more than `limit` connections are in flight at once, handshakes included. A connection accepted while all slots are taken is closed immediately and is not queued [main.go:serve].
- A TLS connection has a 10-second deadline for the handshake, which is cleared after success. A probe or failed handshake returns without dialling sshd, and handshake errors are not logged. The deadline and handshake run only when the accepted connection is a `*tls.Conn`; `serve` on a plain listener dials the target at once. `main` always passes a TLS listener [main.go:forward, main.go:main].
- Dialling the target has a 10-second timeout [main.go:forward].
- Half-close is propagated in both directions: client EOF calls `CloseWrite` on the TCP connection to the target, and target EOF calls `CloseWrite` on the TLS connection [main.go:splice].
- After the handshake there is no idle timeout; sshd's `ClientAlive` ends dead sessions. Once either copy direction ends, both connections get a deadline of `closeGrace` (5 seconds) and are then closed, so a client that stays silent after sshd closed frees its slot [main.go:splice].
- A connection over the limit is closed before the handshake, so `probe` fails while every slot is taken [main.go:serve, main.go:probe].
- `reload` swaps the certificate only when the concatenated cert+key bytes differ from the last pair that loaded successfully. A missing or unreadable file, or a pair that does not parse (for example, during a Secret update), keeps the current certificate; the error is logged on each tick until it clears. Only the initial load is fatal [main.go:certStore.reload, main.go:certStore.watch, main.go:main].
- Every client gets the same certificate whatever its SNI (`get` ignores the `ClientHelloInfo`), and there is no client authentication. Without `HTTP_ADDRESS` no ALPN protocol is offered, so any client that completes a TLS handshake reaches sshd, which does the authentication [main.go:certStore.get, main.go:main].
- With `HTTP_ADDRESS` the only protocol offered is `http/1.1`. A client that offers it (alone or beside `h2`) reaches `HTTP_ADDRESS`; a client that offers no ALPN is told apart by its first four bytes, read for at most `sniffWait` (1 second) and passed on to the backend: `SSH-`, or fewer than four bytes in that time, reaches sshd, and anything else reaches `HTTP_ADDRESS` (HTTP clients such as `ureq` offer no ALPN); a client that offers only other protocols fails the handshake and reaches neither. The HTTP server does its own authentication, and the bytes are passed on unchanged, WebSocket upgrades and event streams included [main.go:tlsConfig, main.go:forward, main.go:sniff].
- Open connections keep the certificate they negotiated; only new handshakes see a reloaded certificate [main.go:certStore.get].
- `certStore` fields `cert` and `loaded` are guarded by `mu` (RWMutex) [main.go:certStore].
- Transient `Accept` errors are logged and retried after 100 ms [main.go:serveFunc].

Activator:

- Startup fails (`log.Fatal`) if `ACTIVATOR_IDLE_TIMEOUT` or `ACTIVATOR_WAKE_TIMEOUT` is not an integer `>= 0`, `ACTIVATOR_MAX_CONNECTIONS` is not an integer `>= 1`, `ACTIVATOR_ROUTES` is empty, has an entry that is not `host=statefulset`, or lists a host or a first label twice, the Kubernetes environment or the ServiceAccount files (`namespace`, `ca.crt` holding a certificate) are missing, or a listener cannot bind [activator.go:runActivator, activator.go:parseRoutes, activator.go:newKubeScaler].
- A connection is passed on only for a server name in `ACTIVATOR_ROUTES` (compared in lower case). With no ClientHello within 10 seconds, no server name, or an unknown one, it is closed and nothing is written to the client. At most 32 KiB are read to find the name [activator.go:handle, activator.go:peekClientHello].
- The activator holds no certificate and ends no TLS. It writes nothing to the client until the backend does: the bytes read are sent to the worker first, then both directions are copied by `splice` [activator.go:handle, activator.go:helloConn].
- A connection counts for its worker from the parsed ClientHello until it ends, and sets the worker's last use at both moments, so `reap` never stops a worker under a client that waits for it [activator.go:handle].
- A worker whose StatefulSet has no replicas is scaled to 1 before the dial; one with replicas, also set by hand, is not patched. The replicas are read anew for every wake, never cached [activator.go:ensureUp, activator.go:wakeOnce].
- Per worker, one wake runs at a time: connections that arrive while it runs wait for its outcome and make no API call of their own. The API calls of a wake and of a scale-down are serialised by the route's `ops` mutex; the route's state mutex `mu` (connections, last use, the wake in flight) is never held during API or network I/O, so holds, `/healthz` and other connections are not delayed by a slow API [activator.go:route, activator.go:ensureUp, activator.go:reapOne].
- A patch to 1 that the API refuses (a 4xx other than 408, 409 and 429) is a failed wake: every connection waiting for it is closed at once and its slot freed, and the failure is logged. A failed read of the replicas, a timeout, a lost connection or a 5xx is uncertain: the dial goes on, and the wake is tried again before later dial attempts, at most `maxWakeAttempts` (3) times per connection [activator.go:connect, activator.go:wakeOnce, activator.go:refused].
- The dial to the worker's Service is retried once a second, 3 seconds per attempt, until `ACTIVATOR_WAKE_TIMEOUT`; then the connection is closed and the failure logged [activator.go:connect].
- A worker is scaled to 0 only when it has no open connection, no wake in flight, its last use (the start or end of a connection, or a hold) was at least `ACTIVATOR_IDLE_TIMEOUT` ago, and its replicas are above 0. This is checked before the replicas are read and again before the patch, so a connection or hold that arrives during the read keeps the worker. A worker whose wake holds `ops` is skipped; a connection that arrives during the patch to 0 waits for it and then wakes the worker. A hold that arrives during that patch does not undo it. Replicas set by hand are scaled to 0 like any other. The check runs every 30 seconds, and not at all when the timeout is 0. The last use of every worker starts at the process start [activator.go:reap, activator.go:reapOne, activator.go:idleNow, activator.go:runActivator, activator.go:parseRoutes].
- `POST /hold/<name>` answers 204 and sets that worker's last use to now; an unknown name gets 404. It neither wakes a worker nor checks who calls. `GET /healthz` answers 204. The server has header, read and write timeouts and a header size limit [activator.go:holdHandler, activator.go:runActivator].
- The scale calls are `GET` and merge `PATCH` of `/apis/apps/v1/namespaces/<namespace>/statefulsets/<name>/scale` with a bearer token read from the file on every call, the API's CA and TLS 1.2 or newer, 10 seconds each. Any status but 200 is an error. A missing `spec.replicas` means 0 [activator.go:kubeScaler.do, activator.go:newKubeScaler].

## Side Effects

- Network: listens on TCP `:${TLS_PORT}` (TLS) and opens one outbound TCP connection to `SSHD_ADDRESS` per successfully handshaken client [main.go:main, main.go:forward].
- Network, activator: listens on TCP `:${ACTIVATOR_PORT}` and `:${ACTIVATOR_HOLD_PORT}`, dials a worker's Service on port 2222 per connection, and calls the Kubernetes API [activator.go:runActivator, activator.go:connect, activator.go:kubeScaler].
- Disk: reads `TLS_CERT` and `TLS_KEY` at startup and every `TLS_RELOAD_INTERVAL` seconds in a background goroutine that runs for the life of the process [main.go:certStore.reload, main.go:certStore.watch].
- Process: on `SIGTERM` or `SIGINT` it calls `os.Exit(0)` immediately, without draining open connections. If the listener is closed, `serve` returns and the process also exits 0 [main.go:main, main.go:serve].
- Kubernetes: changes the replicas of the workers' StatefulSets to 1 (wake) and 0 (idle), and nothing else; it reads the ServiceAccount's token on every call [activator.go:wakeOnce, activator.go:reapOne, activator.go:kubeScaler].
- Process, activator: on `SIGTERM` or `SIGINT` it calls `os.Exit(0)` without draining; a failing hold server is fatal; if the listener is closed, `serveFunc` returns and the process exits 0 [activator.go:runActivator].
- Logging, activator: prefix `activator: `; it logs each wake and each scale-down, the failed API calls and the connections that got no answer or were closed after a failed wake [activator.go:runActivator, activator.go:wakeOnce, activator.go:reapOne, activator.go:handle].
- Logging: writes to stderr with prefix `tls-proxy: ` (accept errors, dial failures, certificate reload failures or changes) [main.go:main, main.go:serve, main.go:forward, main.go:certStore.watch].

## Verification

- Run: `go test ./cmd/tls-proxy/...` (repository-wide: `go test ./...`; CI runs `go test -race ./...`). Tests: `TestForwardAndReload`, `TestConnectionLimit`, `TestSlotFreedWhenBackendCloses`, `TestHalfCloseAnswerAfterClientEOF`, `TestHTTPByALPN`, `TestHTTPByFirstBytesWithoutALPN`, `TestNoHTTPWithoutAddress` in `main_test.go`; `TestActivatorWakesAndPassesThrough`, `TestActivatorUnknownServerName`, `TestActivatorReapAndHold`, `TestActivatorCoalescesConcurrentWakes`, `TestActivatorRefusedWakeEndsConnection`, `TestActivatorUncertainWakeIsBounded`, `TestActivatorReapRechecksAfterRead`, `TestActivatorWakeWaitsForScaleDown`, `TestActivatorManualScaling`, `TestRefused`, `TestParseRoutes` and `TestKubeScaler` in `activator_test.go`. The concurrency tests hold the fake API at a call with a gate instead of sleeping, and fail if a hold or a reap blocks while it is held.
