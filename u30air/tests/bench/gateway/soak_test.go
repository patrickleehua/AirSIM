package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"runtime"
	"strconv"
	"testing"
	"time"

	"airsim.local/mu300/internal/gateway"
	"airsim.local/mu300/internal/pairing"
)

const benchNumber = "+12025550123" // reserved for fiction

// benchPhone speaks the iOS client's wire protocol. The protocol tests check
// that format against the iOS sources; here it only has to be driven for long.
type benchPhone struct {
	t          *testing.T
	b          *bench
	key        []byte
	http       *http.Client
	base, pcmA string
	serial     int
	maxJoin    time.Duration // slowest PCM start
	gaps       int           // longest run of 20 ms steps without downlink
	frames     int
}

func (p *benchPhone) check(ok bool, format string, args ...any) bool {
	if !ok {
		p.t.Errorf(format, args...)
	}
	return ok
}

// known reports a proven gap that production code has not closed yet.
func (p *benchPhone) known(id string, closed bool, detail string) {
	switch {
	case closed:
		p.t.Logf("RESOLVED %s: remove this known gap", id)
	case os.Getenv("BENCH_STRICT") == "1":
		p.t.Errorf("GAP %s: %s", id, detail)
	default:
		p.t.Logf("GAP %s: %s", id, detail)
	}
}

func (p *benchPhone) signature(method, path string, body []byte) (stamp, nonce, signature string) {
	raw := make([]byte, 16)
	rand.Read(raw)
	stamp, nonce = strconv.FormatInt(time.Now().Unix(), 10), base64.RawURLEncoding.EncodeToString(raw)
	return stamp, nonce, gateway.Sign(p.key, fmt.Sprintf("%s\n%s\n%s\n%s\n%s", method, path, sha256Hex(body), stamp, nonce))
}

func (p *benchPhone) signed(ctx context.Context, method, path string, body any) *http.Request {
	var raw []byte
	if body != nil {
		raw, _ = json.Marshal(body)
	}
	r, _ := http.NewRequestWithContext(ctx, method, p.base+path, bytes.NewReader(raw))
	stamp, nonce, signature := p.signature(method, path, raw)
	r.Header.Set("X-AirSIM-VoWLAN-Version", "1")
	r.Header.Set("X-AirSIM-VoWLAN-Timestamp", stamp)
	r.Header.Set("X-AirSIM-VoWLAN-Nonce", nonce)
	r.Header.Set("X-AirSIM-VoWLAN-Signature", signature)
	return r
}

func (p *benchPhone) do(method, path string, body any) (int, map[string]any) {
	resp, err := p.http.Do(p.signed(context.Background(), method, path, body))
	if err != nil {
		return 0, nil
	}
	defer resp.Body.Close()
	var v map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&v)
	return resp.StatusCode, v
}

func (p *benchPhone) pair() {
	resp, err := http.Get(fmt.Sprintf("http://%s:%d/pair/v1/info", p.b.host, p.b.d.settings.PairPort))
	if p.check(err == nil && resp.StatusCode == 410, "pairing must be closed before a code is requested") {
		resp.Body.Close()
	}
	code := p.b.pairingCode()
	resp, err = http.Get(fmt.Sprintf("http://%s:%d/pair/v1/info", p.b.host, p.b.d.settings.PairPort))
	if err != nil {
		p.t.Fatal(err)
	}
	var s pairing.Session
	if err := json.NewDecoder(resp.Body).Decode(&struct {
		ID     *string `json:"session_id"`
		Public *string `json:"server_public_key"`
	}{&s.ID, &s.Public}); err != nil {
		p.t.Fatal(err)
	}
	resp.Body.Close()
	registration, _ := json.Marshal(map[string]any{"local_mode": true, "cloud_enabled": false,
		"vowlan_secret": base64.RawURLEncoding.EncodeToString(p.key)})
	for _, try := range []struct {
		code string
		want int
	}{{fmt.Sprintf("%06d", (atoi(code)+1)%1000000), 401}, {code, 200}, {code, 410}} {
		resp, err := http.Post(fmt.Sprintf("http://%s:%d/pair/v1/claim", p.b.host, p.b.d.settings.PairPort), "application/json",
			bytes.NewReader(encryptedPairingBytes(p.t, &s, try.code, registration)))
		if err != nil {
			p.t.Fatal(err)
		}
		resp.Body.Close()
		p.check(resp.StatusCode == try.want, "pairing claim: HTTP %d, want %d", resp.StatusCode, try.want)
	}
}

