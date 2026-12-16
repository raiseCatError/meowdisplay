# streamlab

Device-free experiments on the Mac sender's frame admission, idle refinement and concurrent streams.
It runs real VideoToolbox encodes of the encoder bench's desktop scenes with the production encoder
settings, and models what `MacSender` does around them (see the header of `main.swift`):

- each stream has its own serial queue, like the ScreenCaptureKit sample handler;
- a frame is encoded only below the in-flight cap (Latency 1, Balanced 2, Smoothness 3), otherwise the
  newest frame is held and retried on a timer, as `FrameAdmission` does;
- `--queue-depth 8` bounds delivered-but-unprocessed frames like `SCStreamConfiguration.queueDepth`;
- `--link-kbps` serialises sends over a link of that rate;
- `--refine 1` runs `Mac/IdleRefinement.swift` from `research/idle-refinement` as `MacSender` runs it.

Latency is measured from the frame's capture time, because an encode call that blocks the queue delays
the frames behind it. `--policy` switches on experiments that production does not have: `liveslot`,
`guard`, `completion`, `refinethread`, `linkidle`, `stale`.

## Build

```bash
xcrun swiftc -O -swift-version 5 ../EncoderQualityBench.swift <IdleRefinement.swift> main.swift -o streamlab
```

`IdleRefinement.swift` is `Mac/IdleRefinement.swift` from `research/idle-refinement`.

## Runs and results

The scripts in `runs/` are the exact runs behind `results/`. They use the research scratch paths
of the session that ran them, and each ran alone under the shared heavy-build lock, because concurrent
encodes change every number.

| Run | Question | Result file |
| --- | --- | --- |
| `run-matrix2.sh` | Refinement variants by typing cadence, cap and link; first contention matrix (unbounded queue) | `results/matrix2.log` |
| `run-refine3.sh` | Refinement round 3: 600 ms quiet, 1–2 repeats, refine thread, slow links | `results/refine3.log`, `results/refine3-table.txt` |
| `run-contention3.sh` | Concurrent streams with SCK's queue depth 8 | `results/contention3.log` |
| `run-contention4.sh` | `stale` and `completion` policies under contention | `results/contention4.log` |
| `run-stale-loss.sh` | 2.3 check: does `stale` starve one of two displays when each one's link loses packets? | `results/stale-loss.log` |

`table.py <log>` tabulates the refinement runs.

### Loss model (`--link-loss`, `--loss-stall-ms`)

With `--link-kbps`, each stream sends over its own serialized link (in
`contention` too). `--link-loss PCT` loses a send with that probability. TCP
then retransmits, so the whole link stalls for `--loss-stall-ms` (default 200,
the minimum retransmission timeout) and everything behind the lost send waits.
The losses come from a generator seeded by the stream's name, so every run
gets the same ones. This is a crude model: no congestion window and no partial
loss inside a frame.

### Stale hold under loss (2.3 check)

Two 2560x1600@60 streams (scroll and drag) at 18 Mbit/s each, each on its own
20 Mbit/s link, with 0, 1 and 3 % loss, and cap 2 and cap 1. Also a 2732 and
a 1920 stream at 1 % loss. With `stale`, every stream kept its fps within
0.5 fps of the run without it, and its longest gap between delivered frames
did not change (about 220 ms at 1 and 3 % loss: the 200 ms loss stall plus a
frame). So `stale` does not starve either display under loss. Here the link
is the bottleneck, so `stale` changes p95 little: at cap 2, without loss
scroll 110 → 100 ms and drag 91 → 65 ms; at 1 % loss scroll 200 → 172 ms and
drag 226 → 230 ms.

The conclusions are in `docs/research/PERFORMANCE_ROADMAP_2026-12.md` on
`research/performance-roadmap-2026-12`.
