package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"airsim.local/mu300/internal/gateway"
)

// LuCI compares this reading with the browser clock before it opens a window.
func TestStatusReportsDeviceTime(t *testing.T) {
	g, err := gateway.New(filepath.Join(t.TempDir(), "keys.json"), "mu300-test")
	if err != nil {
		t.Fatal(err)
	}
	d := &daemon{gateway: g, client: &http.Client{Transport: callTransport(func(*http.Request) (*http.Response, error) {
		return nil, http.ErrServerClosed
	})}}
	w := httptest.NewRecorder()
	before := time.Now().Unix()
	d.status(w, httptest.NewRequest("GET", "/status", nil))
	var s struct {
		Time int64 `json:"device_time"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &s); err != nil || s.Time < before || s.Time > time.Now().Unix() {
		t.Fatalf("device time %d: %v", s.Time, err)
	}
	if d.session != nil {
		t.Fatal("reading the clock opened a pairing window")
	}
}
