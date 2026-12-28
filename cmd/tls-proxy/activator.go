package main

// `tls-proxy activator` runs in front of the session's workers, which sleep
// at zero replicas. It reads the server name of a TLS connection without
// ending TLS, scales that worker's StatefulSet to one replica when it has
// none, waits until the worker's `tls` sidecar accepts a connection and then
// passes the bytes through, the ClientHello first. A worker with no open
// connection and no hold for ACTIVATOR_IDLE_TIMEOUT is scaled to zero.
//
// A worker keeps itself awake while it is busy with `POST /hold/<name>` on
// ACTIVATOR_HOLD_PORT, a plain HTTP port for the cluster only; `GET /healthz`
// there is the probe.

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// scaler reads and sets the replicas of a StatefulSet in the namespace.
type scaler interface {
	Replicas(name string) (int, error)
	Scale(name string, replicas int) error
}

// route is one worker: the server name clients ask for, its StatefulSet and
// the address of its Service.
type route struct {
	host, name, statefulSet, backend string

	// ops serialises the API calls of this worker, so a wake and a
	// scale-down never interleave. It may be taken before mu, never while
	// mu is held.
	ops sync.Mutex
	// mu guards conns, last and waking. It is never held during I/O, so a
	// slow API delays neither holds nor other connections' bookkeeping.
	mu     sync.Mutex
	conns  int
	last   time.Time
	waking *wakeCall
}

// wakeCall is one wake in flight; the connections that arrive meanwhile wait
// for its outcome instead of asking the API again.
type wakeCall struct {
	done    chan struct{}
	outcome wakeOutcome
	// joined counts the connections that waited for this call (for tests).
	joined int
}

// wakeOutcome is what a wake knows about the worker afterwards.
type wakeOutcome int

const (
	// wakeUp: the worker has replicas, or was just scaled to one.
	wakeUp wakeOutcome = iota
	// wakeUncertain: the replicas could not be read, or the patch may have
	// been applied all the same. The worker may be up; the dial goes on.
	wakeUncertain
	// wakeFailed: the API refused the patch, so the worker stays at zero.
	wakeFailed
)

// maxWakeAttempts bounds the wakes one connection tries after uncertain
// outcomes before it only waits for the Service.
const maxWakeAttempts = 3

func (r *route) touch(now time.Time) {
	r.mu.Lock()
	r.last = now
	r.mu.Unlock()
}

type activator struct {
	byHost map[string]*route
	byName map[string]*route
	scaler scaler
	// idle is how long a worker stays up unused; zero never scales down.
	idle time.Duration
	// wake is how long a connection waits for its worker to answer.
	wake  time.Duration
	retry time.Duration
	now   func() time.Time
}

// parseRoutes reads ACTIVATOR_ROUTES, `host=statefulset` pairs separated by
// commas. The backend is the Service named like the StatefulSet, port 2222;
// the hold name is the host's first label.
func parseRoutes(s string, now time.Time) ([]*route, error) {
	var routes []*route
	seen := map[string]bool{}
	for _, pair := range strings.Split(s, ",") {
		pair = strings.TrimSpace(pair)
		if pair == "" {
			continue
		}
		host, sts, ok := strings.Cut(pair, "=")
		host = strings.ToLower(strings.TrimSpace(host))
		sts = strings.TrimSpace(sts)
		if !ok || host == "" || sts == "" {
			return nil, fmt.Errorf("ACTIVATOR_ROUTES: %q is not host=statefulset", pair)
		}
		name, _, _ := strings.Cut(host, ".")
		if seen[host] || seen[name] {
			return nil, fmt.Errorf("ACTIVATOR_ROUTES: %q is listed twice", host)
		}
		seen[host], seen[name] = true, true
		routes = append(routes, &route{host: host, name: name, statefulSet: sts, backend: net.JoinHostPort(sts, "2222"), last: now})
	}
	if len(routes) == 0 {
		return nil, errors.New("ACTIVATOR_ROUTES is empty")
	}
	return routes, nil
}

