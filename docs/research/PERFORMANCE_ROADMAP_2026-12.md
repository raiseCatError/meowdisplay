# Performance research and roadmap (2026-12-15)

This is device-free research after the 2.3 audit. The 2.3 final candidate, 5f12e9e4, is frozen, and
nothing here is in it. Each experiment is on its own branch, based on 5f12e9e4:

| Branch | Contents |
| --- | --- |
| `research/encoder-quality-bench` | Encoder quality, size and latency bench; window-scaling bench; results; `docs/research/RESEARCH_ENCODER_QUALITY.md` |
| `research/idle-refinement` | Experimental re-encode of a still screen. Off by default, with tests. |
| `research/tailnet-dial-deadline` | libtailscale patch 0005: a 10 s bound on `TsnetDial`, with lifecycle and concurrency tests |
| `research/performance-roadmap-2026-12` | This roadmap and the R-026 restart-window experiment (`tools/research/r026-restart-window/`) |

All measurements: base M2 MacBook Air, 8 GB, macOS 27, Xcode 27.1. No iPhone, iPad or simulator was used.

**Proven** means measured here with a control. **Hypothesis** means reasoned or partly measured, and
it needs the next step before anyone relies on it.

## Ranked roadmap

| # | Change | Status | Measured benefit | Cost and complexity | Compatibility | Risks | Next step |
| --: | --- | --- | --- | --- | --- | --- | --- |
| 1 | **Idle refinement**: after 150 ms of no new frames, re-encode the last frame up to 8 times at the frame interval | Proven gain. Implementation exists, off by default. | Text edges on a still screen: 32.4 → 38.6 dB, for 170 KB once per still period. After a video stops: 34.2 → 39.8 dB. | Small. One pure state machine (`Mac/IdleRefinement.swift`) and one timer in `MacSender`. 8 unit tests. | Sender only. Receivers see ordinary P-frames. Works with every shipped receiver. | Bursts of up to about 170 KB on slow links (it pauses while the pipeline is backed up). 8 more encodes per still period, energy not measured. | Turn it on in a QA build. Compare text after a connect and after a reconnect on the iPad. Watch `sender.submit.idle_refine`. |
| 2 | **Bounded tailnet dial** (patch 0005, 10 s) | Proven in tests | A dial to a sleeping or gone peer ends at the bound, not at gVisor's 63 s+ SYN schedule. 8 parallel dials all end at the bound. A live dial right after takes about 2 ms. A peer that comes back within the bound is still reached. | Small. One function in the libtailscale patch set. No C API change, no Swift change. | Transparent | A link slower than 10 s to set up is cut, but its SYN at 7 s still gets 3 s. | Build the framework with 0005. Run the whole patch suite under `-race`. Run net-lab with a sleeping Mac. |
| 3 | **R-026: send rate after idle on remote links** | Cause proven, fix not yet chosen | gVisor resets cwnd after idle (RFC 5681 restart window). After 12 s idle on a 300 ms DERP link: first frame 1.6 s, first-2 s p50 2.06 s. Keep-warm at 100–250 ms, or no restart window: 0.33 s. LAN: not affected. | Medium. Option A: an adaptive keep-warm at about half the RTO, remote links only. Option B: carry a gVisor patch. | Option A is sender only. Option B changes the pinned gVisor. | A: about 10 small packets a second while idle on remote links only; a fixed 1 s does not help. B: 2 of 3 runs showed a later p95 spike to 0.9 s. | Build option A behind a flag. Measure the first frame and idle bytes in net-lab. Look into the separate 0.97 s first-frame mode. |
| 4 | **Remove the two encoder settings that do nothing** | Proven no-op | None. The rtvc encoder refuses `PrioritizeEncodingSpeedOverQuality` and `MaxFrameDelayCount` (-12900). | Trivial | None | None | Remove them, or log a refused status once, in the next cleanup PR |
| 5 | **Low-bitrate floor: fps before raster** | Raster result proven, fps idea a hypothesis | At the same bitrate, a 0.75 raster loses 10–22 dB of text-edge quality against full raster. At 3–4 Mbit/s, full raster drops 13–14 of 60 moving frames and 0.75 raster drops none. | Small. Controller policy only. | Sender only | Text at 30 fps on a constrained link may feel worse than softer text at 60 fps: a perceptual call | Add a 30 fps full-raster rung to the bench at 3 and 4 Mbit/s. Then test it on a device. |
| 6 | **2732×2048 at 60 fps on base M2** | Saturation proven, mitigation a hypothesis | The encoder takes 16.2 ms per moving frame (the budget is 16.7). p95 reaches 69 ms, and keyframes queue to 70–99 ms. 2560×1600: 10.4 ms. | Small. A size/fps cap on Macs with one encode engine. | Sender only | M2 Pro and M2 Max (two engines) were not measured | Bench 0.875 raster and 50 fps at that size. Check an M-series Pro. |
| 7 | **Post-keyframe drops at ≤ 6 Mbit/s** | Proven | At 6 Mbit/s, rtvc drops frames 1, 3, 5 and 7 after every keyframe: half rate for about 130 ms after each connect and recovery. | Unknown | — | — | Try a smaller keyframe through a short bitrate ramp. Measure with the bench at 4 and 6 Mbit/s. |
| 8 | **QUIC over Built-In Tailscale** | Hypothesis | tsnet carries UDP between nodes: 500 echoes of 1200 B, none lost, direct p50 0.07 ms, DERP p50 0.11 ms, same as TCP in-process. | Large. libtailscale bridges every connection through a SOCK_STREAM socketpair, so datagrams need a new C API (a datagram bridge or a loopback UDP relay). | New C API, new transport mode | No gain over DERP, which still runs over TCP. It helps only on lossy direct paths. | Only after a lossy-direct-path measurement in net-lab shows head-of-line blocking costs enough |

