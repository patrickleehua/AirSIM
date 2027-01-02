package main

import (
	"context"
	"errors"
	"net/http"
	"testing"
	"time"
)

// Each step is one answer of the Agent: a list of call IDs, or "down".
func TestPCMSessionEndsWithItsCall(t *testing.T) {
	state := "active"
	list := func(ids ...string) string {
		body := `{"active":null,"calls":[`
		for i, id := range ids {
			if i > 0 {
				body += ","
			}
			body += `{"id":"mu300-` + id + `","state":"` + state + `"}`
		}
		return body + `]}`
	}
	none, a, b, both := list(), list("a"), list("b"), list("a", "b")
	state = "incoming"
	ringing := list("c")
	for name, tc := range map[string]struct {
		steps []string // the last one repeats
		ends  int      // at this read; 0 means it must stay open
	}{
		"call goes on":                    {[]string{a}, 0},
		"call over":                       {[]string{a, a, none}, 4},
		"one empty read is not the end":   {[]string{a, none, a}, 0},
		"next call at once":               {[]string{a, ringing}, 2},
		"Agent restarted unnoticed":       {[]string{a, b}, 0},
		"waiting call taken over":         {[]string{a, both, b}, 0},
		"Agent down":                      {[]string{a, "down"}, 0},
		"Agent restarted, new ID":         {[]string{a, "down", b}, 0},
		"list still empty after the dial": {[]string{none, none, none, a}, 0},
		"no call ever listed":             {[]string{none}, 10},
	} {
		t.Run(name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			reads := 0
			d := &daemon{client: &http.Client{Transport: callTransport(func(*http.Request) (*http.Response, error) {
				reads++
				if reads == 30 {
					cancel()
				}
				step := tc.steps[min(reads, len(tc.steps))-1]
				if step == "down" {
					return nil, errors.New("down")
				}
				return callResponse(200, step), nil
			})}}
			ended := d.waitPCMCallEnd(ctx, time.Millisecond)
			if ended != (tc.ends != 0) || ended && reads != tc.ends {
				t.Fatalf("ended %v after %d reads, want %d", ended, reads, tc.ends)
			}
		})
	}
}
