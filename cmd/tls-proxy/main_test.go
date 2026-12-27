package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"io"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func writePair(t *testing.T, dir, cn string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano()),
		Subject:      pkix.Name{CommonName: cn},
		DNSNames:     []string{cn},
		NotBefore:    time.Now().Add(-time.Minute),
		NotAfter:     time.Now().Add(time.Hour),
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	if err := os.WriteFile(filepath.Join(dir, "tls.crt"), certPEM, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "tls.key"), keyPEM, 0o600); err != nil {
		t.Fatal(err)
	}
}

func servedCN(t *testing.T, addr string) string {
	t.Helper()
	c, err := tls.Dial("tcp", addr, &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	return c.ConnectionState().PeerCertificates[0].Subject.CommonName
}

func TestForwardAndReload(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "one.test")

	// An echo server standing in for sshd: it answers after the client's
	// half-close, which forward must pass on.
	backend, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	go func() {
		for {
			c, err := backend.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				data, _ := io.ReadAll(c)
				_, _ = c.Write(data)
			}()
		}
	}()

	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{GetCertificate: store.get})
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go serve(ln, backend.Addr().String(), "", 8)

	c, err := tls.Dial("tcp", ln.Addr().String(), &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := c.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	if err := c.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(c)
	c.Close()
	if err != nil || string(got) != "ping" {
		t.Fatalf("echo through the proxy: %q, %v", got, err)
	}

	if cn := servedCN(t, ln.Addr().String()); cn != "one.test" {
		t.Fatalf("served %s, want one.test", cn)
	}

	// A half-written pair keeps the current certificate.
	if err := os.WriteFile(filepath.Join(dir, "tls.key"), []byte("partial"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := store.reload(); err == nil {
		t.Fatal("reload accepted a broken key")
	}
	if cn := servedCN(t, ln.Addr().String()); cn != "one.test" {
		t.Fatalf("served %s after a broken update, want one.test", cn)
	}

	writePair(t, dir, "two.test")
	if changed, err := store.reload(); err != nil || !changed {
		t.Fatalf("reload: changed=%v, %v", changed, err)
	}
	if cn := servedCN(t, ln.Addr().String()); cn != "two.test" {
		t.Fatalf("served %s after renewal, want two.test", cn)
	}
}

// With one slot taken by an idle connection, a second is closed at once and
// the first still works; when the first ends, a new one is served again.
func TestConnectionLimit(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "limit.test")

	backend, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	go func() {
		for {
			c, err := backend.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				_, _ = io.Copy(c, c)
			}()
		}
	}()

	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{GetCertificate: store.get})
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go serve(ln, backend.Addr().String(), "", 1)

	cfg := &tls.Config{InsecureSkipVerify: true}
	first, err := tls.Dial("tcp", ln.Addr().String(), cfg)
	if err != nil {
		t.Fatal(err)
	}
	echo := func(c *tls.Conn) error {
		if _, err := c.Write([]byte("x")); err != nil {
			return err
		}
		_ = c.SetReadDeadline(time.Now().Add(2 * time.Second))
		_, err := io.ReadFull(c, make([]byte, 1))
		return err
	}
	if err := echo(first); err != nil {
		t.Fatalf("first connection: %v", err)
	}

	if second, err := tls.Dial("tcp", ln.Addr().String(), cfg); err == nil {
		defer second.Close()
		if err := echo(second); err == nil {
			t.Fatal("a second connection was served past the limit")
		}
	}
	if err := echo(first); err != nil {
		t.Fatalf("first connection after a refused one: %v", err)
	}

	first.Close()
	deadline := time.Now().Add(5 * time.Second)
	for {
		c, err := tls.Dial("tcp", ln.Addr().String(), cfg)
		if err == nil {
			err = echo(c)
			c.Close()
		}
		if err == nil {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("no connection served after the slot was freed: %v", err)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// sshd closes a connection whose client stays silent (LoginGraceTime). The
// slot must come free a grace period later, though the client never reads,
// writes or closes. The probe fails while the slot is taken.
func TestSlotFreedWhenBackendCloses(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "silent.test")

	backend, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	closeNow := make(chan struct{})
	go func() {
		for {
			c, err := backend.Accept()
			if err != nil {
				return
			}
			go func() {
				<-closeNow
				c.Close()
			}()
		}
	}()

	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{GetCertificate: store.get})
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go serve(ln, backend.Addr().String(), "", 1)

	silent, err := tls.Dial("tcp", ln.Addr().String(), &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	defer silent.Close()

	if err := probe(ln.Addr().String()); err == nil {
		t.Fatal("the probe passed with every slot taken")
	}

	closed := time.Now()
	close(closeNow)
	deadline := closed.Add(closeGrace + 5*time.Second)
	for probe(ln.Addr().String()) != nil {
		if time.Now().After(deadline) {
			t.Fatal("the slot of a silent client was not freed after the backend closed")
		}
		time.Sleep(50 * time.Millisecond)
	}

	// The silent client got the backend's EOF.
	_ = silent.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := io.ReadAll(silent); err != nil {
		t.Fatalf("silent client: %v", err)
	}
}

// After the client's half-close, sshd may still answer, within the grace
// period; the answer arrives and the slot comes free.
func TestHalfCloseAnswerAfterClientEOF(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "half.test")

	backend, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	go func() {
		for {
			c, err := backend.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				data, _ := io.ReadAll(c)
				time.Sleep(time.Second)
				_, _ = c.Write(data)
			}()
		}
	}()

	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{GetCertificate: store.get})
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go serve(ln, backend.Addr().String(), "", 1)

	c, err := tls.Dial("tcp", ln.Addr().String(), &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := c.Write([]byte("late")); err != nil {
		t.Fatal(err)
	}
	if err := c.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(c)
	c.Close()
	if err != nil || string(got) != "late" {
		t.Fatalf("answer after the half-close: %q, %v", got, err)
	}

	deadline := time.Now().Add(5 * time.Second)
	for probe(ln.Addr().String()) != nil {
		if time.Now().After(deadline) {
			t.Fatal("the slot was not freed after both sides closed")
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// banner starts a backend that greets every connection with name and closes.
func banner(t *testing.T, name string) net.Listener {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			_, _ = c.Write([]byte(name))
			_ = c.Close()
		}
	}()
	return ln
}

// greeting connects with the ALPN protocols given and returns the negotiated
// protocol and what the backend said.
func greeting(t *testing.T, addr string, protos ...string) (string, string) {
	t.Helper()
	c, err := tls.Dial("tcp", addr, &tls.Config{InsecureSkipVerify: true, NextProtos: protos})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(5 * time.Second))
	data, _ := io.ReadAll(c)
	return c.ConnectionState().NegotiatedProtocol, string(data)
}

