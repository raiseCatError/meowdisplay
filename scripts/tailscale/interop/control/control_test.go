// A local Tailscale control plane, DERP relay and STUN server for the embedded-node interop
// check (scripts/tailscale/interop.sh). Tailscale's own test control server: everything stays
// on 127.0.0.1, in memory, and ends with the run. No account, key or tailnet is involved.
//
// It is a Go test only because Tailscale's helpers take a testing.TB; run by the script, not by
// `go test ./...` (it skips without MEOW_CONTROL_DIR).
package control

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func TestServe(t *testing.T) {
	dir := os.Getenv("MEOW_CONTROL_DIR")
	if dir == "" {
		t.Skip("run by scripts/tailscale/interop.sh")
	}
	netns.SetEnabled(false)

	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{
		DERPMap:          derpMap,
		DNSConfig:        &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain:   "meow-interop.ts.net",
		RequireAuth:      true, // every node signs in interactively, like a real one
		AllNodesSameUser: true,
		Logf:             logger.Discard,
	}
	mux := http.NewServeMux()
	// Stands in for the person finishing Tailscale's login page in a browser.
	mux.HandleFunc("/meow/complete", func(w http.ResponseWriter, r *http.Request) {
		if !control.CompleteAuth(r.FormValue("url")) {
			http.Error(w, "unknown auth URL", http.StatusNotFound)
		}
	})
	mux.HandleFunc("/meow/nodes", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, control.NumNodes())
	})
	mux.Handle("/", control)
	control.HTTPTestServer = httptest.NewUnstartedServer(mux)
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()

	if err := os.WriteFile(filepath.Join(dir, "control-url"), []byte(control.HTTPTestServer.URL), 0o600); err != nil {
		t.Fatal(err)
	}
	stop := filepath.Join(dir, "stop")
	deadline := time.Now().Add(10 * time.Minute)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(stop); err == nil {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("not stopped within 10 minutes")
}
