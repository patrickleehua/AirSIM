package main

// Overlaid onto the patched Agent by ../run.sh. Simulated modem only: no AT
// device, network peer, telephone number or message outside this process.

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type protocolModem struct {
	mu    sync.Mutex
	line  string // one CLCC row, without the state column filled in
	state int
	polls int
	ghost bool // ATD is accepted but CLCC never lists the call
	noSIM bool
	log   []string
	sms   int
}

func (m *protocolModem) at(command string, _ time.Duration) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	switch {
	case command == "AT+CLCC":
		if m.line == "" {
			return "OK", nil
		}
		// dialing, then alerting, then answered by the simulated remote party.
		if m.state == 2 || m.state == 3 {
			m.polls++
			if m.polls > 2 {
				m.state = 3
			}
			if m.polls > 5 {
				m.state = 0
			}
		}
		return fmt.Sprintf(m.line, m.state) + "\nOK", nil
	case strings.HasPrefix(command, "ATD"):
		m.log = append(m.log, "ATD")
		if !m.ghost {
			m.line, m.state, m.polls = `+CLCC: 1,0,%d,0,0,"`+strings.TrimSuffix(command[3:], ";")+`",129`, 2, 0
		}
		return "OK", nil
	case command == "ATA":
		m.log = append(m.log, "ATA")
		m.state = 0
		return "OK", nil
	case command == "AT+CHUP":
		m.log = append(m.log, "CHUP")
		m.line = ""
		return "OK", nil
	case strings.HasPrefix(command, "AT+VTS="):
		m.log = append(m.log, command)
		return "OK", nil
	case command == "AT+CPIN?" && m.noSIM:
		return "+CPIN: SIM PIN\nOK", nil
	case command == "AT+CPIN?":
		return "+CPIN: READY\nOK", nil
	case command == "AT+CNUM":
		return `+CNUM: "","15550009999",129` + "\nOK", nil
	case command == "AT+CSQ":
		return "+CSQ: 20,99\nOK", nil
	case command == "AT+CEREG?":
		return "+CEREG: 0,1\nOK", nil
	case command == "AT+COPS?":
		return `+COPS: 0,0,"TEST",7` + "\nOK", nil
	}
	return "", fmt.Errorf("unexpected AT command %q", command)
}
func (m *protocolModem) ring(number string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.line, m.state = `+CLCC: 1,1,%d,0,0,"`+number+`",129`, 4
}

func protocolAgent(t *testing.T) (*agent, *protocolModem) {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("AIRSIM_RUNTIME_PROFILE", "mu300-openwrt") // the device mode below depends on it
	t.Setenv("AIRSIM_MU300_MODE", "local") // never let the push path reach a Relay
	m := &protocolModem{}
	b := newMU300SMSBackend(dir)
	b.poolRoot, b.pool = "", filepath.Join(dir, "pool")
	if err := os.Mkdir(b.pool, 0700); err != nil {
		t.Fatal(err)
	}
	b.runSend = func(context.Context, string) (string, error) {
		m.mu.Lock()
		defer m.mu.Unlock()
		m.sms++
		return "sent (1)", nil
	}
	b.runLong = func(requests []string, _ func()) error {
		m.mu.Lock()
		defer m.mu.Unlock()
		m.sms += len(requests)
		return nil
	}
	a := testMU300Calls(t, m.at)
	a.mu300SIMRoot = activeSlotFixture(t, "0")
	a.at, a.started, a.mu300SMS = newATPort("mu300-atd"), time.Now(), b
	a.smsNotices, a.eventChanged, a.callChanged = make(chan smsStorageRef, 4), make(chan struct{}), make(chan struct{})
	a.push = newPushManager(filepath.Join(dir, "push.json"))
	a.mu300Operations = &mu300OperationStore{directory: filepath.Join(dir, "calls")}
	a.callControlSleep = nil
	a.mu300DialWindow = 1500 * time.Millisecond
	return a, m
}

func protocolDo(h http.Handler, method, path, body string) (int, string) {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:40000"
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w.Code, w.Body.String()
}

func protocolFixture(t *testing.T) map[string]any {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(os.Getenv("PROTOCOL_DIR"), "fixtures/ios-client.json"))
	if err != nil {
		t.Fatal(err)
	}
	var v map[string]any
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