// poll holds the same two long polls an iPhone holds.
func (p *benchPhone) poll(ctx context.Context) {
	for _, path := range []string{"/api/events", "/api/calls/events"} {
		go func() {
			after := "0"
			for ctx.Err() == nil {
				resp, err := p.http.Do(p.signed(ctx, "GET", path+"?after="+after+"&timeout_ms=25000", nil))
				if err != nil {
					time.Sleep(300 * time.Millisecond)
					continue
				}
				var v struct{ Revision json.Number }
				if json.NewDecoder(resp.Body).Decode(&v) == nil && v.Revision != "" {
					after = v.Revision.String()
				} else {
					after = "0" // the Agent restarted
					time.Sleep(300 * time.Millisecond)
				}
				resp.Body.Close()
			}
		}()
	}
}

// call returns the live call, or an empty state when there is none.
func (p *benchPhone) call() (id, state string) {
	code, v := p.do("GET", "/api/calls/status", nil)
	if code != 200 {
		return "", "unreachable"
	}
	active, _ := v["active"].(map[string]any)
	if active == nil {
		return "", "idle"
	}
	id, _ = active["android_id"].(string)
	state, _ = active["state"].(string)
	return id, state
}

func (p *benchPhone) wait(state string, limit time.Duration) (id string) {
	var got string
	for start := time.Now(); time.Since(start) < limit; time.Sleep(100 * time.Millisecond) {
		if id, got = p.call(); got == state {
			return id
		}
	}
	p.t.Errorf("the call is %q, want %q within %v", got, state, limit)
	return id
}

func (p *benchPhone) sim(do, value string) simState {
	s, err := p.b.sim(do, value)
	if err != nil {
		p.t.Fatal("simulated modem: ", err)
	}
	return s
}

func (p *benchPhone) operation() string {
	p.serial++
	return fmt.Sprintf("bench-%d-%d", os.Getpid(), p.serial)
}

func (p *benchPhone) dial() (id string) {
	code, v := p.do("POST", "/api/calls/dial", map[string]string{"number": benchNumber, "operation_id": p.operation(), "sim_account": "0"})
	id, _ = v["android_id"].(string)
	p.check(code == 200 && id != "" && v["operation_proof"] != nil, "dial: HTTP %d %v", code, v)
	return id
}

func (p *benchPhone) outgoing() (id string) {
	id = p.dial()
	p.sim("answer", "")
	p.wait("active", 4*time.Second)
	return id
}

func (p *benchPhone) incoming() (id string) {
	p.sim("ring", "")
	id = p.wait("incoming", 4*time.Second)
	code, v := p.do("POST", "/api/calls/answer", map[string]string{"call_id": id})
	p.check(code == 200, "answer: HTTP %d %v", code, v)
	p.wait("active", 2*time.Second)
	return id
}

func (p *benchPhone) hangup(id string, want int) {
	code, v := p.do("POST", "/api/calls/hangup", map[string]string{"call_id": id})
	p.check(code == want, "hangup: HTTP %d %v, want %d", code, v, want)
}