func newActivator(routes []*route, s scaler, idle, wake time.Duration) *activator {
	a := &activator{
		byHost: map[string]*route{},
		byName: map[string]*route{},
		scaler: s,
		idle:   idle,
		wake:   wake,
		retry:  time.Second,
		now:    time.Now,
	}
	for _, r := range routes {
		a.byHost[r.host] = r
		a.byName[r.name] = r
	}
	return a
}

func runActivator() {
	log.SetPrefix("activator: ")
	seconds := func(name, fallback string) time.Duration {
		n, err := strconv.Atoi(env(name, fallback))
		if err != nil || n < 0 {
			log.Fatalf("%s must be a number of seconds, zero or more", name)
		}
		return time.Duration(n) * time.Second
	}
	idle := seconds("ACTIVATOR_IDLE_TIMEOUT", "1800")
	wake := seconds("ACTIVATOR_WAKE_TIMEOUT", "300")
	limit, err := strconv.Atoi(env("ACTIVATOR_MAX_CONNECTIONS", "256"))
	if err != nil || limit < 1 {
		log.Fatalf("ACTIVATOR_MAX_CONNECTIONS must be a positive number")
	}
	routes, err := parseRoutes(os.Getenv("ACTIVATOR_ROUTES"), time.Now())
	if err != nil {
		log.Fatal(err)
	}
	ks, err := newKubeScaler(env("ACTIVATOR_SERVICEACCOUNT_DIR", "/var/run/secrets/kubernetes.io/serviceaccount"))
	if err != nil {
		log.Fatal(err)
	}
	a := newActivator(routes, ks, idle, wake)

	ln, err := net.Listen("tcp", ":"+env("ACTIVATOR_PORT", "2222"))
	if err != nil {
		log.Fatal(err)
	}
	hold := &http.Server{
		Addr:              ":" + env("ACTIVATOR_HOLD_PORT", "8080"),
		Handler:           a.holdHandler(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		MaxHeaderBytes:    8 << 10,
	}
	go func() { log.Fatal(hold.ListenAndServe()) }()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-stop
		os.Exit(0)
	}()

	if idle > 0 {
		go func() {
			for range time.Tick(30 * time.Second) {
				a.reap()
			}
		}()
	}
	log.Printf("%d worker(s); idle timeout %s, wake timeout %s", len(routes), idle, wake)
	serveFunc(ln, limit, a.handle)
}

// handle serves one client: server name, wake, pass through. The connection
// counts for its worker from the ClientHello to the end, so a worker is never
// scaled down under a client that waits for it.
func (a *activator) handle(c net.Conn) {
	defer c.Close()
	_ = c.SetDeadline(a.now().Add(10 * time.Second))
	host, hello, err := peekClientHello(c)
	if err != nil {
		return
	}
	_ = c.SetDeadline(time.Time{})
	r := a.byHost[strings.ToLower(host)]
	if r == nil {
		return
	}

	a.acquire(r)
	defer a.release(r)

	b, err := a.connect(r)
	if err != nil {
		log.Printf("%s: %v", r.name, err)
		return
	}
	defer b.Close()
	if _, err := b.Write(hello); err != nil {
		return
	}
	splice(c, b)
}

// acquire counts a connection for r and sets its last use.
func (a *activator) acquire(r *route) {
	r.mu.Lock()
	r.conns++
	r.last = a.now()
	r.mu.Unlock()
}

// release ends a connection of r and sets its last use.
func (a *activator) release(r *route) {
	r.mu.Lock()
	r.conns--
	r.last = a.now()
	r.mu.Unlock()
}

// connect wakes the worker and dials its Service. A refused wake ends the
// connection at once; after an uncertain one the wake is tried again, up to
// maxWakeAttempts in all, while the dial goes on until the wake timeout.
func (a *activator) connect(r *route) (net.Conn, error) {
	deadline := a.now().Add(a.wake)
	outcome, attempts := a.ensureUp(r), 1
	for {
		if outcome == wakeFailed {
			return nil, errors.New("not woken; closing the connection")
		}
		b, err := net.DialTimeout("tcp", r.backend, 3*time.Second)
		if err == nil {
			return b, nil
		}
		if !a.now().Add(a.retry).Before(deadline) {
			return nil, fmt.Errorf("no answer from %s within %s: %w", r.backend, a.wake, err)
		}
		time.Sleep(a.retry)
		if outcome == wakeUncertain && attempts < maxWakeAttempts {
			outcome, attempts = a.ensureUp(r), attempts+1
		}
	}
}

