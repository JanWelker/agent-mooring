package main

import (
	"crypto/tls"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

// fakeScaler holds replicas in memory and runs onScale after each change.
// before, when set, runs at the start of each call outside mu, with "get" or
// "scale" and the replicas asked for, so a test can hold a call there.
// readErr and scaleErr make the calls fail without a change.
type fakeScaler struct {
	mu                sync.Mutex
	replicas          map[string]int
	calls             []int
	reads             int
	readErr, scaleErr error
	onScale           func(name string, replicas int)
	before            func(op string, replicas int)
}

func (f *fakeScaler) hook(op string, replicas int) {
	f.mu.Lock()
	h := f.before
	f.mu.Unlock()
	if h != nil {
		h(op, replicas)
	}
}

func (f *fakeScaler) Replicas(name string) (int, error) {
	f.hook("get", 0)
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reads++
	if f.readErr != nil {
		return 0, f.readErr
	}
	return f.replicas[name], nil
}

func (f *fakeScaler) Scale(name string, replicas int) error {
	f.hook("scale", replicas)
	f.mu.Lock()
	f.calls = append(f.calls, replicas)
	if err := f.scaleErr; err != nil {
		f.mu.Unlock()
		return err
	}
	f.replicas[name] = replicas
	hook := f.onScale
	f.mu.Unlock()
	if hook != nil {
		hook(name, replicas)
	}
	return nil
}

func (f *fakeScaler) get(name string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.replicas[name]
}

// counts returns the reads and a copy of the scale calls.
func (f *fakeScaler) counts() (int, []int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.reads, append([]int(nil), f.calls...)
}

// gate holds the scaler calls that match until released, and tells on
// entered when one arrived.
type gate struct {
	entered chan string
	release chan struct{}
}

func newGate() *gate {
	return &gate{entered: make(chan string, 64), release: make(chan struct{})}
}

// hold returns a before hook that holds the calls named in ops.
func (g *gate) hold(ops ...string) func(string, int) {
	return func(op string, _ int) {
		for _, o := range ops {
			if o == op {
				g.entered <- op
				<-g.release
				return
			}
		}
	}
}

// wait returns the next held call, or fails the test after 5 seconds.
func (g *gate) wait(t *testing.T) string {
	t.Helper()
	select {
	case op := <-g.entered:
		return op
	case <-time.After(5 * time.Second):
		t.Fatal("no scaler call arrived")
		return ""
	}
}

// eventually fails the test when cond does not hold within 5 seconds.
func eventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting: %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// within fails the test when f does not return within 2 seconds: the state
// lock must not wait for the API.
func within(t *testing.T, what string, f func()) {
	t.Helper()
	done := make(chan struct{})
	go func() {
		defer close(done)
		f()
	}()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatalf("%s blocked while an API call ran", what)
	}
}

func routeState(r *route) (conns int, waking *wakeCall) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.conns, r.waking
}

// echoTLS serves TLS on ln with the pair in dir and echoes each connection.
func echoTLS(t *testing.T, ln net.Listener, dir string) {
	t.Helper()
	cert, err := tls.LoadX509KeyPair(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Error(err)
		return
	}
	tl := tls.NewListener(ln, &tls.Config{Certificates: []tls.Certificate{cert}})
	for {
		c, err := tl.Accept()
		if err != nil {
			return
		}
		go func() {
			defer c.Close()
			_, _ = io.Copy(c, c)
		}()
	}
}

func startActivator(t *testing.T, a *activator) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go serveFunc(ln, 8, a.handle)
	return ln.Addr().String()
}

