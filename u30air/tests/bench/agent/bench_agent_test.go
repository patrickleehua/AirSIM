package main

// Overlaid onto the patched Agent by ../run.sh, next to the protocol tests whose
// simulated modem it reuses. The modem is a separate process, as on the router,
// so a call can outlive an Agent restart.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

// Reserved for fiction. These stay in the iPhone's history, where a redial through
// a real router later must not reach anybody.
const benchCaller, benchOwn = "+12025550123", "+12025550199"

type benchModem struct {
	protocolModem
	root string

	manual bool           // the remote party answers only when told to (guarded by mu)
	counts map[string]int // (guarded by mu)

	fault     sync.Mutex
	failVerb  string // the next failCount such commands return ERROR
	failCount int
	lateVerb  string // the next such command is carried out, but answered late
	late      time.Duration
	smsFail   bool
	smsFiles  int
}

func (m *benchModem) at(command string) (string, error) {
	m.fault.Lock()
	fail := m.failCount > 0 && strings.HasPrefix(command, m.failVerb)
	if fail {
		m.failCount--
	}
	var late time.Duration
	if m.late > 0 && strings.HasPrefix(command, m.lateVerb) {
		late, m.late = m.late, 0
	}
	m.fault.Unlock()
	if fail {
		return "", errors.New("simulated AT ERROR")
	}
	m.mu.Lock()
	if m.manual && (m.state == 2 || m.state == 3) && m.polls > 3 {
		m.polls = 3 // keep alerting
	}
	m.mu.Unlock()
	text, err := m.protocolModem.at(command, 0)
	m.mu.Lock()
	for _, entry := range m.log { // keep counts, not an endless log
		m.counts[strings.SplitN(entry, "=", 2)[0]]++
	}
	m.log = nil
	m.mu.Unlock()
	time.Sleep(late)
	if command == "AT+CNUM" {
		text = `+CNUM: "","` + benchOwn + `",145` + "\nOK"
	}
	return text, err
}

// The native AT daemon logs call ends; the Agent reads that log.
func (m *benchModem) drop() {
	m.mu.Lock()
	direction := 0
	if strings.HasPrefix(m.line, "+CLCC: 1,1") {
		direction = 1
	}
	had := m.line != ""
	m.line = ""
	m.mu.Unlock()
	if !had {
		return
	}
	if f, err := os.OpenFile(filepath.Join(m.root, "urc.log"), os.O_APPEND|os.O_WRONLY, 0600); err == nil {
		fmt.Fprintf(f, "^DSCI: 1,%d,6,1\n", direction)
		f.Close()
	}
}

func (m *benchModem) receive(text string) error {
	m.fault.Lock()
	m.smsFiles++
	id := fmt.Sprintf("%06d", m.smsFiles)
	m.fault.Unlock()
	now := time.Now()
	body := fmt.Sprintf("id: %s\ndir: mt\nstatus: unread\nfrom: %s\nscts: %s\nreceived: %d\nlength: %d\n\n%s\n",
		id, benchCaller, now.Format("2006-01-02 15:04:05"), now.Unix(), len(text), text)
	tmp := filepath.Join(m.root, "sms.tmp")
	if err := os.WriteFile(tmp, []byte(body), 0600); err != nil {
		return err
	}
	return os.Rename(tmp, filepath.Join(m.root, "sms", id))
}

