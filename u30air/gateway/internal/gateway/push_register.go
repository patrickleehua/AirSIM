package gateway

import (
	"encoding/json"
	"errors"
)

// PrepareRegistration cleans a registration, both when pairing and when a
// paired phone refreshes its push tokens. The removed fields belong to the
// phone-side gateway, not the Go Agent's strict pushRegistration schema. MU300
// has no Android notification-forwarding source.
// Preserve all cloud credentials; never log the decrypted registration.
func PrepareRegistration(reg map[string]any, deviceID string) {
	delete(reg, "vowlan_secret")
	delete(reg, "notification_forwarding")
	reg["android_agent_id"] = deviceID
	reg["android_agent_kind"] = "mu300"
	reg["android_device_name"] = "AirSIM MU300"
	reg["android_manufacturer"] = "ZTE"
	reg["android_model"] = "MU300"
}

// pushRefreshBody applies the same cleaning as pairing. Whether the phone may
// change the saved registration is decided by the Agent, which has the secret:
// it refuses local mode, another phone and another Relay for every request that
// carries the owner header (mu300_push_refresh.go).
func pushRefreshBody(body []byte, deviceID string) ([]byte, error) {
	var reg map[string]any
	if json.Unmarshal(body, &reg) != nil || reg == nil {
		return nil, errors.New("invalid registration")
	}
	if _, present := reg["e2e_key"]; present {
		return nil, errors.New("encrypted SMS is not supported")
	}
	PrepareRegistration(reg, deviceID)
	return json.Marshal(reg)
}
