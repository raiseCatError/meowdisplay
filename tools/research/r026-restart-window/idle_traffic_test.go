package main

// Idle cost of two Built-In Tailscale nodes with an open but silent session: bytes over the DERP
// link (all peer traffic, DERP only) in 15 s buckets, and the process's CPU time while idle.

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"strconv"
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

var derpBytes atomic.Int64

func countingProxy(t *testing.T, target string) int {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	pipe := func(dst, src net.Conn) {
		buf := make([]byte, 32<<10)
		for {
			n, err := src.Read(buf)
			if n > 0 {
				derpBytes.Add(int64(n))
				if _, werr := dst.Write(buf[:n]); werr != nil {
					return
				}
			}
			if err != nil {
				dst.Close()
				return
			}
		}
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
			go pipe(u, c)
			go pipe(c, u)
		}
	}()
	return ln.Addr().(*net.TCPAddr).Port
}

func cpuTime() time.Duration {
	var ru syscall.Rusage
	syscall.Getrusage(syscall.RUSAGE_SELF, &ru)
	return time.Duration(ru.Utime.Nano() + ru.Stime.Nano())
}

func TestIdleTraffic(t *testing.T) {
	netns.SetEnabled(false)
	idle := time.Duration(envF("IDLE_S", 120) * float64(time.Second))
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	node := derpMap.Regions[1].Nodes[0]
	node.DERPPort = countingProxy(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(node.DERPPort)))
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
	go func() {
		if c, err := ln.Accept(); err == nil {
			io.Copy(io.Discard, c)
		}
	}()
	ip, _ := phone.TailscaleIPs()
	c, err := mac.Dial(context.Background(), "tcp", net.JoinHostPort(ip.String(), "9001"))
	if err != nil {
		t.Fatal(err)
	}
	frame := make([]byte, 12<<10)
	for range 30 { // one second of 12 KB frames
		c.Write(frame)
		time.Sleep(33 * time.Millisecond)
	}
	time.Sleep(time.Second)
	b0, cpu0, t0 := derpBytes.Load(), cpuTime(), time.Now()
	last := b0
	fmt.Printf("RESULT variant=%s session open, silent for %v; DERP bytes per 15 s:", os.Getenv("VARIANT"), idle)
	for time.Since(t0) < idle {
		time.Sleep(15 * time.Second)
		now := derpBytes.Load()
		fmt.Printf(" %d", now-last)
		last = now
	}
	cpu := cpuTime() - cpu0
	el := time.Since(t0)
	fmt.Printf(" | total %d B (%.0f B/s) | process CPU %.2f%% of one core (both nodes and DERP)\n",
		last-b0, float64(last-b0)/el.Seconds(), 100*cpu.Seconds()/el.Seconds())
}
