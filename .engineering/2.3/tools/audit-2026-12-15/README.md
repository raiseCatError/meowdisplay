# Audit experiments (2026-12-15)

These are Go tests against the pinned libtailscale module (Go 1.27.4, `tailscale.com` v1.106.3, gVisor as
pinned in `scripts/tailscale/pins.sh`). They use `testcontrol`, a local DERP and STUN, and nothing leaves
the Mac. To run them, copy them into the patched libtailscale work tree that
`scripts/tailscale/build-libtailscale.sh` creates (its `go.mod` and module cache), then use
`GOPROXY=off -tags ts_omit_logtail`.

- `dial_test.go`: dial a peer that is listed but gone, a live peer, and a closed port (A-02: 127.0 s,
  2.5 ms, 0.25 ms).
- `shared_state_test.go`: two tsnet servers on one state folder (A-01).
- `idle_test.go`: a 30 fps stream through a shaped DERP link, then idle, then resume (R-026). `WINDOW=8`
  adds a receipt window; `KEEPWARM_MS` sends 12-byte writes while idle. `run-idle.sh` produced
  `idle-run1.log` (no window); `run-idle2.sh` produced `idle-run2.log` (window of 8, 3 repetitions).
