# Research: encoder quality, size and latency on desktop content (2026-12-15)

Research branch `research/encoder-quality-bench`, based on the 2.3 final candidate 5f12e9e4. Nothing
here is in 2.3. Related issues: #123 (quality metrics in the performance lab) and #138 (Window view
softness).

## Method

`tools/research/encoder-quality/EncoderQualityBench.swift` encodes deterministic desktop scenes with
the sender's VideoToolbox settings, property for property as `MacSenderVideoEncoder.create` sets them.
It then decodes every frame and compares it with its exact source.

Scenes, drawn at 2560x1600 (other sizes: `--size`):

| Scene | What it shows |
| --- | --- |
| `static` | A desktop (wallpaper, menu bar, Xcode-dark code editor, document with a small-text sidebar, dock) that does not change: one keyframe, then nothing, as ScreenCaptureKit delivers. |
| `type` | One character appears 10 times a second. |
| `scroll` | The code editor scrolls 600 px/s for 1 s. |
| `drag` | The document window moves 720 px left and 300 px down in 1 s. |
| `video` | A 1280x720 player shows a panning, zooming photo-like texture for 1.5 s. |
| `pan` | The whole screen pans across that texture for 1 s (worst case). |

Every scene ends with 8 re-encodes of its last frame, which is what idle refinement would send.

Metrics, against the source in 4:4:4 BT.709:
- PSNR-Y, and SSIM-Y on 8x8 blocks;
- **edge PSNR**: Y and CbCr only on source pixels with a strong gradient, which are text strokes, UI
  lines and shape borders;
- bytes per frame, and encode latency from submit to output callback.

Frames are paced at 60 fps, or 10 fps for typing. The bench is deterministic: a variant whose only
setting the encoder refused (`aq0`) matched the baseline to 3 decimals. So differences between
variants are not noise; latency varies by about 0.2 ms.

Run it with `run-bench.sh <out dir>` and summarize with `summarize.py <out dir>`. The results of these
runs are in `results/2026-12-15/`. Machine: M2 (base), 8 GB, macOS 27, Xcode 27.1.

## Findings

### 1. Two of the sender's encoder settings do nothing (proven)

With low-latency rate control, VideoToolbox selects `com.apple.videotoolbox.videoencoder.hevc.rtvc`
(`h264.rtvc` for H.264), not the AVE encoder `ave.hevc`. rtvc refuses
`kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality` and `MaxFrameDelayCount` with -12900
(not supported), and the sender ignores the status. It also refuses `SpatialAdaptiveQPLevel`, and
reports no `UsingHardwareAcceleratedVideoEncoder` property.
- rtvc is the right choice. Without low-latency rate control, AVE with the speed flag (what the code
  asks for) is about 3 dB worse in luma on every scene. AVE without the speed flag matches rtvc in
  quality, but has higher p95 latency.
- **Cost of fixing:** remove the two calls, or log the refused status once. No change in behaviour.

### 2. A still screen keeps the quality of its keyframe (proven, the largest gain)

ScreenCaptureKit sends no frames while nothing changes. A screen shown by a keyframe alone (after a
connect, or the reconnect replay) stays at that keyframe's quality.

| 2560x1600, 18 Mbit/s | Edge PSNR-Y | Cost |
| --- | --: | --: |
| Keyframe alone (`static`, today) | 32.4 dB | 235 KB keyframe |
| + 1 re-encode | 33.4 dB | +19 KB |
| + 4 re-encodes | 36.7 dB | +106 KB |
| + 8 re-encodes | **38.6 dB** | +170 KB |
| After 3 s of typing, for comparison | 43.5 dB | — |

- At 1920x1200: 37.2 → 42.9 dB. At 10 Mbit/s: 27.5 → 32.7 dB.
- After a video stops: 34.2 → 39.8 dB (+308 KB). After a full-screen pan: 38.7 → 41.3 dB.
- After scrolling, dragging or typing, the last frame has already converged (43.3–43.5 dB), and 8
  re-encodes cost 13–21 KB in all.

**Experimental implementation:** `research/idle-refinement`. Once the screen has been still for
150 ms, the sender re-encodes the last frame up to 8 times at the encoder's frame interval, through the
drop replay's path, and only while it can send. It is off by default (`experimentIdleRefinement`) and
has focused tests.

### 3. At the same bandwidth, lowering raster costs far more than lowering bitrate (proven for these scenes)

Edge PSNR-Y, motion average (all frames at full size; the 0.75 raster is scaled back up by
VideoToolbox):

| Scene | Full raster, 6 Mbit/s | 0.75 raster, 6 Mbit/s | 0.75 raster, 18 Mbit/s |
| --- | --: | --: | --: |
| scroll | 35.9 | 21.3 | 21.7 |
| drag | 33.8 | 21.2 | 21.7 |
| video | 27.1 | 22.7 | 23.5 |
| pan | 27.4 | 23.2 | 25.2 |