// connect opens one PCM session, or returns an error when it is refused.
func (p *benchPhone) connect() (net.Conn, error) {
	start := time.Now()
	c, err := net.DialTimeout("tcp", p.pcmA, 3*time.Second)
	if err != nil {
		return nil, err
	}
	stamp, nonce, signature := p.signature("PCM", "/v1/pcm", nil)
	fmt.Fprintf(c, "AIRSIMVWL1 %s %s %s\n", stamp, nonce, signature)
	c.SetDeadline(time.Now().Add(8 * time.Second)) // as the iPhone waits
	ack := make([]byte, len("AIRSIMREADY"))
	if _, err := io.ReadFull(c, ack); err != nil || string(ack) != "AIRSIMREADY" {
		c.Close()
		return nil, errors.Join(err, errors.New("PCM refused"))
	}
	c.SetDeadline(time.Time{})
	p.maxJoin = max(p.maxJoin, time.Since(start))
	return c, nil
}

// reconnect retries as the iPhone does while the previous session is torn down.
func (p *benchPhone) reconnect() net.Conn {
	var err error
	for start := time.Now(); time.Since(start) < 8*time.Second; time.Sleep(250 * time.Millisecond) {
		var c net.Conn
		if c, err = p.connect(); err == nil {
			return c
		}
	}
	p.t.Error("PCM never started: ", err)
	return nil
}

func sha256Hex(body []byte) string { sum := sha256.Sum256(body); return hex.EncodeToString(sum[:]) }
func atoi(s string) int            { n, _ := strconv.Atoi(s); return n }

func tone(hertz float64, from, samples int) []byte {
	out := make([]byte, samples*2)
	for i := range samples {
		binary.LittleEndian.PutUint16(out[i*2:], uint16(int16(6000*math.Sin(2*math.Pi*hertz*float64(from+i)/8000))))
	}
	return out
}

// loudest returns the strongest 200 ms of one tone, as an amplitude.
func loudest(pcm []byte, hertz float64) (best float64) {
	const window = 1600
	for ; len(pcm) >= window*2; pcm = pcm[window*2:] {
		var re, im float64
		for i := range window {
			v := float64(int16(binary.LittleEndian.Uint16(pcm[i*2:])))
			angle := 2 * math.Pi * hertz * float64(i) / 8000
			re, im = re+v*math.Cos(angle), im+v*math.Sin(angle)
		}
		best = max(best, 2*math.Hypot(re, im)/window)
	}
	return best
}

// talk sends a 1 kHz microphone tone in iPhone-sized 100 ms bursts and checks
// that real-time audio arrives. From two seconds on it must hear both the
// beeps and its own echo.
func (p *benchPhone) talk(c net.Conn, d time.Duration) {
	if c == nil {
		return
	}
	stop := make(chan struct{})
	sent := make(chan struct{})
	go func() {
		defer close(sent)
		tick := time.NewTicker(100 * time.Millisecond)
		defer tick.Stop()
		for n := 0; ; n += 800 {
			if _, err := c.Write(tone(1000, n, 800)); err != nil {
				return
			}
			select {
			case <-stop:
				return
			case <-tick.C:
			}
		}
	}()
	var heard []byte
	frame := make([]byte, 320)
	last, start := time.Now(), time.Now()
	for time.Since(start) < d {
		c.SetReadDeadline(time.Now().Add(2 * time.Second))
		if _, err := io.ReadFull(c, frame); err != nil {
			p.t.Errorf("PCM stopped after %v of %v: %v", time.Since(start).Round(time.Millisecond), d, err)
			break
		}
		p.gaps = max(p.gaps, int(time.Since(last)/(20*time.Millisecond)))
		last = time.Now()
		heard = append(heard, frame...)
	}
	close(stop)
	<-sent
	c.SetReadDeadline(time.Time{})
	got, want := len(heard)/320, int(d/(20*time.Millisecond))
	p.frames += got
	p.check(got > want*8/10 && got < want*12/10+10, "%d downlink frames in %v, want about %d", got, d, want)
	if d >= 2*time.Second {
		p.check(loudest(heard, beepHertz) > 2000, "no beeps in the downlink")
		p.check(loudest(heard, 1000) > 1500, "no microphone echo in the downlink")
	}
}

