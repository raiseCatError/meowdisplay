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

`table.py <log>` tabulates the refinement runs.

The conclusions are in `docs/research/PERFORMANCE_ROADMAP_2026-12.md` on
`research/performance-roadmap-2026-12`.
