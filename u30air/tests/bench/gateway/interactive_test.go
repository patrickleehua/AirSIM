package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

const benchHelp = `命令：
  p  新配对码（两分钟内有效，只能用一次）
  c  模拟来电（虚构号码 +1 202 555 0123）
  a  对方接听（手机拨出后使用）      auto on|off  对方自动接听
  h  对方挂断
  s [文字]  收到一条测试短信
  r  重启 Agent（通话保持）
  i  状态    ?  帮助    q  退出`

// TestBench is the interactive bench. Messages and numbers from the phone are
// counted, never printed.
func TestBench(t *testing.T) {
	if os.Getenv("BENCH_MODE") != "interactive" {
		t.Skip("started by run.sh")
	}
	host, ifname := "127.0.0.1", ""
	if want := os.Getenv("BENCH_LAN"); want != "" {
		var err error
		if host, ifname, err = benchLAN(want); err != nil {
			t.Fatal(err)
		}
	}
	b, err := startBench(os.Getenv("BENCH_ROOT"), host, ifname, true)
	if err != nil {
		t.Fatal(err)
	}
	defer b.close()
	_, _ = b.sim("manual", "on")
	s := b.d.settings
	fmt.Printf(`
==== 模拟网关：不会拨出真实电话，也不会发送真实短信 ====
基带和声音都是模拟的；网关和 Agent 是真实程序。请勿用于紧急呼叫。
地址 %s   配对端口 %d   控制 %d   音频 %d
`, host, s.PairPort, s.ControlPort, s.PCMPort)
	if host == "127.0.0.1" {
		fmt.Println("只在本机可用。iPhone 和模拟器里的 App 都不接受 127.0.0.1，测试 App 请用 --lan。")
	} else {
		fmt.Println("同一局域网的设备可以连接，但必须先用配对码配对。")
	}
	fmt.Println(benchHelp)
	fmt.Println("配对码", b.pairingCode())

	var mu sync.Mutex // one command at a time, from the keyboard or --control
	run := func(line string) string {
		mu.Lock()
		defer mu.Unlock()
		return b.command(line)
	}
	done := make(chan os.Signal, 1)
	signal.Notify(done, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	if address := os.Getenv("BENCH_CONTROL"); address != "" {
		l, err := net.Listen("tcp4", "127.0.0.1:"+address)
		if err != nil {
			t.Fatal(err)
		}
		defer l.Close()
		// The header keeps web pages in a browser on this computer out.
		go http.Serve(l, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != "POST" || r.Header.Get("X-Bench") != "1" {
				http.Error(w, "forbidden", http.StatusForbidden)
				return
			}
			fmt.Fprint(w, run(r.URL.Query().Get("do")))
		}))
	}
	go b.watch()
	go func() {
		in := bufio.NewScanner(os.Stdin)
		for in.Scan() {
			line := strings.TrimSpace(in.Text())
			if line == "q" || line == "quit" {
				done <- os.Interrupt
				return
			}
			if line != "" {
				fmt.Println(run(line))
			}
		}
		if os.Getenv("BENCH_CONTROL") == "" {
			done <- os.Interrupt // standard input closed
		}
	}()
	<-done
	fmt.Println("正在退出并删除临时数据")
}

func benchLAN(want string) (host, ifname string, err error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return "", "", err
	}
	for _, i := range interfaces {
		// Without a name, take the first real adapter: VPNs are not "en" or "eth".
		if i.Flags&net.FlagUp == 0 || (want != "auto" && i.Name != want) || (want == "auto" && !strings.HasPrefix(i.Name, "e")) {
			continue
		}
		if host, err := lanAddress(i.Name); err == nil {
			return host, i.Name, nil
		}
	}
	return "", "", fmt.Errorf("没有找到带私网 IPv4 地址的网卡（%s）", want)
}

