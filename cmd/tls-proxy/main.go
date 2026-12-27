// Command tls-proxy is the TLS sidecar: it terminates TLS on :2222 with the
// session's certificate and forwards each connection to sshd on loopback. It
// re-reads the certificate every TLS_RELOAD_INTERVAL, so a cert-manager
// renewal reaches the next handshake without a restart; open connections keep
// the certificate they started with. At most TLS_MAX_CONNECTIONS connections
// are served at once and the rest are closed on accept: the listener is public
// and a handshake costs memory before anyone has authenticated.
//
// With HTTP_ADDRESS set, the same port also serves an HTTP server of the pod:
// the proxy offers the ALPN protocol http/1.1, and a connection that
// negotiated it goes to HTTP_ADDRESS instead of sshd. Browsers ask for it;
// ssh through `openssl s_client` does not, and neither do some HTTP clients,
// so a connection without ALPN is told apart by its first bytes: an ssh
// client opens with "SSH-", and anything else is HTTP.
//
// `tls-proxy activator` is another program in the same binary, the workers'
// activator: see activator.go.
//
// `tls-proxy probe` is the liveness check: it completes a TLS handshake with
// the proxy on loopback and fails when the proxy has no free slot.
package main

import (
	"bytes"
	"crypto/tls"
	"errors"
	"io"
	"log"
	"net"
	"os"
	"os/signal"
	"strconv"
	"sync"
	"syscall"
	"time"
)

func main() {
	log.SetFlags(0)
	log.SetPrefix("tls-proxy: ")

	if len(os.Args) >= 2 && os.Args[1] == "activator" {
		runActivator()
		return
	}
	certFile := env("TLS_CERT", "/tls/tls.crt")
	keyFile := env("TLS_KEY", "/tls/tls.key")
	port := env("TLS_PORT", "2222")
	if len(os.Args) == 2 && os.Args[1] == "probe" {
		if err := probe("127.0.0.1:" + port); err != nil {
			log.Fatalf("probe: %v", err)
		}
		return
	}
	target := env("SSHD_ADDRESS", "127.0.0.1:2223")
	httpTarget := os.Getenv("HTTP_ADDRESS")
	if httpTarget != "" {
		if _, _, err := net.SplitHostPort(httpTarget); err != nil {
			log.Fatalf("HTTP_ADDRESS must be host:port: %v", err)
		}
	}
	interval, err := strconv.Atoi(env("TLS_RELOAD_INTERVAL", "60"))
	if err != nil || interval < 1 {
		log.Fatalf("TLS_RELOAD_INTERVAL must be a positive number of seconds")
	}

	limit, err := strconv.Atoi(env("TLS_MAX_CONNECTIONS", "64"))
	if err != nil || limit < 1 {
		log.Fatalf("TLS_MAX_CONNECTIONS must be a positive number")
	}

	store, err := newCertStore(certFile, keyFile)
	if err != nil {
		log.Fatal(err)
	}
	go store.watch(time.Duration(interval) * time.Second)

	ln, err := tls.Listen("tcp", ":"+port, tlsConfig(store, httpTarget != ""))
	if err != nil {
		log.Fatal(err)
	}

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-stop
		os.Exit(0)
	}()

	serve(ln, target, httpTarget, limit)
}

// alpnHTTP is the ALPN protocol that marks a connection as HTTP.
const alpnHTTP = "http/1.1"

// tlsConfig is the listener's configuration. With withHTTP it offers alpnHTTP,
// so a client that asks for it gets it; h2 is not offered, because the proxy
// passes bytes on and the backend speaks HTTP/1.1.
func tlsConfig(store *certStore, withHTTP bool) *tls.Config {
	cfg := &tls.Config{
		GetCertificate: store.get,
		MinVersion:     tls.VersionTLS12,
	}
	if withHTTP {
		cfg.NextProtos = []string{alpnHTTP}
	}
	return cfg
}

// probe completes a TLS handshake with the proxy at addr. A connection over
// the limit is closed before the handshake, so a proxy with every slot taken
// fails the probe. The certificate is not checked: this is about liveness.
func probe(addr string) error {
	d := &net.Dialer{Timeout: 5 * time.Second}
	c, err := tls.DialWithDialer(d, "tcp", addr, &tls.Config{
		InsecureSkipVerify: true,
		MinVersion:         tls.VersionTLS12,
	})
	if err != nil {
		return err
	}
	return c.Close()
}

func env(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

// serve accepts until the listener fails, and drops a connection arriving
// while limit are in flight, handshakes included. Handshake errors are not
// logged: every TCP probe is one.
func serve(ln net.Listener, target, httpTarget string, limit int) {
	serveFunc(ln, limit, func(c net.Conn) { forward(c, target, httpTarget) })
}

// serveFunc is the accept loop of serve with handle run for each connection
// that got a slot.
func serveFunc(ln net.Listener, limit int, handle func(net.Conn)) {
	slots := make(chan struct{}, limit)
	for {
		c, err := ln.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return
			}
			log.Printf("accept: %v", err)
			time.Sleep(100 * time.Millisecond)
			continue
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				handle(c)
			}()
		default:
			_ = c.Close()
		}
	}
}

