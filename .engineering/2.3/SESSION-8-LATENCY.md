# Session 8: remote video delay through built-in Tailscale

Status: cause reproduced and fixed on `fix/23-video-delivery-window` (head `c0fd4f9b`, base `dev` 710451ec),
review fixes included. QA integration branch `codex/23-session8-qa` (see SESSION-8-REPORT.md). Physical
confirmation pending owner QA.

## Installed provenance (10 December)

| Device | App | Version (build) | Source | Signing |
| --- | --- | --- | --- | --- |
| Mac (M2 Air) | `~/Applications/MeowDisplay Dev.app` | 2.3.0 (9000103), running | `3576db03` | Apple Development, CZ8BW9J896 |
| Mac | `~/Applications/MeowDisplay Receiver Dev.app` | 2.3.0 (9000103) | `3576db03` | same |
| Mac | `/Applications/MeowDisplay.app` | 2.1.0 (Developer ID), untouched | release | |
| iPhone 14 Pro Max | MeowDisplay | not verifiable today: `devicectl` lists it unavailable | recorded install 9000103 | |

No 9000110 build exists on this Mac or in the build outputs. Framework in 9000103 and in the session 8
build: `BUILD-INFO.txt` SHA-256 `3516ff4d…a473b5` (libtailscale `da5e1020`, tailscale.com v1.106.3).

## Recording (private, not copied)

53 s, iPhone on Jio LTE. Two panes (Full Desktop + Firefox), Streaming Profile Performance, Priority
Balanced then Latency, Privacy Shield on near the end. No synchronized Mac view: end-to-end delay is
measured below, not read from the video.

## Cause

1. **The sender's only network backpressure sees local buffers.** `MacSenderPipelineState.admitFrame`
   drops a capture only while 3 video sends have no `NWConnection` completion (since `608af2dd`,
   2026-09-21). A completion fires once bytes reach a local buffer.
2. **Built-in Tailscale puts a large invisible buffer behind that.** The Mac's `NWConnection` ends at the
   127.0.0.1 bridge (`TailnetFDRelay`, 64 KiB), then a socketpair, then gVisor TCP in the Go node. On
   macOS tailscale.com v1.106.3 lets that TCP send buffer auto-tune to 2×cwnd×MSS, up to **6 MiB**
   (`wgengine/netstack/netstack_tcpbuf_default.go`, gVisor `computeTCPSendBufferSize`). Over a DERP
   relay the inner TCP sees no loss (the relay leg is itself reliable TCP), so cwnd and the buffer keep
   growing: at 8 Mbps, 6 MiB is 6.3 s. Input travels the other, idle direction, so it stays immediate.
3. **External Tailscale was not the same path.** In Auto the Mac dials QUIC once the device has
   authenticated QUIC support (`TransportProtocolSelector.decide`). Through the built-in node only TCP
   is possible (`MacSender.connect`, `TailnetRoute`), so the comparison changed transport and buffering
   at once.
4. **Streaming Priority cannot help.** It only sets the encoder depth (1/2/3,
   `StreamingPriorityPolicy.maxPendingEncodes`).
5. **The telemetry went blind.** The receiver dropped pongs ≥ 2 s and frame ages ≥ 5 s
   (`23b62b3d`, 2026-09-01), so the HUD and the adaptive controller lost RTT exactly in this state.

Rejected: #373 (packaging copies only), #379/#381 (receiver QUIC assembly; not on this TCP path), #385
(Adaptive Automatic only; the owner used fixed Performance). None changed admission or send
accounting since v2.2.0 (`6287a600..3576db03`); the probe below reproduces the delay without that code.

## Reproduction (real libtailscale nodes, `tools/s8-latency/`)

Two pinned libtailscale nodes, a local testcontrol, the app's own `TailnetLoopbackBridge` and
`NWConnection`. DERP forced (`TS_DEBUG_ALWAYS_USE_DERP`, harness copy of `TailnetLibrary` only) and
behind a byte-transparent shaper (rate, one-way delay, 256 KB queue). 60 fps synthetic video with an 8×
keyframe every 2 s; age measured in one process (one clock). `run.sh WORKTREE LABEL KBPS DELAY QUEUE_KB`.

8 Mbps / 30 ms, 12 Mbps offered, 30 s (`evidence-s8/m1.txt`). Age p50 per 5 s:

