//go:debug x509usefallbackroots=1

package main

// Simulated surroundings for relay_test.go. The Relay is the real Worker source
// in the real workerd runtime; APNs, the phone, the modem and the DSP are
// simulated. Every key, token, number and message is made up for the run.

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

const (
	simAgentID = "mu300-relay-fixture"
	simBundle  = "com.example.airsim"
	simCaller  = "15550001111"
)

type simPush struct {
	host, path, topic, kind, priority string
	payload                           map[string]any
}

type relaySim struct {
	t          *testing.T
	origin     string // what the Agent and the phone see: https://127.0.0.1:port
	httpPort   int
	capnp      string
	process    *exec.Cmd
	logs       *lockedBuffer
	dashboard  string
	apnsKey    *ecdsa.PrivateKey
	client     *http.Client
	strays     atomic.Int32 // requests to anything but the fake APNs
	badPushes  atomic.Int32 // pushes that APNs itself would refuse
	blockAgent atomic.Bool  // the Agent's command channel is unreachable
	private    bool         // the self-hosted private Relay instead of the ordinary one
	maintain   int          // its maintenance port, where invitations come from

	mu     sync.Mutex
	pushes []simPush
	wakes  []string // bodies sent to the wake gateway of a private Relay

	agent    *agent
	modem    *protocolModem
	dspCalls atomic.Int32
	uplink   chan []byte
	secret   string
	phone    map[string]any // device_id and device_secret, as in every phone request
}

type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}
func (l *lockedBuffer) String() string { l.mu.Lock(); defer l.mu.Unlock(); return l.b.String() }

func simToken() string {
	b := make([]byte, 32)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func simListen(t *testing.T) (net.Listener, int) {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	return l, l.Addr().(*net.TCPAddr).Port
}

func simFreePort(t *testing.T) int {
	l, port := simListen(t)
	l.Close()
	return port
}

func newRelaySim(t *testing.T, private bool) *relaySim {
	t.Helper()
	dir := t.TempDir()
	s := &relaySim{t: t, logs: &lockedBuffer{}, dashboard: simToken(), secret: simToken(), uplink: make(chan []byte, 1), httpPort: simFreePort(t), maintain: simFreePort(t), private: private}
	sum := sha256.Sum256([]byte(s.secret))
	s.phone = map[string]any{"device_id": "phone-" + hex.EncodeToString(sum[:8]), "device_secret": s.secret}
	if private {
		s.phone["device_id"] = hex.EncodeToString(sum[:16])
	}
	var err error
	if s.apnsKey, err = ecdsa.GenerateKey(elliptic.P256(), rand.Reader); err != nil {
		t.Fatal(err)
	}
	p8, _ := x509.MarshalPKCS8PrivateKey(s.apnsKey)

	apns, apnsPort := simListen(t)
	go http.Serve(apns, http.HandlerFunc(s.serveAPNs))
	sink, sinkPort := simListen(t)
	go http.Serve(sink, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if body, _ := io.ReadAll(r.Body); private && r.Host == "wake.invalid" && r.URL.Path == "/v1/wake/deliver" {
			s.mu.Lock()
			s.wakes = append(s.wakes, string(body))
			s.mu.Unlock()
			return
		}
		s.strays.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))

	s.serveTLS(t)
	config := map[string]string{"APNS_TEAM_ID": "SIMTEAM001", "APNS_KEY_ID": "SIMKEY0001", "ALLOWED_BUNDLE_ID": simBundle, "DASHBOARD_TOKEN": s.dashboard,
		"APNS_P8": string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: p8}))}
	if private { // no Apple key at all
		config = map[string]string{"ALLOWED_BUNDLE_ID": simBundle, "DASHBOARD_TOKEN": s.dashboard, "PRIVATE_ORIGIN": s.origin, "WAKE_GATEWAY_URL": "https://wake.invalid"}
	}
	settings, _ := json.Marshal(map[string]any{"dataDir": filepath.Join(dir, "relay-data"), "httpPort": s.httpPort, "maintenancePort": s.maintain, "apnsPort": apnsPort, "sinkPort": sinkPort, "config": config})
	file := filepath.Join(dir, "settings.json")
	s.capnp = filepath.Join(dir, "relay.capnp")
	if os.Mkdir(filepath.Join(dir, "relay-data"), 0700) != nil || os.WriteFile(file, settings, 0600) != nil {
		t.Fatal("cannot write the Relay settings")
	}
	if out, err := exec.Command("node", os.Getenv("RELAY_SIM_CONFIG"), os.Getenv("RELAY_SIM_REPO"), file, s.capnp).CombinedOutput(); err != nil {
		t.Fatalf("Relay config: %v %s", err, out)
	}
	s.startRelay()
	t.Cleanup(s.stopRelay)
	s.startAgent(t)
	return s
}

