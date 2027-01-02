package main

// The simulated DSP. The gateway's real audio.Bridge runs the stand-in arecord
// and aplay, which end up here. Audio lives in one short ring and is never
// written anywhere.

import (
	"bufio"
	"encoding/binary"
	"io"
	"math"
	"net"
	"strings"
	"sync"
	"time"
)

const (
	dspRate   = 16000
	beepHertz = 600
	echoDelay = dspRate // one second
)

type benchDSP struct {
	l     net.Listener
	start time.Time

	mu              sync.Mutex
	ring            [4 * dspRate]int16 // microphone audio by time, until echoed
	next            int                // where the next microphone sample goes
	scene           bool
	scenes          int
	captures, plays int
	streams         map[net.Conn]bool
	late            int // microphone audio arrived later than the DSP buffer lasts
	startDelay      time.Duration
}

type dspState struct {
	Scene                 bool
	Captures, Plays, Late int
	Scenes                int
}

func newBenchDSP(path string) (*benchDSP, error) {
	l, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	d := &benchDSP{l: l, start: time.Now(), streams: map[net.Conn]bool{}}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go d.serve(c)
		}
	}()
	return d, nil
}

func (d *benchDSP) state() dspState {
	d.mu.Lock()
	defer d.mu.Unlock()
	return dspState{d.scene, d.captures, d.plays, d.late, d.scenes}
}

// fault breaks the running streams, like an ALSA overrun.
func (d *benchDSP) fault() {
	d.mu.Lock()
	defer d.mu.Unlock()
	for c := range d.streams {
		c.Close()
	}
}

func (d *benchDSP) now() int { return int(time.Since(d.start) * dspRate / time.Second) }

func (d *benchDSP) serve(c net.Conn) {
	defer c.Close()
	r := bufio.NewReader(c)
	line, err := r.ReadString('\n')
	if err != nil {
		return
	}
	stream := func(count *int, run func()) {
		d.mu.Lock()
		*count++
		d.streams[c] = true
		d.mu.Unlock()
		run()
		d.mu.Lock()
		*count--
		delete(d.streams, c)
		d.mu.Unlock()
	}
	switch strings.TrimSpace(line) {
	case "SCENE start":
		d.mu.Lock()
		delay := d.startDelay
		d.mu.Unlock()
		time.Sleep(delay)
		d.mu.Lock()
		d.scene = true
		d.scenes++
		d.mu.Unlock()
		io.WriteString(c, "OK\n")
	case "SCENE stop":
		d.mu.Lock()
		d.scene = false
		clear(d.ring[:])
		d.mu.Unlock()
		io.WriteString(c, "OK\n")
	case "MIXER":
		io.WriteString(c, "OK\n")
	case "CAPTURE":
		stream(&d.captures, func() { d.capture(c) })
	case "PLAYBACK":
		stream(&d.plays, func() { d.playback(r) })
	}
}

// One beep, then two, then three: lost or repeated audio is easy to hear.
func beep(n int) float64 {
	const cycle, slot = 3 * dspRate, 2 * dspRate / 5
	beeps, at := n/cycle%3+1, n%cycle
	if at/slot >= beeps || at%slot >= slot/2 {
		return 0
	}
	return 6000 * math.Sin(2*math.Pi*beepHertz*float64(n)/dspRate)
}

// 48 kHz stereo in real time: beeps plus the microphone one second ago.
func (d *benchDSP) capture(c net.Conn) {
	const samples = dspRate / 50
	begin := d.now()
	frame := make([]byte, samples*3*4)
	for n := 0; ; n += samples {
		time.Sleep(time.Until(d.start.Add(time.Duration(begin+n) * time.Second / dspRate)))
		d.mu.Lock()
		for i := range samples {
			at := begin + n + i - echoDelay
			value := beep(n + i)
			if at >= 0 {
				slot := &d.ring[at%len(d.ring)]
				value += 0.8 * float64(*slot)
				*slot = 0
			}
			v := uint16(int16(max(-32768, min(32767, value))))
			for channel := range 6 {
				binary.LittleEndian.PutUint16(frame[i*12+channel*2:], v)
			}
		}
		d.mu.Unlock()
		if _, err := c.Write(frame); err != nil {
			return
		}
	}
}

func (d *benchDSP) playback(r io.Reader) {
	frame := make([]byte, dspRate/50*2)
	const buffered = 120 * dspRate / 1000 // aplay --buffer-size
	for first := true; ; first = false {
		if _, err := io.ReadFull(r, frame); err != nil {
			return
		}
		d.mu.Lock()
		if now := d.now(); first || now-d.next > buffered || d.next-now > dspRate/2 {
			if !first {
				d.late++
			}
			d.next = now
		}
		for i := range len(frame) / 2 {
			d.ring[d.next%len(d.ring)] = int16(binary.LittleEndian.Uint16(frame[i*2:]))
			d.next++
		}
		d.mu.Unlock()
	}
}