| Path, gate | Age p50 per 5 s | Delivered |
| --- | --- | --- |
| Kernel TCP, current gate | 794, 904, 887, 893, 890, 893 ms | 40 fps, 8.1 Mbps |
| Built-in, current gate | 1425, 1775, 1912, 2796, 4038, **5285** ms | 35 fps, 7.0 Mbps |
| Built-in, current gate, Latency | 1496 … **5583** ms | 35 fps |
| Built-in, 2 panes, current gate | to 6.0 s / 2.5 s, 2.7 vs 4.3 Mbps | unfair |
| Kernel TCP, receipt window | 145–194 ms | 37 fps |
| Built-in, window, Latency / Balanced / Smoothness | ~146 / ~236 / ~310 ms, flat | 26 / 29 / 32 fps |
| Built-in, 2 panes, window, Balanced | ~270 / ~300 ms | 3.09 / 3.11 Mbps (fair) |

Step 20 → 4 → 20 Mbps (`step.txt`, 2 s buckets): current gate 1.4 → 5.7 s, drains only after the link
returns; window 0.3–0.7 s during 4 Mbps (one 200 KB keyframe is 0.4 s at 4 Mbps), back to 75 ms.
Headroom (400 Mbps, 40 Mbps offered, `lan.txt`): identical 60 fps and 3 ms (TCP) / 8–9 ms (built-in).

## Fix (`5d8df71e`)

- `Shared/VideoDeliveryWindow.swift`: receiver receipts drive admission. A capture waits (pre-encode,
  counted as a net drop; the drop replay re-encodes the newest frame) while the oldest unreceipted
  frame is older than base RTT + slack (Latency 40, Balanced 100, Smoothness 200 ms) or too many are
  outstanding (8/16/30). A probe frame every 500 ms; no receipts for 5 s → legacy behaviour.
- Wire, additive: the Mac's `ping` carries `"vr":1`; only then does that connection's receiver send
  `{"type":"vr","s":<snd>}` when a frame's bytes arrive. Older receivers (Android 2.0, iOS 2.2.x) send
  nothing and nothing changes; older Macs never ask. Allowed during Privacy Shield unlock (liveness).
- Receiver reports RTT and frame age up to 60 s; the clock offset still uses only RTT < 2 s.
- Tests: `VideoDeliveryWindowTests` (13 + a hidden-buffer simulation that reproduces the growth),
  `MacSenderPipelineStateTests` (+2). 36/36 pass locally (swiftc + xctest).
- Not changed: transport selection, TLS/pinning, admission, the bridge, libtailscale.

## Review fixes (Codex review, `0e58a824`, `6e3f9db0`, `c0fd4f9b`)

Codex reviewed `710451ec..5d8df71e` read-only and found seven issues; all were confirmed and fixed.

| Finding | Fix |
| --- | --- |
| P1: receipts for frames past the 256 remembered stamps were ignored, so a link already >2 s behind at 120 fps never activated the window. | Forgotten frames are counted. A receipt for one activates the window (no RTT sample). |
| P2: the Wi-Fi-to-cable migration (`becomeReady` path) kept the old window. | `transportSessionBecameReady` resets the window on every transport. |
| P2: a queued ping could enable receipts for a newly adopted Mac. | Adoption clears the request. A receipt needs the frame pipeline's generation to equal the current send target's. |
| P2: ping-key tests expected the old exact JSON. | Updated for `vr`. |
| P3: on TCP, receipts went out before receiver admission. | Gated on `sessionAdmission.admitted`. |
| P3: histogram percentiles collapsed above 10 s. | Edges up to 60 s. |
| P3: export caveats still said 2 s / 5 s. | Caveats and docs corrected; metric dictionary v3, with the perf-lab golden bundle and catalog regenerated. |

PROTOCOL.md §8.1 was amended and §8.3 documents receipts.

Local `xcodebuild test` (Xcode 27.1, serial): VideoDeliveryWindow, MacSenderPipelineState, AdaptiveSenderCallSite, AdaptiveStreamingWiring, RemoteEndpointsWire, RemoteAccessGuidance, StreamDiagnostics, PerformanceLabRun, PerformanceLabScenario, StreamDiagnosticsClassifierExport, RemoteEndpointStore and AutomaticRemoteRoutes all pass. `tools/perf-lab/test_perf_lab.py`: 44 tests pass.

## Open

- Owner-assisted physical A/B (see QA steps in SESSION-8-REPORT.md).
- Fixed profiles still choose bitrate up front: under a sustained narrow link the window lowers the
  frame rate, not the bitrate. Adaptive Automatic can use the now-reported RTT.
- Possible further step (not done, needs approval): cap the node's TCP send buffer in libtailscale.
