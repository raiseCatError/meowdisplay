// Regression test for ../0004-follow-system-routes.patch (R-029).
//
// A tsnet node owns no TUN device, so nothing it sends can route back into it. With netns on (the
// package default), every listener and dialer the node makes gets a hook that pins the socket to
// the physical default interface on Apple platforms, which bypasses any other VPN. Cloudflare
// WARP refuses traffic outside its tunnel, so each control and DERP connection was refused and
// the node never started (QA build 9000117, 2026-12-15).

//go:build meow_fdtest

package main

import (
	"net"
	"testing"

	"tailscale.com/net/netmon"
	"tailscale.com/net/netns"
	"tailscale.com/types/logger"
)

func TestANewServerLeavesItsSocketsToTheSystemRoutes(t *testing.T) {
	netMon := netmon.NewStatic()
	// Another test may have made a server already: start from the package default.
	netns.SetEnabled(true)
	if netns.Listener(logger.Discard, netMon).Control == nil {
		t.Fatal("precondition: with netns on, a listener gets the interface hook")
	}
	// Never started: nothing contacts a control server.
	sd := meowTestNewServer(t.TempDir())
	defer func() {
		if rc := meowTestClose(sd); rc != 0 {
			t.Errorf("TsnetClose: %d", rc)
		}
	}()
	if netns.Listener(logger.Discard, netMon).Control != nil {
		t.Error("after tailscale_new, the node's listeners are still pinned to an interface")
	}
	d := &net.Dialer{}
	netns.FromDialer(logger.Discard, netMon, d)
	if d.ControlContext != nil {
		t.Error("after tailscale_new, the node's dialers are still pinned to an interface")
	}
}
