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

	// mu serialises the wake and the scale-down of this worker and guards
	// conns and last.
	mu    sync.Mutex
	conns int
	last  time.Time
}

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

	r.mu.Lock()
	r.conns++
	r.last = a.now()
	a.ensureUp(r)
	r.mu.Unlock()
	defer func() {
		r.mu.Lock()
		r.conns--
		r.last = a.now()
		r.mu.Unlock()
	}()

	b, err := a.dial(r)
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

// ensureUp scales the worker to one replica when it has none. The caller
// holds r.mu. An API error is logged and the dial goes on: the worker may be
// up all the same.
func (a *activator) ensureUp(r *route) {
	n, err := a.scaler.Replicas(r.statefulSet)
	if err != nil {
		log.Printf("%s: replicas not read: %v", r.name, err)
		return
	}
	if n > 0 {
		return
	}
	if err := a.scaler.Scale(r.statefulSet, 1); err != nil {
		log.Printf("%s: not woken: %v", r.name, err)
		return
	}
	log.Printf("%s: woken", r.name)
}

// dial connects to the worker's Service, again and again until the wake
// timeout: the Service refuses or drops the connection until the pod is
// ready.
func (a *activator) dial(r *route) (net.Conn, error) {
	deadline := a.now().Add(a.wake)
	for {
		b, err := net.DialTimeout("tcp", r.backend, 3*time.Second)
		if err == nil {
			return b, nil
		}
		if !a.now().Add(a.retry).Before(deadline) {
			return nil, fmt.Errorf("no answer from %s within %s: %w", r.backend, a.wake, err)
		}
		time.Sleep(a.retry)
	}
}

// reap scales every worker to zero that has no connection and whose last
// connection or hold is at least the idle timeout ago.
func (a *activator) reap() {
	for _, r := range a.byHost {
		r.mu.Lock()
		if r.conns == 0 && a.now().Sub(r.last) >= a.idle {
			n, err := a.scaler.Replicas(r.statefulSet)
			switch {
			case err != nil:
				log.Printf("%s: replicas not read: %v", r.name, err)
			case n > 0:
				if err := a.scaler.Scale(r.statefulSet, 0); err != nil {
					log.Printf("%s: not scaled down: %v", r.name, err)
				} else {
					log.Printf("%s: idle for %s, scaled to zero", r.name, a.idle)
				}
			}
		}
		r.mu.Unlock()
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
		return nil, fmt.Errorf("%s scale of %s: %s", method, name, resp.Status)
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
