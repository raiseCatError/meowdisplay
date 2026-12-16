package main

import (
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"sort"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

// R-026 reproduction: a video-like stream between two tsnet nodes whose DERP relay sits behind a
// shaped link (as tools/net-lab), a still screen (no writes), then a resume. One process, one clock:
// frame age = arrival - send, exactly.
func envF(k string, d float64) float64 {
	if v, err := strconv.ParseFloat(os.Getenv(k), 64); err == nil {
		return v
	}
	return d
}

// Bytes and reads through the shaped DERP link, both directions, both nodes.
var wireBytes, wireReads atomic.Int64

type link struct {
	bps   float64
	delay time.Duration
	queue int
}

func (l link) pipe(src, dst net.Conn) {
	defer src.Close()
	defer dst.Close()
	type chunk struct {
		b   []byte
		due time.Time
	}
	var mu sync.Mutex
	cond := sync.NewCond(&mu)
	queued := 0
	q := make(chan chunk, 1<<16)
	go func() {
		for c := range q {
			if d := time.Until(c.due); d > 0 {
				time.Sleep(d)
			}
			if _, err := dst.Write(c.b); err != nil {
				return
			}
			mu.Lock()
			queued -= len(c.b)
			cond.Broadcast()
			mu.Unlock()
		}
	}()
	next := time.Now()
	buf := make([]byte, 16<<10)
	for {
		n, err := src.Read(buf)
		if n > 0 {
			wireBytes.Add(int64(n))
			wireReads.Add(1)
			mu.Lock()
			for queued+n > l.queue && queued > 0 {
				cond.Wait()
			}
			queued += n
			mu.Unlock()
			if now := time.Now(); next.Before(now) {
				next = now
			}
			next = next.Add(time.Duration(float64(n) * 8 / l.bps * float64(time.Second)))
			q <- chunk{append([]byte(nil), buf[:n]...), next.Add(l.delay)}
		}
		if err != nil {
			close(q)
			return
		}
	}
}

func shapedProxy(t *testing.T, target string, l link) int {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			u, err := net.Dial("tcp", target)
			if err != nil {
				c.Close()
				continue
			}
			c.(*net.TCPConn).SetReadBuffer(64 << 10)
			u.(*net.TCPConn).SetReadBuffer(64 << 10)
			go l.pipe(c, u)
			go l.pipe(u, c)
		}
	}()
	return ln.Addr().(*net.TCPAddr).Port
}

func pct(xs []float64, p float64) float64 {
	if len(xs) == 0 {
		return -1
	}
	s := append([]float64(nil), xs...)
	sort.Float64s(s)
	return s[int(p*float64(len(s)-1)+0.5)]
}

var phoneConn atomic.Pointer[net.Conn]

