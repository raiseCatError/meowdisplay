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

`scripts/tailscale/patches/0005-bounded-dial.patch` gives `TsnetDial` a 15 s bound through
`dialContext()`. The pins record the patch's hash and its marker symbol, `main.dialContext`. The C API
does not change, so the Swift code does not change either.

Why the bound is safe:

- **Connections outlive the context.** In the pinned gVisor,
  `gonet.DialTCPWithBind` watches the context only while connecting. If the context ends first, it
  closes the half-open endpoint. It never stores the context in the `TCPConn` it returns.
- **Why 15 s.** 15 s covers the SYNs at 0, 1, 3 and 7 s, which is plenty for a peer reached first
  through DERP. The apps' own retries (backoff 2, 5, 10, 20, 30 s) start the next attempt anyway.
- **The wait for Running is bounded too.** A node stuck in Starting now fails a dial after 15 s instead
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
   to the same sleeping Mac reuse one slot. Add it only if step 2 shows slots still run out within 15 s.
4. Consider offering the change upstream as a context-taking dial in libtailscale's C API.
