package control

// A byte-transparent TCP proxy that models a constrained link for tools/net-lab: each direction
// drains at rateBps with a one-way delay and holds at most queueBytes before it stops reading (so
// the sender's own buffers fill, as behind a real bottleneck). Optional: outages (/meow/pause) and
// Wi-Fi-style radio sleeps (MEOW_SHAPE_JITTER="every:min:max" ms: after an exponentially
// distributed gap with mean `every`, the link delivers nothing for a uniform min..max ms; bytes
// stay in order, as they do on TCP over a sleeping radio).

import (
	"fmt"
	"io"
	"math/rand"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// liveKbps, when set (>0), overrides rateBps: /meow/rate changes it mid-run.
var liveKbps atomic.Int64

// liveDelayMs, when set (>0), overrides each link's one-way delay: /meow/delay changes it mid-run
// (a route change). Bytes already queued keep their delivery time.
var liveDelayMs atomic.Int64

// pauseUntil (Unix ns): no shaped link delivers anything before it.
var pauseUntil atomic.Int64

var pipeSeed atomic.Int64

type shaper struct {
	rateBps    float64
	delay      time.Duration
	queueBytes int
}

type chunk struct {
	b   []byte
	due time.Time
}

// jitter reads MEOW_SHAPE_JITTER ("every:min:max" ms); zero values mean none.
func jitter() (every, lo, hi float64) {
	p := strings.Split(os.Getenv("MEOW_SHAPE_JITTER"), ":")
	if len(p) != 3 {
		return 0, 0, 0
	}
	e, _ := strconv.ParseFloat(p[0], 64)
	l, _ := strconv.ParseFloat(p[1], 64)
	h, _ := strconv.ParseFloat(p[2], 64)
	return e, l, h
}

func (s shaper) serve(ln net.Listener, target string) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		fmt.Fprintf(os.Stderr, "shaper: connection %v -> %s\n", c.RemoteAddr(), target)
		go func() {
			u, err := net.Dial("tcp", target)
			if err != nil {
				c.Close()
				return
			}
			for _, x := range []net.Conn{c, u} {
				x.(*net.TCPConn).SetReadBuffer(64 << 10)
			}
			go s.pipe(c, u)
			go s.pipe(u, c)
		}()
	}
}

func (s shaper) pipe(src, dst net.Conn) {
	defer src.Close()
	defer dst.Close()
	var mu sync.Mutex
	cond := sync.NewCond(&mu)
	queued := 0
	q := make(chan chunk, 1<<16)
	done := make(chan struct{})
	every, lo, hi := jitter()
	rng := rand.New(rand.NewSource(int64(envInt("MEOW_SHAPE_SEED", 1)) + pipeSeed.Add(1)))
	nextSleep := time.Now()
	if every > 0 {
		nextSleep = nextSleep.Add(time.Duration(rng.ExpFloat64() * every * float64(time.Millisecond)))
	}
	go func() {
		defer close(done)
		for ch := range q {
			if d := time.Until(ch.due); d > 0 {
				time.Sleep(d)
			}
			if every > 0 && !time.Now().Before(nextSleep) {
				time.Sleep(time.Duration((lo + rng.Float64()*(hi-lo)) * float64(time.Millisecond)))
				nextSleep = time.Now().Add(time.Duration(rng.ExpFloat64() * every * float64(time.Millisecond)))
			}
			if d := time.Until(time.Unix(0, pauseUntil.Load())); d > 0 {
				time.Sleep(d)
			}
			if _, err := dst.Write(ch.b); err != nil {
				return
			}
			mu.Lock()
			queued -= len(ch.b)
			cond.Broadcast()
			mu.Unlock()
		}
	}()
	next := time.Now()
	buf := make([]byte, 16<<10)
	for {
		n, err := src.Read(buf)
		if n > 0 {
			mu.Lock()
			for queued+n > s.queueBytes && queued > 0 {
				cond.Wait()
			}
			queued += n
			mu.Unlock()
			now := time.Now()
			if next.Before(now) {
				next = now
			}
			rate := s.rateBps
			if k := liveKbps.Load(); k > 0 {
				rate = float64(k) * 1000
			}
			next = next.Add(time.Duration(float64(n) * 8 / rate * float64(time.Second)))
			b := append([]byte(nil), buf[:n]...)
			delay := s.delay
			if ms := liveDelayMs.Load(); ms > 0 {
				delay = time.Duration(ms) * time.Millisecond
			}
			q <- chunk{b, next.Add(delay)}
		}
		if err != nil {
			close(q)
			<-done
			if err != io.EOF {
				return
			}
			return
		}
	}
}
