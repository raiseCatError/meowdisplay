# Session 9 handoff: device QA infrastructure (10 December, cut off by usage limit)

Owner brief: automated physical-device QA on the MacBook Air M2 and iPhone 14 Pro Max, genuine
remote streaming while the phone stays on Wi-Fi. Authorized: dev builds, in-place installs, automated
QA on both devices. Not merged, not published.

## Done
- 9000111 installed on Mac (sender, receiver) and iPhone over Wi-Fi; 9000103 rollback in
  /Volumes/XcodeBuilds/QA/rollback-9000103 (its phone-data copy holds the built-in Tailscale node key: private).
- T7Tmp: owner approved deleting s3/logtail-mutant, tailscale/out, s6/ts-build, dd-p1 (now ~25 GB free).
- `feat/23-route-test-policy` (base feature/23-embedded-tailscale): Debug-only RouteTestPolicy
  (MEOW_ROUTE_POLICY automatic|local|remote|builtin|external, Settings > Developer on Mac and iPhone),
  enforced at the Mac dial, Mac live path, receiver pre-adoption and receiver live path; remote stops
  Bonjour and knocks over the tunnel; MEOW_TRANSPORT_POLICY. Tests: RouteTestPolicyTests.
- `feat/23-device-qa` (base codex/23-session8-qa): tools/device-qa/meowqa.py + cases.json,
  docs/testing/device-qa.md, Mac/QAAutopilot.swift (MEOW_QA_DIR: unattended Performance Lab + journal),
  Shared/QATestHooks.swift (MEOW_QA_SHAPE shaper in the built-in Tailscale bridge; MEOW_QA_RECEIPT_GAP),
  iOSUITests/LiveRemoteQATests.swift, receipt RTT + window state in the senderPipeline log line.
- `codex/23-session9-qa` 5d7ba283 = both merged. 146 focused Mac unit tests pass. `meowqa preflight`
  and `identity` verified on the real devices.

## In progress / next
1. Build 9000112 (`meowqa build --apps sender,iphone`, out /Volumes/XcodeBuilds/DerivedData/s9-qa,
   log scratch/23-mission/s9/build2.log) was running at cut-off: check it, then
   `meowqa install --qa .../s9-qa/qa --rollback /Volumes/XcodeBuilds/QA/rollback-9000111 --mac --iphone`.
2. `meowqa run --suite smoke`, then `latency` (xctestrun under .../s9-qa/iphone/Build/Products).
   First run will shake out UI-test navigation and signing of the UI test runner (do not pass
   -allowProvisioningUpdates without owner approval).
3. Suspected defect (code reading, not yet measured): VideoDeliveryWindow hands back to the legacy
   gate after 5 s without receipts, so an outage > 5 s on the built-in path can refill the hidden
   6 MiB buffer and replay stale video. Cases builtin-stall-balanced / builtin-receipt-gap-balanced
   test it. Proposed fix: once receipts flowed on a transport, silence never releases the window
   (keep 500 ms probes); update VideoDeliveryWindowTests.testReceiptSilenceHandsBackToTheLegacyGate
   and PROTOCOL.md 8.3. Separate branch off fix/23-video-delivery-window (#388).
4. Codex review of route policy (networking/security boundary) and QATestHooks.
5. Draft PRs for the two feature branches.
