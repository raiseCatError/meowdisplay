package main

import (
	"context"
	"fmt"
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

// Two apps (MeowDisplay and MeowDisplay Receiver, or a Dev build) on one Mac resolve the same
// TailnetStateDirectory. This starts two tsnet servers on one Dir, as those apps would, and
// reports what a third node sees and what one app's sign-out does to the other.
func TestTwoServersOneStateDir(t *testing.T) {
	netns.SetEnabled(false)
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{DERPMap: derpMap}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()
	url := control.HTTPTestServer.URL
	shared, _ := os.MkdirTemp(os.Getenv("TMPDIR"), "shared-node")
	cDir, _ := os.MkdirTemp(os.Getenv("TMPDIR"), "c")

	sender := &tsnet.Server{Dir: shared, Hostname: "mac-1a2b3c4d", ControlURL: url, Logf: logger.Discard}
	if _, err := sender.Up(context.Background()); err != nil {
		t.Fatal(err)
	}
	defer sender.Close()
	phone := &tsnet.Server{Dir: cDir, Hostname: "phone", ControlURL: url, Ephemeral: true, Logf: logger.Discard}
	if _, err := phone.Up(context.Background()); err != nil {
		t.Fatal(err)
	}
	defer phone.Close()
	show := func(label string) {
		lc, _ := phone.LocalClient()
		st, _ := lc.Status(context.Background())
		for _, p := range st.Peer {
			fmt.Printf("%s: phone sees %q online=%v ips=%v\n", label, p.HostName, p.Online, p.TailscaleIPs)
		}
		for _, s := range []struct {
			n string
			s *tsnet.Server
		}{{"sender", sender}, {"receiverApp", receiverApp}} {
			if s.s == nil {
				continue
			}
			l, _ := s.s.LocalClient()
			if st, err := l.Status(context.Background()); err == nil {
				fmt.Printf("%s: %s state=%s self=%q key=%s\n", label, s.n, st.BackendState, st.Self.HostName, st.Self.PublicKey.ShortString())
			}
		}
	}
	show("only sender")
	// The second app turns Built-In Tailscale on: same directory, its own host name (no tag).
	receiverApp = &tsnet.Server{Dir: shared, Hostname: "mac", ControlURL: url, Logf: logger.Discard}
	start := time.Now()
	_, err := receiverApp.Up(context.Background())
	fmt.Printf("second app Up on the shared dir: %v err=%v\n", time.Since(start), err)
	time.Sleep(3 * time.Second)
	show("both running")
	// The second app signs out (IntegratedTailnet.signOut -> LocalAPI logout + erase).
	l2, _ := receiverApp.LocalClient()
	err = l2.Logout(context.Background())
	fmt.Printf("second app logout err=%v\n", err)
	receiverApp.Close()
	os.RemoveAll(shared)
	receiverApp = nil
	time.Sleep(3 * time.Second)
	show("after second app signed out")
}

var receiverApp *tsnet.Server