// clean is the leak check after every scenario: no call, no audio session, no
// DSP scene and no arecord/aplay may remain.
func (p *benchPhone) clean(name string) {
	var state, left string
	for start := time.Now(); time.Since(start) < 15*time.Second; time.Sleep(100 * time.Millisecond) {
		_, state = p.call()
		dsp := p.b.dsp.state()
		audio, pcm := p.b.d.bridge.Status()["active"], p.b.d.gateway.Diagnostics()["pcm_active"]
		left = fmt.Sprintf("call %s, bridge %v, gateway PCM %v, DSP %+v", state, audio, pcm, dsp)
		if state == "idle" && audio == false && pcm == false && !dsp.Scene && dsp.Captures == 0 && dsp.Plays == 0 {
			p.acknowledge()
			return
		}
	}
	p.t.Errorf("leak after %s: %s", name, left)
	p.sim("drop", "")
}

// The iPhone stores finished calls and then acknowledges them.
func (p *benchPhone) acknowledge() []any {
	_, v := p.do("GET", "/api/calls/status", nil)
	history, _ := v["history"].([]any)
	ids := []string{}
	for _, item := range history {
		if call, ok := item.(map[string]any); ok {
			id, _ := call["id"].(string)
			ids = append(ids, id)
		}
	}
	if len(ids) > 0 {
		code, _ := p.do("POST", "/api/calls/history/ack", map[string]any{"ids": ids})
		p.check(code == 200, "history acknowledgement: HTTP %d", code)
	}
	return history
}

