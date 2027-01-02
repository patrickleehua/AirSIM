package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"airsim.local/mu300/internal/gateway"
)

func TestNoAudioModeFollowsTheMarker(t *testing.T) {
	data := t.TempDir()
	if noAudioMode(data) || noAudioMode(filepath.Join(data, "absent")) {
		t.Fatal("mode without a marker")
	}
	marker := filepath.Join(data, noAudioFile)
	if os.WriteFile(marker, nil, 0600) != nil || !noAudioMode(data) {
		t.Fatal("marker ignored")
	}
	// Anything in its place, or a state that cannot be read, keeps calls off.
	os.Remove(marker)
	if os.Symlink("/nonexistent", marker) != nil || !noAudioMode(data) {
		t.Fatal("dangling marker ignored")
	}
	if !noAudioMode("/dev/null") {
		t.Fatal("unreadable state opened calls")
	}
}

func TestUINoAudioRefusesDialAndAnswerButEndsCalls(t *testing.T) {
	reached := []string{}
	d := &daemon{noAudio: true, client: &http.Client{Transport: callTransport(func(r *http.Request) (*http.Response, error) {
		reached = append(reached, r.URL.Path)
		return callResponse(200, `{"hung_up":true}`), nil
	})}}
	post := func(body string) string {
		w := httptest.NewRecorder()
		d.callAction(w, httptest.NewRequest("POST", "/call/action", strings.NewReader(body)))
		return w.Body.String()
	}
	for _, body := range []string{
		`{"action":"dial","number":"15550001111","operation_id":"operation-123"}`,
		`{"action":"answer","call_id":"mu300-selected"}`,
	} {
		if reply := post(body); !strings.Contains(reply, gateway.CallsOffMessage) || strings.Contains(reply, `"ok"`) {
			t.Fatal(reply)
		}
	}
	if len(reached) != 0 {
		t.Fatalf("the Agent received %q", reached)
	}
	if reply := post(`{"action":"hangup","call_id":"mu300-selected"}`); !strings.Contains(reply, `"ok":true`) || len(reached) != 1 {
		t.Fatal(reply, reached)
	}
}

func TestSelfcheckReportsNoAudioModeInsteadOfAudioParts(t *testing.T) {
	root := t.TempDir()
	a := &deviceAdmin{root: root, data: "/data"}
	names := func() string {
		out := ""
		for _, c := range a.selfcheck()["checks"].([]map[string]any) {
			out += c["name"].(string) + ":" + c["detail"].(string) + "\n"
		}
		return out
	}
	os.MkdirAll(filepath.Join(root, "data"), 0700)
	if s := names(); strings.Contains(s, noAudioDetail) || !strings.Contains(s, "ALSA 声卡") {
		t.Fatal(s)
	}
	os.WriteFile(filepath.Join(root, "data", noAudioFile), nil, 0600)
	if s := names(); !strings.Contains(s, noAudioDetail) || strings.Contains(s, "ALSA 声卡") || strings.Contains(s, "DSP 固件") {
		t.Fatal(s)
	}
}