func TestActivatorWakesAndPassesThrough(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "magni.example.test")

	// The worker's address is reserved now and answers only once it is woken.
	reserve, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	backend := reserve.Addr().String()
	reserve.Close()

	s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 0}}
	s.onScale = func(_ string, replicas int) {
		if replicas != 1 {
			return
		}
		go func() {
			time.Sleep(150 * time.Millisecond)
			ln, err := net.Listen("tcp", backend)
			if err != nil {
				t.Error(err)
				return
			}
			t.Cleanup(func() { ln.Close() })
			echoTLS(t, ln, dir)
		}()
	}
	r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: backend, last: time.Now()}
	a := newActivator([]*route{r}, s, time.Hour, 5*time.Second)
	a.retry = 20 * time.Millisecond
	addr := startActivator(t, a)

	c, err := tls.Dial("tcp", addr, &tls.Config{ServerName: "Magni.Example.Test", InsecureSkipVerify: true})
	if err != nil {
		t.Fatalf("handshake through the activator: %v", err)
	}
	defer c.Close()
	if cn := c.ConnectionState().PeerCertificates[0].Subject.CommonName; cn != "magni.example.test" {
		t.Fatalf("served by %q, want the worker's certificate", cn)
	}
	if _, err := c.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 4)
	if _, err := io.ReadFull(c, got); err != nil || string(got) != "ping" {
		t.Fatalf("echo: %q, %v", got, err)
	}
	if n := s.get("mooring-s-magni"); n != 1 {
		t.Fatalf("replicas %d, want 1", n)
	}

	// An open connection keeps the worker, however long ago it started.
	a.idle = 0
	a.reap()
	if n := s.get("mooring-s-magni"); n != 1 {
		t.Fatalf("scaled down under an open connection")
	}
	c.Close()
	deadline := time.Now().Add(closeGrace + 2*time.Second)
	for {
		r.mu.Lock()
		conns := r.conns
		r.mu.Unlock()
		if conns == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the connection was not released")
		}
		time.Sleep(20 * time.Millisecond)
	}
	a.reap()
	if n := s.get("mooring-s-magni"); n != 0 {
		t.Fatalf("replicas %d after the idle timeout, want 0", n)
	}
}

func TestActivatorUnknownServerName(t *testing.T) {
	s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 0}}
	r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: "127.0.0.1:1", last: time.Now()}
	a := newActivator([]*route{r}, s, time.Hour, time.Second)
	addr := startActivator(t, a)

	if _, err := tls.Dial("tcp", addr, &tls.Config{ServerName: "other.example.test", InsecureSkipVerify: true}); err == nil {
		t.Fatal("a handshake for an unknown server name succeeded")
	}
	// Not TLS at all: closed without a byte.
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_, _ = c.Write([]byte("SSH-2.0-OpenSSH_9.9\r\n"))
	_ = c.SetReadDeadline(time.Now().Add(5 * time.Second))
	if n, err := c.Read(make([]byte, 1)); n != 0 || err == nil {
		t.Fatalf("read %d bytes, %v; want a closed connection", n, err)
	}
	if len(s.calls) != 0 {
		t.Fatalf("scaled %v for clients without a known server name", s.calls)
	}
}

func TestActivatorReapAndHold(t *testing.T) {
	var clock struct {
		sync.Mutex
		t time.Time
	}
	clock.t = time.Unix(1_000_000, 0)
	now := func() time.Time {
		clock.Lock()
		defer clock.Unlock()
		return clock.t
	}
	advance := func(d time.Duration) {
		clock.Lock()
		clock.t = clock.t.Add(d)
		clock.Unlock()
	}
	s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 1, "mooring-s-modi": 1}}
	routes, err := parseRoutes("magni.example.test=mooring-s-magni, modi.example.test=mooring-s-modi", now())
	if err != nil {
		t.Fatal(err)
	}
	a := newActivator(routes, s, 30*time.Minute, time.Second)
	a.now = now

	// A fresh activator gives every worker a full idle timeout.
	advance(29 * time.Minute)
	a.reap()
	if s.get("mooring-s-magni") != 1 || s.get("mooring-s-modi") != 1 {
		t.Fatal("scaled down before the idle timeout")
	}

	srv := httptest.NewServer(a.holdHandler())
	defer srv.Close()
	post := func(path string) int {
		resp, err := http.Post(srv.URL+path, "", nil)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	if code := post("/hold/magni"); code != http.StatusNoContent {
		t.Fatalf("hold: %d", code)
	}
	if code := post("/hold/unknown"); code != http.StatusNotFound {
		t.Fatalf("hold of an unknown worker: %d", code)
	}
	resp, err := http.Get(srv.URL + "/healthz")
	if err != nil || resp.StatusCode != http.StatusNoContent {
		t.Fatalf("healthz: %v, %v", resp, err)
	}
	resp.Body.Close()

	advance(2 * time.Minute)
	a.reap()
	if s.get("mooring-s-magni") != 1 {
		t.Fatal("the held worker was scaled down")
	}
	if s.get("mooring-s-modi") != 0 {
		t.Fatal("the idle worker was not scaled down")
	}
	// A sleeping worker is not scaled again.
	calls := len(s.calls)
	a.reap()
	if len(s.calls) != calls {
		t.Fatal("scaled a worker that is at zero")
	}
}

