package gateway

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPushRegisterIsAuthenticatedCleanedAndMarked(t *testing.T) {
	g, err := New(filepath.Join(t.TempDir(), "keys.json"), "mu300-fixture")
	if err != nil {
		t.Fatal(err)
	}
	key := []byte(strings.Repeat("s", 32))
	if err := g.Add(base64.RawURLEncoding.EncodeToString(key)); err != nil {
		t.Fatal(err)
	}
	var forwarded []map[string]any
	owner, status := "", 200
	g.client = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.String() != "http://127.0.0.1:8575/api/push/register" {
			t.Fatalf("forwarded to %s", r.URL)
		}
		var reg map[string]any
		if err := json.NewDecoder(r.Body).Decode(&reg); err != nil {
			t.Fatal(err)
		}
		forwarded, owner = append(forwarded, reg), r.Header.Get("X-AirSIM-Internal-Call-Owner")
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(`{"error":"fixture"}`))}, nil
	})}
	nonce := 0
	send := func(method, body, signedBody string, change func(*http.Request)) *httptest.ResponseRecorder {
		nonce++
		r := httptest.NewRequest(method, "/api/push/register", strings.NewReader(body))
		ts, n := fmt.Sprint(time.Now().Unix()), fmt.Sprintf("push-fixture-%d", nonce)
		r.Header.Set("X-AirSIM-VoWLAN-Version", "1")
		r.Header.Set("X-AirSIM-VoWLAN-Timestamp", ts)
		r.Header.Set("X-AirSIM-VoWLAN-Nonce", n)
		r.Header.Set("X-AirSIM-VoWLAN-Signature", Sign(key, canonical(method, "/api/push/register", []byte(signedBody), ts, n)))
		if change != nil {
			change(r)
		}
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		return w
	}
	// Shaped like the iOS encoder, with fields a phone must not choose.
	good := `{"cloud_enabled":true,"local_mode":false,"device_id":"phone-a","device_secret":"fixture-secret-0001","voip_token":"aa","relay_url":"https://relay.invalid","vowlan_secret":"x","notification_forwarding":{"enabled":true},"android_agent_id":"other-agent","android_agent_kind":"android"}`

	for name, tc := range map[string]struct {
		code int
		w    *httptest.ResponseRecorder
	}{
		"unsigned":          {401, send("POST", good, good, func(r *http.Request) { r.Header.Del("X-AirSIM-VoWLAN-Signature") })},
		"unpaired key":      {401, send("POST", good, good, func(r *http.Request) { r.Header.Set("X-AirSIM-VoWLAN-Signature", strings.Repeat("A", 43)) })},
		"body changed":      {401, send("POST", good+" ", good, nil)},
		"expired timestamp": {401, send("POST", good, good, func(r *http.Request) { r.Header.Set("X-AirSIM-VoWLAN-Timestamp", "1700000000") })},
		"too large":         {413, send("POST", strings.Repeat("x", 32769), "", nil)},
		"GET":               {404, send("GET", "", "", nil)},
		"not JSON":          {400, send("POST", "{", "{", nil)},
		"null":              {400, send("POST", "null", "null", nil)},
		"SMS key":           {400, send("POST", `{"e2e_key":"x"}`, `{"e2e_key":"x"}`, nil)},
	} {
		if tc.w.Code != tc.code {
			t.Errorf("%s: HTTP %d, want %d", name, tc.w.Code, tc.code)
		}
	}
	if len(forwarded) != 0 {
		t.Fatalf("%d refused requests reached the Agent", len(forwarded))
	}

	w := send("POST", good, good, func(r *http.Request) { r.Header.Set("X-AirSIM-Internal-Call-Owner", "") })
	if w.Code != 200 || len(forwarded) != 1 {
		t.Fatalf("signed refresh: HTTP %d", w.Code)
	}
	got := forwarded[0]
	if got["vowlan_secret"] != nil || got["notification_forwarding"] != nil || got["android_agent_id"] != "mu300-fixture" || got["android_agent_kind"] != "mu300" {
		t.Errorf("not cleaned like a pairing: %v", got)
	}
	if got["device_id"] != "phone-a" || got["voip_token"] != "aa" || got["relay_url"] != "https://relay.invalid" {
		t.Errorf("phone fields changed: %v", got)
	}
	// The Agent treats exactly the requests with this header as a refresh.
	if !strings.HasPrefix(owner, "wlan:") || len(owner) != 69 {
		t.Errorf("owner header %q", owner)
	}
	status = 409
	if w = send("POST", good, good, nil); w.Code != 409 || !strings.Contains(w.Body.String(), "fixture") {
		t.Errorf("refusal by the Agent was hidden: HTTP %d %s", w.Code, w.Body)
	}
	if allowed("GET", "/api/push/mode") || allowed("GET", "/api/push/private") || allowed("POST", "/api/push/heartbeat") {
		t.Error("another push route is open")
	}
}
