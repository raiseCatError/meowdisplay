# R-026: the restart window is the cause (research, 2026-12-15)

R-026 is the slow resume of a Built-In Tailscale stream after the screen has been still. This folder
tests whether gVisor's restart window causes it. The restart window (RFC 5681 section 4.1) cuts a TCP
sender's congestion window back to its initial 10 segments after it has sent nothing for longer than
one RTO. The tests compare that with keep-warm traffic at several intervals. Nothing here is in 2.3.

## Set-up

The harness is `idle_test.go` from the 2.3 audit, unchanged:
- two tsnet nodes over testcontrol, DERP only, over a shaped link (6 Mbit/s, 150 ms each way, 96 KB
  queue);
- a 30 fps stream of 12 KB frames with a receipt window of 8 frames, as the apps use;
- 12 s of idle, then the stream resumes.

`gvisor-no-restart-window.patch` changes a scratch copy of the pinned gVisor, wired in with a `replace`
in a scratch `go.mod`. When `MEOW_NO_CWND_RESTART=1`, the reset in `sender.sendData` is skipped, so the
same binary runs both arms. `run-idle3.sh` runs every arm 3 times. Its output is `idle-run3.log`.

## Results (3 repetitions each)

| Arm | First frame after resume | First 2 s p50 | Frames in first 2 s | p95 after 5 s |
| --- | --: | --: | --: | --: |
| idle 12 s (2.3 behaviour) | 1588–1598 ms | 2054–2065 ms | 10 | 333–340 ms |
| no restart window | 407–974 ms | 331–341 ms | 18–24 | 347, **905, 894** ms |
| keep-warm every 100 ms | 419–978 ms | 334–337 ms | 17–24 | 332–349 ms |
| keep-warm every 250 ms | 418–965 ms | 332–339 ms | 17–24 | 348–421 ms |
| keep-warm every 1 s | 1570–1577 ms | 2028–2036 ms | 10 | 331–339 ms |
| LAN link (2 ms, 100 Mbit/s), idle | 31–38 ms | 7 ms | 60 | 9 ms |
| LAN link, no restart window | 12–23 ms | 7 ms | 60 | 9–11 ms |

## What it shows

- **Cause, proven.** With the restart window skipped and no traffic sent while idle, the resume is as
  good as with keep-warm every 100 ms: first-2 s p50 about 335 ms instead of about 2060 ms.
- **A keep-warm works only below the RTO.** Every 1 s does nothing. Every 250 ms works on this 300 ms
  RTT, but it would not on a LAN, where the RTO is the 200 ms minimum.
- **Removing the restart window has the risk the RFC names.** In 2 of 3 runs, the full old window was
  sent at once into the 96 KB queue, and p95 latency later in the resume rose to about 900 ms. The
  resume itself was good in every run.
- **LAN paths are not affected.** At 2 ms RTT the window recovers in milliseconds.
- About 970 ms appears as a first-frame value in every arm that fixes the resume, including keep-warm.
  It is not the restart window. Not investigated further.

## Options, ranked

1. **Adaptive keep-warm in the app.** Send it only on Built-In Tailscale or remote paths, only for a
   bounded time after the last frame (for example 30 s), and at about half the measured RTO. The cost is
   one 12-byte write per interval for at most 30 s; no dependency changes. It needs the RTT, which the
   receipt window already measures.
2. **A gentler restart window in gVisor**, for example halve the window instead of resetting it to 10
   segments. This would need a patch to a dependency, which the build does not do today: the patches
   cover libtailscale only. Untested here.
3. **No restart window.** Proven to fix the resume, but it caused the later spikes above. Not
   recommended.

## Two more probes on the same harness

The scripts expect the scratch module the harness was run from: a `go.mod` with a `replace` of
gVisor by a patched copy. Paths are at the top of each script. Edit `E` and `W` to rerun.

- **Idle traffic** (`idle_traffic_test.go`, `run-idle-traffic.sh`, `idle-traffic.log`). A session held
  open and silent for 120 s over DERP. A counting proxy in front of DERP measured 216 B/s in all. Both
  nodes and the DERP server used 0.27 % of one core together. This is the baseline a keep-warm would
  add to.
- **UDP between tsnet nodes** (`udp_test.go`, `run-udp.sh`, `udp.log`). `tsnet.Dial("udp")` to a
  `ListenPacket` on the peer: 500 echoes of 1200 B, none lost.

  | Path | UDP p50 / p95 | TCP p50 / p95 |
  | --- | --: | --: |
  | direct | 0.07 / 0.16 ms | 0.08 / 0.09 ms |
  | DERP | 0.11 / 0.18 ms | 0.11 / 0.14 ms |

  Both nodes run in one process, so the timings only show that the path works without overhead. They
  say nothing about the WAN. QUIC would still need a datagram path through libtailscale's C API,
  which today bridges every connection through a SOCK_STREAM socketpair.

## Keep-warm strategies (2026-12-16)

`idle_test.go` gained `KEEPWARM_MODE`: `fixed` (every `KEEPWARM_MS`), `rto` (`KEEPWARM_RTO_FACTOR` × the
RTO estimated from receipts, nothing below `KEEPWARM_SKIP_RTT_MS` of smoothed RTT), and `receiver` (the
receiver writes every `KEEPWARM_MS`). `KEEPWARM_FOR_S` stops it after that long. Each run also prints
wire bytes, socket reads and CPU while idle. `run-keepwarm.sh` (12 s idle, `keepwarm.log`) and
`run-keepwarm2.sh` (45 s idle, `keepwarm2.log`) each ran every variant 3 times.

First frame after the idle period (ms, 3 runs):

| Path | Idle | None | Keep-warm |
| --- | --- | --- | --- |
| WAN, DERP, srtt ~630 ms | 12 s | 1648 / 1592 / 1588 | fixed 100 ms: 418 / 969 / 417; 0.8×RTO: 977 / 417 / 416; receiver 100 ms: 425 / 972 / 412 |
| WAN | 45 s | 1601 / 1635 / 1684 | fixed 100 ms the whole time: 409 / 417 / 980; 0.5×RTO for the first 30 s only: 3459 / 3420 / 3404 |
| Mid, srtt ~240 ms | 12 s | 575 / 600 / 596 | 0.5×RTO (~120 ms): 216 / 220 / 220 |
| Mid | 45 s | 587 / 587 / 597 | 0.5×RTO: 213 / 217 / 372 |
| LAN, srtt ~13 ms | 12 s | 46 / 32 / 33 | skipped below 20 ms srtt (0 sent): 33 / 36 / 32 |

Traffic in either direction resets the restart window. A keep-warm must run until the stream resumes:
stopping it partway was worse than never starting. CPU is for this process, which hosts both nodes:
0.4–0.8 % idle, 1.2–1.6 % at 0.8×RTO on WAN, 2.5–3.6 % at 100–120 ms. Idle wire bytes vary too much
between runs (the previous stream's tail drains into the idle window) to give a per-keep-warm cost.