// The Agent and iOS insist on HTTPS and WSS. Production puts Cloudflare or Nginx
// here; this is a loopback proxy with a certificate that lives for one run.
func (s *relaySim) serveTLS(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "simulated Relay"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)}, IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	certificate, _ := x509.ParseCertificate(der)
	roots := x509.NewCertPool()
	roots.AddCert(certificate)
	x509.SetFallbackRoots(roots) // with the go:debug line at the top: the only trusted root
	target := &url.URL{Scheme: "http", Host: fmt.Sprintf("127.0.0.1:%d", s.httpPort)}
	proxy := &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(target)
			r.Out.Host = r.In.Host
			r.Out.Header.Set("X-Forwarded-Proto", "https")
		},
		ErrorHandler: func(http.ResponseWriter, *http.Request, error) { panic(http.ErrAbortHandler) },
		ErrorLog:     log.New(io.Discard, "", 0),
	}
	l, port := simListen(t)
	s.origin = fmt.Sprintf("https://127.0.0.1:%d", port)
	server := &http.Server{ErrorLog: log.New(io.Discard, "", 0), Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if s.blockAgent.Load() && (strings.HasSuffix(r.URL.Path, "/commands/connect") || strings.HasSuffix(r.URL.Path, "/commands/pull")) {
			panic(http.ErrAbortHandler)
		}
		proxy.ServeHTTP(w, r)
	})}
	go server.Serve(tls.NewListener(l, &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}, NextProtos: []string{"http/1.1"}}))
	s.client = &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

func (s *relaySim) startRelay() {
	s.t.Helper()
	s.process = exec.Command(os.Getenv("RELAY_SIM_WORKERD"), "serve", s.capnp)
	s.process.Stdout, s.process.Stderr = s.logs, s.logs
	if err := s.process.Start(); err != nil {
		s.t.Fatal(err)
	}
	s.until("the Relay to start", 20*time.Second, func() bool {
		resp, err := s.client.Get(s.origin + "/healthz")
		if err == nil {
			resp.Body.Close()
		}
		return err == nil && resp.StatusCode == 200
	})
}

func (s *relaySim) stopRelay() {
	_ = s.process.Process.Kill() // as in a crash: nothing is flushed for us
	_ = s.process.Wait()
}