func TestIdleResume(t *testing.T) {
	netns.SetEnabled(false)
	l := link{bps: envF("KBPS", 6000) * 1000, delay: time.Duration(envF("DELAY_MS", 150)) * time.Millisecond, queue: int(envF("QUEUE_KB", 96)) << 10}
	idle := time.Duration(envF("IDLE_S", 12) * float64(time.Second))
	keepWarm := time.Duration(envF("KEEPWARM_MS", 0)) * time.Millisecond
	fps := envF("FPS", 30)
	pBytes, kBytes := int(envF("P_KB", 12))<<10, int(envF("K_KB", 60))<<10
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	node := derpMap.Regions[1].Nodes[0]
	node.DERPPort = shapedProxy(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(node.DERPPort)), l)
	control := &testcontrol.Server{DERPMap: derpMap}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()
	up := func(name string) *tsnet.Server {
		dir, _ := os.MkdirTemp(os.Getenv("TMPDIR"), name)
		s := &tsnet.Server{Dir: dir, Hostname: name, ControlURL: control.HTTPTestServer.URL, Ephemeral: true, Logf: logger.Discard}
		if _, err := s.Up(context.Background()); err != nil {
			t.Fatal(err)
		}
		return s
	}
	mac, phone := up("mac"), up("phone")
	defer mac.Close()
	defer phone.Close()
	ln, err := phone.Listen("tcp", ":9001")
	if err != nil {
		t.Fatal(err)
	}
	ip, _ := phone.TailscaleIPs()
	t0 := time.Now()
	type arrival struct{ sent, got float64 }
	var mu sync.Mutex
	var arrivals []arrival
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		phoneConn.Store(&c)
		hdr := make([]byte, 12)
		for {
			if _, err := io.ReadFull(c, hdr); err != nil {
				return
			}
			n := int(binary.BigEndian.Uint32(hdr[8:]))
			if _, err := io.CopyN(io.Discard, c, int64(n)); err != nil {
				return
			}
			if n == 0 {
				continue // keep-warm
			}
			got := time.Since(t0).Seconds() * 1000
			c.Write(hdr[:8])
			mu.Lock()
			arrivals = append(arrivals, arrival{float64(binary.BigEndian.Uint64(hdr)) / 1e6, got})
			mu.Unlock()
		}
	}()
	c, err := mac.Dial(context.Background(), "tcp", net.JoinHostPort(ip.String(), "9001"))
	if err != nil {
		t.Fatal(err)
	}
	payload := make([]byte, kBytes)
	window := int(envF("WINDOW", 0))
	var wmu sync.Mutex
	inflight := map[uint64]bool{}
	var srtt, rttvar float64 // ms
	rto := func() float64 {
		wmu.Lock()
		defer wmu.Unlock()
		if srtt == 0 {
			return 1000
		}
		r := srtt + 4*rttvar
		if r < 200 {
			r = 200
		}
		return r
	}
	skipped, skippedResume := 0, 0
	inResume := false
	go func() {
		r := make([]byte, 8)
		for {
			if _, err := io.ReadFull(c, r); err != nil {
				return
			}
			id := binary.BigEndian.Uint64(r)
			if id == 0 {
				continue // the receiver-side keep-warm control
			}
			rtt := float64(time.Since(t0).Nanoseconds()-int64(id)) / 1e6
			wmu.Lock()
			delete(inflight, id)
			if srtt == 0 {
				srtt, rttvar = rtt, rtt/2
			} else {
				d := srtt - rtt
				if d < 0 {
					d = -d
				}
				rttvar = 0.75*rttvar + 0.25*d
				srtt = 0.875*srtt + 0.125*rtt
			}
			wmu.Unlock()
		}
	}()
	send := func(n int) {
		if n > 0 && window > 0 {
			wmu.Lock()
			full := len(inflight) >= window
			wmu.Unlock()
			if full {
				skipped++
				if inResume {
					skippedResume++
				}
				return
			}
		}
		hdr := make([]byte, 12)
		binary.BigEndian.PutUint64(hdr, uint64(time.Since(t0).Nanoseconds()))
		binary.BigEndian.PutUint32(hdr[8:], uint32(n))
		if n > 0 && window > 0 {
			wmu.Lock()
			inflight[binary.BigEndian.Uint64(hdr)] = true
			wmu.Unlock()
		}
		c.Write(append(hdr, payload[:n]...))
	}
	stream := func(d time.Duration) {
		tick := time.NewTicker(time.Duration(float64(time.Second) / fps))
		defer tick.Stop()
		end := time.Now().Add(d)
		send(kBytes)
		for i := 1; time.Now().Before(end); i++ {
			<-tick.C
			if i%int(2*fps) == 0 {
				send(kBytes)
			} else {
				send(pBytes)
			}
		}
	}
	stream(10 * time.Second)
	idleStart := time.Since(t0).Seconds() * 1000
	// KEEPWARM_MODE: fixed (KEEPWARM_MS), rto (KEEPWARM_RTO_FACTOR x the RTO estimated from receipts;
	// none below KEEPWARM_SKIP_RTT_MS of smoothed RTT), receiver (the phone writes every KEEPWARM_MS:
	// a control, the restart window is the sender's). KEEPWARM_FOR_S bounds it after the last frame.
	mode := os.Getenv("KEEPWARM_MODE")
	if mode == "" && keepWarm > 0 {
		mode = "fixed"
	}
	bound := time.Duration(envF("KEEPWARM_FOR_S", 1e6) * float64(time.Second))
	var ru0 syscall.Rusage
	syscall.Getrusage(syscall.RUSAGE_SELF, &ru0)
	b0, r0 := wireBytes.Load(), wireReads.Load()
	warmSent := 0
	interval := keepWarm
	if mode == "rto" {
		interval = time.Duration(envF("KEEPWARM_RTO_FACTOR", 0.5) * rto() * float64(time.Millisecond))
		wmu.Lock()
		if srtt < envF("KEEPWARM_SKIP_RTT_MS", 0) {
			mode = "rto-skipped"
		}
		wmu.Unlock()
	}
	idleT0 := time.Now()
	end := idleT0.Add(idle)
	switch mode {
	case "fixed", "rto":
		for time.Now().Before(end) {
			time.Sleep(interval)
			if time.Since(idleT0) < bound && time.Now().Before(end) {
				send(0)
				warmSent++
			}
		}
	case "receiver":
		pc := phoneConn.Load()
		for time.Now().Before(end) {
			time.Sleep(interval)
			if pc != nil {
				(*pc).Write(make([]byte, 8))
				warmSent++
			}
		}
	default:
		time.Sleep(idle)
	}
	var ru1 syscall.Rusage
	syscall.Getrusage(syscall.RUSAGE_SELF, &ru1)
	cpu := float64(ru1.Utime.Nano()+ru1.Stime.Nano()-ru0.Utime.Nano()-ru0.Stime.Nano()) / float64(idle.Nanoseconds()) * 100
	idleBytes, idleReads := wireBytes.Load()-b0, wireReads.Load()-r0
	resume := time.Since(t0).Seconds() * 1000
	inResume = true
	stream(2 * time.Second)
	inResume = false
	stream(6 * time.Second)
	time.Sleep(3 * time.Second)
	mu.Lock()
	defer mu.Unlock()
	var steady, first2, after5 []float64
	firstAge, firstAt := -1.0, -1.0
	for _, a := range arrivals {
		age := a.got - a.sent
		switch {
		case a.sent > 4000 && a.sent < idleStart:
			steady = append(steady, age)
		case a.sent >= resume && a.sent < resume+2000:
			if firstAge < 0 {
				firstAge, firstAt = age, a.got-resume
			}
			first2 = append(first2, age)
		case a.sent >= resume+5000:
			after5 = append(after5, age)
		}
	}
	fmt.Printf("RESULT window=%d skipped=%d skipped-first-2s=%d ", window, skipped, skippedResume)
	fmt.Printf("RESULT mode=%s interval=%v sent=%d srtt=%.0f rto=%.0f idle wire %.0f B/s %.1f reads/s cpu %.2f%% ", mode, interval, warmSent,
		srtt, rto(), float64(idleBytes)/idle.Seconds(), float64(idleReads)/idle.Seconds(), cpu)
	fmt.Printf("RESULT variant=%s idle=%v keepwarm=%v steady p50=%.0f p95=%.0f | resume first frame age=%.0f (arrived %.0f ms after resume) | first 2 s p50=%.0f p95=%.0f max=%.0f n=%d | after 5 s p95=%.0f\n",
		os.Getenv("VARIANT"), idle, keepWarm, pct(steady, .5), pct(steady, .95), firstAge, firstAt,
		pct(first2, .5), pct(first2, .95), pct(first2, 1), len(first2), pct(after5, .95))
}
