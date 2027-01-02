package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// One run of the cloud path in order, because pairing, calls and restarts build
// on each other. Simulated results only: see docs/u30-air/REMOTE_SETUP.md.
func TestRelaySim(t *testing.T) {
	s := newRelaySim(t, false)
	voip, alert := simToken(), simToken()
	registration := func(voip string) map[string]any {
		return map[string]any{"cloud_enabled": true, "local_mode": false, "voip_token": voip, "alert_token": alert, "bundle_id": simBundle,
			"environment": "sandbox", "relay_url": s.origin, "live_activity_presentation": "agent_status", "app_media_capabilities": []string{"legacy_pcm"}, "force_legacy_pcm": true}
	}
	step := func(name string, body func(t *testing.T)) {
		t.Run(name, func(t *testing.T) { s.t = t; body(t) })
		s.t = t
	}

	step("register and heartbeat", func(t *testing.T) {
		// Pairing: the gateway hands the Agent a registration, without the LAN header.
		if code, body := s.agentRegister(registration(voip), ""); code != 200 {
			t.Fatalf("Agent refused the pairing: %d %s", code, body)
		}
		var status map[string]any
		s.until("the heartbeat", 15*time.Second, func() bool {
			_, status = s.post("/v1/devices/status", nil)
			return status["cloud_online"] == true
		})
		slots, _ := status["sim_slots"].([]any)
		if status["agent_id"] != simAgentID || status["agent_kind"] != "mu300" || status["command_routing_version"] != 1.0 || len(slots) != 1 || status["at_ok"] != true {
			t.Errorf("heartbeat as the phone sees it: %v", status)
		}
		s.connected()
		if push := s.agent.push.status(); !push.CallPushReady || !push.MessagePushReady || push.LastError != "" {
			t.Errorf("Agent push status: ready %v %v, error %q", push.CallPushReady, push.MessagePushReady, push.LastError)
		}
	})

	step("wrong credentials", func(t *testing.T) {
		before, log := s.pushCount(), s.modemLog()
		wrong := map[string]any{"device_secret": simToken()}
		with := func(extra map[string]any) map[string]any {
			for k, v := range wrong {
				extra[k] = v
			}
			return extra
		}
		for path, body := range map[string]map[string]any{
			"/v1/devices/register": with(registration(simToken())), // cannot take over the phone's entry
			"/v1/devices/status":   with(map[string]any{}),
			"/v1/events/heartbeat": with(map[string]any{"event": "agent_heartbeat", "agent_id": simAgentID, "at_ok": true, "cellular_state": "registered"}),
			"/v2/events/call":      with(simIncoming(time.Now().Add(45 * time.Second))),
			"/v2/commands/enqueue": with(simDial(simUUID(t))),
			"/v2/commands/pull":    with(map[string]any{"agent_id": simAgentID}),
		} {
			if code, _ := s.post(path, body); code != 401 {
				t.Errorf("%s with a wrong secret: HTTP %d", path, code)
			}
		}
		other := registration(simToken())
		other["device_id"], other["bundle_id"] = "phone-other", "com.example.other"
		if code, _ := s.post("/v1/devices/register", other); code != 400 {
			t.Errorf("another app's Bundle ID: HTTP %d", code)
		}
		address := strings.Replace(s.origin, "https:", "wss:", 1) + "/v2/devices/" + s.phone["device_id"].(string) + "/commands/connect?agent_id=" + simAgentID
		if socket, err := s.socket(address, simToken()); err == nil {
			socket.Close()
			t.Error("command channel opened with a wrong secret")
		}
		if resp, err := s.client.Get(s.origin + "/dashboard/api/summary"); err != nil || resp.StatusCode != 401 {
			t.Error("dashboard data without its token")
		}
		if s.pushCount() != before || s.modemLog() != log {
			t.Error("a refused request had an effect")
		}
	})

	step("incoming call: push, answer and hang up by command, replay", func(t *testing.T) {
		call := s.ring(voip, "https://api.sandbox.push.apple.com")
		answer := call.action("answer", simUUID(t))
		if _, receipt := s.act(call, answer); receipt["status"] != "completed" || s.callState() != "active" {
			t.Fatalf("answer: %v, call is %q", receipt, s.callState())
		}
		// The same request again is the same command. Changed content is refused.
		if code, again := s.post(call.actions(), answer); code != 202 || again["duplicate"] != true {
			t.Errorf("replayed answer: HTTP %d %v", code, again)
		}
		changed := call.action("end", answer["command_id"].(string))
		if code, _ := s.post(call.actions(), changed); code != 409 {
			t.Errorf("used command ID with another action: HTTP %d", code)
		}
		stale := call.action("end", simUUID(t))
		stale["generation"] = call.generation + 1
		if code, _ := s.post(call.actions(), stale); code != 409 {
			t.Errorf("wrong generation: HTTP %d", code)
		}
		from := s.pushCount()
		_, receipt := s.act(call, call.action("end", simUUID(t)))
		result, _ := receipt["result"].(map[string]any)
		if receipt["status"] != "completed" || result["ended"] != true || result["modem_confirmed"] != true {
			t.Fatalf("hang up: %v", receipt)
		}
		s.until("the ended notice", 5*time.Second, func() bool {
			return s.push(from, func(p simPush) bool { return p.payload["event"] == "call_owner" && p.payload["phase"] == "ended" }) != nil
		})
		if log := s.modemLog(); log != "ATA CHUP" {
			t.Errorf("modem got %q", log)
		}
	})

	step("incoming call: cloud PCM in both directions", func(t *testing.T) {
		call := s.ring(voip, "https://api.sandbox.push.apple.com")
		if socket, err := s.socket(call.mediaURL+"?role=iphone&token="+simToken(), ""); err == nil {
			socket.Close()
			t.Error("media opened with a wrong call secret")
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
	})

	step("outgoing call: dial once, DTMF, PCM, hang up", func(t *testing.T) {
		s.clearModemLog()
		dial := simDial(simUUID(t))
		code, accepted := s.post("/v2/commands/enqueue", dial)
		details, _ := accepted["call"].(map[string]any)
		if code != 202 || details == nil {
			t.Fatalf("dial: HTTP %d %v", code, accepted)
		}
		call := simCallFrom(details)
		if code, again := s.post("/v2/commands/enqueue", dial); code != 202 || again["duplicate"] != true || again["call"].(map[string]any)["call_uuid"] != call.uuid {
			t.Errorf("replayed dial: HTTP %d %v", code, again["duplicate"])
		}
		changed := simDial(dial["command_id"].(string))
		changed["number"] = "15550002222"
		if code, _ := s.post("/v2/commands/enqueue", changed); code != 409 {
			t.Errorf("used command ID with another number: HTTP %d", code)
		}
		if result := s.result(dial["command_id"].(string)); result["status"] != "completed" || result["result"].(map[string]any)["dialing"] != true {
			t.Fatalf("dial result: %v", result)
		}
		media := s.join(call)
		defer media.Close()
		media.send(call.action("answer", simUUID(t))) // the phone is ready for audio
		media.wait("active", "pcm_ready")             // after the simulated remote party answers
		s.checkPCM(media)
		tone := map[string]any{"command_id": simUUID(t), "type": "dtmf", "number": "5", "target_agent_id": simAgentID, "call_uuid": call.uuid, "call_id": call.id, "generation": call.generation}
		if code, _ := s.post("/v2/commands/enqueue", tone); code != 202 || s.result(tone["command_id"].(string))["status"] != "completed" {
			t.Errorf("DTMF: HTTP %d", code)
		}
		media.send(call.action("end", simUUID(t)))
		media.wait("ended")
		s.until("the call to end", 5*time.Second, func() bool { return s.callState() == "" })
		if log := s.modemLog(); log != `ATD AT+VTS="5" CHUP` {
			t.Errorf("modem got %q", log)
		}
	})

	step("SMS: send, repeat, replay, and receive", func(t *testing.T) {
		first := simSMS(simUUID(t), "simulated text")
		if got := s.command(first); got["status"] != "completed" || got["result"].(map[string]any)["sent"] != true {
			t.Fatalf("send: %v", got)
		}
		if got := s.command(simSMS(simUUID(t), "simulated text")); got["status"] != "failed" || got["error"] != "两分钟内已发送过相同内容，本次未发送" {
			t.Errorf("the same text as a new request: %v", got)
		}
		if code, again := s.post("/v2/commands/enqueue", first); code != 202 || again["duplicate"] != true || again["status"] != "completed" || again["error"] != nil {
			t.Errorf("replay of the first request: HTTP %d %v", code, again)
		}
		if n := s.submitted(); n != 1 {
			t.Errorf("%d messages submitted, want 1", n)
		}
		from := s.pushCount()
		s.deliverSMS(t, "000001", "simulated inbox 654321")
		var got *simPush
		s.until("the SMS notification", 10*time.Second, func() bool {
			got = s.push(from, func(p simPush) bool { return p.payload["event"] == "incoming_sms" })
			return got != nil
		})
		if got.kind != "alert" || got.topic != simBundle || got.path != "/3/device/"+alert || got.payload["code"] != "654321" || got.payload["sim_slot"] != "SIM 1" || got.payload["agent_id"] != simAgentID {
			t.Errorf("SMS notification: %s %s %v", got.kind, got.topic, got.payload)
		}
	})

	step("Relay restart", func(t *testing.T) {
		before := simSMS(simUUID(t), "before the restart")
		if got := s.command(before); got["status"] != "completed" {
			t.Fatalf("send: %v", got)
		}
		sent := s.submitted()
		s.stopRelay()
		s.until("the Agent to notice", 30*time.Second, func() bool { return !s.agent.push.status().CommandConnected })
		s.startRelay()
		// Sent before the Agent is back: it waits in the Relay.
		waiting := simSMS(simUUID(t), "during the reconnect")
		if code, queued := s.post("/v2/commands/enqueue", waiting); code != 202 || queued["agent_connected"] != false {
			t.Errorf("queued SMS: HTTP %d %v", code, queued)
		}
		if got := s.result(waiting["command_id"].(string)); got["status"] != "completed" {
			t.Errorf("queued SMS after the reconnect: %v", got)
		}
		s.connected()
		if code, again := s.post("/v2/commands/enqueue", before); code != 202 || again["duplicate"] != true || again["status"] != "completed" {
			t.Errorf("replay across the restart: HTTP %d %v", code, again)
		}
		if n := s.submitted() - sent; n != 1 {
			t.Errorf("%d messages submitted after the restart, want 1", n)
		}
		if code, _ := s.post("/v1/devices/status", map[string]any{"device_secret": simToken()}); code != 401 {
			t.Errorf("wrong secret after the restart: HTTP %d", code)
		}
		call := s.ring(voip, "https://api.sandbox.push.apple.com")
		if _, receipt := s.act(call, call.action("reject", simUUID(t))); receipt["status"] != "completed" {
			t.Errorf("reject after the restart: %v", receipt)
		}
	})

	step("calls that are over or expired", func(t *testing.T) {
		from := s.pushCount()
		// The end of the previous call may still be announced, so look for this one.
		expired := simIncoming(time.Now().Add(-time.Minute))
		id := expired["call_uuid"]
		code, _ := s.post("/v2/events/call", expired)
		if p := s.push(from, func(p simPush) bool { return p.payload["call_uuid"] == id }); code != 400 || p != nil {
			t.Errorf("expired call event: HTTP %d, push %v", code, p)
		}
		// The caller gives up before the phone answers.
		call := s.ring(voip, "https://api.sandbox.push.apple.com")
		s.remoteHangup()
		if _, receipt := s.act(call, call.action("answer", simUUID(t))); receipt["status"] != "failed" || receipt["error"] == "" {
			t.Errorf("answer after the caller hung up: %v", receipt)
		}
		// Someone else rings. A late hang-up for the first caller is not for them.
		s.clearModemLog()
		s.modem.ring("15550003333")
		s.until("the next caller", 5*time.Second, func() bool { return s.callState() == "incoming" })
		if _, receipt := s.act(call, call.action("end", simUUID(t))); receipt["status"] != "failed" || s.callState() != "incoming" || s.modemLog() != "" {
			t.Errorf("late hang-up: %v, next call %q, modem got %q", receipt, s.callState(), s.modemLog())
		}
		s.remoteHangup()
		// The Agent is unreachable until an answer has expired. It must not be
		// carried out late, even though the caller is still waiting.
		call = s.ring(voip, "https://api.sandbox.push.apple.com")
		s.dropAgentChannel()
		answer := call.action("answer", simUUID(t))
		if code, queued := s.post(call.actions(), answer); code != 202 || queued["agent_connected"] != false {
			t.Errorf("queued answer: HTTP %d %v", code, queued)
		}
		var receipt map[string]any
		s.until("the answer to expire", 45*time.Second, func() bool { receipt = s.receipt(call, answer); return receipt["status"] == "expired" })
		s.blockAgent.Store(false)
		s.connected()
		time.Sleep(time.Second)
		if s.callState() != "incoming" || s.modemLog() != "" {
			t.Errorf("expired answer was carried out: call %q, modem %q", s.callState(), s.modemLog())
		}
		s.remoteHangup()
	})

	step("push token refresh over the LAN", func(t *testing.T) {
		const lan = "wlan:0000000000000000000000000000000000000000000000000000000000000001" // as set by the gateway
		stolen := registration(simToken())
		stolen["relay_url"] = "https://127.0.0.1:1"
		if code, _ := s.agentRegister(stolen, lan); code != 409 {
			t.Errorf("another Relay: HTTP %d", code)
		}
		fresh := registration(simToken())
		fresh["environment"] = "production" // for example TestFlight after an Xcode build
		if code, body := s.agentRegister(fresh, lan); code != 200 {
			t.Fatalf("refresh: %d %s", code, body)
		}
		time.Sleep(500 * time.Millisecond) // the Agent forwards it to the Relay in the background
		if !s.agent.push.status().CommandConnected {
			t.Error("the refresh dropped the command channel")
		}
		s.ring(fresh["voip_token"].(string), "https://api.push.apple.com")
		s.remoteHangup()
		voip = fresh["voip_token"].(string)
	})

	step("nothing left this computer or reached a log", func(t *testing.T) {
		if n := s.strays.Load(); n != 0 {
			t.Errorf("%d requests to a host other than APNs", n)
		}
		if n := s.badPushes.Load(); n != 0 {
			t.Errorf("%d pushes with an invalid provider token or payload", n)
		}
		logs := s.logs.String()
		for name, private := range map[string]string{"device secret": s.secret, "VoIP token": voip, "alert token": alert, "number": simCaller, "SMS text": "simulated", "dashboard token": s.dashboard} {
			if strings.Contains(logs, private) {
				t.Errorf("the Relay log contains the %s", name)
			}
		}
	})
}

type simCall struct {
	id, uuid, secret, mediaURL string
	generation                 float64
}

func simCallFrom(v map[string]any) simCall {
	text := func(k string) string { s, _ := v[k].(string); return s }
	generation, _ := v["generation"].(float64)
	return simCall{text("call_id"), text("call_uuid"), text("call_secret"), text("media_url"), generation}
}
func (c simCall) actions() string { return "/v2/calls/" + c.uuid + "/actions" }
func (c simCall) action(action, command string) map[string]any {
	return map[string]any{"action": action, "call_id": c.id, "call_uuid": c.uuid, "generation": c.generation, "command_id": command, "trace_id": "simulated", "owner": "iphone"}
}

func simUUID(t *testing.T) string {
	t.Helper()
	id, err := randomUUID()
	if err != nil {
		t.Fatal(err)
	}
	return id
}
func simDial(id string) map[string]any {
	return map[string]any{"command_id": id, "type": "dial", "number": simCaller, "target_agent_id": simAgentID, "sim_account": "0"}
}
func simSMS(id, text string) map[string]any {
	return map[string]any{"command_id": id, "type": "send_sms", "number": simCaller, "message": text, "target_agent_id": simAgentID, "sim_account": "0"}
}
func simIncoming(expires time.Time) map[string]any {
	return map[string]any{"event": "incoming_call", "agent_id": simAgentID, "call_id": "simulated", "call_uuid": "d9b59660-05bb-4ea8-9aeb-4505b35c93f9", "generation": 1,
		"call_secret": simToken(), "number": simCaller, "issued_at": expires.Add(-45 * time.Second).UTC().Format(time.RFC3339), "expires_at": expires.UTC().Format(time.RFC3339)}
}

// agentRegister is what the gateway sends after cleaning a registration.
func (s *relaySim) agentRegister(registration map[string]any, owner string) (int, string) {
	for k, v := range s.phone {
		registration[k] = v
	}
	registration["android_agent_id"], registration["android_agent_kind"] = simAgentID, "mu300"
	body, _ := json.Marshal(registration)
	r, w := httptest.NewRequest("POST", "/api/push/register", strings.NewReader(string(body))), httptest.NewRecorder()
	r.RemoteAddr = "127.0.0.1:40000"
	if owner != "" {
		r.Header.Set(mu300OwnerHeader, owner)
	}
	s.agent.routes(testLogger()).ServeHTTP(w, r)
	return w.Code, w.Body.String()
}

func (s *relaySim) connected() {
	s.t.Helper()
	// After repeated quick drops the Agent waits up to 75 seconds before it retries.
	s.until("the command channel", 90*time.Second, func() bool { return s.agent.push.status().CommandConnected })
}

func (s *relaySim) dropAgentChannel() {
	s.t.Helper()
	s.blockAgent.Store(true)
	s.agent.push.mu.Lock()
	if socket := s.agent.push.commandSocket; socket != nil {
		socket.conn.Close()
	}
	s.agent.push.mu.Unlock()
	s.until("the channel to drop", 5*time.Second, func() bool { return !s.agent.push.status().CommandConnected })
	time.Sleep(200 * time.Millisecond) // until the Relay has seen it too
}

// ring simulates a caller and returns what the phone learns from the push.
func (s *relaySim) ring(token, apnsHost string) simCall {
	s.t.Helper()
	s.clearModemLog()
	from := s.pushCount()
	s.modem.ring(simCaller)
	var got *simPush
	s.until("the VoIP push", 15*time.Second, func() bool {
		got = s.push(from, func(p simPush) bool { return p.kind == "voip" })
		return got != nil
	})
	call := simCallFrom(got.payload)
	expires, err := time.Parse(time.RFC3339Nano, fmt.Sprint(got.payload["expires_at"]))
	if got.host != apnsHost || got.path != "/3/device/"+token || got.topic != simBundle+".voip" || got.priority != "10" {
		s.t.Errorf("VoIP push to %s, topic %s, priority %s, expected token %v", got.host, got.topic, got.priority, got.path == "/3/device/"+token)
	}
	if got.payload["event"] != "incoming_call" || got.payload["agent_id"] != simAgentID || got.payload["number"] != simCaller || call.id == "" || len(call.secret) < 24 || call.generation < 1 ||
		call.mediaURL != strings.Replace(s.origin, "https:", "wss:", 1)+"/v1/calls/"+call.uuid+"/connect" || err != nil || time.Until(expires) < 30*time.Second || time.Until(expires) > 45*time.Second {
		s.t.Errorf("VoIP payload: event %v, agent %v, expires %v", got.payload["event"], got.payload["agent_id"], got.payload["expires_at"])
	}
	s.until("the Agent's side of the call", 5*time.Second, func() bool { d, ok := s.agent.currentCloudCallDescriptor(); return ok && d.CallID == call.id })
	return call
}

func (s *relaySim) remoteHangup() {
	s.t.Helper()
	s.modem.mu.Lock()
	s.modem.line = ""
	s.modem.mu.Unlock()
	s.until("the call to end", 15*time.Second, func() bool { return s.callState() == "" })
	s.until("the Agent to leave the call", 15*time.Second, func() bool {
		d, ok := s.agent.currentCloudCallDescriptor()
		return !ok || !s.agent.cloudCallDescriptorAlive(d)
	})
}

// act sends a call action the way iOS does and waits for its final receipt.
func (s *relaySim) act(call simCall, action map[string]any) (int, map[string]any) {
	s.t.Helper()
	code, accepted := s.post(call.actions(), action)
	if code != 202 {
		return code, accepted
	}
	var receipt map[string]any
	s.until("the result of "+action["action"].(string), 20*time.Second, func() bool {
		receipt = s.receipt(call, action)
		return receipt["status"] == "completed" || receipt["status"] == "failed"
	})
	return code, receipt
}

func (s *relaySim) receipt(call simCall, action map[string]any) map[string]any {
	s.t.Helper()
	r, _ := http.NewRequest("GET", s.origin+call.actions()+"/"+action["command_id"].(string), nil)
	r.Header.Set("Authorization", "Bearer "+s.secret)
	r.Header.Set("X-AirSIM-Device-ID", s.phone["device_id"].(string))
	resp, err := s.client.Do(r)
	if err != nil {
		s.t.Fatal(err)
	}
	defer resp.Body.Close()
	var receipt map[string]any
	json.NewDecoder(resp.Body).Decode(&receipt)
	return receipt
}

func (s *relaySim) command(body map[string]any) map[string]any {
	s.t.Helper()
	if code, out := s.post("/v2/commands/enqueue", body); code != 202 {
		s.t.Fatalf("command: HTTP %d %v", code, out)
	}
	return s.result(body["command_id"].(string))
}

func (s *relaySim) result(command string) (out map[string]any) {
	s.t.Helper()
	s.until("a command result", 45*time.Second, func() bool {
		_, out = s.post("/v2/commands/result", map[string]any{"command_id": command, "target_agent_id": simAgentID})
		return out["status"] == "completed" || out["status"] == "failed"
	})
	return out
}

func (s *relaySim) submitted() int { s.modem.mu.Lock(); defer s.modem.mu.Unlock(); return s.modem.sms }

func (s *relaySim) deliverSMS(t *testing.T, id, text string) {
	t.Helper()
	entry := fmt.Sprintf("id: %s\ndir: mt\nstatus: unread\nfrom: %s\nscts: 2026-01-01 08:00:00\nreceived: %d\nlength: %d\n\n%s\n", id, simCaller, time.Now().Unix(), len(text), text)
	if err := os.WriteFile(filepath.Join(s.agent.mu300SMS.pool, id), []byte(entry), 0600); err != nil {
		t.Fatal(err)
	}
}

// simMedia is the phone's end of the call's audio channel.
type simMedia struct {
	*cloudWebSocket
	s  *relaySim
	mu sync.Mutex
	// guarded by mu
	statuses []string
	frames   [][]byte
}

func (s *relaySim) join(call simCall) *simMedia {
	s.t.Helper()
	socket, err := s.socket(call.mediaURL+"?role=iphone&token="+call.secret, "")
	if err != nil {
		s.t.Fatal(err)
	}
	m := &simMedia{cloudWebSocket: socket, s: s}
	go func() {
		for {
			opcode, data, err := socket.ReadMessage()
			if err != nil {
				return
			}
			var status struct{ Status, Message string }
			m.mu.Lock()
			if opcode == cloudOpcodeBinary {
				m.frames = append(m.frames, append([]byte(nil), data...))
			} else if json.Unmarshal(data, &status) == nil && status.Status != "" {
				m.statuses = append(m.statuses, strings.TrimSpace(status.Status+" "+status.Message))
			}
			m.mu.Unlock()
		}
	}()
	return m
}

func (m *simMedia) send(v map[string]any) {
	m.s.t.Helper()
	data, _ := json.Marshal(v)
	if err := m.WriteText(data); err != nil {
		m.s.t.Fatal(err)
	}
}

func (m *simMedia) wait(statuses ...string) {
	m.s.t.Helper()
	for _, want := range statuses {
		seen := func() (found bool, all []string) {
			m.mu.Lock()
			defer m.mu.Unlock()
			for _, status := range m.statuses {
				found = found || status == want
			}
			return found, append(all, m.statuses...)
		}
		for deadline := time.Now().Add(15 * time.Second); ; time.Sleep(25 * time.Millisecond) {
			found, all := seen()
			if found {
				break
			}
			if time.Now().After(deadline) {
				m.s.t.Fatalf("media channel never reported %q, only %q", want, all)
			}
		}
	}
}

// checkPCM compares sample bytes, not sound quality: 25 downlink frames in
// order and without gaps, then an uplink burst as it arrives at the DSP.
func (s *relaySim) checkPCM(m *simMedia) {
	s.t.Helper()
	s.until("downlink PCM", 10*time.Second, func() bool { m.mu.Lock(); defer m.mu.Unlock(); return len(m.frames) >= 25 })
	m.mu.Lock()
	first := -1
	for i, frame := range m.frames[:25] {
		if len(frame) != cloudPCMFrameBytes || frame[2] != 1 {
			s.t.Errorf("downlink frame %d: %d bytes", i, len(frame))
			break
		}
		n := int(binary.LittleEndian.Uint16(frame))
		if first < 0 {
			first = n
		}
		if n != first+i {
			s.t.Errorf("downlink frame %d is number %d, want %d", i, n, first+i)
			break
		}
	}
	m.mu.Unlock()
	go func() {
		for n := range 150 {
			if m.WriteBinary(simFrame(n, 2)) != nil {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
	}()
	previous := -1
	for range 25 {
		select {
		case frame := <-s.uplink:
			n := int(binary.LittleEndian.Uint16(frame))
			if frame[2] != 2 || n <= previous {
				s.t.Fatalf("uplink frame %d after %d, mark %d", n, previous, frame[2])
			}
			previous = n
		case <-time.After(5 * time.Second):
			s.t.Fatalf("the DSP received no uplink after frame %d", previous)
		}
	}
}
