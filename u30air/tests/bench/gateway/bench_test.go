package main

// Overlaid onto the gateway by ../run.sh. Starts the same pieces as main(): the
// pairing, control and PCM listeners, the gateway and the real audio bridge.
// Only the modem and the DSP behind them are simulated.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"airsim.local/mu300/internal/gateway"
	"github.com/grandcat/zeroconf"
)

type bench struct {
	root, host, agentAddress string
	d                        *daemon
	dsp                      *benchDSP
	modem                    *http.Client
	agent, modemProcess      *benchChild
	stop                     context.CancelFunc
	closers                  []func()
}

type benchChild struct {
	cmd  *exec.Cmd
	hold interface{ Close() error }
	done chan struct{}
}

func (c *benchChild) kill() {
	_ = c.cmd.Process.Kill()
	<-c.done
	c.hold.Close()
}

// The child ends when its standard input closes, so it cannot outlive the bench.
func (b *bench) child(test string) (*benchChild, error) {
	cmd := exec.Command(os.Getenv("BENCH_AGENT_TEST"), "-test.run", "^"+test+"$", "-test.timeout", "0")
	cmd.Dir = b.root
	cmd.Env = append(os.Environ(), "BENCH_AGENT="+b.agentAddress, "TMPDIR="+filepath.Join(b.root, "tmp"))
	log, err := os.OpenFile(filepath.Join(b.root, test+".log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return nil, err
	}
	defer log.Close()
	cmd.Stdout, cmd.Stderr = log, log
	hold, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	c := &benchChild{cmd, hold, make(chan struct{})}
	go func() { _ = cmd.Wait(); close(c.done) }()
	return c, nil
}

func (b *bench) startAgent() error {
	var err error
	if b.agent, err = b.child("TestBenchAgent"); err != nil {
		return err
	}
	for start := time.Now(); time.Since(start) < 20*time.Second; time.Sleep(50 * time.Millisecond) {
		if resp, err := http.Get("http://127.0.0.1:8575/api/health"); err == nil {
			resp.Body.Close()
			return nil
		}
		select {
		case <-b.agent.done:
			return errors.New("the Agent stopped; see TestBenchAgent.log")
		default:
		}
	}
	return errors.New("the Agent did not answer")
}

func (b *bench) restartAgent() error { b.agent.kill(); return b.startAgent() }

func freePort() (int, error) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port, nil
}

