package main

import (
	"bufio"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

// The router's real mu300-at and mu300-atd on a simulated modem channel, with
// another client asking for calls all the time. run.sh starts it in OpenWrt.
func TestProtocolLongSMSThroughTheRouterATService(t *testing.T) {
	router := os.Getenv("PROTOCOL_ROUTER")
	if router == "" {
		t.Skip("needs MU300_LINUX_SRC, see run.sh")
	}
	modem, err := os.OpenFile("/dev/ptmx", os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer modem.Close()
	var number, unlocked int32
	for request, value := range map[uintptr]*int32{syscall.TIOCGPTN: &number, syscall.TIOCSPTLCK: &unlocked} {
		if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, modem.Fd(), request, uintptr(unsafe.Pointer(value))); e != 0 {
			t.Fatal(e)
		}
	}
	// OpenWrt has no stty. The real channel is no terminal: no echo, no editing.
	raw := syscall.Termios{Cflag: syscall.CS8 | syscall.CREAD | syscall.B115200}
	raw.Cc[syscall.VMIN] = 1
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, modem.Fd(), syscall.TCSETS, uintptr(unsafe.Pointer(&raw))); e != 0 {
		t.Fatal(e)
	}
	m := mu300LongSMS{root: t.TempDir(), tool: filepath.Join(router, "bin/mu300-at"), lockWait: 30 * time.Second}
	daemon := exec.Command("/bin/sh", filepath.Join(router, "bin/mu300-atd"))
	daemon.Env = append(os.Environ(), fmt.Sprintf("MU300_AT_DEV=/dev/pts/%d", number), "MU300_AT_DIR="+m.dir(), "MU300_AT_URC_CHANNELS=", "MU300_RUN_DIR_LIB="+filepath.Join(router, "lib/run-dir.sh"))
	daemon.Stderr = os.Stderr
	if err := daemon.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { daemon.Process.Kill(); daemon.Wait() }()

	var mu sync.Mutex
	var log []string
	refuse := 0 // the part to answer with an error
	go func() {
		in, sent := bufio.NewReader(modem), 0
		for {
			line, err := in.ReadString('\r')
			if err != nil {
				return
			}
			line = strings.Trim(line, "\r\n")
			answer := "OK"
			if strings.HasPrefix(line, "AT+CMGS=") {
				fmt.Fprint(modem, "\r\n> ")
				pdu, _ := in.ReadString('\x1a')
				line += "|" + strings.Trim(pdu, "\r\n\x1a")
				sent++
				mu.Lock()
				answer = fmt.Sprintf("+CMGS: %d\r\n\r\nOK", sent)
				if sent == refuse {
					answer = "+CMS ERROR: 500"
				}
				mu.Unlock()
			} else if line == "AT+CSCA?" {
				answer = `+CSCA: "2B38363133383030",145` + "\r\n\r\nOK"
			}
			if line != "" {
				mu.Lock()
				log = append(log, line)
				mu.Unlock()
				fmt.Fprintf(modem, "\r\n%s\r\n", answer)
			}
		}
	}()
	for i := 0; ; i++ {
		if _, err := os.Stat(filepath.Join(m.dir(), "cmd")); err == nil {
			break
		} else if i > 100 {
			t.Fatal("mu300-atd did not start")
		}
		time.Sleep(100 * time.Millisecond)
	}
	stop, polls := make(chan struct{}), 0
	var wg sync.WaitGroup
	wg.Add(1)
	go func() { // as the Agent's call poller
		defer wg.Done()
		for {
			select {
			case <-stop:
				return
			default:
			}
			cmd := exec.Command(m.tool, "-t", "2", "-")
			cmd.Env = append(os.Environ(), "MU300_AT_DIR="+m.dir())
			cmd.Stdin = strings.NewReader("AT+CLCC\n")
			if out, err := cmd.Output(); err == nil && strings.Contains(string(out), "OK") {
				polls++
			}
		}
	}()
	text := strings.Repeat("长短信😀", 30)
	parts, gsm := mu300SplitSMS(text)
	var requests []string
	for i, part := range parts {
		requests = append(requests, mu300SMSPartCommand("10086", gsm, part, 7, len(parts), i+1))
	}
	pause := func() { time.Sleep(mu300SMSPartPause) }
	err = m.send(requests, pause)
	mu.Lock()
	first := len(log)
	refuse = len(parts) + 2
	mu.Unlock()
	refused := m.send(requests, pause)
	close(stop)
	wg.Wait()
	if err != nil || refused != errMU300SMSUnconfirmed {
		t.Fatalf("%v, %v, modem saw %q", err, refused, log)
	}
	var want []string
	for _, request := range append(append([]string{}, requests...), requests[:2]...) {
		want = append(want, "AT+CSCA?", `AT+CSCA="2B38363133383030",145`, "AT+CMGF=0", strings.TrimSuffix(strings.Replace(request, "\r", "|", 1), "\x1a"))
	}
	var got []string
	for i, line := range log {
		if line != "AT+CLCC" {
			got = append(got, line)
		} else if len(got)%4 != 0 {
			t.Errorf("another client got in between at %d of %d", i, first)
		}
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") || polls == 0 {
		t.Errorf("%d polls answered, modem saw %q", polls, got)
	}
}
