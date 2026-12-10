# Session 10: testing without the owner's iPhone (2026-12-10)

Owner: the device harness takes the personal iPhone for too long. Reserve it for hardware questions.

## Architecture chosen
1. net-lab (`tools/net-lab`, `docs/testing/net-lab.md`, on feat/23-device-qa 228f4650): the Session 8
   scratch harness promoted into the repo. Real libtailscale nodes, local testcontrol plus DERP plus
   STUN, opt-in shaper in `scripts/tailscale/interop/control/shaper.go` (rate, delay, queue,
   `/meow/pause` outages, `MEOW_SHAPE_JITTER` radio sleeps). Production VideoDeliveryWindow and
   StreamingPriority from the ref under test; Tailscale files from `NETLAB_TAILNET_REF`; no
   hand-copied production code (one line patched at build, asserted). Offline (GOPROXY=off).
   Inputs on this Mac: framework in DerivedData/s9-qa/qa/MeowDisplay Dev.app; Go
   /Volumes/T7Tmp/ai-dev/toolchains/go1.27.4; module cache scratch/23-mission/tailscale/gopath.
   Results: scratch/23-mission/s10-netlab/{outage,jitter}.txt.
2. MacTests for protocol, route policy and window state (unchanged, CI).
3. Hosted simulator Demo UI tests for iOS UI (unchanged; extending to live sessions needs a
   capture-free test sender and automated pairing: not built).
4. iPhone: `smoke` plus a few named cases, announced, minutes not hours.

## Rejected or deferred
- Mac sender plus Mac receiver on one Mac: the receiver uses `TrustStore.receiverRole` (real
  keychain identity), advertises Bonjour and runs pairing listeners on start; real pairing would
  change production trust state; Mirror would capture itself. Needs injectable identity and
  advertising off before it is safe. Deferred.
- In-process MacSender to StreamReceiver test: possible seam (`offerLatestFrame`), same blockers on
  the receiver side. Deferred.
- Device farms (AWS Device Farm, BrowserStack): run XCUITest on real iPhones, but they cannot reach
  a sender on this Mac over LAN, Bonjour or QUIC without exposing the Mac or tailnet; upload of
  private builds. Pricing not checked. Not recommended now.

## Results without the phone
- Receipt silence, 8 s outage, 6 Mbit/s offered, Balanced, median age per 2 s after the outage:
  #388 8469, 5390, 6315 ms then normal; #395 8058, 320, 259 ms. Confirms the defect and the fix at
  real bitrate (the phone test reached 0.13 Mbit/s).
- Latency priority under radio sleeps (400:30:110): slack 40 holds 29-32% (41-43 fps), p95 90-91 ms;
  Balanced 12% p95 98; Smoothness 3% p95 113; legacy 0% p95 200. Local experiment refs
  lab/latency-slack-60/80 (not pushed): slack 80 holds 14-15% (51 fps), p95 93-94. Owner decision.
- Route gap fixed: feat/23-route-test-policy c7cbdbb0, Debug-only QUIC pre-adoption check
  (`NWMultiplexGroup.members.first`; unknown remote refused under a non-automatic policy).
  111 focused MacTests pass (RouteTestPolicy, QUICReceiverAuthority, QUICGoodbyeOrdering,
  VideoDeliveryWindow, TransportProtocolSelection). Not exercised against a refused QUIC peer.
- QA branch codex/23-session9-qa 7b2ef0a5.

## 2026-12-11: stabilisation follow-ups (owner: no new test architecture before 2.3)
- Latency slack: sweep in tools/net-lab over 40/60/80/100 ms on six links (docs/testing/net-lab.md;
  raw scratch/23-mission/s10-sweep*.txt). Chosen 80: neutral healthy/outage, +22% fps under radio
  sleeps with flat p95, fixes 40's starvation of a 4 Mbit/s link (2.6 -> 3.3 Mbit/s, p95 407 -> 346),
  beats 60; 100 would equal Balanced. Branch fix/23-latency-slack 4428a09e, draft PR #396 (base #395).
  Local lab/latency-slack-{60,80,100} refs are experiments, not pushed.
- New finding (not fixed): with a standing 2 MB queue, age reaches 1-2.5 s at any slack; the window's
  10 s minimum base round trip absorbs the queue. Candidate for after 2.3 or a targeted fix.
