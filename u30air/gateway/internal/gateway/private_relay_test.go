package gateway

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The vectors are upstream's (docs/protocols/private-relay-v1-vectors.json, v0.9.13).
func TestPrivateBoxMatchesUpstream(t *testing.T) {
	data, err := os.ReadFile("testdata/private-relay-v1-vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var v struct {
		Secret    []byte          `json:"secret"`
		RequestID string          `json:"request_id"`
		AgentID   string          `json:"agent_id"`
		Request   json.RawMessage `json:"request"`
		Reply     json.RawMessage `json:"reply"`
	}
	if json.Unmarshal(data, &v) != nil {
		t.Fatal("unreadable vectors")
	}
	request, err := openPrivate(v.Secret, "request", v.Request)
	if err != nil || !strings.Contains(string(request), v.RequestID) {
		t.Fatalf("request: %v %s", err, request)
	}
	reply, err := openPrivate(v.Secret, "reply", v.Reply)
	if err != nil || !strings.Contains(string(reply), v.AgentID) {
		t.Fatalf("reply: %v %s", err, reply)
	}
	if _, err := openPrivate(v.Secret, "reply", v.Request); err == nil {
		t.Error("a request was accepted as a reply")
	}
}

func TestPrivateRelayRoute(t *testing.T) {
	g, err := New(filepath.Join(t.TempDir(), "keys.json"), "mu300-fixture")
	if err != nil {
		t.Fatal(err)
	}
	key, other := bytes.Repeat([]byte{1}, 32), bytes.Repeat([]byte{2}, 32)
	if g.Add(base64.RawURLEncoding.EncodeToString(key)) != nil {
		t.Fatal("pairing fixture")
	}
	var forwarded map[string]any
	status, owner := 200, ""
	g.client = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.String() != "http://127.0.0.1:8575/api/push/private" {
			t.Fatalf("forwarded to %s", r.URL)
		}
		forwarded = nil
		json.NewDecoder(r.Body).Decode(&forwarded)
		owner = r.Header.Get("X-AirSIM-Internal-Call-Owner")
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(`{"configured":true,"device_id":"d","relay_url":"https://relay.invalid"}`))}, nil
	})}
	nonce := 0
	post := func(body []byte) *httptest.ResponseRecorder {
		nonce++
		r := httptest.NewRequest("POST", "/api/push/private", bytes.NewReader(body))
		ts, n := fmt.Sprint(time.Now().Unix()), fmt.Sprintf("private-fixture-%d", nonce)
		r.Header.Set("X-AirSIM-VoWLAN-Version", "1")
		r.Header.Set("X-AirSIM-VoWLAN-Timestamp", ts)
		r.Header.Set("X-AirSIM-VoWLAN-Nonce", n)
		r.Header.Set("X-AirSIM-VoWLAN-Signature", Sign(key, canonical("POST", "/api/push/private", body, ts, n)))
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		return w
	}
	sealed := func(secret []byte, value map[string]any) []byte {
		box, err := sealPrivate(secret, "request", value)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := json.Marshal(box)
		return body
	}
	id := strings.Repeat("a", 32)
	apply := func() map[string]any {
		return map[string]any{"op": "apply", "request_id": id, "agent_id": "mu300-fixture", "device_id": strings.Repeat("b", 32), "e2e_key": "sms-key",
			"registration": map[string]any{"device_secret": "relay-secret", "vowlan_secret": "x", "pairing_owner": "x", "android_agent_id": "x"}}
	}

	w := post(sealed(key, apply()))
	if w.Code != 200 || strings.Contains(w.Body.String(), "relay.invalid") {
		t.Fatalf("apply: %d %s", w.Code, w.Body)
	}
	plain, err := openPrivate(key, "reply", w.Body.Bytes())
	var reply map[string]any
	if err != nil || json.Unmarshal(plain, &reply) != nil || reply["request_id"] != id || reply["op"] != "apply" || reply["agent_id"] != "mu300-fixture" || reply["relay_url"] != "https://relay.invalid" {
		t.Fatalf("reply: %v %v", err, reply)
	}
	registration, _ := forwarded["registration"].(map[string]any)
	if registration["device_secret"] != "relay-secret" || registration["vowlan_secret"] != nil || registration["pairing_owner"] != nil || registration["android_agent_id"] != "mu300-fixture" ||
		forwarded["e2e_key"] != "sms-key" || owner != PairingOwner(key) {
		t.Errorf("forwarded %v for %s", forwarded, owner)
	}
	// The probe learns the identity first and carries nothing else.
	if w = post(sealed(key, map[string]any{"op": "probe", "request_id": id, "device_id": "ignored"})); w.Code != 200 || len(forwarded) != 1 {
		t.Errorf("probe: %d %v", w.Code, forwarded)
	}

	forwarded = nil
	wrongAgent, badID := apply(), apply()
	wrongAgent["agent_id"], badID["request_id"] = "someone-else", "short"
	for name, body := range map[string][]byte{
		"plain JSON": []byte(`{"op":"probe"}`), "another key": sealed(other, apply()), "extra field": []byte(`{"v":1,"box":"","x":1}`),
		"another gateway": sealed(key, wrongAgent), "request ID": sealed(key, badID),
	} {
		if w := post(body); w.Code != 409 || forwarded != nil {
			t.Errorf("%s: %d, forwarded %v", name, w.Code, forwarded)
		}
	}
	status = 409
	if w = post(sealed(key, apply())); w.Code != 409 || strings.Contains(w.Body.String(), "relay") {
		t.Errorf("refusal by the Agent: %d %s", w.Code, w.Body)
	}
}
