package control

// A byte-transparent TCP proxy that models a constrained link: each direction drains at
// rateBps with a one-way delay and holds at most queueBytes before it stops reading (so the
// sender's own buffers fill, as behind a real bottleneck).

import (
	"fmt"
	"io"
	"os"
	"net"
	"sync"
	"sync/atomic"
	"time"
)

// liveKbps, when set (>0), overrides rateBps: /meow/rate changes it mid-run.
var liveKbps atomic.Int64

type shaper struct {
	rateBps    float64
	delay      time.Duration
	queueBytes int
}

type chunk struct {
	b   []byte
	due time.Time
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
	go func() {
		defer close(done)
		for ch := range q {
			if d := time.Until(ch.due); d > 0 {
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
			q <- chunk{b, next.Add(s.delay)}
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
