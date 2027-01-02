package gateway

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// A paired gateway in no-audio mode and every path that reached the Agent.
func callsOffGateway(t *testing.T) (*Gateway, []byte, *[]string) {
	g, _ := New(filepath.Join(t.TempDir(), "clients.json"), "mu300-test")
	key := []byte(strings.Repeat("s", 32))
	if err := g.Add(base64.RawURLEncoding.EncodeToString(key)); err != nil {
		t.Fatal(err)
	}
	reached := []string{}
	g.client = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		reached = append(reached, r.Method+" "+r.URL.Path)
		return &http.Response{StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(
			`{"ok":true,"canonical_call_ids":true,"runtime_profile":"mu300-openwrt"}`))}, nil
	})}
	g.DisableCalls()
	return g, key, &reached
}

func callsOffRequest(g *Gateway, method, path, body, nonce string, key []byte) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	ts := fmt.Sprint(time.Now().Unix())
	r.Header.Set("X-AirSIM-VoWLAN-Version", "1")
	r.Header.Set("X-AirSIM-VoWLAN-Timestamp", ts)
	r.Header.Set("X-AirSIM-VoWLAN-Nonce", nonce)
	r.Header.Set("X-AirSIM-VoWLAN-Signature", Sign(key, canonical(method, path, []byte(body), ts, nonce)))
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	return w
}

func TestCallsOffRefusesCallsBeforeTheAgent(t *testing.T) {
	g, key, reached := callsOffGateway(t)
	for i, path := range []string{"dial", "answer", "dtmf", "audio/mute", "audio/host/warmup", "audio/host/register"} {
		w := callsOffRequest(g, "POST", "/api/calls/"+path, `{"number":"15550001111","operation_id":"op"}`, fmt.Sprintf("refuse-%d", i), key)
		var reply map[string]string
		if json.Unmarshal(w.Body.Bytes(), &reply) != nil || w.Code != 409 || reply["error"] != CallsOffMessage {
			t.Errorf("%s: %d %s", path, w.Code, w.Body)
		}
	}
	// The mode is not disclosed without pairing.
	if w := callsOffRequest(g, "POST", "/api/calls/dial", "{}", "stranger", []byte(strings.Repeat("x", 32))); w.Code != 401 {
		t.Error("unpaired request", w.Code)
	}
	if w := callsOffRequest(g, "POST", "/api/watch/answer", "{}", "watch-answer", key); w.Code != 404 {
		t.Error("watch answer", w.Code)
	}
	if w := callsOffRequest(g, "GET", "/api/calls/early-media?call_id=c", "", "early-media", key); w.Code != 501 {
		t.Error("early media", w.Code)
	}
	if len(*reached) != 0 {
		t.Fatalf("the Agent received %q", *reached)
	}
}

func TestCallsOffKeepsStatusSMSAndHangup(t *testing.T) {
	g, key, reached := callsOffGateway(t)
	want := []string{"GET /api/health"}
	w := callsOffRequest(g, "GET", "/v1/health", "", "health-1", key)
	var health map[string]any
	if json.Unmarshal(w.Body.Bytes(), &health) != nil || health["ok"] != true || health["call_audio"] != false ||
		health["canonical_call_ids"] != true || health["watch_direct_version"] != nil {
		t.Fatalf("health %s", w.Body)
	}
	for i, request := range []string{"GET /api/status", "GET /api/sms", "POST /api/sms/send", "GET /api/calls/status", "POST /api/calls/reject", "POST /api/calls/hangup"} {
		method, path, _ := strings.Cut(request, " ")
		if w := callsOffRequest(g, method, path, "", fmt.Sprintf("allowed-%d", i), key); w.Code != 200 {
			t.Errorf("%s: %d", request, w.Code)
		}
		want = append(want, request)
	}
	if strings.Join(*reached, ",") != strings.Join(want, ",") {
		t.Fatalf("the Agent received %q", *reached)
	}
}

// Even a correctly signed audio connection is closed at once.
func TestCallsOffRefusesPCM(t *testing.T) {
	g, key, _ := callsOffGateway(t)
	client, server := net.Pipe()
	done := make(chan struct{})
	go func() { defer close(done); g.ServePCM(context.Background(), server) }()
	ts, nonce := fmt.Sprint(time.Now().Unix()), "pcm-nonce"
	client.SetDeadline(time.Now().Add(3 * time.Second))
	io.WriteString(client, "AIRSIMVWL1 "+ts+" "+nonce+" "+Sign(key, canonical("PCM", "/v1/pcm", nil, ts, nonce))+"\n")
	if line, err := bufio.NewReader(client).ReadString('\n'); err != io.EOF || line != "" {
		t.Fatalf("audio connection answered %q %v", line, err)
	}
	<-done
	if events := g.Diagnostics()["events"].(map[string]uint64); events["pcm_refused_no_audio"] != 1 || events["pcm_authenticated"] != 0 {
		t.Fatal(events)
	}
	w := httptest.NewRecorder()
	r := httptest.NewRequest("GET", "/internal/cloud-early-media?call_id=c&call_uuid=u&generation=1", nil)
	r.RemoteAddr = "127.0.0.1:1"
	g.ServeCloudEarlyMedia(w, r)
	if w.Code != 501 {
		t.Fatal("cloud early media", w.Code)
	}
}