// serveAPNs stands where self-hosted/apns-bridge.mjs does. The Worker still
// builds the complete request for Apple's host, including the signed token.
func (s *relaySim) serveAPNs(w http.ResponseWriter, r *http.Request) {
	var payload map[string]any
	body, _ := io.ReadAll(r.Body)
	if json.Unmarshal(body, &payload) != nil || len(body) > 4096 || !s.validProviderToken(r.Header.Get("Authorization")) {
		s.badPushes.Add(1)
		w.WriteHeader(403)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pushes = append(s.pushes, simPush{r.Header.Get("X-Airsim-Apns-Origin"), r.URL.Path, r.Header.Get("Apns-Topic"), r.Header.Get("Apns-Push-Type"), r.Header.Get("Apns-Priority"), payload})
}

func (s *relaySim) validProviderToken(header string) bool {
	parts := strings.Split(strings.TrimPrefix(header, "bearer "), ".")
	if len(parts) != 3 {
		return false
	}
	var head struct{ Alg, Kid string }
	var claims struct {
		Iss string
		Iat int64
	}
	h, _ := base64.RawURLEncoding.DecodeString(parts[0])
	c, _ := base64.RawURLEncoding.DecodeString(parts[1])
	signature, _ := base64.RawURLEncoding.DecodeString(parts[2])
	if json.Unmarshal(h, &head) != nil || json.Unmarshal(c, &claims) != nil || len(signature) != 64 {
		return false
	}
	age := time.Since(time.Unix(claims.Iat, 0))
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	return head.Alg == "ES256" && head.Kid == "SIMKEY0001" && claims.Iss == "SIMTEAM001" && age > -time.Minute && age < time.Hour &&
		ecdsa.Verify(&s.apnsKey.PublicKey, digest[:], new(big.Int).SetBytes(signature[:32]), new(big.Int).SetBytes(signature[32:]))
}

func (s *relaySim) startAgent(t *testing.T) {
	s.agent, s.modem = protocolAgent(t)
	t.Setenv("AIRSIM_MU300_MODE", "cloud")
	t.Setenv("AIRSIM_MU300_RELAY", s.origin) // as entered in LuCI
	if s.private {
		t.Setenv("AIRSIM_MU300_RELAY", "")
	}
	pushDNSServers = nil // no name is ever looked up
	dsp, port := simListen(t)
	go s.serveDSP(dsp)
	a := s.agent
	a.voiceBackend.endpoint = fmt.Sprintf("127.0.0.1:%d", port)
	a.push.onCallDelivered = a.startCloudCall
	go a.mu300PollLoop()
	go a.mu300SMSPollLoop()
	go a.cloudHeartbeatLoop()
	go a.cloudCommandLoop()
}

// serveDSP speaks the local PCM protocol: 20 ms frames whose first sample
// counts up, and the same the other way.
func (s *relaySim) serveDSP(l net.Listener) {
	for {
		c, err := l.Accept()
		if err != nil {
			return
		}
		s.dspCalls.Add(1)
		go func() {
			defer c.Close()
			hello := make([]byte, 11)
			if _, err := io.ReadFull(c, hello); err != nil || string(hello) != "AIRSIMPCM1\n" {
				return
			}
			c.Write([]byte("AIRSIMREADY"))
			go func() {
				frame := make([]byte, cloudPCMFrameBytes)
				for {
					if _, err := io.ReadFull(c, frame); err != nil {
						return
					}
					select {
					case s.uplink <- append([]byte(nil), frame...):
					default:
					}
				}
			}()
			for n := 0; ; n++ {
				if _, err := c.Write(simFrame(n, 1)); err != nil {
					return
				}
				time.Sleep(20 * time.Millisecond)
			}
		}()
	}
}

func simFrame(n int, mark byte) []byte {
	frame := bytes.Repeat([]byte{mark}, cloudPCMFrameBytes)
	frame[0], frame[1] = byte(n), byte(n>>8)
	return frame
}

func (s *relaySim) until(what string, limit time.Duration, check func() bool) {
	s.t.Helper()
	for deadline := time.Now().Add(limit); time.Now().Before(deadline); time.Sleep(25 * time.Millisecond) {
		if check() {
			return
		}
	}
	s.t.Fatalf("timed out waiting for %s", what)
}

// post sends a phone request. The phone's identity is added unless overridden.
func (s *relaySim) post(path string, body map[string]any) (int, map[string]any) {
	s.t.Helper()
	full := map[string]any{}
	for _, m := range []map[string]any{s.phone, body} {
		for k, v := range m {
			full[k] = v
		}
	}
	data, _ := json.Marshal(full)
	resp, err := s.client.Post(s.origin+path, "application/json", bytes.NewReader(data))
	if err != nil {
		s.t.Fatal(err)
	}
	defer resp.Body.Close()
	var out map[string]any
	json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out
}

func (s *relaySim) push(from int, match func(simPush) bool) *simPush {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, p := range s.pushes[from:] {
		if match(p) {
			return &p
		}
	}
	return nil
}
func (s *relaySim) pushCount() int { s.mu.Lock(); defer s.mu.Unlock(); return len(s.pushes) }

func (s *relaySim) modemLog() string {
	s.modem.mu.Lock()
	defer s.modem.mu.Unlock()
	return strings.Join(s.modem.log, " ")
}
func (s *relaySim) clearModemLog() { s.modem.mu.Lock(); s.modem.log = nil; s.modem.mu.Unlock() }

func (s *relaySim) callState() string {
	s.agent.mu.RLock()
	defer s.agent.mu.RUnlock()
	if s.agent.calls.Active == nil {
		return ""
	}
	return s.agent.calls.Active.State
}

func (s *relaySim) socket(address, bearer string) (*cloudWebSocket, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	return dialCloudWebSocketAuthorized(ctx, address, bearer)
}