// The Agent decodes with DisallowUnknownFields. The registration below is what
// the real iOS encoder writes; the gateway removes exactly these two fields.
func TestProtocolCloudRegistrationMatchesStrictSchema(t *testing.T) {
	a, _ := protocolAgent(t)
	var reg map[string]any
	if err := json.Unmarshal([]byte(protocolFixture(t)["cloud_registration"].(string)), &reg); err != nil {
		t.Fatal(err)
	}
	delete(reg, "vowlan_secret")
	delete(reg, "notification_forwarding")
	reg["android_agent_id"], reg["android_agent_kind"] = "mu300-fixture", "mu300"
	body, _ := json.Marshal(reg)
	if code, out := protocolDo(a.routes(testLogger()), "POST", "/api/push/register", string(body)); code != 200 {
		t.Fatalf("iOS registration rejected: %d %s", code, out)
	}
}

// AirSIMAPI.canQueryUnknownDial reads the receipt only after a 5xx, so an
// uncertain dial needs one and a definite refusal must not look like one.
func TestProtocolUncertainDialIsNotARefusal(t *testing.T) {
	a, m := protocolAgent(t)
	m.ghost = true
	h := a.routes(testLogger())
	const body = `{"number":"15550001111","operation_id":"op-ghost"}`
	for range 2 { // the same operation again must not dial again
		if code, out := protocolDo(h, "POST", "/api/calls/dial", body); code != http.StatusBadGateway {
			t.Fatalf("uncertain dial: HTTP %d %s", code, out)
		}
	}
	if len(m.log) != 1 || m.log[0] != "ATD" {
		t.Fatalf("modem log %v", m.log)
	}
	if _, status := protocolDo(h, "GET", "/api/calls/operation?operation_id=op-ghost", ""); !strings.Contains(status, `"status":"unknown"`) {
		t.Fatalf("operation receipt: %s", status)
	}
	m.ring("15550002222")
	if code, out := protocolDo(h, "POST", "/api/calls/dial", `{"number":"15550001111","operation_id":"op-busy"}`); code != http.StatusConflict || len(m.log) != 1 {
		t.Fatalf("refused dial: HTTP %d %s, modem log %v", code, out, m.log)
	}
}

func TestProtocolLongPollsForSeveralPhones(t *testing.T) {
	a, _ := protocolAgent(t)
	s := httptest.NewServer(a.routes(testLogger()))
	defer s.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	// One iPhone holds exactly these two: AppModel and LocalDeviceDirectory.
	// Three pairs are two phones, one of them back after a silent Wi-Fi drop.
	for range 3 {
		for _, path := range []string{"/api/events", "/api/calls/events"} {
			r, _ := http.NewRequestWithContext(ctx, "GET", s.URL+path+"?after=0&timeout_ms=5000", nil)
			go func() {
				if resp, err := http.DefaultClient.Do(r); err == nil {
					resp.Body.Close()
				}
			}()
		}
	}
	time.Sleep(300 * time.Millisecond)
	resp, err := http.Get(s.URL + "/api/calls/events?after=0&timeout_ms=100")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("another poll got HTTP %d", resp.StatusCode)
	}
}

// iOS shows known English text and any Chinese text. Everything else becomes
// "unconfirmed, ask the recipient", which is wrong when nothing was sent.
func TestProtocolSMSRefusalsAreExplained(t *testing.T) {
	a, m := protocolAgent(t)
	swift, err := os.ReadFile(filepath.Join(os.Getenv("PROTOCOL_REPO"), "iOS/AirSIM/SMSConversationPresentation.swift"))
	if err != nil {
		t.Fatal(err)
	}
	h := a.routes(testLogger())
	check := func(account string) {
		t.Helper()
		code, out := protocolDo(h, "POST", "/api/sms/send", `{"phone":"15550001111","message":"fixture"`+account+`}`)
		var v struct{ Error string }
		if json.Unmarshal([]byte(out), &v) != nil || v.Error == "" || code == 200 || m.sms != 0 {
			t.Fatalf("not refused: %d %s, %d sent", code, out, m.sms)
		}
		chinese := strings.ContainsFunc(v.Error, func(r rune) bool { return r >= 0x3400 && r <= 0x9fff })
		if !chinese && !strings.Contains(string(swift), `"`+strings.ToLower(v.Error)+`"`) {
			t.Errorf("iOS shows \"unconfirmed\" for %q", v.Error)
		}
	}
	m.noSIM = true
	check(`,"sim_account":"0"`)
	m.ring("15550001111")
	check("")
	// iOS always names account "0" once it has the SIM roster.
	check(`,"sim_account":"0"`)
}