func TestBenchModem(t *testing.T) {
	root := os.Getenv("BENCH_ROOT")
	if root == "" {
		t.Skip("helper process for the bench")
	}
	m := &benchModem{root: root, counts: map[string]int{}}
	if err := errors.Join(os.Mkdir(filepath.Join(root, "sms"), 0700), os.WriteFile(filepath.Join(root, "urc.log"), nil, 0600)); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/at", func(w http.ResponseWriter, r *http.Request) {
		command, _ := io.ReadAll(io.LimitReader(r.Body, 256))
		text, err := m.at(string(command))
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		io.WriteString(w, text)
	})
	mux.HandleFunc("/sms-submit", func(w http.ResponseWriter, r *http.Request) {
		m.fault.Lock()
		failed := m.smsFail
		m.fault.Unlock()
		m.mu.Lock()
		m.sms++
		m.mu.Unlock()
		if failed {
			http.Error(w, "simulated submission failure", http.StatusBadGateway)
			return
		}
		io.WriteString(w, "sent (1)")
	})
	mux.HandleFunc("/sim", func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		value := q.Get("value")
		switch q.Get("do") {
		case "ring":
			m.ring(benchCaller)
		case "answer":
			m.mu.Lock()
			if m.state == 2 || m.state == 3 {
				m.state = 0
			}
			m.mu.Unlock()
		case "drop":
			m.drop()
		case "sms":
			if err := m.receive(value); err != nil {
				http.Error(w, err.Error(), 500)
				return
			}
		case "manual":
			m.mu.Lock()
			m.manual = value == "on"
			m.mu.Unlock()
		case "ghost":
			m.mu.Lock()
			m.ghost = value == "on"
			m.mu.Unlock()
		case "sms-fail":
			m.fault.Lock()
			m.smsFail = value == "on"
			m.fault.Unlock()
		case "fail": // "AT+CLCC 4"
			m.fault.Lock()
			fmt.Sscan(value, &m.failVerb, &m.failCount)
			m.fault.Unlock()
		case "late": // "ATD 7s"
			verb, text, _ := strings.Cut(value, " ")
			m.fault.Lock()
			m.lateVerb = verb
			m.late, _ = time.ParseDuration(text)
			m.fault.Unlock()
		}
		m.mu.Lock()
		defer m.mu.Unlock()
		state := "idle"
		if m.line != "" {
			state = []string{"active", "held", "dialing", "alerting", "incoming"}[m.state]
		}
		json.NewEncoder(w).Encode(map[string]any{"state": state, "counts": m.counts, "sms": m.sms})
	})
	l, err := net.Listen("unix", filepath.Join(root, "modem.sock"))
	if err != nil {
		t.Fatal(err)
	}
	go http.Serve(l, mux)
	_, _ = os.Stdin.Read(make([]byte, 1)) // the bench closes stdin, or dies
}

// The same Agent the protocol tests assemble, with its state kept in the bench
// directory and the production timings restored.
func TestBenchAgent(t *testing.T) {
	root, address := os.Getenv("BENCH_ROOT"), os.Getenv("BENCH_AGENT")
	if address == "" {
		t.Skip("helper process for the bench")
	}
	configureRuntimeStability()
	a, _ := protocolAgent(t)
	post := func(path, body string, timeout time.Duration) (string, error) {
		client := http.Client{Timeout: timeout, Transport: &http.Transport{DisableKeepAlives: true,
			Dial: func(string, string) (net.Conn, error) { return net.Dial("unix", filepath.Join(root, "modem.sock")) }}}
		resp, err := client.Post("http://modem"+path, "text/plain", strings.NewReader(body))
		if err != nil {
			return "", errors.New("AT request timed out")
		}
		defer resp.Body.Close()
		out, err := io.ReadAll(resp.Body)
		if err == nil && resp.StatusCode != 200 {
			err = errors.New("AT request failed")
		}
		return string(out), err
	}
	a.callControlCommand = func(command string, timeout time.Duration) (string, error) { return post("/at", command, timeout) }
	a.mu300DialWindow = 0
	a.mu300URC = &mu300URCTail{path: filepath.Join(root, "urc.log")}
	a.push = newPushManager(filepath.Join(root, "agent", "push.json"))
	a.mu300Operations = &mu300OperationStore{directory: filepath.Join(root, "agent", "calls")}
	b := newMU300SMSBackend(filepath.Join(root, "agent"))
	b.poolRoot, b.pool = "", filepath.Join(root, "sms")
	b.runSend = func(context.Context, string) (string, error) { return post("/sms-submit", "", 10*time.Second) }
	a.mu300SMS = b
	go a.mu300PollLoop()
	go a.mu300SMSPollLoop()
	mux := http.NewServeMux()
	mux.Handle("/", a.routes(testLogger()))
	mux.HandleFunc("/bench/runtime", func(w http.ResponseWriter, _ *http.Request) {
		runtime.GC()
		var mem runtime.MemStats
		runtime.ReadMemStats(&mem)
		fds, _ := os.ReadDir("/dev/fd")
		json.NewEncoder(w).Encode(map[string]int{"goroutines": runtime.NumGoroutine(), "heap_kib": int(mem.HeapAlloc >> 10), "fds": len(fds)})
	})
	// Same limits as main().
	server := &http.Server{Addr: address, Handler: mux, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 15 * time.Second,
		WriteTimeout: 190 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10}
	go func() {
		if err := server.ListenAndServe(); err != nil {
			fmt.Fprintln(os.Stderr, "bench agent:", err)
			os.Exit(1)
		}
	}()
	_, _ = os.Stdin.Read(make([]byte, 1))
}
