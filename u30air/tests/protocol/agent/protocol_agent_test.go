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
	a := testMU300Calls(t, m.at)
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

// gap records a proven difference from what iOS needs. It is an expected
// failure until the gateway changes; PROTOCOL_STRICT=1 turns it into a failure.
func gap(t *testing.T, id string, met bool, detail string) {
	t.Helper()
	switch {
	case met:
		t.Logf("RESOLVED %s: remove this gap from PROTOCOL_COMPATIBILITY.md", id)
	case os.Getenv("PROTOCOL_STRICT") == "1":
		t.Errorf("GAP %s: %s", id, detail)
	default:
		t.Logf("GAP %s: %s", id, detail)
	}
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

func TestProtocolGapAmbiguousDialLooksLikeRefusal(t *testing.T) {
	a, m := protocolAgent(t)
	m.ghost = true
	h := a.routes(testLogger())
	code, out := protocolDo(h, "POST", "/api/calls/dial", `{"number":"15550001111","operation_id":"op-ghost"}`)
	if len(m.log) != 1 || m.log[0] != "ATD" {
		t.Fatalf("modem log %v", m.log)
	}
	_, status := protocolDo(h, "GET", "/api/calls/operation?operation_id=op-ghost", "")
	if !strings.Contains(status, `"status":"unknown"`) {
		t.Fatalf("operation receipt: %s", status)
	}
	// AirSIMAPI.canQueryUnknownDial only queries the receipt after a 5xx.
	gap(t, "dial-ambiguous-409", code >= 500, fmt.Sprintf("ATD was sent, yet HTTP %d: %s", code, strings.TrimSpace(out)))
}

func TestProtocolGapLongPollCapacity(t *testing.T) {
	a, _ := protocolAgent(t)
	s := httptest.NewServer(a.routes(testLogger()))
	defer s.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	// One iPhone holds exactly these two: AppModel and LocalDeviceDirectory.
	for _, path := range []string{"/api/events", "/api/calls/events"} {
		r, _ := http.NewRequestWithContext(ctx, "GET", s.URL+path+"?after=0&timeout_ms=5000", nil)
		go func() {
			if resp, err := http.DefaultClient.Do(r); err == nil {
				resp.Body.Close()
			}
		}()
	}
	time.Sleep(300 * time.Millisecond)
	resp, err := http.Get(s.URL + "/api/calls/events?after=0&timeout_ms=100")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	gap(t, "long-poll-capacity", resp.StatusCode == 200,
		fmt.Sprintf("a second iPhone, or the same one after a silent Wi-Fi drop, gets HTTP %d", resp.StatusCode))
}

func TestProtocolGapSMSErrorTextDuringCall(t *testing.T) {
	a, m := protocolAgent(t)
	swift, err := os.ReadFile(filepath.Join(os.Getenv("PROTOCOL_REPO"), "iOS/AirSIM/SMSConversationPresentation.swift"))
	if err != nil {
		t.Fatal(err)
	}
	m.ring("15550001111")
	h := a.routes(testLogger())
	known := func(account string) (string, bool) {
		_, out := protocolDo(h, "POST", "/api/sms/send", `{"phone":"15550001111","message":"fixture"`+account+`}`)
		var v struct{ Error string }
		if json.Unmarshal([]byte(out), &v) != nil || v.Error == "" {
			t.Fatalf("no error text: %s", out)
		}
		return v.Error, strings.Contains(string(swift), `"`+strings.ToLower(v.Error)+`"`)
	}
	if text, ok := known(""); !ok {
		t.Fatalf("iOS no longer recognises %q", text)
	}
	// iOS always names account "0" once it has the SIM roster.
	text, ok := known(`,"sim_account":"0"`)
	gap(t, "sms-error-text", ok && m.sms == 0, fmt.Sprintf("nothing was sent, but iOS shows \"unconfirmed\" for %q", text))
}

func TestProtocolGapRepeatedSMSReportedAsSent(t *testing.T) {
	a, m := protocolAgent(t)
	h := a.routes(testLogger())
	body := `{"phone":"15550001111","message":"ok","sim_account":"0"}`
	if code, out := protocolDo(h, "POST", "/api/sms/send", body); code != 200 {
		t.Fatalf("%d %s", code, out)
	}
	code, _ := protocolDo(h, "POST", "/api/sms/send", body)
	// iOS never resends by itself, so a second request is a second user action.
	gap(t, "sms-repeat-dropped", m.sms == 2 || code != 200, fmt.Sprintf("second user send got HTTP %d sent:true, but only %d was submitted", code, m.sms))
}

// iOS SMSReplyLine.suggested matches number, then sub id, then a "SIM n" slot
// that the roster must also show, by slot_index or by a label of that form.
func TestProtocolGapSMSLineMatchesRoster(t *testing.T) {
	a, _ := protocolAgent(t)
	writeSMSFixture(t, a, "000001", "mt", "fixture")
	a.mu300RefreshSMS()
	a.mu300RefreshModemWithSignal(func() *int { return nil })
	slots, err := json.Marshal(a.mu300HeartbeatSIMSlots())
	if err != nil {
		t.Fatal(err)
	}
	_, sms := protocolDo(a.routes(testLogger()), "GET", "/api/sms", "")
	var roster, messages []map[string]any
	if json.Unmarshal(slots, &roster) != nil || json.Unmarshal([]byte(sms), &messages) != nil || len(roster) != 1 || len(messages) != 1 {
		t.Fatalf("roster %s messages %s", slots, sms)
	}
	// A later reply also carries the roster number, and iOS files threads by
	// number first. So both sides must agree on it, or neither may have one.
	message, slot := messages[0], roster[0]
	index, hasIndex := slot["slot_index"].(float64)
	matches := message["sim_number"] == slot["number"] && (slot["number"] != nil ||
		message["sim_slot"] == slot["label"] || (hasIndex && message["sim_slot"] == fmt.Sprintf("SIM %d", int(index)+1)))
	gap(t, "sms-reply-line", matches, fmt.Sprintf("message sim_slot=%v sim_number=%v, roster label=%v number=%v slot_index=%v",
		message["sim_slot"], message["sim_number"], slot["label"], slot["number"], slot["slot_index"]))
}

// Serves the Agent for the gateway's live test. Skipped unless asked for.
func TestProtocolServe(t *testing.T) {
	address := os.Getenv("PROTOCOL_SERVE")
	if address == "" {
		t.Skip("helper process for the live test")
	}
	a, m := protocolAgent(t)
	writeSMSFixture(t, a, "000001", "mt", "fixture 123456")
	a.mu300RefreshModemWithSignal(func() *int { return nil })
	go a.mu300PollLoop()
	go a.mu300SMSPollLoop()
	mux := http.NewServeMux()
	mux.Handle("/", a.routes(testLogger()))
	mux.HandleFunc("/sim/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/sim/ring" {
			m.ring("15550001111")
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