// clock is a settable time for activator.now.
type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *clock) advance(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

func postHold(t *testing.T, a *activator, name string) int {
	t.Helper()
	w := httptest.NewRecorder()
	a.holdHandler().ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/hold/"+name, nil))
	return w.Code
}

// closedAddr is a local address that refuses connections.
func closedAddr(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	ln.Close()
	return addr
}

func TestActivatorCoalescesConcurrentWakes(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "magni.example.test")
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go echoTLS(t, ln, dir)

	g := newGate()
	s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 0}, before: g.hold("get")}
	r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: ln.Addr().String(), last: time.Now()}
	// Idle timeout 0: only an open connection or a wake in flight keeps it.
	a := newActivator([]*route{r}, s, 0, 5*time.Second)
	a.retry = 20 * time.Millisecond
	addr := startActivator(t, a)

	const clients = 5
	errs := make(chan error, clients)
	for range clients {
		go func() {
			c, err := tls.Dial("tcp", addr, &tls.Config{ServerName: "magni.example.test", InsecureSkipVerify: true})
			if err != nil {
				errs <- err
				return
			}
			defer c.Close()
			if _, err := c.Write([]byte("ping")); err != nil {
				errs <- err
				return
			}
			got := make([]byte, 4)
			_, err = io.ReadFull(c, got)
			errs <- err
		}()
	}

	// The first connection's read is held; the others join its wake.
	g.wait(t)
	eventually(t, "every connection counted and joined", func() bool {
		r.mu.Lock()
		defer r.mu.Unlock()
		return r.conns == clients && r.waking != nil && r.waking.joined == clients-1
	})
	within(t, "a hold", func() {
		if code := postHold(t, a, "magni"); code != http.StatusNoContent {
			t.Errorf("hold: %d", code)
		}
	})
	within(t, "the reaper", a.reap)
	close(g.release)

	for range clients {
		if err := <-errs; err != nil {
			t.Fatalf("client: %v", err)
		}
	}
	if reads, calls := s.counts(); reads != 1 || len(calls) != 1 || calls[0] != 1 {
		t.Fatalf("%d reads and scale calls %v, want one read and [1]", reads, calls)
	}
}

func TestActivatorRefusedWakeEndsConnection(t *testing.T) {
	s := &fakeScaler{
		replicas: map[string]int{"mooring-s-magni": 0},
		scaleErr: &statusError{method: "PATCH", name: "mooring-s-magni", status: "403 Forbidden", code: http.StatusForbidden},
	}
	r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: closedAddr(t), last: time.Now()}
	a := newActivator([]*route{r}, s, time.Hour, time.Minute)
	a.retry = 20 * time.Millisecond
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	// One slot: the second client gets it only if the first freed it.
	go serveFunc(ln, 1, a.handle)

	for i := range 2 {
		start := time.Now()
		d := &net.Dialer{Timeout: 10 * time.Second}
		_, err := tls.DialWithDialer(d, "tcp", ln.Addr().String(), &tls.Config{ServerName: "magni.example.test", InsecureSkipVerify: true})
		if err == nil {
			t.Fatal("a handshake succeeded without a worker")
		}
		if took := time.Since(start); took > 3*time.Second {
			t.Fatalf("client %d closed after %s, want at once", i, took)
		}
		eventually(t, "the connection released", func() bool {
			conns, _ := routeState(r)
			return conns == 0
		})
		// Each client got the slot and asked for one wake.
		if _, calls := s.counts(); len(calls) != i+1 {
			t.Fatalf("client %d: scale calls %v", i, calls)
		}
	}
}

func TestActivatorUncertainWakeIsBounded(t *testing.T) {
	for name, s := range map[string]*fakeScaler{
		"read fails": {replicas: map[string]int{}, readErr: errors.New("timeout")},
		"patch 503":  {replicas: map[string]int{}, scaleErr: &statusError{code: http.StatusServiceUnavailable, status: "503"}},
		"patch lost": {replicas: map[string]int{}, scaleErr: errors.New("connection reset")},
	} {
		t.Run(name, func(t *testing.T) {
			r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: closedAddr(t), last: time.Now()}
			a := newActivator([]*route{r}, s, time.Hour, 400*time.Millisecond)
			a.retry = 20 * time.Millisecond
			start := time.Now()
			if _, err := a.connect(r); err == nil {
				t.Fatal("connected without a worker")
			}
			if took := time.Since(start); took < 300*time.Millisecond {
				t.Fatalf("gave up after %s, before the wake timeout", took)
			}
			reads, calls := s.counts()
			if reads != maxWakeAttempts {
				t.Fatalf("%d reads, want %d", reads, maxWakeAttempts)
			}
			if s.scaleErr != nil && len(calls) != maxWakeAttempts {
				t.Fatalf("scale calls %v, want %d", calls, maxWakeAttempts)
			}
		})
	}
}