// ensureUp scales the worker to one replica when it has none. Concurrent
// callers share one wake: the first asks the API, the others wait for its
// outcome. The API calls run under r.ops, after any scale-down in flight,
// and never under r.mu. A worker with replicas, also one scaled by hand, is
// left alone.
func (a *activator) ensureUp(r *route) wakeOutcome {
	r.mu.Lock()
	if w := r.waking; w != nil {
		w.joined++
		r.mu.Unlock()
		<-w.done
		return w.outcome
	}
	w := &wakeCall{done: make(chan struct{})}
	r.waking = w
	r.mu.Unlock()

	r.ops.Lock()
	outcome := a.wakeOnce(r)
	r.ops.Unlock()

	r.mu.Lock()
	w.outcome = outcome
	r.waking = nil
	r.mu.Unlock()
	close(w.done)
	return outcome
}

// wakeOnce reads the replicas and patches them to one when there are none.
// The caller holds r.ops.
func (a *activator) wakeOnce(r *route) wakeOutcome {
	n, err := a.scaler.Replicas(r.statefulSet)
	if err != nil {
		log.Printf("%s: replicas not read: %v", r.name, err)
		return wakeUncertain
	}
	if n > 0 {
		return wakeUp
	}
	if err := a.scaler.Scale(r.statefulSet, 1); err != nil {
		log.Printf("%s: not woken: %v", r.name, err)
		if refused(err) {
			return wakeFailed
		}
		return wakeUncertain
	}
	log.Printf("%s: woken", r.name)
	return wakeUp
}

// reap scales every worker to zero that has no connection and whose last
// connection or hold is at least the idle timeout ago.
func (a *activator) reap() {
	for _, r := range a.byHost {
		a.reapOne(r)
	}
}

// idleNow says whether r may be scaled down now: no connection, no wake in
// flight, and no use for the idle timeout.
func (a *activator) idleNow(r *route) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.conns == 0 && r.waking == nil && a.now().Sub(r.last) >= a.idle
}

// reapOne scales r to zero when it is idle. It skips a worker whose wake
// runs, and checks again after reading the replicas, so a connection or a
// hold that came meanwhile keeps the worker. A connection that comes later
// waits on r.ops for the patch and then wakes the worker again.
func (a *activator) reapOne(r *route) {
	if !a.idleNow(r) || !r.ops.TryLock() {
		return
	}
	defer r.ops.Unlock()
	n, err := a.scaler.Replicas(r.statefulSet)
	switch {
	case err != nil:
		log.Printf("%s: replicas not read: %v", r.name, err)
	case n > 0 && a.idleNow(r):
		if err := a.scaler.Scale(r.statefulSet, 0); err != nil {
			log.Printf("%s: not scaled down: %v", r.name, err)
		} else {
			log.Printf("%s: idle for %s, scaled to zero", r.name, a.idle)
		}
	}
}

// holdHandler serves the cluster-only port: POST /hold/<name> counts as use
// of that worker now, GET /healthz answers the probes.
func (a *activator) holdHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("POST /hold/{name}", func(w http.ResponseWriter, req *http.Request) {
		r := a.byName[req.PathValue("name")]
		if r == nil {
			http.NotFound(w, req)
			return
		}
		r.touch(a.now())
		w.WriteHeader(http.StatusNoContent)
	})
	return mux
}

// helloConn lets crypto/tls parse a ClientHello from r while every write, the
// alert included, is dropped.
type helloConn struct{ r io.Reader }

func (c helloConn) Read(p []byte) (int, error)     { return c.r.Read(p) }
func (helloConn) Write(p []byte) (int, error)      { return 0, io.ErrClosedPipe }
func (helloConn) Close() error                     { return nil }
func (helloConn) LocalAddr() net.Addr              { return nil }
func (helloConn) RemoteAddr() net.Addr             { return nil }
func (helloConn) SetDeadline(time.Time) error      { return nil }
func (helloConn) SetReadDeadline(time.Time) error  { return nil }
func (helloConn) SetWriteDeadline(time.Time) error { return nil }

