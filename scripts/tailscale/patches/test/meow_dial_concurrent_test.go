// Concurrent bounded dials (0005): each ends at the bound, none waits behind another, and they
// leave no sockets or goroutines behind.

//go:build meow_fdtest

package main

import (
	"runtime"
	"sync"
	"syscall"
	"testing"
	"time"
)

func TestConcurrentDialsToAGonePeerEachEndAtTheBoundAndReleaseEverything(t *testing.T) {
	const bound, n = 3 * time.Second, 8 // the apps allow 8 pending dials
	defer meowTestSetDialTimeout(bound)()
	url := meowDialEnv(t)
	sd := meowUpDialer(t, url)
	defer meowTestClose(sd)
	gone, goneTarget := meowEchoPeer(t, url, t.TempDir(), "gone", true)
	live, liveTarget := meowEchoPeer(t, url, t.TempDir(), "live", true)
	defer live.Close()
	for _, target := range []string{goneTarget, liveTarget} {
		if rc, fd := meowTestDial(sd, "tcp", target); rc != 0 {
			t.Fatalf("warm-up dial to %s: %d %s", target, rc, meowTestErr(sd))
		} else {
			syscall.Close(fd)
		}
	}
	gone.Close()
	time.Sleep(2 * time.Second)
	// Three bursts of n dials. The first may open connections the node keeps (DERP, the netmap
	// poll); after it, sockets and goroutines must not grow from burst to burst.
	var fds, goroutines int
	for burst := 1; burst <= 3; burst++ {
		start := time.Now()
		var wg sync.WaitGroup
		ends, rcs := make([]time.Duration, n), make([]int, n)
		for i := range n {
			wg.Add(1)
			go func() {
				defer wg.Done()
				rcs[i], _ = meowTestDial(sd, "tcp", goneTarget)
				ends[i] = time.Since(start)
			}()
		}
		wg.Wait()
		all := time.Since(start)
		for i := range n {
			if rcs[i] == 0 {
				t.Errorf("burst %d: dial %d to the gone peer succeeded", burst, i)
			}
			if ends[i] < bound-500*time.Millisecond || ends[i] > bound+3*time.Second {
				t.Errorf("burst %d: dial %d ended after %v; its bound is %v", burst, i, ends[i].Round(time.Millisecond), bound)
			}
		}
		if all > bound+3*time.Second {
			t.Errorf("burst %d: %d dials took %v together: they waited behind each other", burst, n, all.Round(time.Millisecond))
		}
		// Nothing is left holding a slot: the live peer answers at once.
		t0 := time.Now()
		rc, fd := meowTestDial(sd, "tcp", liveTarget)
		if rc != 0 {
			t.Fatalf("burst %d: dial to the live peer after the bounded dials: %d %s", burst, rc, meowTestErr(sd))
		}
		liveDial := time.Since(t0)
		meowEcho(t, fd)
		time.Sleep(time.Second)
		nowFDs, nowG := meowOpenSockets(), runtime.NumGoroutine()
		t.Logf("burst %d: %d dials ended after %v to %v (bound %v); a live dial then took %v; %d sockets, %d goroutines",
			burst, n, minDur(ends).Round(time.Millisecond), all.Round(time.Millisecond), bound, liveDial.Round(time.Microsecond), nowFDs, nowG)
		if burst == 1 {
			fds, goroutines = nowFDs, nowG
			continue
		}
		if nowFDs > fds {
			t.Errorf("burst %d: %d sockets open, %d after burst 1", burst, nowFDs, fds)
		}
		if nowG > goroutines+5 {
			t.Errorf("burst %d: %d goroutines, %d after burst 1", burst, nowG, goroutines)
		}
	}
}

func minDur(ds []time.Duration) time.Duration {
	m := ds[0]
	for _, d := range ds {
		m = min(m, d)
	}
	return m
}
