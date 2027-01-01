package gateway

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

type protocolClient struct {
	Secret string                                                                        `json:"secret"`
	PCM    string                                                                        `json:"pcm_handshake"`
	Signed []struct{ Method, Path, Body, Timestamp, Nonce, Canonical, Signature string } `json:"signed_requests"`
}

func protocolClientFixture(t *testing.T) protocolClient {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(os.Getenv("PROTOCOL_DIR"), "fixtures/ios-client.json"))
	if err != nil {
		t.Fatal(err)
	}
	var f protocolClient
	if err := json.Unmarshal(raw, &f); err != nil || len(f.Signed) != 3 {
		t.Fatalf("fixture: %v", err)
	}
	return f
}

func TestProtocolIOSSignatures(t *testing.T) {
	f := protocolClientFixture(t)
	key, err := base64.RawURLEncoding.DecodeString(f.Secret)
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range f.Signed {
		text := canonical(r.Method, r.Path, []byte(r.Body), r.Timestamp, r.Nonce)
		if text != r.Canonical || Sign(key, text) != r.Signature {
			t.Errorf("%s %s: canonical or signature differs", r.Method, r.Path)
		}
	}
	parts := strings.Split(strings.TrimSuffix(f.PCM, "\n"), " ")
	if len(parts) != 4 || parts[0] != "AIRSIMVWL1" || Sign(key, canonical("PCM", "/v1/pcm", nil, parts[1], parts[2])) != parts[3] {
		t.Errorf("PCM handshake differs: %q", f.PCM)
	}
	g, err := New(filepath.Join(t.TempDir(), "keys.json"), "mu300-fixture")
	if err != nil || g.Add(f.Secret) != nil {
		t.Fatal("gateway setup")
	}
	r := f.Signed[0]
	if g.authenticate(r.Method, r.Path, nil, r.Timestamp, r.Nonce, r.Signature) != nil {
		t.Error("a correctly signed but stale request was accepted")
	}
}

// Every path the iOS client can request, read from its source. A new path, or a
// changed allow-list, must be classified here.
func TestProtocolIOSPathsAgainstAllowList(t *testing.T) {
	source, err := os.ReadFile(filepath.Join(os.Getenv("PROTOCOL_REPO"), "iOS/AirSIM/AirSIMAPI.swift"))
	if err != nil {
		t.Fatal(err)
	}
	paths := map[string]bool{}
	for _, m := range regexp.MustCompile(`"(api/[a-z0-9/-]+)"`).FindAllStringSubmatch(string(source), -1) {
		paths["/"+m[1]] = true
	}
	var refused []string
	for path := range paths {
		if !allowed(http.MethodGet, path) && !allowed(http.MethodPost, path) && !allowed(http.MethodPatch, path) {
			refused = append(refused, path)
		}
	}
	sort.Strings(refused)
	// Diagnostics, device-side recording and destructive SMS cleanup, plus the
	// push refresh covered in the document. None is needed for a LAN call or SMS.
	want := "/api/calls/audio/record /api/debug /api/debug/clear /api/feedback /api/push/mode /api/push/register /api/sms/clear-module"
	if len(paths) < 20 || strings.Join(refused, " ") != want {
		t.Errorf("%d iOS paths, refused: %s", len(paths), strings.Join(refused, " "))
	}
}
