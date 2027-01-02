// Stand-in for the router's command line tools. The gateway's real audio code
// starts these by name; each one only talks to the bench over a Unix socket.
// There is no sound card, modem or recording here.
package main

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func main() {
	root := os.Getenv("BENCH_ROOT")
	dsp := func(request string) net.Conn {
		c, err := net.DialTimeout("unix", filepath.Join(root, "dsp.sock"), 3*time.Second)
		if err != nil {
			os.Exit(1)
		}
		fmt.Fprintln(c, request)
		return c
	}
	// Anything but a clean "OK" line is a failed tool, as on the router.
	ok := func(c net.Conn) {
		if line, _ := io.ReadAll(c); string(line) != "OK\n" {
			os.Exit(1)
		}
	}
	switch name := filepath.Base(os.Args[0]); name {
	case "mu300-at":
		client := http.Client{Timeout: 4 * time.Second, Transport: &http.Transport{
			Dial: func(string, string) (net.Conn, error) { return net.Dial("unix", filepath.Join(root, "modem.sock")) }}}
		resp, err := client.Post("http://modem/at", "text/plain", strings.NewReader(os.Args[len(os.Args)-1]))
		if err != nil || resp.StatusCode != http.StatusOK {
			os.Exit(1)
		}
		io.Copy(os.Stdout, resp.Body)
		fmt.Println()
	case "mu300-voice": // audio start dsp | audio stop
		ok(dsp("SCENE " + os.Args[2]))
	case "amixer":
		ok(dsp("MIXER"))
	case "arecord":
		c := dsp("CAPTURE")
		io.Copy(os.Stdout, c)
		os.Exit(1) // a capture stream never ends by itself
	case "aplay":
		c := dsp("PLAYBACK")
		go func() { io.Copy(io.Discard, c); os.Exit(1) }() // the DSP went away
		io.Copy(c, os.Stdin)
	default: // mu300-audio-dsp, pcmhost and ctlset only have to exist
		os.Exit(1)
	}
}
