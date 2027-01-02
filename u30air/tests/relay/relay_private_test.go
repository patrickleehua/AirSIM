package main

// The self-hosted private Relay of upstream v0.9.13 (QR setup, no Apple key),
// again the real source in the real runtime. The test plays the iPhone: it uses
// the invitation, polls its sealed events and opens the encrypted messages.

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"
)

const (
	simOwner  = "wlan:0000000000000000000000000000000000000000000000000000000000000001"
	simSMSKey = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
)

func TestPrivateRelaySim(t *testing.T) {
	s := newRelaySim(t, true)
	inbox := &simInbox{s: s}
	step := func(name string, body func(t *testing.T)) {
		t.Run(name, func(t *testing.T) { s.t = t; body(t) })
		s.t = t
	}
	registration := func() map[string]any {
		return map[string]any{"relay_mode": "private_v1", "cloud_enabled": true, "local_mode": false, "bundle_id": simBundle, "environment": "production", "relay_url": s.origin,
			"media_transport": "legacy_pcm", "app_media_capabilities": []string{"legacy_pcm"}, "force_legacy_pcm": true, "live_activity_presentation": "agent_status"}
	}

	step("invitation, pairing and heartbeat", func(t *testing.T) {
		claim := map[string]any{"relay_mode": "private_v1", "bundle_id": simBundle, "environment": "production"}
		if code, _ := s.post("/v1/devices/register", claim); code != 403 {
			t.Errorf("registered without an invitation: HTTP %d", code)
		}
		resp, err := http.Post(fmt.Sprintf("http://127.0.0.1:%d/private/invite", s.maintain), "", nil)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var invitation struct{ Invite, Origin string }
		json.NewDecoder(resp.Body).Decode(&invitation)
		claim["invite"] = invitation.Invite
		if code, body := s.post("/v1/private/claim", claim); code != 200 || invitation.Origin != s.origin {
			t.Fatalf("claim: HTTP %d %v", code, body)
		}
		paired := registration()
		paired["e2e_key"], paired["pairing_owner"] = simSMSKey, simOwner
		if code, body := s.agentRegister(paired, ""); code != 200 {
			t.Fatalf("Agent refused the pairing: %d %s", code, body)
		}
		s.until("the heartbeat", 15*time.Second, func() bool {
			_, status := s.post("/v1/devices/status", nil)
			return status["cloud_online"] == true && status["agent_id"] == simAgentID
		})
		s.connected()
		if status := s.agent.push.status(); status.LastError != "" || !status.MessagePushReady {
			t.Errorf("Agent status: %+v", status)
		}
		if code, _ := s.agentRegister(registration(), simOwner); code != 409 {
			t.Errorf("unsealed change over the LAN: HTTP %d", code)
		}
	})

	step("incoming call with PCM in both directions", func(t *testing.T) {
		s.clearModemLog()
		s.modem.ring(simCaller)
		event := inbox.wait("incoming_call")
		call := simCallFrom(event)
		if event["number"] != simCaller || event["agent_id"] != simAgentID || call.mediaURL != strings.Replace(s.origin, "https:", "wss:", 1)+"/v1/calls/"+call.uuid+"/connect" {
			t.Errorf("call event: agent %v, media %v", event["agent_id"], call.mediaURL)
		}
		media := s.join(call)
		defer media.Close()
		media.send(call.action("answer", simUUID(t)))
		media.wait("active", "pcm_ready")
		s.checkPCM(media)
		media.send(call.action("end", simUUID(t)))
		media.wait("ended")
		s.until("the call to end", 5*time.Second, func() bool { return s.callState() == "" })
		if log := s.modemLog(); log != "ATA CHUP" {
			t.Errorf("modem got %q", log)
		}
		if over := inbox.waitFor("call_owner", func(v map[string]any) bool { return v["phase"] == "ended" }); over["missed"] == true {
			t.Error("an answered call was reported as missed")
		}
	})

	step("the caller gives up", func(t *testing.T) {
		s.modem.ring(simCaller)
		call := simCallFrom(inbox.wait("incoming_call"))
		s.remoteHangup()
		over := inbox.waitFor("call_owner", func(v map[string]any) bool { return v["call_uuid"] == call.uuid })
		if over["phase"] != "ended" || over["missed"] != true || over["number"] != simCaller {
			t.Errorf("end of the call: %v", over)
		}
	})

	step("outgoing call and SMS by command", func(t *testing.T) {
		s.clearModemLog()
		dial := simDial(simUUID(t))
		code, accepted := s.post("/v2/commands/enqueue", dial)
		details, _ := accepted["call"].(map[string]any)
		if code != 202 || details == nil || s.result(dial["command_id"].(string))["status"] != "completed" {
			t.Fatalf("dial: HTTP %d %v", code, accepted)
		}
		call := simCallFrom(details)
		media := s.join(call)
		defer media.Close()
		media.send(call.action("answer", simUUID(t)))
		media.wait("active", "pcm_ready")
		s.checkPCM(media)
		media.send(call.action("end", simUUID(t)))
		media.wait("ended")
		s.until("the call to end", 5*time.Second, func() bool { return s.callState() == "" })
		if got := s.command(simSMS(simUUID(t), "simulated text")); got["status"] != "completed" {
			t.Errorf("SMS: %v", got)
		}
	})

	step("encrypted SMS, also after an outage", func(t *testing.T) {
		if code, body := s.post("/v1/private/wake", map[string]any{"enabled": true, "route": strings.Repeat("1", 32), "ticket": strings.Repeat("2", 64), "gateway": "https://wake.invalid"}); code != 200 {
			t.Fatalf("wake: HTTP %d %v", code, body)
		}
		smsLineSIM(s.agent, "15550009999")
		s.deliverSMS(t, "000001", "simulated inbox 654321")
		got := inbox.sms()
		if got.Sender != simCaller || got.Content != "simulated inbox 654321" || got.Truncated || got.SIMSlot != "SIM 1" || got.SIMNumber != "15550009999" {
			t.Errorf("SMS: %+v", got)
		}
		s.until("the wake request", 5*time.Second, func() bool { s.mu.Lock(); defer s.mu.Unlock(); return len(s.wakes) > 0 })

		s.stopRelay()
		s.deliverSMS(t, "000002", "simulated during the outage")
		s.until("the Agent to give up for now", 30*time.Second, func() bool {
			s.agent.push.mu.Lock()
			defer s.agent.push.mu.Unlock()
			return len(s.agent.push.smsUnsent) == 1
		})
		s.startRelay()
		if got := inbox.sms(); got.Content != "simulated during the outage" {
			t.Errorf("SMS after the outage: %+v", got)
		}
	})

	step("nothing readable left this computer", func(t *testing.T) {
		if n := s.strays.Load(); n != 0 || s.pushCount() != 0 {
			t.Errorf("%d requests elsewhere, %d to Apple", n, s.pushCount())
		}
		seen := map[string]string{"Relay log": s.logs.String(), "wake gateway": strings.Join(s.wakes, "\n")}
		for where, text := range seen {
			for name, private := range map[string]string{"device secret": s.secret, "number": simCaller, "SMS text": "simulated", "SMS key": simSMSKey} {
				if strings.Contains(text, private) {
					t.Errorf("%s contains the %s", where, name)
				}
			}
		}
	})
}

