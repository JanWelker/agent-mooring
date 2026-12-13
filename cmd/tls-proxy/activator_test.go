package main

import (
	"crypto/tls"
	"encoding/json"
	"encoding/pem"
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
type fakeScaler struct {
	mu       sync.Mutex
	replicas map[string]int
	calls    []int
	onScale  func(name string, replicas int)
}

func (f *fakeScaler) Replicas(name string) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.replicas[name], nil
}

func (f *fakeScaler) Scale(name string, replicas int) error {
	f.mu.Lock()
	f.replicas[name] = replicas
	f.calls = append(f.calls, replicas)
	hook := f.onScale
	f.mu.Unlock()
	if hook != nil {
		hook(name, replicas)
	}
	return nil
}

func (f *fakeScaler) get(name string) int {
	n, _ := f.Replicas(name)
	return n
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
