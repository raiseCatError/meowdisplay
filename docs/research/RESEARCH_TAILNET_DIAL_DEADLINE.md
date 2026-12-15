# Research: a deadline for Built-In Tailscale dials (not in 2.3)

Status: research branch `research/tailnet-dial-deadline`, based on the 2.3 final candidate 5f12e9e4.
It is **not** part of 2.3 and is not proposed for it (owner, 2026-12-15). Source: the 2.3 audit, finding
A-02 (`.engineering/2.3/AUDIT-2026-12-15.md` on `docs/23-audit-2026-12-15`).

## Problem (measured)

libtailscale's `TsnetDial` dials with `context.Background()`. That one context covers two waits: the
wait for the node to reach Running (`tsnet.Server.awaitRunning`), and the TCP connect.

A dial to a peer that the netmap still lists but that no longer answers therefore waits out gVisor's
whole SYN schedule. The schedule is InitialRTO 1 s with 6 retries, so SYNs go out at 0, 1, 3, 7, 15, 31
and 63 s. Measured against testcontrol with the pinned Tailscale v1.106.3:

| Dial | Time |
| --- | ---: |
| to a peer that is listed but gone | 127.0 s ("operation timed out") |
| to a live peer | 2.5 ms |
| to a closed port on a live peer | 0.25 ms |

The apps let at most 8 dials wait at once (`IntegratedTailnet.maxPendingDials`). Things that can stack
up dials to a sleeping Mac:

- `routes(host:)` checks only that a peer is listed, not that it is online.
- A knock's 8 s deadline does not cancel the dial underneath it.
- Recovery retries and network changes each start new dials.

So a sleeping Mac can hold every dial slot for up to two minutes. It fails closed and recovers by
itself, but reconnecting after the Mac wakes can be late.

## Change on this branch

`scripts/tailscale/patches/0005-bounded-dial.patch` gives `TsnetDial` a 10 s bound through
`dialContext()`. The pins record the patch's hash and its marker symbol, `main.dialContext`. The C API
does not change, so the Swift code does not change either.

Why the bound is safe:

- **Connections outlive the context.** In the pinned gVisor,
  `gonet.DialTCPWithBind` watches the context only while connecting. If the context ends first, it
  closes the half-open endpoint. It never stores the context in the `TCPConn` it returns.
- **Why 10 s.** gVisor sends SYNs at 0, 1, 3, 7 and 15 s. 10 s leaves the SYN at 7 s up to 3 s for
  its answer, over DERP too. A 15 s bound would add no SYN that can still be answered, and would hold
  the caller 5 s longer. The apps' own retries (backoff 2, 5, 10, 20, 30 s) then dial afresh.
- **The wait for Running is bounded too.** A node stuck in Starting now fails a dial after 10 s instead
  of holding it. That is also fail-closed.

## Verification (local, 2026-12-15)

Test: `patches/test/meow_dial_test.go`, run through `TsnetDial` itself (cgo wrappers in
`meow_dialtest_hooks.go`), with testcontrol and a local DERP. Results:

- The patch applies to the 0001–0004 tree and reverse-checks, the same way `build-libtailscale.sh`
  applies patches.
- `go vet` is clean.
- With the bound set to 3 s for the test:
  - A dial to a gone peer ended after 3.0019, 3.0015 and 3.0013 s (3 of 3 runs).
  - A connection to a live peer still echoed bytes after the bound had passed.
- The existing 0004 test still passes alongside it.
- Mutation check: with `dialContext` ignoring its bound, the test **FAILS** ("still waits after 13.0 s;
  the bound is 3 s").
- `test-libtailscale-patches.sh` now requires 0005 in the build and requires this test to pass.

Lifecycle and concurrency (`meow_dial_lifecycle_test.go`, `meow_dial_concurrent_test.go`, bound 3 s):

| Case | With 0005 | Without 0005 |
| --- | --- | --- |
| 8 parallel dials to a gone peer | each ended at 3.001–3.002 s, in 3 bursts | wait for gVisor's SYN schedule (63 s+) |
| A live dial right after them | 0.4–2.3 ms | — |
| Sockets and goroutines, burst 1 → 3 | unchanged | — |
| `TsnetClose` while a dial waits | the dial ends 80–146 ms later | 109 ms: closing already cancelled dials |
| The peer comes back 2 s into a dial | connected at 7.004–7.008 s (the SYN at 7 s) | the same, 7.008 s |

So the bound only adds an end for dials to a peer that stays away. Closing the node and a peer coming
back behave exactly as before.

A note on descriptor checks: the first concurrency run counted every open descriptor and saw pipes
drift (9 → 18 over five bursts). Controls with the same waits and no dials (10 → 13), and with
quickly-refused dials (9 → 13), drift the same way. A repeat of the gone-peer arm went 10 → 8. The
nodes open and close pipes in the background, so the test now counts sockets, which are what a dial
creates.

Not done yet:

- A full `build-libtailscale.sh` build of the framework with 0005.
- The whole patch suite under `-race`.
- App-level net-lab runs with a peer that sleeps.

## Before adopting it (after 2.3)

1. Build the framework from the pins with 0005, then run `test-libtailscale-patches.sh` in full, including
   the 10× `TestGetRemoteAddr` loop and the race run.
2. Measure in net-lab: put the Mac's node to sleep, start a few dials, wake it, and record time to
   reconnect with and without 0005.
3. Decide whether a Swift-side companion is worth adding: one dial per host at a time, so repeated dials
   to the same sleeping Mac reuse one slot. Add it only if step 2 shows slots still run out within 10 s.
4. Consider offering the change upstream as a context-taking dial in libtailscale's C API.