func (b *bench) command(line string) string {
	verb, rest, _ := strings.Cut(line, " ")
	sim := func(do, value, text string) string {
		if _, err := b.sim(do, value); err != nil {
			return "失败：" + err.Error()
		}
		return text
	}
	state, _ := b.sim("", "")
	switch verb {
	case "p", "pair":
		return "配对码 " + b.pairingCode()
	case "c", "call":
		if state.State != "idle" {
			return "已有通话，请先用 h 结束"
		}
		return sim("ring", "", "模拟来电中")
	case "a", "answer":
		if state.State != "dialing" && state.State != "alerting" {
			return "没有等待对方接听的拨出电话；来电请在 iPhone 上接听"
		}
		return sim("answer", "", "对方已接听")
	case "h", "hangup":
		if state.State == "idle" {
			return "当前没有通话"
		}
		return sim("drop", "", "对方已挂断")
	case "auto":
		if rest == "on" {
			return sim("manual", "off", "对方会在几秒后自动接听")
		}
		return sim("manual", "on", "对方不再自动接听")
	case "s", "sms":
		if rest == "" {
			rest = "AirSIM 模拟短信 " + time.Now().Format("15:04:05")
		}
		return sim("sms", rest, "测试短信已放入模拟收件箱，约 3 秒后手机可见")
	case "r", "restart":
		if err := b.restartAgent(); err != nil {
			return "失败：" + err.Error()
		}
		return "Agent 已重启"
	case "i", "state":
		return b.summary()
	}
	return benchHelp
}

var simStateText = map[string]string{"idle": "空闲", "dialing": "正在拨出", "alerting": "对方响铃", "active": "通话中", "incoming": "来电响铃", "held": "保持"}

func (b *bench) summary() string {
	modem, _ := b.sim("", "")
	audio, gateway, dsp := b.d.bridge.Status(), b.d.gateway.Diagnostics(), b.dsp.state()
	events, _ := json.Marshal(gateway["events"])
	yes := map[bool]string{true: "是", false: "否"}
	return fmt.Sprintf("通话：%s   已配对设备：%v   音频会话：%s\n"+
		"音频帧（每帧 20 ms）：发往手机 %v，来自手机 %v，补静音 %v，丢弃 %v\n"+
		"模拟 DSP：已打开 %s，采集 %d，播放 %d，话筒断流 %d 次   最近音频错误：%v\n"+
		"手机请求：拨号 %d，接听 %d，挂断 %d，发短信 %d\n网关事件：%s",
		simStateText[modem.State], gateway["paired_clients"], yes[audio["active"] == true],
		audio["downlink_frames"], audio["received_uplink_frames"], audio["silence_frames"], audio["dropped_uplink_frames"],
		yes[dsp.Scene], dsp.Captures, dsp.Plays, dsp.Late, audio["last_error"],
		modem.Counts["ATD"], modem.Counts["ATA"], modem.Counts["CHUP"], modem.SMS, events)
}

// watch tells the person at the keyboard what the phone just did.
func (b *bench) watch() {
	last, _ := b.sim("", "")
	paired, audio := b.d.gateway.Diagnostics()["paired_clients"], false
	for range time.Tick(300 * time.Millisecond) {
		now, err := b.sim("", "")
		if err != nil {
			return
		}
		if now.State != last.State {
			text := "· 通话：" + simStateText[now.State]
			if now.State == "dialing" {
				text += "（手机拨出，输入 a 让对方接听）"
			}
			fmt.Println(text)
		}
		if now.SMS != last.SMS {
			fmt.Println("· 手机提交了一条短信，模拟基带已接收，没有发出")
		}
		if p := b.d.gateway.Diagnostics()["paired_clients"]; p != paired {
			fmt.Println("· 已配对设备：", p)
			paired = p
		}
		if on := b.d.bridge.Status()["active"] == true; on != audio {
			fmt.Println("· 音频会话：", map[bool]string{true: "开始", false: "结束"}[on])
			audio = on
		}
		last = now
	}
}
