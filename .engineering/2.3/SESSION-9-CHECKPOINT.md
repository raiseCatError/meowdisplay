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

## Receipt-silence fix (unit-tested; device measurement in progress)
Branch `fix/23-receipt-silence` (1b31f33b, pushed) off fix/23-video-delivery-window (#388), worktree
/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-s9-silence. 177 focused Mac tests pass (incl. the
Performance Lab catalog test). Behaviour:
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

## State at 21:25
- Smoke PASS on 9000113 (/Volumes/XcodeBuilds/QA/results/9000113-smoke): LAN quic 36 fps 0.2 Mbit/s
  receipt p50 9 / p95 175 ms; built-in tcp 45 fps 2.1 Mbit/s receipt p50 14 / p95 120 ms.
  Both ends agreed on the route.
- 9000114 (32d7bc9d = session9-qa + harness + silence fix) built, copy /Volumes/XcodeBuilds/QA/9000114.
  iPhone has 9000114; the Mac deliberately stays 9000112 (unfixed) for the latency baseline:
  /Volumes/XcodeBuilds/QA/results/mac9000112-latency. Next: install Mac 9000114
  (`meowqa install --qa /Volumes/XcodeBuilds/QA/9000114 --rollback .../rollback-mac9000112 --mac`)
  and rerun stall, receipt-gap and the three healthy priorities into results/mac9000114-latency.
- Performance Lab trials were `incomplete: noReceiverSummary` before 9000114: the phone's
  diagnostics were off. The QA UI test now passes `-streamDiagnosticsEnabled YES` (argument
  domain, not saved). The catalog lacked `fixture.draw_interval_ms`, so `perf_lab report` refused
  every real fixture bundle: fixed on feat/23-device-qa.
- Harness has `uitest` cases (live and demo suites) and regression/comprehensive suites; not yet run.
- Draft PRs: #393 route policy (base feature/23-embedded-tailscale), #394 device QA
  (base codex/23-session8-qa). Codex reviewer out of quota until 12 December; do not retry before.
- Static check: no QA/route-policy symbol is reachable outside `#if DEBUG` (Mac, Shared, iOS,
  MacReceiver). A Release binary `strings` check was not run.

## Paused at 21:42 (owner needed the iPhone)
- Baseline latency suite on Mac 9000112 (unfixed #388), results/mac9000112-latency:
  builtin-latency PASS (receiver arrivals 30-47 fps, fixture 59.8; window holds 8/s median, ~20% of
  the ~40 admitted frames/s, receipt p95 97 ms vs base 7 ms), builtin-balanced PASS (holds ~0/s),
  builtin-smoothness PASS. builtin-8m-latency and builtin-8m-balanced FAILED while the owner was
  using or stopping the phone: invalid, rerun with --rerun. Not run: 8m-smoothness, step, stall,
  receipt-gap.
- Capture admits only ~40-45 frames/s of a 60 fps fixture on this Mac: most of the fps shortfall
  is upstream of #388. Latency priority's 40 ms slack against Wi-Fi receipt jitter costs ~20% of
  frames with no latency benefit; Balanced is unaffected. Owner decision, not changed.
- Resume: phone unlocked, Auto-Lock off, then
  `meowqa run --suite latency --rerun --cases builtin-8m-latency,builtin-8m-balanced,builtin-8m-smoothness,builtin-step-balanced,builtin-stall-balanced,builtin-receipt-gap-balanced --out /Volumes/XcodeBuilds/QA/results/mac9000112-latency`
  (xctestrun under /Volumes/XcodeBuilds/DerivedData/s9-qa/iphone/Build/Products), then install
  Mac 9000114 and rerun stall, receipt-gap and the three healthy priorities into
  results/mac9000114-latency; then the live and demo suites.
- Debug-only gap left open: QUIC inbound has no pre-adoption route check (live-path check cuts it).
- Devices now: Mac sender 9000112 (normal settings), Mac receiver 9000111, iPhone 9000114.

## Resumed 21:55-22:40: defect verdict (draft PR #395)
- Devices now: Mac sender 9000114 (fixed, normal settings), Mac receiver 9000111, iPhone 9000114.
  Rollbacks: rollback-mac9000112, rollback-mac9000114 (Mac apps), QA/9000112 and QA/9000114 (full sets).
- Baseline, Mac 9000112 (results/mac9000112-latency): builtin-8m-latency PASS, 8m-balanced PASS,
  stall PASS, receipt-gap PASS, stall-high-motion PASS. Not run: 8m-smoothness, step (cut for time).
- Fixed, Mac 9000114 (results/mac9000114-latency): stall, receipt-gap, balanced,
  stall-high-motion all PASS.
- Silence analysis (scratch silence.py logic, frames encoded after 5 s without receipts):
  stall 47,12 -> 2,2; high-motion stall 33,46 -> 2,5; receipt gap 104 -> 14. Worst receipt after
  recovery, high motion: 1001 -> 604 ms. Defect confirmed on hardware, fix confirmed; harm small here
  because (a) an 8 s stall ends the session about 6 s in (liveness `reconnectScheduled`, the same on
  both builds, pre-existing) and the new transport resets the window, (b) even mirror.high-motion
  streamed ~0.13 Mbit/s: the phone restored a two-pane workspace (panes=2), so the fixture was not
  full screen. Harness gap: the QA UI test does not force single-pane Mirror.
- Fps across runs is noisy because capture admits 36-59 frames/s run to run (thermal, layout);
  compare window holds, not fps.
- Not run this session: live and demo suites (implemented, `--suite live` about 30-40 min; demo
  is largely covered by hosted CI DuoUITests). Owner preferred the phone over GitHub but wants
  shorter runs: use `--cases` and skip tuning cases.