// closeGrace is how long the other side gets once one direction has ended.
const closeGrace = 5 * time.Second

// forward completes the handshake, then copies both ways and passes a
// half-close on, as ssh expects. A TCP probe or a failed handshake never
// reaches sshd. There is no idle timeout: sshd's ClientAlive ends a dead
// session. Once one direction has ended, both connections get closeGrace to
// finish, so a client that stays silent after sshd closed cannot hold its
// slot. A connection that negotiated alpnHTTP goes to httpTarget, which is
// set only when the listener offers that protocol; so does one without ALPN
// whose first bytes are not ssh's, and those bytes are passed on first.
func forward(c net.Conn, target, httpTarget string) {
	defer c.Close()
	var first []byte
	if t, ok := c.(*tls.Conn); ok {
		_ = t.SetDeadline(time.Now().Add(10 * time.Second))
		if err := t.Handshake(); err != nil {
			return
		}
		_ = t.SetDeadline(time.Time{})
		if httpTarget != "" {
			if t.ConnectionState().NegotiatedProtocol == alpnHTTP {
				target = httpTarget
			} else if first = sniff(t); len(first) == len(sshPrefix) && string(first) != sshPrefix {
				target = httpTarget
			}
		}
	}
	b, err := net.DialTimeout("tcp", target, 10*time.Second)
	if err != nil {
		log.Printf("dial %s: %v", target, err)
		return
	}
	defer b.Close()
	if len(first) > 0 {
		if _, err := b.Write(first); err != nil {
			return
		}
	}

	splice(c, b)
}

// sshPrefix opens every ssh client's identification string (RFC 4253, 4.2).
const sshPrefix = "SSH-"

// sniffWait is how long a client without ALPN gets to send its first bytes.
// An ssh client may wait for sshd's banner instead, and then waits this long
// for it.
const sniffWait = time.Second

// sniff returns the first len(sshPrefix) bytes of the client, or fewer when
// it sent none within sniffWait. A read deadline leaves a TLS connection
// usable, so the caller reads on afterwards.
func sniff(c net.Conn) []byte {
	buf := make([]byte, len(sshPrefix))
	_ = c.SetReadDeadline(time.Now().Add(sniffWait))
	n, _ := io.ReadFull(c, buf)
	_ = c.SetReadDeadline(time.Time{})
	return buf[:n]
}

// splice copies both ways between the client c and the backend b and passes
// a half-close on. Once one direction has ended, both connections get
// closeGrace to finish.
func splice(c, b net.Conn) {
	type closeWriter interface{ CloseWrite() error }
	done := make(chan struct{}, 2)
	pipe := func(dst, src net.Conn) {
		_, _ = io.Copy(dst, src)
		if w, ok := dst.(closeWriter); ok {
			_ = w.CloseWrite()
		}
		done <- struct{}{}
	}
	go pipe(b, c)
	go pipe(c, b)
	<-done
	deadline := time.Now().Add(closeGrace)
	_ = c.SetDeadline(deadline)
	_ = b.SetDeadline(deadline)
	<-done
}

type certStore struct {
	certFile, keyFile string

	mu     sync.RWMutex
	cert   *tls.Certificate
	loaded []byte
}

func newCertStore(certFile, keyFile string) (*certStore, error) {
	s := &certStore{certFile: certFile, keyFile: keyFile}
	if _, err := s.reload(); err != nil {
		return nil, err
	}
	return s, nil
}

func (s *certStore) get(*tls.ClientHelloInfo) (*tls.Certificate, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.cert, nil
}

// reload swaps in the files' certificate when they changed. A pair that does
// not parse, as during a Secret update, keeps the current one.
func (s *certStore) reload() (bool, error) {
	certPEM, err := os.ReadFile(s.certFile)
	if err != nil {
		return false, err
	}
	keyPEM, err := os.ReadFile(s.keyFile)
	if err != nil {
		return false, err
	}
	both := append(append([]byte{}, certPEM...), keyPEM...)
	s.mu.RLock()
	same := bytes.Equal(both, s.loaded)
	s.mu.RUnlock()
	if same {
		return false, nil
	}
	cert, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return false, err
	}
	s.mu.Lock()
	s.cert, s.loaded = &cert, both
	s.mu.Unlock()
	return true, nil
}

func (s *certStore) watch(every time.Duration) {
	for range time.Tick(every) {
		changed, err := s.reload()
		switch {
		case err != nil:
			log.Printf("certificate not reloaded: %v", err)
		case changed:
			log.Printf("certificate changed, serving the new one")
		}
	}
}
