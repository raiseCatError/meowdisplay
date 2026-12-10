# Session 9 checkpoint: physical-device QA (10 December, resumed after the usage limit)

Read SESSION-9-HANDOFF.md first for what existed before this resume. Not merged, not published.

## Builds and installs
- 9000112: Mac sender + iPhone app/UI runner from `codex/23-session9-qa` 5d7ba283. Verified (team
  CZ8BW9J896, codesign strict, runner signed with the team wildcard profile, no
  -allowProvisioningUpdates). Copy kept at /Volumes/XcodeBuilds/QA/9000112.
- Installed in place: Mac sender 9000112 (receiver app stays 9000111), iPhone 9000112, then iPhone
  9000113 (from 2ec496ca: route probe + UI test fix; Mac sources unchanged, so the Mac stays 9000112).
  Build folder /Volumes/XcodeBuilds/DerivedData/s9-qa (qa/PROVENANCE.txt records the mix).
- Rollbacks (chmod 700; the phone-data copies hold the built-in Tailscale node key, private):
  /Volumes/XcodeBuilds/QA/rollback-9000111 (Mac sender 9000111 + phone data),
  /Volumes/XcodeBuilds/QA/rollback-9000112 (phone data), /Volumes/XcodeBuilds/QA/9000111 (all 9000111 apps).

## Harness fixes found by the first real runs (feat/23-device-qa daa6b793)
1. devicectl lists the phone unavailable for a while after an install: `run` declared BLOCKED at
   once. Now waits up to 120 s.
2. The IPv6 redaction pattern ate the `[hh:mm:ss.mmm]` log stamps, so every latency summary was
   None. The stamp is now kept; fps comes from `vtOK` (frames encoded that second; `frames=` is a
   running total).
3. The phone restores its last workspace (here two panes, controls faded). The Settings element's
   accessibility frame is the whole screen, so `tap()` landed between panes and Settings never
   opened. The route is now read from a Debug-only probe `qaActualRoute` (feat/23-route-test-policy
   8ab1537d, inert unless MEOW_ROUTE_POLICY is set); the session ends by quitting the app.
4. The Mac autopilot reports Performance Lab `finished` even when the session died after trial 1.
   The harness now requires every trial's `measuring-N` phase and a session that outlived the run.

## Evidence so far (9000112 Mac, first smoke attempt)
- Built-in Tailscale is genuinely used with the phone on Wi-Fi: Mac log
  `routePolicy: requested=builtin actual=Remote node=true`, protocol tcp (the node carries TCP only).
  LAN case: `requested=local actual=LAN node=false`, QUIC.
- #388 window on healthy paths at 0.1-0.6 Mbit/s (frame counter): receipt p50 20-127 ms, p95 95-345 ms
  against a 6 ms base on BOTH LAN/QUIC and built-in/TCP. Balanced holds 2-58 captures a second:
  encoded fps 23-57 instead of 60. The window is route-independent. Receipts are sent at reassembly
  (before decode) via the receiver's `queue`, so the jitter is Wi-Fi (phone power save) plus that
  queue's wait. Demonstrated regression; measure per priority before choosing a fix.
- When the phone app died, receipts stopped; after 5 s the window turned off and frames flowed at
  ~31 fps into the dead connection: the silence hand-back mechanism behaves as the code reads.

## Receipt-silence fix (prepared, not yet measured on device)
Branch `fix/23-receipt-silence` off fix/23-video-delivery-window (#388), worktree
/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-s9-silence (uncommitted until unit tests run):
once a receipt arrives on a transport the window stays in charge until reset (new transport);
silence keeps holding with the 500 ms probes. Older receivers never establish receipts, so they
keep the legacy gate. Tests: testSilenceAfterReceiptsKeepsHoldingWithProbes,
testAnOlderReceiverNeverHolds, testAnOutageDoesNotRefillTheHiddenBuffer (simulation compares the
old 5 s hand-back); PROTOCOL.md 8.3 updated.

## Review notes (route policy, QA hooks)
- Every enforcement point and hook is inside `#if DEBUG`; Release paths are semantically unchanged
  (`nodeAllowed = true`, `advertisesMediaLocally = true`). The policy only refuses; TLS pinning
  and pairing still decide identity.
- Debug-only gap: QUIC inbound connections get no pre-adoption route check (TCP/TLS do); the
  live-path check still cuts them. Low risk (test builds, Bonjour off under remote policies).
- Shaper wraps only TailnetRelay (built-in path); stalls pace the Mac to phone direction only.
- PR 391 mac-tests failure: IntegratedTailnetTests peer-naming race, which
  fix/23-tailnet-peer-record-first (17184cc5, no PR yet) targets.
