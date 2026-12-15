package main

// Can QUIC's datagrams cross Built-In Tailscale? 1200-byte UDP echo between two tsnet nodes
// (tsnet.Dial "udp" and ListenPacket on the pinned v1.106.3), against a TCP echo of the same size.

import (
	"context"
	"fmt"
	"io"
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

func TestUDPAcrossTailnet(t *testing.T) {
	netns.SetEnabled(false)
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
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
	ip, _ := phone.TailscaleIPs()

	pc, err := phone.ListenPacket("udp", net.JoinHostPort(ip.String(), "9443"))
	if err != nil {
		t.Fatalf("ListenPacket: %v", err)
	}
	go func() {
		buf := make([]byte, 2048)
		for {
			n, from, err := pc.ReadFrom(buf)
			if err != nil {
				return
			}
			pc.WriteTo(buf[:n], from)
		}
	}()
	ln, err := phone.Listen("tcp", ":9444")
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

	measure := func(network, port string) {
		c, err := mac.Dial(context.Background(), network, net.JoinHostPort(ip.String(), port))
		if err != nil {
			t.Fatalf("dial %s: %v", network, err)
		}
		defer c.Close()
		msg, got := make([]byte, 1200), make([]byte, 2048)
		var rtts []float64
		lost := 0
		for i := range 500 {
			msg[0] = byte(i)
			start := time.Now()
			c.Write(msg)
			c.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
			var err error
			if network == "tcp" {
				_, err = io.ReadFull(c, got[:1200])
			} else {
				_, err = c.Read(got)
			}
			if err != nil {
				lost++
				continue
			}
			rtts = append(rtts, float64(time.Since(start).Microseconds())/1000)
		}
		fmt.Printf("RESULT variant=%s %s 1200 B echo x500: p50 %.2f ms p95 %.2f ms, lost %d\n",
			os.Getenv("VARIANT"), network, pct(rtts, .5), pct(rtts, .95), lost)
	}
	measure("udp", "9443")
	measure("tcp", "9444")
}