func TestActivatorReapRechecksAfterRead(t *testing.T) {
	for name, use := range map[string]func(*testing.T, *activator, *route) func(){
		"hold": func(t *testing.T, a *activator, _ *route) func() {
			within(t, "a hold", func() {
				if code := postHold(t, a, "magni"); code != http.StatusNoContent {
					t.Errorf("hold: %d", code)
				}
			})
			return func() {}
		},
		"connection": func(t *testing.T, a *activator, r *route) func() {
			within(t, "a connection's start", func() { a.acquire(r) })
			woke := make(chan wakeOutcome, 1)
			go func() { woke <- a.ensureUp(r) }()
			return func() {
				if got := <-woke; got != wakeUp {
					t.Errorf("wake: %v", got)
				}
				a.release(r)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			c := &clock{t: time.Unix(1_000_000, 0)}
			g := newGate()
			s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 1}}
			r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: "127.0.0.1:1", last: c.now()}
			a := newActivator([]*route{r}, s, 30*time.Minute, time.Second)
			a.now = c.now
			c.advance(31 * time.Minute)

			// Only the reaper's read is held; a later read goes through.
			var once sync.Once
			hold := g.hold("get")
			s.before = func(op string, n int) { once.Do(func() { hold(op, n) }) }
			reaped := make(chan struct{})
			go func() {
				a.reap()
				close(reaped)
			}()
			g.wait(t)
			finish := use(t, a, r)
			close(g.release)
			<-reaped
			finish()
			if _, calls := s.counts(); len(calls) != 0 || s.get("mooring-s-magni") != 1 {
				t.Fatalf("scale calls %v; a worker in use was scaled down", calls)
			}
		})
	}
}

func TestActivatorWakeWaitsForScaleDown(t *testing.T) {
	c := &clock{t: time.Unix(1_000_000, 0)}
	g := newGate()
	s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 1}}
	s.before = func(op string, n int) {
		if op == "scale" && n == 0 {
			g.hold("scale")(op, n)
		}
	}
	r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: "127.0.0.1:1", last: c.now()}
	a := newActivator([]*route{r}, s, 30*time.Minute, time.Second)
	a.now = c.now
	c.advance(31 * time.Minute)

	reaped := make(chan struct{})
	go func() {
		a.reap()
		close(reaped)
	}()
	g.wait(t)

	// A client comes while the scale-down is on its way.
	within(t, "a connection's start", func() { a.acquire(r) })
	woke := make(chan wakeOutcome, 1)
	go func() { woke <- a.ensureUp(r) }()
	eventually(t, "the wake started", func() bool {
		_, w := routeState(r)
		return w != nil
	})
	within(t, "a second reap", a.reap)
	select {
	case <-woke:
		t.Fatal("the wake ran before the scale-down ended")
	default:
	}
	close(g.release)
	<-reaped
	if got := <-woke; got != wakeUp {
		t.Fatalf("wake: %v", got)
	}
	a.release(r)
	if _, calls := s.counts(); len(calls) != 2 || calls[0] != 0 || calls[1] != 1 || s.get("mooring-s-magni") != 1 {
		t.Fatalf("scale calls %v, want [0 1] and the worker up", calls)
	}
}

