package gateway

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
)

// The LAN signature proves who sent a request but does not hide it, and this one
// carries the credentials of the user's own Relay. Both directions are therefore
// sealed with keys derived from the pairing, as in upstream's PrivateRelayWire.java.
type privateBox struct {
	V   int    `json:"v"`
	Box string `json:"box"`
}

var privateRequestID = regexp.MustCompile(`^[a-f0-9]{32}$`)

func privateCipher(secret []byte, direction string) (cipher.AEAD, []byte, error) {
	label := []byte("AirSIM/private-config/v1/" + direction)
	mac := hmac.New(sha256.New, secret)
	mac.Write(label)
	key := mac.Sum(nil)
	defer clear(key)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, nil, err
	}
	gcm, err := cipher.NewGCM(block)
	return gcm, label, err
}

func sealPrivate(secret []byte, direction string, value any) (*privateBox, error) {
	plaintext, err := json.Marshal(value)
	if err != nil {
		return nil, err
	}
	defer clear(plaintext)
	gcm, label, err := privateCipher(secret, direction)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, 12)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	return &privateBox{1, base64.StdEncoding.EncodeToString(gcm.Seal(nonce, nonce, plaintext, label))}, nil
}

func openPrivate(secret []byte, direction string, body []byte) ([]byte, error) {
	bad := errors.New("invalid private configuration")
	var box privateBox
	decoder := json.NewDecoder(bytes.NewReader(body))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&box) != nil || box.V != 1 {
		return nil, bad
	}
	data, err := base64.StdEncoding.DecodeString(box.Box)
	if err != nil || len(data) < 30 {
		return nil, bad
	}
	gcm, label, err := privateCipher(secret, direction)
	if err != nil {
		return nil, bad
	}
	return gcm.Open(nil, data[:12], data[12:], label)
}

// servePrivateRelay opens the request, lets the Agent decide, and seals the reply.
// The phone accepts only a reply that repeats its own random request ID.
func (g *Gateway) servePrivateRelay(w http.ResponseWriter, r *http.Request, body, key []byte) {
	reply, err := g.privateRelay(r, body, key)
	if err != nil {
		g.event("private_relay_refused")
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusConflict)
		io.WriteString(w, `{"error":"private_configuration_unavailable"}`)
		return
	}
	g.event("private_relay_accepted")
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(reply)
}

func (g *Gateway) privateRelay(r *http.Request, body, key []byte) (*privateBox, error) {
	plaintext, err := openPrivate(key, "request", body)
	if err != nil {
		return nil, err
	}
	defer clear(plaintext)
	var command map[string]any
	if err := json.Unmarshal(plaintext, &command); err != nil {
		return nil, err
	}
	request, _ := command["request_id"].(string)
	op, _ := command["op"].(string)
	agent, _ := command["agent_id"].(string)
	if !privateRequestID.MatchString(request) || op != "probe" && agent != g.id {
		return nil, errors.New("wrong target")
	}
	forward := map[string]any{"op": op}
	if op != "probe" {
		for _, name := range []string{"device_id", "previous_device_id", "e2e_key", "registration"} {
			if value, present := command[name]; present {
				forward[name] = value
			}
		}
	}
	if registration, ok := forward["registration"].(map[string]any); ok {
		PrepareRegistration(registration, g.id)
	}
	inner, err := json.Marshal(forward)
	if err != nil {
		return nil, err
	}
	defer clear(inner)
	req, err := http.NewRequestWithContext(r.Context(), http.MethodPost, "http://127.0.0.1:8575/api/push/private", bytes.NewReader(inner))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-AirSIM-Internal-Call-Owner", PairingOwner(key))
	resp, err := g.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var reply map[string]any
	if resp.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(resp.Body, 32768)).Decode(&reply) != nil || reply == nil {
		return nil, errors.New("the Agent refused the configuration")
	}
	reply["request_id"], reply["op"], reply["agent_id"] = request, op, g.id
	return sealPrivate(key, "reply", reply)
}
