package pairing

import (
	"crypto/ecdh"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// The claim was sealed by the iOS app's SamsungPairingCrypto with fixed keys.
func TestProtocolOpensIOSClaim(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join(os.Getenv("PROTOCOL_DIR"), "fixtures/ios-client.json"))
	if err != nil {
		t.Fatal(err)
	}
	var f struct {
		Pairing struct {
			Session      string `json:"session_id"`
			Code         string `json:"code"`
			Private      string `json:"server_private_key"`
			Client       string `json:"client_public_key"`
			Sealed       string `json:"sealed_registration"`
			Registration string `json:"registration"`
		} `json:"pairing"`
	}
	if err := json.Unmarshal(raw, &f); err != nil {
		t.Fatal(err)
	}
	private, _ := base64.RawURLEncoding.DecodeString(f.Pairing.Private)
	key, err := ecdh.X25519().NewPrivateKey(private)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	claim := Claim{Version: 1, SessionID: f.Pairing.Session, ClientPublic: f.Pairing.Client, Sealed: f.Pairing.Sealed}
	open := func(code string) ([]byte, error) {
		s := &Session{ID: f.Pairing.Session, Code: code, Expires: now.Add(time.Minute).UnixMilli(), private: key}
		return s.Open(claim, now)
	}
	if plain, err := open(f.Pairing.Code); err != nil || string(plain) != f.Pairing.Registration {
		t.Fatalf("iOS claim: %v %q", err, plain)
	}
	if _, err := open("000000"); err == nil {
		t.Fatal("wrong code opened the claim")
	}
}
