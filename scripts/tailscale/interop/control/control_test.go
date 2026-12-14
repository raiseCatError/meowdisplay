// A local Tailscale control plane, DERP relay and STUN server for the embedded-node interop
// check (scripts/tailscale/interop.sh). Tailscale's own test control server: everything stays
// on 127.0.0.1, in memory, and ends with the run. No account, key or tailnet is involved.
//
// It is a Go test only because Tailscale's helpers take a testing.TB; run by the script, not by
// `go test ./...` (it skips without MEOW_CONTROL_DIR).
//
// With MEOW_SHAPE_KBPS set (tools/net-lab/run.sh) the DERP relay sits behind shaper.go's link model,
// and /meow/shape, /meow/rate and /meow/pause drive it. Unset, nothing is shaped.
package control

import (
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func envInt(name string, def int) int {
	if v, err := strconv.Atoi(os.Getenv(name)); err == nil {
		return v
	}
	return def
}

func TestServe(t *testing.T) {
	dir := os.Getenv("MEOW_CONTROL_DIR")
	if dir == "" {
		t.Skip("run by scripts/tailscale/interop.sh or tools/net-lab/run.sh")
	}
	netns.SetEnabled(false)

	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	if rate := envInt("MEOW_SHAPE_KBPS", 0); rate > 0 {
		s := shaper{rateBps: float64(rate) * 1000, delay: time.Duration(envInt("MEOW_SHAPE_DELAY_MS", 30)) * time.Millisecond,
			queueBytes: envInt("MEOW_SHAPE_QUEUE_KB", 256) << 10}
		for _, region := range derpMap.Regions {
			for _, node := range region.Nodes {
				ln, err := net.Listen("tcp", "127.0.0.1:0")
				if err != nil {
					t.Fatal(err)
				}
				go s.serve(ln, net.JoinHostPort("127.0.0.1", strconv.Itoa(node.DERPPort)))
				fmt.Fprintf(os.Stderr, "derp %d shaped via %v\n", node.DERPPort, ln.Addr())
				node.DERPPort = ln.Addr().(*net.TCPAddr).Port
			}
		}
	}
	control := &testcontrol.Server{
		DERPMap:          derpMap,
		DNSConfig:        &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain:   "meow-interop.ts.net",
		RequireAuth:      true,
		AllNodesSameUser: true,
		Logf:             logger.Discard,
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/meow/complete", func(w http.ResponseWriter, r *http.Request) {
		if !control.CompleteAuth(r.FormValue("url")) {
			http.Error(w, "unknown auth URL", http.StatusNotFound)
		}
	})
	mux.HandleFunc("/meow/nodes", func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, control.NumNodes()) })
	// A shaped plain-TCP path to a local port: the comparison without any Tailscale node.
	mux.HandleFunc("/meow/shape", func(w http.ResponseWriter, r *http.Request) {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		s := shaper{rateBps: float64(envInt("MEOW_SHAPE_KBPS", 8000)) * 1000,
			delay: time.Duration(envInt("MEOW_SHAPE_DELAY_MS", 30)) * time.Millisecond,
			queueBytes: envInt("MEOW_SHAPE_QUEUE_KB", 256) << 10}
		go s.serve(ln, net.JoinHostPort("127.0.0.1", r.FormValue("port")))
		fmt.Fprint(w, ln.Addr().(*net.TCPAddr).Port)
	})
	mux.HandleFunc("/meow/rate", func(w http.ResponseWriter, r *http.Request) {
		k, _ := strconv.Atoi(r.FormValue("kbps"))
		liveKbps.Store(int64(k))
	})
	// A route change: every shaped link's one-way delay becomes ms milliseconds.
	mux.HandleFunc("/meow/delay", func(w http.ResponseWriter, r *http.Request) {
		ms, _ := strconv.Atoi(r.FormValue("ms"))
		liveDelayMs.Store(int64(ms))
	})
	// An outage: nothing moves through any shaped link for ms milliseconds (the radio is gone).
	mux.HandleFunc("/meow/pause", func(w http.ResponseWriter, r *http.Request) {
		ms, _ := strconv.Atoi(r.FormValue("ms"))
		pauseUntil.Store(time.Now().Add(time.Duration(ms) * time.Millisecond).UnixNano())
	})
	mux.Handle("/", control)
	control.HTTPTestServer = httptest.NewUnstartedServer(mux)
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()
	if err := os.WriteFile(filepath.Join(dir, "control-url"), []byte(control.HTTPTestServer.URL), 0o600); err != nil {
		t.Fatal(err)
	}
	stop := filepath.Join(dir, "stop")
	for deadline := time.Now().Add(15 * time.Minute); time.Now().Before(deadline); time.Sleep(100 * time.Millisecond) {
		if _, err := os.Stat(stop); err == nil {
			return
		}
	}
}