// maxHello bounds what is read before the server name is known.
const maxHello = 32 << 10

// peekClientHello reads the ClientHello from c and returns its server name
// and the bytes read, which the worker must get first. Nothing is written to
// c.
func peekClientHello(c net.Conn) (string, []byte, error) {
	var buf bytes.Buffer
	var name string
	seen := false
	_ = tls.Server(helloConn{io.TeeReader(io.LimitReader(c, maxHello), &buf)}, &tls.Config{
		GetConfigForClient: func(h *tls.ClientHelloInfo) (*tls.Config, error) {
			name, seen = h.ServerName, true
			return nil, errors.New("server name read")
		},
	}).HandshakeContext(context.Background())
	if !seen {
		return "", nil, errors.New("no ClientHello")
	}
	if name == "" {
		return "", nil, errors.New("ClientHello without a server name")
	}
	return name, buf.Bytes(), nil
}

// kubeScaler talks to the scale subresource of StatefulSets in the pod's
// namespace with the ServiceAccount token, read on every call because the
// kubelet rotates it.
type kubeScaler struct {
	base, tokenFile string
	client          *http.Client
}

func newKubeScaler(dir string) (*kubeScaler, error) {
	host, port := os.Getenv("KUBERNETES_SERVICE_HOST"), os.Getenv("KUBERNETES_SERVICE_PORT")
	if host == "" || port == "" {
		return nil, errors.New("KUBERNETES_SERVICE_HOST and KUBERNETES_SERVICE_PORT are not set")
	}
	ns, err := os.ReadFile(dir + "/namespace")
	if err != nil {
		return nil, err
	}
	ca, err := os.ReadFile(dir + "/ca.crt")
	if err != nil {
		return nil, err
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(ca) {
		return nil, fmt.Errorf("%s/ca.crt holds no certificate", dir)
	}
	return &kubeScaler{
		base:      fmt.Sprintf("https://%s/apis/apps/v1/namespaces/%s/statefulsets/", net.JoinHostPort(host, port), strings.TrimSpace(string(ns))),
		tokenFile: dir + "/token",
		client: &http.Client{
			Timeout:   10 * time.Second,
			Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}},
		},
	}, nil
}

type scale struct {
	Spec struct {
		// Absent when zero.
		Replicas int `json:"replicas"`
	} `json:"spec"`
}

// statusError is an answer of the API other than 200.
type statusError struct {
	method, name, status string
	code                 int
}

func (e *statusError) Error() string {
	return fmt.Sprintf("%s scale of %s: %s", e.method, e.name, e.status)
}

// refused says whether err is the API's final no: a 4xx answer other than
// 408, 409 and 429, which a retry may get past. A timeout, a lost
// connection or a 5xx leaves open whether the change was made.
func refused(err error) bool {
	var s *statusError
	if !errors.As(err, &s) {
		return false
	}
	switch s.code {
	case http.StatusRequestTimeout, http.StatusConflict, http.StatusTooManyRequests:
		return false
	}
	return s.code >= 400 && s.code < 500
}

func (k *kubeScaler) do(method, name string, body []byte) (*scale, error) {
	token, err := os.ReadFile(k.tokenFile)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequest(method, k.base+name+"/scale", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(token)))
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/merge-patch+json")
	}
	resp, err := k.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, &statusError{method: method, name: name, status: resp.Status, code: resp.StatusCode}
	}
	var s scale
	if err := json.Unmarshal(data, &s); err != nil {
		return nil, err
	}
	return &s, nil
}

func (k *kubeScaler) Replicas(name string) (int, error) {
	s, err := k.do(http.MethodGet, name, nil)
	if err != nil {
		return 0, err
	}
	return s.Spec.Replicas, nil
}

func (k *kubeScaler) Scale(name string, replicas int) error {
	_, err := k.do(http.MethodPatch, name, []byte(fmt.Sprintf(`{"spec":{"replicas":%d}}`, replicas)))
	return err
}