// simInbox is the iPhone's foreground poll of its private events.
type simInbox struct {
	s       *relaySim
	ack     []string
	waiting []map[string]any
}

func (b *simInbox) wait(event string) map[string]any {
	b.s.t.Helper()
	return b.waitFor(event, func(map[string]any) bool { return true })
}

func (b *simInbox) waitFor(event string, match func(map[string]any) bool) map[string]any {
	b.s.t.Helper()
	for deadline := time.Now().Add(75 * time.Second); time.Now().Before(deadline); {
		for i, v := range b.waiting {
			if v["event"] == event && match(v) {
				b.waiting = append(b.waiting[:i], b.waiting[i+1:]...)
				return v
			}
		}
		code, reply := b.s.post("/v1/private/events", map[string]any{"ack": append([]string{}, b.ack...), "wait_ms": 1000})
		if code != 200 {
			b.s.t.Fatalf("events: HTTP %d %v", code, reply)
		}
		b.ack = nil
		for _, item := range reply["events"].([]any) {
			sealed := item.(map[string]any)
			b.waiting = append(b.waiting, b.open(sealed))
			b.ack = append(b.ack, sealed["id"].(string))
		}
	}
	b.s.t.Fatalf("no %s event, only %v", event, b.waiting)
	return nil
}

func (b *simInbox) open(event map[string]any) map[string]any {
	b.s.t.Helper()
	extract := hmac.New(sha256.New, []byte(b.s.phone["device_id"].(string)))
	extract.Write([]byte(b.s.secret))
	expand := hmac.New(sha256.New, extract.Sum(nil))
	expand.Write([]byte("AirSIM/private-events/v1\x01"))
	aad := fmt.Sprintf("1|%s|%s|%.0f", event["kind"], event["id"], event["exp"])
	return b.decrypt(expand.Sum(nil), event["box"].(string), aad)
}

func (b *simInbox) decrypt(key []byte, text, aad string) (out map[string]any) {
	b.s.t.Helper()
	data, err := base64.RawURLEncoding.DecodeString(text)
	if err != nil || len(data) < 28 {
		b.s.t.Fatal("malformed envelope")
	}
	block, _ := aes.NewCipher(key)
	gcm, _ := cipher.NewGCM(block)
	plain, err := gcm.Open(nil, data[:12], data[12:], []byte(aad))
	if err != nil || json.Unmarshal(plain, &out) != nil {
		b.s.t.Fatalf("cannot open: %v", err)
	}
	return out
}

func (b *simInbox) sms() (out mu300SMSPlaintext) {
	b.s.t.Helper()
	event := b.wait("incoming_sms")
	if event["content"] != nil || event["sender"] != nil {
		b.s.t.Errorf("readable SMS: %v", event)
	}
	e := event["e2e"].(map[string]any)
	nonce, _ := base64.RawURLEncoding.DecodeString(e["n"].(string))
	sealed, _ := base64.RawURLEncoding.DecodeString(e["ct"].(string))
	key, _ := mu300E2EKey(simSMSKey)
	plain := b.decrypt(mu300E2ESubkey(key, "sms-in"), base64.RawURLEncoding.EncodeToString(append(nonce, sealed...)),
		strings.Join([]string{"AirSIM-E2E/v1", "incoming_sms", b.s.phone["device_id"].(string), simAgentID, event["delivery_id"].(string)}, "|"))
	data, _ := json.Marshal(plain)
	json.Unmarshal(data, &out)
	return out
}