func (p *benchPhone) scenarios(long bool) []scenario {
	list := []scenario{
		{"outgoing call, iPhone hangs up, repeated and expired hangup", func() {
			old := p.outgoing()
			c := p.reconnect()
			p.talk(c, 2500*time.Millisecond)
			code, _ := p.do("POST", "/api/calls/dtmf", map[string]string{"call_id": old, "digit": "5"})
			p.check(code == 200, "DTMF: HTTP %d", code)
			before := p.sim("", "").Counts["CHUP"]
			p.hangup(old, 200)
			c.Close()
			p.hangup(old, 200) // a lost reply makes the iPhone repeat it
			p.check(p.sim("", "").Counts["CHUP"] == before+1, "a repeated hangup reached the modem")
			p.clean("outgoing call")
			p.sim("ring", "")
			id := p.wait("incoming", 4*time.Second)
			code, _ = p.do("POST", "/api/calls/hangup", map[string]string{"call_id": old})
			_, state := p.call()
			p.check(code != 200 && state == "incoming", "an expired hangup got HTTP %d and left the new call %s", code, state)
			code, _ = p.do("POST", "/api/calls/reject", map[string]string{"call_id": id})
			p.check(code == 200, "reject: HTTP %d", code)
		}},
		{"incoming call, remote side hangs up", func() {
			p.incoming()
			c := p.reconnect()
			p.talk(c, time.Second)
			p.sim("drop", "")
			p.wait("idle", 8*time.Second)
			c.Close()
		}},
		{"missed call", func() {
			p.sim("ring", "")
			id := p.wait("incoming", 4*time.Second)
			p.sim("drop", "")
			p.wait("idle", 8*time.Second)
			p.hangup(id, 200) // late, harmless
			missed := false
			for _, item := range p.acknowledge() {
				call, _ := item.(map[string]any)
				missed = missed || call["id"] == id && call["missed"] == true
			}
			p.check(missed, "the missed call is not in the history")
		}},
		{"abrupt disconnect, overlapping PCM, DSP stream failure", func() {
			id := p.outgoing()
			c := p.reconnect()
			p.talk(c, 500*time.Millisecond)
			c.(*net.TCPConn).SetLinger(0) // reset, as when the app is killed
			c.Close()
			c = p.reconnect()
			if second, err := p.connect(); err == nil {
				second.Close()
				p.t.Error("a second PCM session was accepted")
			}
			stranger := *p
			stranger.key = bytes.Repeat([]byte{9}, 32)
			if second, err := stranger.connect(); err == nil {
				second.Close()
				p.t.Error("an unpaired PCM session was accepted")
			}
			code, _ := stranger.do("POST", "/api/calls/hangup", map[string]string{"call_id": id})
			p.check(code == 401, "an unpaired hangup got HTTP %d", code)
			p.talk(c, 500*time.Millisecond) // undisturbed
			p.b.dsp.fault()
			c.SetReadDeadline(time.Now().Add(3 * time.Second))
			_, err := io.Copy(io.Discard, c)
			p.check(err == nil || !errors.Is(err, os.ErrDeadlineExceeded), "the PCM session survived a dead DSP stream")
			c.Close()
			c = p.reconnect()
			p.talk(c, 500*time.Millisecond)
			p.hangup(id, 200)
			c.Close()
		}},
		{"Agent restart during a call", func() {
			operation := p.operation()
			body := map[string]string{"number": benchNumber, "operation_id": operation}
			_, v := p.do("POST", "/api/calls/dial", body)
			old, _ := v["android_id"].(string)
			p.sim("answer", "")
			p.wait("active", 4*time.Second)
			c := p.reconnect()
			if err := p.b.restartAgent(); err != nil {
				p.t.Fatal(err)
			}
			p.talk(c, time.Second) // audio does not pass through the Agent
			id := p.wait("active", 4*time.Second)
			dials := p.sim("", "").Counts["ATD"]
			p.do("POST", "/api/calls/dial", body)
			p.check(p.sim("", "").Counts["ATD"] == dials, "the same dial operation dialled again after a restart")
			code, _ := p.do("POST", "/api/calls/hangup", map[string]string{"call_id": old})
			_, state := p.call()
			p.check(id == old || code != 200 && state == "active", "a call ID from before the restart got HTTP %d, call %s", code, state)
			p.hangup(id, 200)
			c.Close()
		}},
		{"modem errors and timeouts, silent iPhone", func() {
			p.sim("late", "ATD 7s") // the reply is lost, the call is not
			id := p.outgoing()
			c := p.reconnect() // and then sends nothing, like a phone out of range
			silent := time.Now()
			p.sim("fail", "AT+CLCC 4")
			time.Sleep(4500 * time.Millisecond)
			now, state := p.call()
			p.check(now == id && state == "active", "AT errors turned the call into %q", state)
			p.sim("fail", "AT+CHUP 1")
			code, _ := p.do("POST", "/api/calls/hangup", map[string]string{"call_id": id})
			_, state = p.call()
			p.check(code >= 400 && state == "active", "a refused CHUP got HTTP %d, call %s", code, state)
			c.SetReadDeadline(silent.Add(14 * time.Second))
			_, err := io.Copy(io.Discard, c)
			p.check(!errors.Is(err, os.ErrDeadlineExceeded), "a silent PCM session was not closed after 10 s")
			c.Close()
			p.hangup(id, 200)
			p.clean("silent iPhone")
			p.sim("ring", "")
			id = p.wait("incoming", 4*time.Second)
			p.sim("late", "ATA 6s")
			code, _ = p.do("POST", "/api/calls/answer", map[string]string{"call_id": id})
			p.check(code == 200, "answer with a late modem reply: HTTP %d", code)
			p.hangup(id, 200)
		}},
		{"dial accepted by the modem but never listed", func() {
			p.sim("ghost", "on")
			operation := p.operation()
			code, _ := p.do("POST", "/api/calls/dial", map[string]string{"number": benchNumber, "operation_id": operation})
			p.sim("ghost", "off")
			_, v := p.do("GET", "/api/calls/operation?operation_id="+operation, nil)
			p.check(code == 502 && v["status"] == "unknown", "uncertain dial: HTTP %d, receipt %v", code, v["status"])
		}},
		{"SMS in and out", func() {
			p.serial++
			text := fmt.Sprintf("bench message %d", p.serial)
			p.sim("sms", text)
			var id string
			for start := time.Now(); id == "" && time.Since(start) < 8*time.Second; time.Sleep(200 * time.Millisecond) {
				id = p.inbox(text)
			}
			if p.check(id != "", "the SMS never arrived") {
				p.do("POST", "/api/sms/ack", map[string]any{"ids": []string{id}})
				p.check(p.inbox(text) == "", "an acknowledged SMS came back")
			}
			before := p.sim("", "").SMS
			code, v := p.do("POST", "/api/sms/send", map[string]string{"phone": benchNumber, "message": text, "sim_account": "0"})
			p.check(code == 200 && p.sim("", "").SMS == before+1, "SMS: HTTP %d %v", code, v)
			p.sim("ring", "")
			call := p.wait("incoming", 4*time.Second)
			code, _ = p.do("POST", "/api/sms/send", map[string]string{"phone": benchNumber, "message": text + " again", "sim_account": "0"})
			p.check(code != 200 && p.sim("", "").SMS == before+1, "SMS during a call: HTTP %d", code)
			p.do("POST", "/api/calls/reject", map[string]string{"call_id": call})
		}},
	}
	if long {
		list = append(list, scenario{"DSP needs 9 s, longer than the iPhone waits", func() {
			p.b.dsp.mu.Lock()
			p.b.dsp.startDelay = 9 * time.Second
			p.b.dsp.mu.Unlock()
			id := p.outgoing()
			c, err := p.connect()
			p.check(err != nil, "PCM started before the DSP was ready")
			if c != nil {
				c.Close()
			}
			p.b.dsp.mu.Lock()
			p.b.dsp.startDelay = 0
			p.b.dsp.mu.Unlock()
			c = p.reconnect()
			p.talk(c, 500*time.Millisecond)
			p.hangup(id, 200)
			if c != nil {
				c.Close()
			}
		}})
	}
	return list
}

