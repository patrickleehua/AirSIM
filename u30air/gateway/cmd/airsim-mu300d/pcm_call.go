package main

import (
	"context"
	"log"
	"net"
	"time"
)

// handlePCM runs one audio session and ends it with its call. A phone that keeps
// the connection open would otherwise be heard by, and hear, the next caller.
func (d *daemon) handlePCM(parent context.Context, c net.Conn) {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	go func() {
		if d.waitPCMCallEnd(ctx, time.Second) {
			log.Print("PCM session closed: its call has ended")
			cancel()
			c.Close()
		}
	}()
	d.bridge.Handle(ctx, c)
}

// waitPCMCallEnd reports true once the call that was up when the session started
// is over, and false when the session ended first. It only reads the Agent's
// cached call list, no AT command is sent.
func (d *daemon) waitPCMCallEnd(ctx context.Context, interval time.Duration) bool {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	var ours map[string]bool // nil until the first call is seen
	empty := 0
	for first := true; ; first = false {
		if !first { // Read at once: the call may end within the first second.
			select {
			case <-ctx.Done():
				return false
			case <-ticker.C:
			}
		}
		now := d.callsSnapshot(ctx)
		if !now.Available {
			// Never cut a live call because its state cannot be read.
			ours, empty = nil, 0
			continue
		}
		if len(now.Calls) == 0 {
			// The bridge saw a call before it started, so the list catches up within
			// seconds of dialling. After that, two empty reads mean it is over.
			if empty++; empty >= 10 || ours != nil && empty >= 2 {
				return true
			}
			continue
		}
		empty = 0
		ids, same := make(map[string]bool, len(now.Calls)), ours == nil
		// A restarted Agent gives the same call another ID, but that call is
		// already connected. A new call is first seen ringing or dialling.
		for _, call := range now.Calls {
			ids[call.ID] = true
			same = same || ours[call.ID] || call.State == "active" || call.State == "held"
		}
		if !same {
			return true
		}
		ours = ids // a waiting call that overlaps with ours may take over
	}
}
