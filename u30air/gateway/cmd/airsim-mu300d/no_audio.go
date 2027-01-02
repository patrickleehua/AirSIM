package main

import (
	"errors"
	"os"
	"path/filepath"
)

// The no-audio mode is one file, written by `activate --without-audio` and removed
// by audio-setup once call audio is in place, or by uninstalling. Shell scripts,
// this program and the doctor all read the same file.
const noAudioFile = "no-audio"

// Read by the Agent: cloud commands reach it without passing through this process.
const noAudioAgentEnv = "AIRSIM_MU300_CALL_AUDIO=off"

const noAudioDetail = "无声音模式已开启：拨打和接听已关闭，配对、状态和短信可用。设备支持通话声音后，由 root 运行 /usr/lib/airsim/activate 退出"

// An unreadable marker counts as present: calls stay off rather than open the DSP.
func noAudioMode(data string) bool {
	_, err := os.Lstat(filepath.Join(data, noAudioFile))
	return !errors.Is(err, os.ErrNotExist)
}