// iOS never resends by itself, so a second request is a second user action and
// must not be reported as sent. iOS shows the Chinese reason as it is.
func TestProtocolRepeatedSMSIsRefusedWithAReason(t *testing.T) {
	a, m := protocolAgent(t)
	h := a.routes(testLogger())
	body := `{"phone":"15550001111","message":"ok","sim_account":"0"}`
	if code, out := protocolDo(h, "POST", "/api/sms/send", body); code != 200 {
		t.Fatalf("%d %s", code, out)
	}
	code, out := protocolDo(h, "POST", "/api/sms/send", body)
	if code < 400 || !strings.Contains(out, `"两分钟内已发送过相同内容，本次未发送"`) || strings.Contains(out, "sent") || m.sms != 1 {
		t.Errorf("second user send got HTTP %d %s, %d submitted", code, out, m.sms)
	}
}

// iOS SMSReplyLine.suggested matches number, then sub id, then a "SIM n" slot
// that the roster must also show, here by its label.
func TestProtocolSMSLineMatchesRoster(t *testing.T) {
	a, _ := protocolAgent(t)
	writeSMSFixture(t, a, "000001", "mt", "before start")
	a.mu300RefreshModemWithSignal(func() *int { return nil })
	a.mu300RefreshSMS()
	writeSMSFixture(t, a, "000002", "mt", "arrived")
	a.mu300RefreshSMS()
	slots, err := json.Marshal(a.mu300HeartbeatSIMSlots())
	if err != nil {
		t.Fatal(err)
	}
	_, sms := protocolDo(a.routes(testLogger()), "GET", "/api/sms", "")
	var roster, messages []map[string]any
	if json.Unmarshal(slots, &roster) != nil || json.Unmarshal([]byte(sms), &messages) != nil || len(roster) != 1 || len(messages) != 2 {
		t.Fatalf("roster %s messages %s", slots, sms)
	}
	slot := roster[0]
	for _, message := range messages {
		// Only a message that arrived while the Agent ran has a proven number.
		want := slot["number"]
		if message["content"] == "before start" {
			want = nil
		}
		if slot["number"] == nil || message["sim_number"] != want || message["sim_slot"] != slot["label"] || slot["label"] != "SIM 1" {
			t.Errorf("message %v, roster %v", message, slot)
		}
	}
}

// Serves the Agent for the gateway's live test. Skipped unless asked for.
func TestProtocolServe(t *testing.T) {
	address := os.Getenv("PROTOCOL_SERVE")
	if address == "" {
		t.Skip("helper process for the live test")
	}
	a, m := protocolAgent(t)
	relay := newFakeRelay(t) // answers registrations and keeps what it receives
	a.push.client = relay.Client()
	a.mu300RefreshModemWithSignal(func() *int { return nil })
	a.mu300RefreshSMS() // the message below arrives while the Agent runs
	writeSMSFixture(t, a, "000001", "mt", "fixture 123456")
	a.mu300RefreshSMS()
	go a.mu300PollLoop()
	go a.mu300SMSPollLoop()
	mux := http.NewServeMux()
	mux.Handle("/", a.routes(testLogger()))
	mux.HandleFunc("/sim/", func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/sim/ring":
			m.ring("15550001111")
		case "/sim/relay":
			json.NewEncoder(w).Encode(map[string]any{"origin": relay.URL, "sms": relay.requests("/v1/events/sms"), "registrations": relay.requests("/v1/devices/register")})
			return
		case "/sim/text":
			writeSMSFixture(t, a, "000009", "mt", "private fixture 654321")
			a.mu300RefreshSMS()
		case "/sim/mode-cloud", "/sim/mode-local": // as set by the owner in LuCI
			os.Setenv("AIRSIM_MU300_MODE", strings.TrimPrefix(r.URL.Path, "/sim/mode-"))
		}
		m.mu.Lock()
		defer m.mu.Unlock()
		if r.URL.Path == "/sim/ghost" {
			m.ghost = !m.ghost
		}
		json.NewEncoder(w).Encode(map[string]any{"log": m.log, "sms": m.sms})
	})
	l, err := net.Listen("tcp", address)
	if err != nil {
		t.Fatal(err)
	}
	// The parent closes stdin, or kills this process, when the live test ends.
	go http.Serve(l, mux)
	_, _ = os.Stdin.Read(make([]byte, 1))
}