type scenario struct {
	name string
	run  func()
}

func (p *benchPhone) inbox(text string) string {
	resp, err := p.http.Do(p.signed(context.Background(), "GET", "/api/sms", nil))
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	var list []struct {
		Content string `json:"content"`
		ID      string `json:"delivery_id"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&list)
	for _, m := range list {
		if m.Content == text {
			return m.ID
		}
	}
	return ""
}

type usage struct{ Goroutines, FDs, HeapKiB int }

func (p *benchPhone) usage() (bench, agent usage) {
	p.http.CloseIdleConnections()
	time.Sleep(300 * time.Millisecond)
	runtime.GC()
	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)
	fds, _ := os.ReadDir("/dev/fd")
	bench = usage{runtime.NumGoroutine(), len(fds), int(mem.HeapAlloc >> 10)}
	resp, err := http.Get("http://" + p.b.agentAddress + "/bench/runtime")
	if err != nil {
		p.t.Error(err)
		return
	}
	defer resp.Body.Close()
	var v map[string]int
	_ = json.NewDecoder(resp.Body).Decode(&v)
	return bench, usage{v["goroutines"], v["fds"], v["heap_kib"]}
}

func TestBenchAuto(t *testing.T) {
	if os.Getenv("BENCH_MODE") != "auto" {
		t.Skip("started by run.sh")
	}
	seconds, err := strconv.Atoi(os.Getenv("BENCH_SECONDS"))
	if err != nil || seconds < 1 {
		t.Fatal("--auto needs a number of seconds")
	}
	b, err := startBench(os.Getenv("BENCH_ROOT"), "127.0.0.1", "", false)
	if err != nil {
		t.Fatal(err)
	}
	defer b.close()
	p := &benchPhone{t: t, b: b, key: make([]byte, 32), http: &http.Client{Timeout: 40 * time.Second, Transport: &http.Transport{MaxIdleConnsPerHost: 4}},
		base: fmt.Sprintf("http://%s:%d", b.host, b.d.settings.ControlPort), pcmA: fmt.Sprintf("%s:%d", b.host, b.d.settings.PCMPort)}
	rand.Read(p.key)
	p.sim("manual", "on")
	if code, _ := p.do("GET", "/v1/health", nil); code != 401 {
		t.Errorf("an unpaired phone got HTTP %d", code)
	}
	p.pair()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	p.poll(ctx)
	t.Log("simulated modem and DSP: no real call or SMS")

	// Each pass runs every scenario once. The first pass is the warm-up.
	start, runs := time.Now(), 0
	var firstBench, firstAgent usage
	length := time.Duration(seconds) * time.Second
	var took time.Duration // start another pass only when most of it fits
	for pass := 1; pass == 1 || time.Since(start)+took/2 < length; pass++ {
		passed := time.Now()
		for i, s := range p.scenarios(seconds > 90) {
			began := time.Now()
			s.run()
			p.clean(s.name)
			runs++
			if pass == 1 {
				t.Logf("%-62s %5.1fs", s.name, time.Since(began).Seconds())
				if i == 0 {
					firstBench, firstAgent = p.usage()
				}
			}
			if t.Failed() {
				t.Fatalf("stopped after %q in pass %d, %v", s.name, pass, time.Since(start).Round(time.Second))
			}
		}
		took = time.Since(passed)
		bench, agent := p.usage()
		if pass == 1 && seconds > 90 {
			firstBench, firstAgent = bench, agent
		}
		t.Logf("pass %d, %4.0fs: gateway process %+v, Agent %+v", pass, time.Since(start).Seconds(), bench, agent)
		p.check(bench.Goroutines <= firstBench.Goroutines+6 && agent.Goroutines <= firstAgent.Goroutines+6, "goroutines grew from %d/%d", firstBench.Goroutines, firstAgent.Goroutines)
		p.check(bench.FDs <= firstBench.FDs+6 && agent.FDs <= firstAgent.FDs+6, "open files grew from %d/%d", firstBench.FDs, firstAgent.FDs)
		p.check(bench.HeapKiB <= firstBench.HeapKiB+4096 && agent.HeapKiB <= firstAgent.HeapKiB+4096, "heap grew from %d/%d KiB", firstBench.HeapKiB, firstAgent.HeapKiB)
	}
	s := p.sim("", "")
	audio := b.d.bridge.Status()
	t.Logf("%v: %d scenarios, %d dials, %d answers, %d hangups, %d SMS, %d audio sessions",
		time.Since(start).Round(time.Second), runs, s.Counts["ATD"], s.Counts["ATA"], s.Counts["CHUP"], s.SMS, b.dsp.state().Scenes)
	t.Logf("20 ms frames: %v to the phone, %v from it, %v silence inserted, %v dropped; %d late microphone refills, longest downlink gap %d ms, slowest audio start %v",
		audio["downlink_frames"], audio["received_uplink_frames"], audio["silence_frames"], audio["dropped_uplink_frames"], b.dsp.state().Late, p.gaps*20, p.maxJoin.Round(time.Millisecond))

	p.orphan()
}

// orphan: nothing in the gateway ends PCM when its call ends. A client that
// keeps the connection open is then connected to the next call as well.
func (p *benchPhone) orphan() {
	p.outgoing()
	c := p.reconnect()
	if c == nil {
		return
	}
	defer p.clean("orphaned PCM")
	defer p.sim("drop", "")
	defer c.Close()
	p.sim("drop", "")
	p.wait("idle", 8*time.Second)
	go io.Copy(io.Discard, c)
	go func() {
		for range 300 {
			if _, err := c.Write(make([]byte, 320)); err != nil {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
	}()
	time.Sleep(2 * time.Second)
	p.sim("ring", "")
	p.wait("incoming", 4*time.Second)
	before := p.b.d.bridge.TX.Load()
	time.Sleep(500 * time.Millisecond)
	p.known("pcm-outlives-call", p.b.d.bridge.TX.Load() == before,
		"a PCM session stayed open after its call ended and was still streaming when the next call rang")
}