func TestHTTPByALPN(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "alpn.test")
	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	sshd := banner(t, "sshd")
	web := banner(t, "web")

	ln, err := tls.Listen("tcp", "127.0.0.1:0", tlsConfig(store, true))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go serve(ln, sshd.Addr().String(), web.Addr().String(), 8)

	for _, tc := range []struct {
		name       string
		protos     []string
		proto, got string
	}{
		{"no ALPN and nothing sent, as an ssh client that waits for the banner", nil, "", "sshd"},
		{"an HTTP/1.1 client", []string{"http/1.1"}, "http/1.1", "web"},
		{"a browser, which prefers h2", []string{"h2", "http/1.1"}, "http/1.1", "web"},
	} {
		proto, got := greeting(t, ln.Addr().String(), tc.protos...)
		if proto != tc.proto || got != tc.got {
			t.Errorf("%s: negotiated %q and reached %q, want %q and %q", tc.name, proto, got, tc.proto, tc.got)
		}
	}

	// A client that speaks only something else is refused in the handshake
	// and reaches neither backend.
	if c, err := tls.Dial("tcp", ln.Addr().String(), &tls.Config{InsecureSkipVerify: true, NextProtos: []string{"h2"}}); err == nil {
		c.Close()
		t.Error("an h2-only client completed the handshake")
	}
}

// echo starts a backend that answers with name and the first n bytes it got.
func echo(t *testing.T, name string, n int) net.Listener {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				buf := make([]byte, n)
				_ = c.SetDeadline(time.Now().Add(5 * time.Second))
				got, _ := io.ReadFull(c, buf)
				_, _ = c.Write([]byte(name + ":" + string(buf[:got])))
			}()
		}
	}()
	return ln
}

// A client that offers no ALPN is told apart by what it sends first, and the
// backend gets those bytes too.
func TestHTTPByFirstBytesWithoutALPN(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "sniff.test")
	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, sent, want string
	}{
		{"an HTTP client without ALPN, as ureq", "GET / HTTP/1.1\r\n", "web:GET / HTTP/1.1\r\n"},
		{"an ssh client, which sends its identification at once", "SSH-2.0-OpenSSH\r\n", "sshd:SSH-2.0-OpenSSH\r\n"},
	} {
		sshd := echo(t, "sshd", len(tc.sent))
		web := echo(t, "web", len(tc.sent))
		ln, err := tls.Listen("tcp", "127.0.0.1:0", tlsConfig(store, true))
		if err != nil {
			t.Fatal(err)
		}
		go serve(ln, sshd.Addr().String(), web.Addr().String(), 8)

		c, err := tls.Dial("tcp", ln.Addr().String(), &tls.Config{InsecureSkipVerify: true})
		if err != nil {
			t.Fatal(err)
		}
		_ = c.SetDeadline(time.Now().Add(5 * time.Second))
		if _, err := c.Write([]byte(tc.sent)); err != nil {
			t.Fatal(err)
		}
		got, _ := io.ReadAll(c)
		c.Close()
		ln.Close()
		if string(got) != tc.want {
			t.Errorf("%s: got %q, want %q", tc.name, got, tc.want)
		}
	}
}

func TestNoHTTPWithoutAddress(t *testing.T) {
	dir := t.TempDir()
	writePair(t, dir, "plain.test")
	store, err := newCertStore(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	sshd := banner(t, "sshd")

	ln, err := tls.Listen("tcp", "127.0.0.1:0", tlsConfig(store, false))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go serve(ln, sshd.Addr().String(), "", 8)

	// Without HTTP_ADDRESS no protocol is offered: every client reaches sshd.
	proto, got := greeting(t, ln.Addr().String(), "http/1.1")
	if proto != "" || got != "sshd" {
		t.Errorf("negotiated %q and reached %q, want no protocol and sshd", proto, got)
	}
}