// startBench binds ports 8580-8582, or free ones for automated runs, on host.
// An interface name also turns on Bonjour, as on the router.
func startBench(root, host, ifname string, fixedPorts bool) (b *bench, err error) {
	ctx, stop := context.WithCancel(context.Background())
	b = &bench{root: root, host: host, stop: stop}
	defer func() {
		if err != nil {
			b.close()
		}
	}()
	if err = os.Mkdir(filepath.Join(root, "tmp"), 0700); err != nil {
		return b, err
	}
	settings := defaultSettings()
	settings.Mode, settings.Interface = "local", ifname
	agentPort, err := freePort()
	if err != nil {
		return b, err
	}
	b.agentAddress = "127.0.0.1:" + strconv.Itoa(agentPort)
	if !fixedPorts {
		for _, port := range []*int{&settings.PairPort, &settings.ControlPort, &settings.PCMPort} {
			if *port, err = freePort(); err != nil {
				return b, err
			}
		}
	}

	// Production code names the Agent's fixed port; only the bench moves it.
	original := http.DefaultTransport
	http.DefaultTransport = callTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "127.0.0.1:8575" {
			r = r.Clone(r.Context())
			r.URL.Host = b.agentAddress
		}
		return original.RoundTrip(r)
	})
	b.closers = append(b.closers, func() { http.DefaultTransport = original })

	b.modem = &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{DisableKeepAlives: true,
		Dial: func(string, string) (net.Conn, error) { return net.Dial("unix", filepath.Join(root, "modem.sock")) }}}
	if b.modemProcess, err = b.child("TestBenchModem"); err != nil {
		return b, err
	}
	for start := time.Now(); ; time.Sleep(50 * time.Millisecond) {
		if _, err = b.sim("", ""); err == nil {
			break
		}
		if time.Since(start) > 20*time.Second {
			return b, fmt.Errorf("the simulated modem did not start: %w", err)
		}
	}
	if b.dsp, err = newBenchDSP(filepath.Join(root, "dsp.sock")); err != nil {
		return b, err
	}
	b.closers = append(b.closers, func() { b.dsp.l.Close(); b.dsp.fault() })
	if err = b.startAgent(); err != nil {
		return b, err
	}

	id, err := identity(filepath.Join(root, "agent-id"))
	if err != nil {
		return b, err
	}
	b.d = &daemon{lan: host, ifname: ifname, settings: settings, deviceID: id, client: &http.Client{Timeout: 10 * time.Second}}
	if b.d.gateway, err = gateway.New(filepath.Join(root, "vowlan-clients.json"), id); err != nil {
		return b, err
	}
	b.d.gateway.SetWatchBackend(gateway.NewMU300WatchBackend())
	b.d.gateway.SetEarlyMediaBackend(gateway.NewMU300EarlyMediaBackend(b.d.bridge.OpenEarlyMedia))

	bridge, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return b, err
	}
	os.Setenv("BENCH_DSP", bridge.Addr().String())
	var sessions sync.WaitGroup
	go func() {
		for {
			c, err := bridge.Accept()
			if err != nil {
				return
			}
			sessions.Add(1)
			go func() { defer sessions.Done(); b.d.bridge.Handle(ctx, c) }()
		}
	}()
	b.closers = append(b.closers, func() { bridge.Close(); b.d.gateway.Shutdown(); sessions.Wait() })

	listeners, err := bindDirectListeners([]string{host}, settings)
	if err != nil {
		return b, fmt.Errorf("the pairing, control or PCM port is in use: %w", err)
	}
	b.closers = append(b.closers, listeners.close)
	b.d.directHosts = map[string]bool{host: true}
	public := http.NewServeMux()
	public.HandleFunc("/pair/v1/info", b.d.pairInfo)
	public.HandleFunc("/pair/v1/claim", b.d.claim)
	pair := privatePairing(public)
	if host == "127.0.0.1" {
		pair = public // the production filter accepts private LAN peers only
	}
	endpoint := listeners.endpoints[0]
	pairServer := &http.Server{Handler: pair, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second, MaxHeaderBytes: 8192}
	controlServer := &http.Server{Handler: b.d.gateway, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 80 * time.Second, MaxHeaderBytes: 8192}
	go pairServer.Serve(endpoint.pair)
	go controlServer.Serve(endpoint.control)
	go func() {
		for {
			c, err := endpoint.pcm.Accept()
			if err != nil {
				return
			}
			go b.d.gateway.ServePCM(ctx, c)
		}
	}()
	b.closers = append(b.closers, func() { pairServer.Close(); controlServer.Close(); b.d.closePair("") })
	if i, e := net.InterfaceByName(ifname); e == nil {
		ad, e := zeroconf.Register("AirSIM-MU300-"+id[len(id)-8:], "_airsim-vowlan._tcp", "local.", settings.ControlPort,
			[]string{"v=1", "agent_id=" + id, "agent_kind=mu300", "device_name=AirSIM MU300", "manufacturer=ZTE", "model=MU300", "host=" + host,
				"control_port=" + portText(settings.ControlPort), "pcm_port=" + portText(settings.PCMPort), "caps=control,pcm"}, []net.Interface{*i})
		if e == nil {
			b.closers = append(b.closers, ad.Shutdown)
		}
	}
	return b, nil
}

func (b *bench) close() {
	b.stop()
	for i := len(b.closers) - 1; i >= 0; i-- {
		b.closers[i]()
	}
	for _, c := range []*benchChild{b.agent, b.modemProcess} {
		if c != nil {
			c.kill()
		}
	}
}

type simState struct {
	State  string         `json:"state"`
	Counts map[string]int `json:"counts"`
	SMS    int            `json:"sms"`
}

func (b *bench) sim(do, value string) (simState, error) {
	var s simState
	resp, err := b.modem.Get("http://modem/sim?do=" + do + "&value=" + url.QueryEscape(value))
	if err != nil {
		return s, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return s, errors.New(resp.Status)
	}
	return s, json.NewDecoder(resp.Body).Decode(&s)
}

// local calls one of the gateway's own management handlers, as LuCI does.
func local(handler http.HandlerFunc, method string) map[string]any {
	w := httptest.NewRecorder()
	handler(w, httptest.NewRequest(method, "/", strings.NewReader("")))
	var v map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &v)
	return v
}

func (b *bench) pairingCode() string {
	code, _ := local(b.d.startPair, "POST")["code"].(string)
	return code
}
