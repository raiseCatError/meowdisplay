# net-lab: 2.3 validation runs (2026-12-16)

Only scenarios that check what goes into 2.3. The scripts hold this Mac's
paths (frameworks under /Volumes/XcodeBuilds/tailscale-builds) and ran one at a
time under the shared build lock. None of this measures a device.

| Script | What | Log |
| --- | --- | --- |
| `validate-dial.sh` | Bounded dial (#427): the receiver's node goes away for 20 s or 90 s (closed, as a sleeping device) and returns with the same state; the Mac redials once a second, at most 8 at once (`MEOW_DIALTEST`) | `dial.log` |
| `validate-keepwarm.sh` | Keep Remote Connections Ready (#431, policy from a2ddfefb): first frame after 12 s idle, off and on. DERP with 150 ms each way and 0–50 ms stalls every 250 ms (#427 framework); direct path with 75 ms, 0–20 ms jitter, 1 % loss in bursts of 3 (lab framework) | `keepwarm.log` |
| `validate-keepwarm-direct.sh` | The direct half again, interleaved off/on/off/on, 3 runs each | `keepwarm-direct.log` |
| `build-lab.sh` | The lab framework (direct-path shaping), offline | — |

The stale-frame hold check is streamlab's, not net-lab's: net-lab does not run
MacSender. See `tools/research/encoder-quality/streamlab` on
`research/encoder-quality-bench` (`runs/run-stale-loss.sh`).

## Results

**Bounded dial.** Reconnect is measured from when the receiver is running again
until the first dial that succeeds.

| Outage | With 0005 (#427) | Without (2.3 candidate 5f12e9e4) |
| --- | --- | --- |
| 20 s | 6.2 s; 16 dials failed, each at 10.0 s | 6.8 s; the 8 dials stayed blocked and succeeded on a later SYN |
| 90 s | **2.7 s**; 71 dials failed, each at 10.0 s | **34.6 s**; 8 dials blocked 127 s each, so every slot was full |

In all four runs threads and descriptors went back to their baseline
(threads 17–20 → at most 25–27 → 17–18; descriptors 23 → 22–23), and no dial
was in flight 2–7 s after the reconnect. Goroutines are not visible from the
probe: a blocked dial holds one thread, so threads stand in for them.

**Keep-warm, first frame after 12 s idle (ms):**

| Path | Off | On |
| --- | --- | --- |
| DERP, 150 ms, stalls | 1871, 1878, 1882 | 354, 412, 1559 |
| Direct, 75 ms, 1 % loss, jitter (9 runs each) | median 467 (99–665) | median 475 (102–1006) |

On DERP keep-warm helped in 2 of 3 runs and was never worse. On the lossy
direct path it gave nothing: the medians are equal, and the median of the
2 s after the resume is too (p50 394 vs 370 ms, p95 612 vs 602 ms). Two of
the 9 on-runs resumed slowly (first frame 640 and 1006 ms, 2 s p50 1.1 and
1.3 s), which no off-run did (worst 665 ms and 609 ms). At 9 runs that is not
significant, and it is not ruled out either. A lost keep-warm segment then a
retransmission timeout just before the resume would cause it. That was not
checked.
