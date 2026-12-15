// Copyright (c) MeowDisplay. Lab-only addition to tailscale.com/wgengine/magicsock (v1.106.3) for
// tools/net-lab: never part of a release build. build-lab-framework.sh copies the pinned module,
// adds this file and three one-line hooks (lab-hooks.patch), and points the lab framework's build at
// the copy with a `replace`.

package magicsock

// A shaped egress link for this Conn's direct UDP (WireGuard and disco), so net-lab can measure the
// direct tailnet path under loss, delay, jitter and rate limits, with real gVisor TCP on top. Off
// unless MEOW_LAB_UDP_<n> is set for the n-th Conn created in this process (net-lab's probe starts
// the Mac's node first: 0 is the Mac's egress, 1 the receiver's):
//
//	MEOW_LAB_UDP_0="kbps:delayMs:jitterMs:lossPct:burstLen:queueKB"
//
// kbps 0 = no rate limit; jitter adds uniform 0..jitterMs but never reorders (FIFO, as on one
// path); lossPct is the long-run loss; burstLen > 1 makes losses come in bursts of that mean length
// (Gilbert-Elliott: bad state drops everything); queueKB bounds the bottleneck buffer (tail drop).
// DERP traffic is not touched: the relay is shaped by the control server's TCP shaper.
//
// MEOW_LAB_UDP_CTL names a file the control server rewrites for MEOW_STEPS ("rate KBPS",
// "delay MS", "pause UNIX_NS"); every link polls it, so rate steps and outages reach the direct path.

import (
	"bufio"
	"fmt"
	"math/rand"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

var (
	meowLabLinks sync.Map // *Conn -> *meowLabLink
	meowLabCount atomic.Int32
)

type meowLabPacket struct {
	b   []byte
	to  netip.AddrPort
	due time.Time
}

type meowLabLink struct {
	c *Conn
	n int32

	mu         sync.Mutex
	rateBps    float64
	delay      time.Duration
	jitter     time.Duration
	loss       float64
	burst      float64
	queueBytes float64
	free       time.Time // when the bottleneck finishes what it already holds
	lastDue    time.Time
	bad        bool
	pauseUntil time.Time
	rng        *rand.Rand

	q                      chan meowLabPacket
	sent, lost, overflowed atomic.Int64
}

// meowLabAttach runs once per NewConn.
func meowLabAttach(c *Conn) {
	n := meowLabCount.Add(1) - 1
	spec := os.Getenv(fmt.Sprintf("MEOW_LAB_UDP_%d", n))
	if spec == "" {
		return
	}
	p := strings.Split(spec, ":")
	f := func(i int) float64 {
		if i >= len(p) {
			return 0
		}
		v, _ := strconv.ParseFloat(p[i], 64)
		return v
	}
	seed, _ := strconv.ParseInt(os.Getenv("MEOW_LAB_SEED"), 10, 64)
	l := &meowLabLink{
		c: c, n: n,
		rateBps: f(0) * 1000, delay: time.Duration(f(1) * float64(time.Millisecond)),
		jitter: time.Duration(f(2) * float64(time.Millisecond)), loss: f(3) / 100, burst: f(4),
		queueBytes: f(5) * 1024, rng: rand.New(rand.NewSource(seed + int64(n))),
		q: make(chan meowLabPacket, 1<<16),
	}
	meowLabLinks.Store(c, l)
	go l.deliver()
	go l.poll(os.Getenv("MEOW_LAB_UDP_CTL"))
	go func() {
		for range time.Tick(5 * time.Second) {
			fmt.Fprintf(os.Stderr, "meowlab link %d: sent %d, lost %d, overflowed %d\n", n, l.sent.Load(), l.lost.Load(), l.overflowed.Load())
		}
	}()
	fmt.Fprintf(os.Stderr, "meowlab link %d: %s\n", n, spec)
}

func meowLabFor(c *Conn) *meowLabLink {
	v, ok := meowLabLinks.Load(c)
	if !ok {
		return nil
	}
	return v.(*meowLabLink)
}

// send takes a copy of b: the caller reuses its buffers.
func (l *meowLabLink) send(b []byte, to netip.AddrPort) {
	l.mu.Lock()
	drop := false
	if l.loss > 0 {
		if l.burst <= 1 {
			drop = l.rng.Float64() < l.loss
		} else {
			leave := 1 / l.burst
			enter := l.loss * leave / (1 - l.loss)
			if l.bad {
				l.bad = l.rng.Float64() >= leave
			} else {
				l.bad = l.rng.Float64() < enter
			}
			drop = l.bad
		}
	}
	if drop {
		l.mu.Unlock()
		l.lost.Add(1)
		return
	}
	now := time.Now()
	start := now
	if l.free.After(start) {
		start = l.free
	}
	if l.rateBps > 0 {
		backlog := l.free.Sub(now).Seconds() * l.rateBps / 8
		if l.queueBytes > 0 && backlog > 0 && backlog+float64(len(b)) > l.queueBytes {
			l.mu.Unlock()
			l.overflowed.Add(1)
			return
		}
		l.free = start.Add(time.Duration(float64(len(b)) * 8 / l.rateBps * float64(time.Second)))
	} else {
		l.free = start
	}
	due := l.free.Add(l.delay)
	if l.jitter > 0 {
		due = due.Add(time.Duration(l.rng.Float64() * float64(l.jitter)))
	}
	if due.Before(l.lastDue) {
		due = l.lastDue
	}
	l.lastDue = due
	l.mu.Unlock()
	l.q <- meowLabPacket{append([]byte(nil), b...), to, due}
}

func (l *meowLabLink) deliver() {
	for p := range l.q {
		if d := time.Until(p.due); d > 0 {
			time.Sleep(d)
		}
		for {
			l.mu.Lock()
			wait := time.Until(l.pauseUntil)
			l.mu.Unlock()
			if wait <= 0 {
				break
			}
			time.Sleep(wait)
		}
		if p.to.Addr().Is4() {
			l.c.pconn4.WriteToUDPAddrPort(p.b, p.to)
		} else {
			l.c.pconn6.WriteToUDPAddrPort(p.b, p.to)
		}
		l.sent.Add(1)
	}
}

// poll applies the control server's steps: "rate KBPS", "delay MS", "pause UNIX_NS".
func (l *meowLabLink) poll(path string) {
	if path == "" {
		return
	}
	var seen string
	for range time.Tick(20 * time.Millisecond) {
		b, err := os.ReadFile(path)
		if err != nil || string(b) == seen {
			continue
		}
		seen = string(b)
		sc := bufio.NewScanner(strings.NewReader(seen))
		for sc.Scan() {
			f := strings.Fields(sc.Text())
			if len(f) != 2 {
				continue
			}
			v, _ := strconv.ParseInt(f[1], 10, 64)
			l.mu.Lock()
			switch f[0] {
			case "rate":
				l.rateBps = float64(v) * 1000
			case "delay":
				l.delay = time.Duration(v) * time.Millisecond
			case "pause":
				l.pauseUntil = time.Unix(0, v)
			}
			l.mu.Unlock()
		}
	}
}
