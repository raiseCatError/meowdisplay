// Shared set-up for the dial tests: a test control server with a local DERP, and echo peers.

//go:build meow_fdtest

package main

import (
	"context"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"strconv"
	"syscall"
	"testing"
	"time"

	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

// meowDialEnv starts a control server and a DERP server and returns the control URL.
func meowDialEnv(t *testing.T) string {
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{DERPMap: derpMap}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	t.Cleanup(control.HTTPTestServer.Close)
	return control.HTTPTestServer.URL
}

// meowEchoPeer brings up a Go tsnet node that echoes on port 9001 and returns it and its address.
func meowEchoPeer(t *testing.T, url, dir, host string, ephemeral bool) (*tsnet.Server, string) {
	peer := &tsnet.Server{Dir: dir, Hostname: host, ControlURL: url, Ephemeral: ephemeral, Logf: logger.Discard}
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
	return peer, net.JoinHostPort(ip.String(), "9001")
}

// meowDialedConn wraps a dialed descriptor (a blocking socketpair end) in a net.Conn, so read
// deadlines work: os.NewFile would leave it outside the poller, and SetReadDeadline would fail
// with os.ErrNoDeadline. The conn holds its own duplicate; the original is closed here.
func meowDialedConn(t *testing.T, fd int) net.Conn {
	t.Helper()
	f := os.NewFile(uintptr(fd), "dialed")
	conn, err := net.FileConn(f)
	f.Close()
	if err != nil {
		t.Fatalf("wrap the dialed descriptor: %v", err)
	}
	return conn
}

// meowEcho sends bytes over a dialed descriptor, expects them back within 10 s, and closes it.
func meowEcho(t *testing.T, fd int) {
	t.Helper()
	conn := meowDialedConn(t, fd)
	defer conn.Close()
	if _, err := conn.Write([]byte("hello")); err != nil {
		t.Fatalf("write: %v", err)
	}
	if err := conn.SetReadDeadline(time.Now().Add(10 * time.Second)); err != nil {
		t.Fatalf("read deadline: %v", err)
	}
	got := make([]byte, 5)
	if _, err := io.ReadFull(conn, got); err != nil || string(got) != "hello" {
		t.Fatalf("echo: %q %v", got, err)
	}
}

// meowOpenSockets counts this process's open sockets: what a dial creates (the socketpair of a
// connection). Pipes are left out on purpose: the nodes open and close some in the background, and
// their number drifts by several over a minute whether or not anything dials.
func meowOpenSockets() int {
	es, _ := os.ReadDir("/dev/fd")
	n := 0
	for _, e := range es {
		fd, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		var st syscall.Stat_t
		if syscall.Fstat(fd, &st) == nil && st.Mode&syscall.S_IFMT == syscall.S_IFSOCK {
			n++
		}
	}
	return n
}

// meowUpDialer brings up the C-API node that dials.
func meowUpDialer(t *testing.T, url string) int {
	sd, rc := meowTestUpServer(t.TempDir(), url, "dialer")
	if rc != 0 {
		t.Fatalf("TsnetUp: %d %s", rc, meowTestErr(sd))
	}
	return sd
}
