// Session 8 latency reproduction: the interop control server (scripts/tailscale/interop/control)
// with its DERP relay behind a shaped link. Scratch only.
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
		t.Skip("run by the script")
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
