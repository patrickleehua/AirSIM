package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"airsim.local/mu300/internal/gateway"
	"airsim.local/mu300/internal/pairing"
)

// The iOS client binary, this gateway and the patched Agent run as three
// processes over loopback TCP. The modem and the DSP bridge are simulated.
func TestProtocolLiveIOSClient(t *testing.T) {
	client, agentTest := os.Getenv("PROTOCOL_IOS_CLIENT"), os.Getenv("PROTOCOL_AGENT_TEST")
	if client == "" || agentTest == "" {
		t.Skip("needs the macOS iOS-source client; fixtures still cover the wire format")
	}
	// The gateway dials this fixed address; refuse to run beside a real bridge.
	dsp, err := net.Listen("tcp", "127.0.0.1:7580")
	if err != nil {
		t.Skip("127.0.0.1:7580 is in use")
	}
	defer dsp.Close()
	listen := func() (net.Listener, string) {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		return l, strconv.Itoa(l.Addr().(*net.TCPAddr).Port)
	}
	reserved, agentPort := listen()
	reserved.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Second)
	defer cancel()
	agent := exec.CommandContext(ctx, agentTest, "-test.run", "^TestProtocolServe$")
	agent.Dir = t.TempDir()
	agent.Env = append(os.Environ(), "PROTOCOL_SERVE=127.0.0.1:"+agentPort)
	hold, _ := agent.StdinPipe()
	if err := agent.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { hold.Close(); _ = agent.Wait() }()

	// Production code names the Agent's fixed port; only the test moves it.
	original := http.DefaultTransport
	http.DefaultTransport = callTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "127.0.0.1:8575" {
			r = r.Clone(r.Context())
			r.URL.Host = "127.0.0.1:" + agentPort
		}
		return original.RoundTrip(r)
	})
	defer func() { http.DefaultTransport = original }()
	for start := time.Now(); ; time.Sleep(50 * time.Millisecond) {
		if resp, err := http.Get("http://127.0.0.1:8575/api/health"); err == nil {
			resp.Body.Close()
			break
		}
		if time.Since(start) > 10*time.Second {
			t.Fatal("simulated Agent did not start")
		}
	}

	pairL, pairPort := listen()
	controlL, controlPort := listen()
	pcmL, pcmPort := listen()
	g, err := gateway.New(filepath.Join(t.TempDir(), "keys.json"), "mu300-fixture")
	if err != nil {
		t.Fatal(err)
	}
	g.SetEarlyMediaBackend(gateway.NewMU300EarlyMediaBackend(func(context.Context) (io.ReadCloser, error) { return nil, io.EOF }))
	settings := managementSettings{}
	settings.ControlPort, _ = strconv.Atoi(controlPort)
	settings.PCMPort, _ = strconv.Atoi(pcmPort)
	d := &daemon{gateway: g, deviceID: "mu300-fixture", client: &http.Client{Timeout: 10 * time.Second},
		settings: settings, directHosts: map[string]bool{"127.0.0.1": true}}
	public := http.NewServeMux()
	public.HandleFunc("/pair/v1/info", d.pairInfo)
	public.HandleFunc("/pair/v1/claim", d.claim)
	public.HandleFunc("/sim/pair", func(w http.ResponseWriter, r *http.Request) {
		s, _ := pairing.New(time.Now())
		d.mu.Lock()
		d.session = s
		d.mu.Unlock()
		json.NewEncoder(w).Encode(map[string]string{"code": s.Code})
	})
	// Same limits as main(). The private-source filter is not under test here.
	pairServer := &http.Server{Handler: public, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second}
	controlServer := &http.Server{Handler: d.gateway, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 80 * time.Second}
	go pairServer.Serve(pairL)
	go controlServer.Serve(controlL)
	defer pairServer.Close()
	defer controlServer.Close()
	defer pcmL.Close()
	go func() {
		for {
			c, err := pcmL.Accept()
			if err != nil {
				return
			}
			go g.ServePCM(ctx, c)
		}
	}()
	uplink := make(chan []byte, 1)
	go protocolDSP(dsp, uplink)

	out, err := exec.CommandContext(ctx, client, "live", pairPort, controlPort, pcmPort, agentPort).CombinedOutput()
	text := string(out)
	for _, line := range strings.Split(strings.TrimSpace(text), "\n") {
		if strings.HasPrefix(line, "FAIL") {
			t.Error(line)
		} else {
			t.Log(line)
		}
	}
	if err != nil || !strings.Contains(text, "DONE") {
		t.Fatalf("iOS client stopped early: %v", err)
	}
	select {
	case got := <-uplink:
		for i := 0; i < 800; i++ {
			if v := int16(binary.LittleEndian.Uint16(got[i*2:])); v != int16(i-400) {
				t.Fatalf("uplink sample %d is %d", i, v)
			}
		}
	case <-time.After(2 * time.Second):
		t.Error("the DSP side never received the 100 ms uplink burst")
	}
}

// Stands in for audio.Bridge.Handle: same hello, acknowledgement and frame size.
// Downlink is a ramp cut at awkward boundaries, glued to the acknowledgement.
func protocolDSP(l net.Listener, uplink chan<- []byte) {
	for {
		c, err := l.Accept()
		if err != nil {
			return
		}
		r := bufio.NewReader(c)
		if line, err := r.ReadString('\n'); err != nil || line != "AIRSIMPCM1\n" {
			c.Close()
			continue
		}
		down := []byte("AIRSIMREADY")
		for i := 0; i < 800; i++ {
			down = binary.LittleEndian.AppendUint16(down, uint16(i))
		}
		// The client hangs up once it has the whole downlink, so the last piece
		// waits until its microphone burst has arrived here.
		for len(down) > 0 {
			n := min(len(down), 333)
			if n == len(down) {
				got := make([]byte, 1600)
				if _, err := io.ReadFull(r, got); err == nil {
					select {
					case uplink <- got:
					default:
					}
				}
			}
			c.Write(down[:n])
			down = down[n:]
			time.Sleep(5 * time.Millisecond)
		}
		io.Copy(io.Discard, r)
		c.Close()
	}
}
