package gateway

import (
	"encoding/json"
	"net/http"
	"strings"
)

// CallsOffMessage is shown as is by the iOS app and by LuCI. The Agent uses the
// same text for cloud commands, which do not pass through this process.
const CallsOffMessage = "网关处于无声音模式，不能拨打或接听电话；配对、设备状态和短信可以正常使用。"

// DisableCalls is the owner's no-audio mode. Call before serving. Everything that
// starts, answers or carries a call is refused here and never reaches the Agent.
// Reading call state, rejecting and hanging up need no audio and stay available.
func (g *Gateway) DisableCalls() { g.callsOff = true }

func needsCallAudio(path string) bool {
	switch path {
	case "/api/calls/dial", "/api/calls/answer", "/api/calls/dtmf":
		return true
	}
	return strings.HasPrefix(path, "/api/calls/audio/")
}

// 409 and the "error" field matter: the app shows that text. After a 5xx it
// would ask for the dial's outcome instead and report the result as unknown.
func refuseCall(w http.ResponseWriter) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusConflict)
	json.NewEncoder(w).Encode(map[string]string{"error": CallsOffMessage, "code": "calls_off"})
}
