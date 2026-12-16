// Regression test for ../0005-bounded-dial.patch (2.3 audit A-02).
//
// Without the patch, TsnetDial waits with context.Background(). A dial to a peer that the netmap
// still lists but that no longer answers then waits out gVisor's whole SYN schedule: 127.0 s,
// measured 2026-12-15 against testcontrol (a live peer answered in 2.5 ms). The apps let at most
// 8 dials wait at once (IntegratedTailnet.maxPendingDials), so a few dials to a sleeping Mac could
// hold every slot for two minutes. With the patch, a dial ends at dialTimeout, and a connection
// that was made outlives the dial's context.

//go:build meow_fdtest

package main

import (
	"context"
	"io"
	"net"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func TestADialEndsAtItsDeadlineAndAConnectionOutlivesIt(t *testing.T) {
	if got := meowTestDialTimeout(); got <= 0 || got > 30*time.Second {
		t.Fatalf("the shipped dial bound is %v; want a bound above 0 and at most 30 s", got)
	}
	const bound = 3 * time.Second
	defer meowTestSetDialTimeout(bound)()

	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{DERPMap: derpMap}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()
	url := control.HTTPTestServer.URL

	sd, rc := meowTestUpServer(t.TempDir(), url, "dialer")
	defer meowTestClose(sd)
	if rc != 0 {
		t.Fatalf("TsnetUp: %d %s", rc, meowTestErr(sd))
	}
	peer := &tsnet.Server{Dir: t.TempDir(), Hostname: "peer", ControlURL: url, Ephemeral: true, Logf: logger.Discard}
	if _, err := peer.Up(context.Background()); err != nil {
		t.Fatal(err)
	}
	ln, err := peer.Listen("tcp", ":9001")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); io.Copy(c, c) }()
		}
	}()
	ip, _ := peer.TailscaleIPs()
	target := net.JoinHostPort(ip.String(), "9001")

	// A live peer: the dial returns, its context is cancelled, and the connection still carries
	// bytes after longer than the bound.
	rc, fd := meowTestDial(sd, "tcp", target)
	if rc != 0 || fd < 0 {
		t.Fatalf("dial to the live peer: rc=%d fd=%d %s", rc, fd, meowTestErr(sd))
	}
	conn := meowDialedConn(t, fd)
	defer conn.Close()
	time.Sleep(bound + time.Second)
	if _, err := conn.Write([]byte("hello")); err != nil {
		t.Fatalf("write after the bound: %v", err)
	}
	if err := conn.SetReadDeadline(time.Now().Add(10 * time.Second)); err != nil {
		t.Fatalf("read deadline: %v", err)
	}
	got := make([]byte, 5)
	if _, err := io.ReadFull(conn, got); err != nil || string(got) != "hello" {
		t.Fatalf("echo after the bound: %q %v; the connection must outlive the dial's context", got, err)
	}

	// A gone peer: still listed, no longer answering.
	peer.Close()
	time.Sleep(2 * time.Second)
	done := make(chan struct{})
	var gone int
	start := time.Now()
	go func() {
		gone, _ = meowTestDial(sd, "tcp", target)
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(bound + 10*time.Second):
		t.Fatalf("a dial to a gone peer still waits after %v; the bound is %v", time.Since(start), bound)
	}
	elapsed := time.Since(start)
	if gone == 0 {
		t.Fatalf("a dial to a gone peer succeeded after %v", elapsed)
	}
	if elapsed < bound-500*time.Millisecond {
		t.Errorf("the dial ended after %v, before its bound %v: something else ended it", elapsed, bound)
	}
	if msg := meowTestErr(sd); !strings.Contains(msg, "deadline") {
		t.Errorf("the dial's error %q does not name its deadline", msg)
	}
	t.Logf("dial to a gone peer ended after %v (bound %v)", elapsed, bound)
}