## Measured and rejected

- **4:2:2 or 4:4:4 chroma.** The 4:2:0 round trip alone limits coloured edges to 35.6 dB. The encoder
  already reaches 35.2–35.4 dB. HEVC 4:2:2 was worse (−1.6 to −2.2 dB) and slower. VideoToolbox
  has no HEVC 4:4:4.
- **AVE instead of rtvc.** With the speed flag the code sets, AVE is about 3 dB worse. Without it, AVE
  matches rtvc in quality with a worse p95.
- **H.264.** Sharper text after scrolling (+2.3 dB), but it uses 1.8× the bits for it and is worse on
  keyframes, video and pans.
- **MaxAllowedFrameQP 32.** It changes nothing at 18 Mbit/s.
- **Lanczos for Window view tiles (#138).** Core Image already averages exactly at 0.5 and 0.25. At
  other factors, Lanczos is not consistently closer to the area-average ideal than today's bilinear:
  +2.4 dB at 0.4, −5 dB at 0.75. Whether an area-average downscale looks sharper is a perceptual
  question. It needs device QA, not more PSNR.

## Checked and cleared

- **Cancelled dials do not leak.** A first run counted every open descriptor and saw pipes grow from 9
  to 18 over five bursts of cancelled dials. Controls cleared it:
  - the same waits with no dials: 10 → 13;
  - quickly-refused dials: 9 → 13;
  - a repeat of the cancelled dials: 10 → 8.

  The nodes open and close pipes in the background. Sockets and goroutines do not grow. The
  concurrency test now counts sockets only.

## Idle cost, for scale

- A silent, open session over DERP: 216 B/s in all and 0.27 % of one core, for both nodes and the DERP
  server together in one process, over 120 s.
- The 100 ms keep-warm from R-026 would add about 10 packets a second on remote links. That is small,
  but not zero, on a battery. No battery claim is made from these numbers.

## Not covered

These were not measured, and none of them is claimed:
- Duo and multi-display streams; several concurrent streams.
- Long sessions, and memory growth across repeated app-level connections.
- Energy on battery.
- App-level runs under RTT, jitter, loss and bandwidth drops. The only adverse condition measured was
  the shaped DERP link in R-026.
- Receiver decode and presentation on iPad or iPhone.

They need the performance lab with devices (#123), or net-lab runs of the app.

## Reproduce

| Area | How |
| --- | --- |
| Encoder | `tools/research/encoder-quality/run-bench.sh <out>`, then `summarize.py <out>` (encoder branch) |
| Window scaling | `WindowScaleBench.swift <text file>` (encoder branch) |
| R-026 | `tools/research/r026-restart-window/run-idle3.sh` (this branch) |
| Dial | `scripts/tailscale/test-libtailscale-patches.sh` (dial branch) |
| Idle refinement | `MacTests/IdleRefinementTests.swift` (idle-refinement branch) |
