# Adaptive Automatic and the host experiments

Baseline 039ece896cb1669ccee87b4528b6011237672e66. [Draft PR #385](https://github.com/raiseCatError/meowdisplay/pull/385) contains `aefe711610c74f58551de7a4134d54f5739cbda7` on `codex/23-adaptive-feedback`. All new traces use synthetic inputs. The committed #123 lab fixture and golden report are synthetic. There is no newly collected physical trace. Host test execution establishes controller decisions. It does not measure glass-to-glass latency, device energy or field congestion.

## Production paths and invariants

| Stage | Source and behavior |
| --- | --- |
| Mode and capabilities | StreamingModePolicy, StreamingFPSPolicy, RefreshNegotiation and AdaptiveStreamingPlanner resolve Automatic/Custom, receiver/source caps, codec and decode ceiling. Adaptive Automatic Beta is off by default. Use Less Data can still apply its static plan. Custom bypasses adaptive control. A receiver without negotiated adaptive telemetry gets the legacy fixed policy. |
| Admission and measurement | MacSender.offerLatestFrame applies its rate gate before encode/send backpressure. MacSenderPipelineState keeps separate video encode, video send and audio send counts. The default send cap is three. Each ping window drains classified enc/net drops. Source cadence comes from captures, encoded FPS is estimated from completed sends, and mean encode latency is measured from submit to output. Pending-send depth itself is a diagnostic; the controller sees the fraction rejected, not the queue size history. |
| Receiver evidence | Optional stats include deliveredFps at presentation hand-off, RTT, jitter, thermal, power and Metal decode p95 where available. The default display-layer receiver has no actual presentation lateness or decode p95. The builder can consume optional decode/enqueue/presentation-age keys when supplied. Official receivers do not populate all of them. The controller does not have packet-level loss, a direct bandwidth measurement, or live Window Mode pane counts. The plant's ground truth is not a control input. |
| Decision | AdaptiveStreamingController.ingest validates generation, route and window, applies policy/thermal clamps, classifies, then confirms a downshift, holds, probes or reverts. Network pressure prefers bitrate. Encoder/decoder overload can lower raster. Serious/critical thermal clamps FPS; critical also caps raster. Quiet sources freeze healthy credit. A non-severe downshift takes two windows, a healthy upshift five plus dwell, and a probe needs confirmation. Stale telemetry holds at 6 s, discards streaks at 15 s, and falls back at 30 s of active transmission. A still screen pauses the loss clock. |
| Application | One AdaptiveStreamingCoordinator per sender. AdaptiveStreamingPlanner selects live FPS update, encoder rebuild or capture restart; actual raster changes respect equivalent sizes and restart arbitration. Per-receiver rate limits, the data-policy dwell, stale-callback rejection and lock-screen/geometry deferrals are separate from the plant simulation. Window Mode keeps its fixed canvas. |

## Defects, controls and trade-offs

1. **Network stalls misattributed to encode.** At 60 FPS, two 2 s windows each have 120 captured, 14 rejected at the send gate and 106 successful sends. The encoder takes 4 ms and drops no frames. Baseline selects overloadRasterDown, a capture restart, at 4 s. The gate accounts for the entire apparent encode deficit. Count that fraction when inferring encoder shortage from completions. The candidate selects networkBitrateDown at 4 s, changing only bitrate (18 to 15 Mbps), and retains native raster. Both paths involve encoder work. The corrected decision avoids a capture restart and trades bitrate for continuity. Explicit encoder drops and high latency retain priority. With 6 network drops and 90 sends, an unexplained deficit remains and is still attributed to the encoder. No threshold changed.
2. **Prior thermal data survived reset.** After a critical receiver, normal policy restarted at 0.75 raster / 18 Mbps / 30 FPS, and saver at 0.75 / 6 / 30, even when the new receiver and sender were cool. Clear sample-derived clamps on reset, keep data policy, and supply current thermal/power observations when available. A cool reconnect starts at 1.0 / 18 / 60 or saver 0.75 / 6 / 60. A critical sender with no new receiver stats retains its 0.75 / 30 protection. Fresh receiver telemetry can immediately clamp again. An unknown receiver has the normal initial policy until its first report.

The first fix attempt suppressed the encode inference whenever network loss crossed 5%, and initial reset always assumed nominal. A separate read-only review found that these masked mixed pressure and raised a still-hot sender. Both review findings reproduced on the first patch (one mixed-cause assertion and two reconnect assertions). The revised implementation accounts for only the missing frames the gate can explain and passes the sender's fresh readings. The focused host run passed 45 tests. At baseline the original two new tests failed seven assertions. Production tests use the real sample builder and injected time.

## Deterministic comparison

Run from the mission worktree with the source worktree as an argument:

    t7run bash .engineering/2.3/tools/adaptive-session7.sh ../23-adaptive-feedback

For a baseline use a clean source worktree at 039ece89; the same adaptive source files in 23-perf-quic2 at d2102a14 also reproduce the baseline. The tool compiles real production sources and the existing simulation. The standard test suite uses all 14 scenarios and multiple seeds plus two isolated receivers. Extended cases use its default seed, 2 s windows and 300 s. The gradual and fluctuating disturbances run from 80 to 180 s. Times below are the start of the next window at the new point.

| Synthetic condition | Baseline | Revised |
| --- | --- | --- |
| Gradual 22 to 8 Mbps | First change 124 s; last full restoration 298 s; 118 s below initial after capacity returns; 297 modeled send drops; 14 changes, 6 raster restarts, 1 flip; 58.3 unique FPS | First change 122 s; restoration 276 s; 96 s below initial; 129 drops; 10 changes, 0 raster restarts, 3 flips; 59.1 unique FPS |
| Sudden 8 Mbps collapse | Change at 82 s, restored at 246 s (66 s after recovery); 396 drops, 12 changes, 0 raster restarts, 5 flips | Same |
| Alternating 8/32 Mbps | Change at 82 s, restored at 262 s; 430 drops, 12 changes, 0 raster restarts, 5 flips | Same |
| One marginal loss window / isolated 10 Mbps bursts | 16 / 274 modeled drops over each run; neither causes a quality change | Same |
| Rising RTT with full delivery | 60 unique FPS, zero drops and changes | Same |
| Jitter without sustained congestion | 48.9 presented unique FPS in the plant; zero send drops, zero controller changes. Hand-off telemetry cannot see the plant's late presentations. | Same |
| Thermal ramp | First change at 154 s; 9 changes, 5 raster restarts, 1 flip; 52.5 modeled unique FPS | Same |
| 6 MB keyframe among 40 KB frames, 60 FPS on modeled serial 4 MB/s link | Production send gate with synthetic completion timing. Peak outstanding 3, 87 rejected frames, pending 1 before migration and 0 after. A stale completion is ignored. | Admission code unchanged |

The gradual trace spends less time below its initial quality after capacity returns, with two additional direction flips. The fixed 300 s comparison table stays unchanged on the standard traces. Existing controller tests cover thermal recovery, probes, oscillation bounds, missing telemetry and manual/legacy bypass; coordinator tests exercise applied restarts and reconfiguration. The simulator counts requested changes. Real encoder rebuild counts and display latency require the application measurements below.

## Physical calibration

On the same sender and receiver compare fixed and adaptive streams using the #123 Performance Lab workload and recorded link conditions. Supply matched frame IDs for capture/submit/network/decode/present. Record presenter timestamps (where available), jitter, pending sends/encodes, actual rebuilds and raster restarts. Repeat jitter-only, gradual congestion, still-to-motion, multiple panes and thermal ramps with independent sender and receiver temperature/power measurements. Determine whether poor presentation follows link jitter or the display pipeline before changing classification. Compare readability, recovery, energy and flicker across repeated trials. Stage latency until presentation and battery effects remain open.
