# Performance and reliability research and roadmap (v2, 2026-12-16)

This is device-free research after the 2.3 audit. v1 (2026-12-15, commit de064369) covered encoder
quality, the tailnet dial and R-026. v2 adds resource lifecycle, keep-warm strategies, idle refinement
tuning, concurrent streams under ScreenCaptureKit's real queue depth, and the adaptive controller's
low-bitrate order. It also corrects four claims from v1 (see "Corrections to v1").

The 2.3 final candidate, 5f12e9e4, is frozen, and nothing here is in it. Items that the 2.3 scope
change accepts (confirmed fixes, measured low-risk changes, mature experiments as opt-in Mac settings)
were handed to the fix and experimental work; this document records the research. Each experiment is on
its own branch, based on 5f12e9e4:

| Branch | Contents |
| --- | --- |
| `research/encoder-quality-bench` | Encoder quality bench, window-scaling bench, fps-vs-raster runs, and **streamlab** (the sender's admission and refinement with real encodes: `tools/research/encoder-quality/streamlab/`) |
| `research/idle-refinement` | Experimental re-encode of a still screen. Off by default, with tests. |
| `research/tailnet-dial-deadline` | libtailscale patch 0005: a 10 s bound on `TsnetDial` |
| `research/resource-lifecycle` | `ResourceLifecycleStressTests` and the decoder/presenter retain-cycle fix |
| `research/adaptive-fps-before-raster` | Opt-in `networkFPSBeforeRaster` controller order, its calibrated simulation, and shared-uplink simulation tests |
| `research/net-lab-adverse` | Per-connection link shaping for net-lab (written, not built or run) |
| `research/performance-roadmap-2026-12` | This roadmap and the R-026 experiments (`tools/research/r026-restart-window/`) |

All measurements: base M2 MacBook Air, 8 GB, macOS 27, Xcode 27.1, HEVC with low-latency rate control
(rtvc) unless noted. No iPhone, iPad or simulator was used.

**Proven** means measured here with a control. **Hypothesis** means reasoned or partly measured, and
it needs the next step before anyone relies on it.

## Corrections to v1

1. **Idle refinement can delay new content.** v1 described it as pausing while the pipeline is backed
   up, and proposed QA with the default 150 ms quiet period and 8 repeats. A refine encode can't be
   preempted, and at 1920–2560 it blocks the sender's queue for ~10–12 ms. With the defaults, the first
   frame after stillness is +7–10 ms later at p95 on typing and bursts, and +20 ms on a saturated
   2732 stream. A 600 ms quiet period with 2 repeats removes this (row 4).
2. **Two streams do not both hold 60 fps.** An early streamlab matrix measured latency from the
   sender's queue time and let the capture queue grow without bound. With true capture timestamps and
   ScreenCaptureKit's queue depth of 8, two 2560×1600@60 streams get 51 fps each at 179 ms p95 from
   capture to encoded frame (row 5).
3. **Keep the encoder speed flag.** v1 proposed removing `PrioritizeEncodingSpeedOverQuality` and
   `MaxFrameDelayCount` as no-ops. Both are refused only by rtvc. The fallback encoder without
   low-latency rate control (#133) accepts `PrioritizeEncodingSpeedOverQuality`. `MaxFrameDelayCount`
   is refused everywhere and already reads 0. Nothing to change.
4. **Keep-warm traffic may go either way.** Writes from the receiver every 100 ms shortened the first
   frame after idle as much as writes from the Mac. The restart window resets on traffic in either
   direction.

## Ranked roadmap

| # | Change | Status | Measured benefit | Cost and complexity | Compatibility | Risks | Next step |
| --: | --- | --- | --- | --- | --- | --- | --- |
| 1 | **Decoder/presenter retain-cycle fix** | Defect proven; fix tested (d5417604) | Without the fix, a `ReceiverVideoDecoder`, a `ReceiverVideoPresenter` and its `AVSampleBufferDisplayLayer` are never freed. 100 dropped decoders that had decoded 1920×1200 HEVC: IOSurface +1010 MB, +501 ports. The Mac receiver makes a new `StreamReceiver` per start, so each receiver-mode stop/start leaks one set. In 2.2.x since v1.20.0. | Small. The pump holds `self` per command; `deinit` finishes the stream. | None | Commands still queued when the last owner goes away are dropped (nobody can observe them). | After the fix, the decoder and presenter are freed. The display layer is still alive 0.2 s after the presenter goes, which may be AVFoundation holding it briefly; that check is open. Optional: `StreamReceiver.stop()` resets the decoder. |
| 2 | **Bounded tailnet dial** (patch 0005, 10 s) | Proven in tests | A dial to a gone peer ends at 10 s, not 127 s. | Small | Transparent | A link slower than 10 s to set up is cut | In the 2.3 fix work |
| 3 | **R-026 adaptive keep-warm** (opt-in) | Proven | First frame after 12 s idle: DERP WAN (srtt 630 ms) 1.6 s → 0.42 s (2 of 3 runs; 0.97 s in one); mid path (srtt 240 ms) 0.59 → 0.22 s. The same after 45 s idle when it runs the whole time. LAN: no gain, so it is skipped. | Small, sender only: interval 0.8 × RTO, clamped to 100 ms–1 s; nothing below 20 ms srtt | Needs a message type every receiver ignores | Cost in the harness process (both ends): 15–17 reads/s and 1.2–1.6 % CPU vs 0.4–0.8 % idle on WAN; 43–45 reads/s and 3.1–3.6 % at a 120 ms interval. No battery claim. Stopping it after 30 s of a 45 s idle made the first frame 3.4 s, worse than no keep-warm (1.6 s), so it must run until the stream resumes. | Opt-in setting, then a device run on a remote link |
| 4 | **Idle refinement, tuned** (opt-in) | Proven | 600 ms quiet, 2 repeats: first frame after stillness at baseline in 32 cases (±2 ms p95). Still text +3.1 dB edge PSNR after slow typing, within 0.2 dB of the default, with 4–8× fewer refine encodes. After fast typing (v1 matrix): 33.4 → 41.2 dB. | Small: two parameters and a bitrate gate | Sender only | Links ≤ 4 Mbit/s: refine bytes delay the next burst (p95 24.6 → 42–46 ms at 4 Mbit/s), so skip refinement below 8 Mbit/s target. The bound on any delay is one encode time, not zero. | Opt-in setting; device QA of text after typing |
| 5 | **Hold stale frames under encoder saturation** | Proven in the lab (production replica) | Two 2560@60 streams: 180 → 52 ms p95 capture to encoded, 51.2 → 50.4 fps. Three streams (2560 + 2388 + 1920): 237 → 58 ms. A 1920 stream next to a 2732: 175 → 51 ms. One 2560@120 stream: 113 → 28 ms, 83.9 → 82.8 fps. A single 60 Hz display is unaffected (1–6 holds in 480 frames). Encodes at 1920–2560 block the capture queue, so today admission never holds a frame and the backlog fills SCK's 8-deep queue. | Small: in `offerLatestFrame`, hold a display frame whose capture PTS is more than two frame intervals old; a newer frame replaces it, and the held-frame retry (never age-checked) encodes the last one | Sender only | A bad PTS must not hold every frame: skip the check for invalid, negative or > 1 s ages | Unit test: a stale frame with nothing newer is still encoded. Then a two-display run on hardware |
| 6 | **Retry a held frame when an encode completes** (Latency Priority) | Measured; a trade-off | Latency Priority halves fps wherever encodes are asynchronous (2732 alone: 32.5 fps). Retrying on completion: 53.8 fps, but p95 27 → 37 ms, and a 1920 stream beside it drops from 60 fps / 28 ms to 53 fps / 175 ms. | Small | Sender only | It moves encoder time from blocking neighbours to the async stream | Decide what Latency Priority should trade; revisit with a shared encoder budget (2.4) |
| 7 | **Prefer sharpness over frame rate** (`networkFPSBeforeRaster`) | Measured; not ready | Bench at 3–6 Mbit/s: full raster at 30 fps keeps the per-frame text-edge PSNR of 60 fps (30.0 vs 30.2 dB at 3M) without the post-keyframe drop burst. A 0.875 raster loses 7–15 dB, a 0.75 raster 9–15 dB. | Small: controller order only, flag off by default | Sender only | Calibrated simulation: only scrolling at 2–4 Mbit/s changes. Stall 40.6 → 14.5 s and 28.8 → 11.3 s, text +5.7–7.5 dB, but delivered fps 52 → 29 and the controller flips 10 times, above its stability bound of 8 (today 6). | Add frame-rate hysteresis in network-limited mode, rerun the simulation, then a device check (2.4) |
| 8 | **Key boost after a keyframe** | Encoder side proven, network side not measured | rtvc drops 13–14 of the first 20 frames after a keyframe at 3–4 Mbit/s full raster. 2× bitrate for 8 frames: 4 drops, +1.5–3.9 dB edge PSNR, same average bitrate. `DataRateLimits` 1.5×: no effect. | Small | Sender only | ~50 KB extra in the first 8 frames: ~130 ms on a saturated 3 Mbit/s link | streamlab run with a link model |
| 9 | **Encode off the capture queue** | Hypothesis (architectural) | Would remove the cause behind rows 5–6 and let a 2560 stream encode while the next frame is captured | Medium–large: hot-path threading change | Sender only | Ordering, back-pressure and teardown races | 2.4 at the earliest, after rows 5–6 |
| 10 | **2732×2048@60 cap on single-engine Macs** | Saturation proven, mitigation a hypothesis | 16.2 ms per frame vs a 16.7 ms budget; p95 69 ms | Small | Sender only | Pro/Max (two engines) not measured | Bench 0.875 raster and 50 fps at that size |
| 11 | **QUIC over Built-In Tailscale** | Hypothesis | UDP crosses tsnet without loss in the lab | Large: new C API | New transport mode | No gain over DERP | Only after a lossy-direct-path measurement |

## Multi-display and concurrent streams (device-free)

The base-M2 HEVC encoder does about 350–390 megapixels a second in total. One 2560×1600@60 stream
uses ~245 MP/s, so a second one, or a single 2560@120 stream, oversubscribes it. Measured in streamlab with
real encodes, true capture timestamps and SCK's queue depth of 8 (`contention3.log`, cap 2 = Balanced):

| Streams together | Each stream | Capture → encoded p95 |
| --- | --- | --- |
| 2 × 1920×1200@60 | 60 fps | 17–18 ms (12 ms alone) |
| 2556×1179 (iPhone) + 2388×1668 (iPad) | 57 fps | 36 ms |
| 2732×2048 + 1920×1200 | 52 / 53 fps | 40 / 174 ms |
| 2 × 2560×1600@60 | 51 fps | 179 ms |
| 2560×1600 + 2388×1668 + 1920×1200 | 39 / 38 / 40 fps | 236 / 54 / 236 ms |
| 1 × 2560×1600@120 | 86 fps | 112 ms |

Streams whose encodes block (1920–2560) build a queue backlog; streams whose encodes are asynchronous
(2388, 2732) are held and lose frames instead. The adaptive controller sees each stream alone and does
not know that another stream is using the encoder. Row 5 bounds the latency. A shared encoder budget
across streams is a 2.4 design question.

Shared uplink (simulation, `AdaptiveSharedLinkTests`): each stream's controller converges on a fair share (two iPads at 12 Mbit/s: 6 + 6; iPad and iPhone at 8: 4 + 4). A receiver that decodes only 150 MP/s does not slow its neighbour, but its own controller makes no change while it stalls at 37.7 fps. Whether production has a decode-pressure signal that the simulation leaves out is not checked.

## Measured and rejected

- **Refine encodes from their own thread.** +18 ms p95 on the first frame after stillness and
  live/refine collisions at cap 1.
- **Refine only with headroom (`guard`).** Never fires at 2560 on M2: no gain.
- **Skip refinement while sends are pending (`linkidle`).** Not reliably better on slow links.
- **`DataRateLimits` 1.5× against post-keyframe drops.** No change.
- **Removing `PrioritizeEncodingSpeedOverQuality`.** It takes effect on the fallback encoder.
- **A fixed 1 s keep-warm** (v1). It doesn't help.
- **A keep-warm that stops after a time bound.** Stopped after 30 s of a 45 s idle, it made the first
  frame 3.4 s, against 1.6 s with no keep-warm.
- **Frame rate before raster as it stands.** It breaks the controller's stability bound (row 7).
- From v1: 4:2:2/4:4:4 chroma, AVE instead of rtvc, H.264, `MaxAllowedFrameQP` 32, Lanczos for
  Window view tiles.

## Checked and cleared

- **Encoder recreation:** 300 create/encode/invalidate cycles, +0.7 MB, flat against a control.
- **`MacSender` lifecycle:** 40 admit/lose/stop cycles, none alive afterwards, no growth.
- **Decoder session recreation** on one decoder: 100 cycles, flat.
- **Cancelled dials** (v1): no leak.

## Not covered

- Devices: decode and presentation on iPad and iPhone, Duo, energy on battery.
- M-series Pro and Max (two encode engines).
- App-level runs under loss, jitter and outages: the net-lab shaping framework is written but not built.
- Idle longer than 45 s beyond the keep-warm runs.

## Reproduce

| Area | How |
| --- | --- |
| Encoder | `tools/research/encoder-quality/run-bench.sh <out>`, then `summarize.py <out>` (encoder branch) |
| FPS vs raster | `tools/research/encoder-quality/run-fps-raster.sh <out>` (encoder branch) |
| Admission, refinement, contention | `tools/research/encoder-quality/streamlab/` (encoder branch; see its README) |
| Lifecycle | `MacTests/ResourceLifecycleStressTests.swift` (resource-lifecycle branch) |
| Controller order, shared uplink | `MacTests/AdaptiveFPSBeforeRasterTests.swift`, `AdaptiveSharedLinkTests.swift` (adaptive branch) |
| R-026 and keep-warm | `tools/research/r026-restart-window/run-idle3.sh`, `run-keepwarm.sh`, `run-keepwarm2.sh` (this branch) |
| Dial | `scripts/tailscale/test-libtailscale-patches.sh` (dial branch) |
| Idle refinement | `MacTests/IdleRefinementTests.swift` (idle-refinement branch) |