- QUIC route check: moved to RouteTestPolicy.admitsInbound(group:listenerPort:); a real loopback QUIC
  dial is refused under builtin and local (every retry), adopted under automatic; the refused dialer
  never becomes ready (no close before the handshake ends). feat/23-route-test-policy, PR #393.
- Release binaries (Release builds of MeowDisplay, MeowDisplay Receiver, iOS from 7b2ef0a5, unsigned,
  /Volumes/XcodeBuilds/BuildProducts): zero matches for MEOW_QA_, MEOW_ROUTE_POLICY,
  MEOW_TRANSPORT_POLICY, RouteTestPolicy, QATestHooks, QAAutopilot, qaRouteProbe, qaActualRoute,
  qaShaper, routePolicy:, MEOW_UITEST_, admitsInbound (strings + demangled nm). Positive control:
  the Debug QA app has hundreds.
- Tailscale interop (scripts/tailscale/interop.sh, shipped 9000114 framework, BUILD-INFO s3): all
  checks pass. First attempt timed out at 60 s on a cold Go cache; start wait now 5 min (feat/23-device-qa).
- CI: c7cbdbb0's `mac` failure was the gate after a cancelled apple-builds (mac-tests passed); new
  runs queued on #393 and #394. #391 still has the IntegratedTailnetTests race (fix/23-tailnet-peer-
  record-first, no PR). #395 and #396 target non-dev bases, so no CI.
- 140 focused MacTests pass on codex/23-session9-qa (QUICSecureTransport, RouteTestPolicy,
  QUICReceiverAuthority, VideoDeliveryWindow, MacSenderPipelineState, TransportProtocolSelection).
- Phone: not used. Later short check: one Latency case (builtin-latency) on 9000115 to confirm the
  hold rate drops from about 20%.
- QA candidate 9000115 (Mac sender + iPhone app/UI runner) from 00848f97, signatures verified,
  team CZ8BW9J896; /Volumes/XcodeBuilds/QA/9000115, xctestrun under
  /Volumes/XcodeBuilds/DerivedData/s10-qa/iphone/Build/Products. Not installed. Short check when the
  owner lends the phone (about 5 minutes): install with --rollback, then
  `meowqa run --suite latency --cases builtin-latency` and compare holds with mac9000112-latency.

## 2026-12-11 (later): start-up backlog, #391 race, readiness
- The "standing queue" finding was a misdiagnosis. Age is 1-2.5 s only in the first 2-4 s, then
  130-150 ms. Trace (MEOW_TRACE=1): the window is off until the first receipt (~1 s on a 6 Mbit/s
  deep-queue link), ~60 frames queue meanwhile, and the inflated first RTT is the base until the
  queue drains. In the app the Mac asks for receipts only in its first periodic ping (~2 s), so it is
  worse there. Fix: #397 (fix/23-receipt-start 9a30ac32, base #396). The receiver adds "vr":1 to its
  hello; the Mac then sends a minimal vr ping at once and arms the window from the first frame (base 0
  until the first receipt). Older peers unchanged. net-lab NETLAB_ARMED=1: Latency p95 1279/2291 ms ->
  313/318; Balanced 938-3718 -> 521-555 (seeds 3, 5, 11; raw scratch/23-mission/s11-start-ab.txt).
  196 focused MacTests pass. net-lab.md and #396's note corrected.
- #391's mac-tests failure is a test race (lookup before the relay starts), not a product defect
  (R-020). fix/23-tailnet-peer-record-first was the dropped redesign, not this. #398
  (fix/23-tailnet-test-record-order 3b8e29b9, base #375): the test reads a relayed byte first.
  IntegratedTailnetTests 50 x 31 pass.
- CI: #396 and #393 "failures" were cancelled jobs (superseded); reruns requested.
- Trial merge of all 15 PRs onto dev 710451ec: no conflicts. Checklist: RELEASE-READINESS.md.
- QA candidate 9000116 (Mac sender + iPhone app/UI runner) from codex/23-session9-qa 0b054098,
  signatures verified, team CZ8BW9J896; /Volumes/XcodeBuilds/QA/9000116, xctestrun under
  /Volumes/XcodeBuilds/DerivedData/s11-qa/iphone/Build/Products. Not installed. Replaces 9000115 for
  the short phone check (RELEASE-READINESS.md section 5).