func TestActivatorManualScaling(t *testing.T) {
	c := &clock{t: time.Unix(1_000_000, 0)}
	s := &fakeScaler{replicas: map[string]int{"mooring-s-magni": 2}}
	r := &route{host: "magni.example.test", name: "magni", statefulSet: "mooring-s-magni", backend: "127.0.0.1:1", last: c.now()}
	a := newActivator([]*route{r}, s, 30*time.Minute, time.Second)
	a.now = c.now

	// Replicas set by hand are not touched by a wake.
	a.acquire(r)
	if got := a.ensureUp(r); got != wakeUp {
		t.Fatalf("wake: %v", got)
	}
	a.release(r)
	if _, calls := s.counts(); len(calls) != 0 || s.get("mooring-s-magni") != 2 {
		t.Fatalf("scale calls %v for a worker scaled by hand", calls)
	}
	// The idle timeout still applies to them.
	c.advance(29 * time.Minute)
	a.reap()
	if s.get("mooring-s-magni") != 2 {
		t.Fatal("scaled down before the idle timeout")
	}
	c.advance(time.Minute)
	a.reap()
	if s.get("mooring-s-magni") != 0 {
		t.Fatal("not scaled down after the idle timeout")
	}
	// The next client wakes it again.
	if got := a.ensureUp(r); got != wakeUp || s.get("mooring-s-magni") != 1 {
		t.Fatalf("wake: %v, replicas %d", got, s.get("mooring-s-magni"))
	}
}

func TestRefused(t *testing.T) {
	for code, want := range map[int]bool{
		http.StatusForbidden:           true,
		http.StatusNotFound:            true,
		http.StatusUnprocessableEntity: true,
		http.StatusRequestTimeout:      false,
		http.StatusConflict:            false,
		http.StatusTooManyRequests:     false,
		http.StatusInternalServerError: false,
		http.StatusServiceUnavailable:  false,
	} {
		if got := refused(fmt.Errorf("wrapped: %w", &statusError{code: code})); got != want {
			t.Errorf("refused(%d) = %v, want %v", code, got, want)
		}
	}
	if refused(errors.New("connection reset")) {
		t.Error("a transport error counts as refused")
	}
}

func TestParseRoutes(t *testing.T) {
	for _, bad := range []string{"", "magni.example.test", "=x", "a.test=s1,a.test=s2", "a.x=s1,a.y=s2"} {
		if _, err := parseRoutes(bad, time.Now()); err == nil {
			t.Errorf("parseRoutes(%q) succeeded", bad)
		}
	}
	routes, err := parseRoutes("Magni.Example.Test=mooring-s-magni,", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	r := routes[0]
	if r.host != "magni.example.test" || r.name != "magni" || r.backend != "mooring-s-magni:2222" {
		t.Fatalf("route %+v", r)
	}
}

func TestKubeScaler(t *testing.T) {
	replicas := 0
	api := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path != "/apis/apps/v1/namespaces/ns/statefulsets/mooring-s-magni/scale" ||
			req.Header.Get("Authorization") != "Bearer secret" {
			http.Error(w, "no", http.StatusForbidden)
			return
		}
		if req.Method == http.MethodPatch {
			if req.Header.Get("Content-Type") != "application/merge-patch+json" {
				http.Error(w, "no", http.StatusUnsupportedMediaType)
				return
			}
			var s scale
			if err := json.NewDecoder(req.Body).Decode(&s); err != nil {
				http.Error(w, "no", http.StatusBadRequest)
				return
			}
			replicas = s.Spec.Replicas
		}
		// Like the API server: spec.replicas is left out when zero.
		spec := map[string]int{}
		if replicas > 0 {
			spec["replicas"] = replicas
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"kind": "Scale", "spec": spec})
	}))
	defer api.Close()

	dir := t.TempDir()
	for name, data := range map[string]string{"namespace": "ns\n", "token": "secret\n"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	u, err := url.Parse(api.URL)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("KUBERNETES_SERVICE_HOST", u.Hostname())
	t.Setenv("KUBERNETES_SERVICE_PORT", u.Port())
	if _, err := newKubeScaler(dir); err == nil {
		t.Fatal("newKubeScaler without ca.crt succeeded")
	}
	if err := os.WriteFile(filepath.Join(dir, "ca.crt"), pemOf(api.Certificate().Raw), 0o600); err != nil {
		t.Fatal(err)
	}
	k, err := newKubeScaler(dir)
	if err != nil {
		t.Fatal(err)
	}
	if n, err := k.Replicas("mooring-s-magni"); err != nil || n != 0 {
		t.Fatalf("Replicas: %d, %v", n, err)
	}
	if err := k.Scale("mooring-s-magni", 1); err != nil {
		t.Fatal(err)
	}
	if n, err := k.Replicas("mooring-s-magni"); err != nil || n != 1 {
		t.Fatalf("Replicas after Scale: %d, %v", n, err)
	}
	if _, err := k.Replicas("other"); err == nil {
		t.Fatal("Replicas of a StatefulSet the token may not read succeeded")
	}
}

func pemOf(der []byte) []byte {
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
}