- Scaling text down and back up loses more than compression does at any bitrate in the ladder.
- 0.75 raster at 18 Mbit/s is no better than at 6 Mbit/s: the loss is the resampling, not the
  compression.
- The adaptive controller lowers bitrate first, down to 0.02 bits per pixel (about 4.9 Mbit/s here),
  so it agrees with this result above that floor.
- **Below the floor (3 and 4 Mbit/s), full raster is still sharper**, also than 0.75 raster at 18 Mbit/s
  (scroll edge Y 30.2 dB at 3 Mbit/s, against 21.7). But at full raster rtvc then drops 13–14 of 60
  moving frames, and 26 of 90 in `video`; the 0.75 raster drops none.
- So the floor is justified by smoothness, not sharpness. **Hypothesis:** at the floor, 30 fps at full
  raster could keep text sharp without the drops. Untested; the controller tries fps above 60 first,
  then raster.
- **Caveat:** the receiver scales with Metal, not VideoToolbox, and PSNR punishes blur hard. Legibility
  should be checked on a device before changing the floor.

### 4. 2732x2048 at 60 fps saturates the M2's low-latency encoder (proven on base M2)

| Size | Encode p50 while moving | Encode p95, worst scene |
| --- | --: | --: |
| 1920x1200 | 6.3 ms | 8.2 ms |
| 2560x1600 | 10.4 ms | 12.0 ms |
| 2732x2048 (12.9-inch iPad Pro) | 16.2 ms | 69 ms |

- 16.2 ms is the whole 16.7 ms frame interval. Any frame that costs more queues behind it: re-encodes
  and keyframes reach 70–99 ms.
- M2 Pro and M2 Max have a second encode engine and may differ; they were not tested.
- **Hypothesis to test:** at this size, raster 0.875 or 50 fps on base-M2 Macs keeps latency flat.

### 5. Chroma: 4:2:0 is the limit, not the encoder (proven)

- The 4:2:0 round trip alone, with no encoding, limits edge PSNR-CbCr to 35.6 dB on the desktop
  scenes. The encoder reaches 35.2–35.4 dB, within 0.4 dB of that limit.
- 4:2:2 would raise the limit to 37.9 dB. rtvc accepts the HEVC Main 4:2:2 10 profile, but in this
  bench it lowered edge chroma by 1.6–2.2 dB and raised latency. VideoToolbox has no HEVC 4:4:4
  profile.
- **No gain available here.** Coloured text is as good as 4:2:0 allows.

### 6. Low bitrates drop frames after a keyframe (proven)

At 6 Mbit/s, rtvc dropped frames 1, 3, 5 and 7 of every scene, paying back the keyframe's bits. That
is half the frame rate for about 130 ms after each keyframe. At 10 and 18 Mbit/s nothing was dropped.
This matters for the reconnect keyframe on a constrained link.

### Also measured, no change suggested

- **H.264 (rtvc).** Sharper text after scrolling (45.6 vs 43.3 dB), but it uses 9.5 vs 5.2 Mbit/s to get
  there, and it is worse on keyframes, video and pans. HEVC stays the right default.
- **MaxAllowedFrameQP 32.** It is accepted, but it changes nothing at 18 Mbit/s.

### 7. Window view tile scaling (#138): no clear gain (measured)

`WindowScaleBench.swift` draws a text window (code editor and document) at 2x, then scales it into a
smaller tile in two ways: the compositor's path (`CIImage.transformed(by:)`, bilinear) and
`CILanczosScaleTransform`. It compares both with an exact area-average downscale of the same source.
There is no encoding. Results: `results/2026-12-15/window-scale.md`.

- At 0.5 and 0.25, Core Image already matches the area average (60 dB).
- At other factors, bilinear skips source pixels: 24–37 dB from the area average, worse the further
  the factor falls below 1.
- Lanczos is not consistently closer: +0.7 and +2.4 dB at 0.3 and 0.4, but −0.6 to −10 dB at
  0.625–0.875. It is a sharper filter with ringing, not an area average.
- Two `transformed(by:)` calls in a row do not stage a downscale: Core Image folds them into one
  transform. A staged downscale would need an intermediate render.
- GPU time for one 1600x1120 window: 0.3–1.2 ms bilinear, 0.5–1.6 ms Lanczos.

Whether an area-average downscale would read sharper in a tile is a perceptual question. PSNR against
one chosen ideal filter cannot settle it. **Next step, if #138 is picked up:** compare bilinear and an
area-average (box) downscale side by side on the iPad at 0.6–0.8.
