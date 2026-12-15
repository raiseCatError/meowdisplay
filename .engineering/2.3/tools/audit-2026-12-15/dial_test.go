package main

import (
	"context"
	"fmt"
	"net"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func node(t *testing.T, name, controlURL string) *tsnet.Server {
	dir, _ := os.MkdirTemp(os.Getenv("TMPDIR"), "ts-"+name)
	s := &tsnet.Server{Dir: dir, Hostname: name, ControlURL: controlURL, Ephemeral: true, Logf: logger.Discard}
	if _, err := s.Up(context.Background()); err != nil {
		t.Fatal(err)
	}
	return s
}

// Measures how long tsnet's Dial (as libtailscale's TsnetDial calls it: context.Background())
// blocks when the peer is still in the netmap but its node is gone.
func TestDialToGonePeer(t *testing.T) {
	netns.SetEnabled(false)
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{DERPMap: derpMap}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()

	a := node(t, "a", control.HTTPTestServer.URL)
	defer a.Close()
	b := node(t, "b", control.HTTPTestServer.URL)
	ln, err := b.Listen("tcp", ":9003")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			c.Close()
		}
	}()
	bIP, _ := b.TailscaleIPs()
	target := net.JoinHostPort(bIP.String(), "9003")
	start := time.Now()
	c, err := a.Dial(context.Background(), "tcp", target)
	fmt.Printf("baseline dial to live peer: %v err=%v\n", time.Since(start), err)
	if c != nil {
		c.Close()
	}
	// Closed port on a live peer: expect a fast RST.
	start = time.Now()
	c, err = a.Dial(context.Background(), "tcp", net.JoinHostPort(bIP.String(), "9999"))
	fmt.Printf("dial to closed port on live peer: %v err=%v\n", time.Since(start), err)
	if c != nil {
		c.Close()
	}
	b.Close()
	time.Sleep(2 * time.Second)
	lc, _ := a.LocalClient()
	st, _ := lc.Status(context.Background())
	for _, p := range st.Peer {
		fmt.Printf("peer %s online=%v ips=%v\n", p.HostName, p.Online, p.TailscaleIPs)
	}
	start = time.Now()
	c, err = a.Dial(context.Background(), "tcp", target)
	fmt.Printf("dial to gone peer (context.Background): %v err=%v\n", time.Since(start), err)
	if c != nil {
		c.Close()
	}
}
