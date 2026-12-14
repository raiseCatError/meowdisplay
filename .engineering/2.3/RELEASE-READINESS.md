# 2.3 release readiness and PR integration checklist (2026-12-11)

This is for the owner. Nothing here has been merged, published or installed. Each merge needs the
owner's approval. Merge into `dev` with a merge commit (no squash, no auto-merge), one PR at a time, in
the order below. Before each merge, check that the PR still shows the head listed here. If the head has
changed, stop and re-read the PR.

Base: `origin/dev` = `710451ec`, `origin/main` = `a4e9f38d`.

## 0. Update 2026-12-14 (Claude, continuing Codex)

Codex consolidated items 1–15 into `codex/23-reviewed-integration` 841abbf2 (Tests run 49291980394
green). New draft PRs on top of it, each independently reviewable:

| PR | Branch | Head | What | CI |
|----|--------|------|------|----|
| #401 | codex/23-receipt-idle | a05e8df2 | expired receipt minima ignored; the newest sample, not zero, budgets resumed frames; hosted net-lab job (label `net-lab`) | queued |
| #399 | codex/23-paired-node-routing | 46b27203 | Built-In Tailscale finds a paired Mac with no address and no first session: key-derived node tag, pinned-TLS availability check on 9005, per-Mac readiness | queued |
| #400 | codex/23-native-appearance | c11b5e00 | optional Liquid Glass (Classic default) on Home and all session chrome; screenshot job (label `screenshots`) | queued |
| #402 | codex/23-release-hook-check | c5639104 | tailnet-apps fails if a Release app carries a QA hook (section 4 becomes a gate) | queued |

Candidate: `codex/23-integration-candidate` 85626c6e (all four merged).
Suggested order after the stack: #401, #399, #400, #402.

Section 3 reviews (Claude, independent of the authors; findings in REVIEWS.md R-021–R-025): no defects
in 1 (window/receipts/hello), 2 (account display), 3 (address list), 4 (verifier), 6 (tooling); 5 is
automated by #402. The earlier #399 `mac-tests` cancellation was a runner that was never acquired, not a
hang.

Local verification 2026-12-14 (owner's Mac, T7 scratch, Xcode 27.1, no simulator booted), candidate
`codex/23-integration-candidate` 85626c6e (#401 a05e8df2, #399 46b27203, #400 c11b5e00, #402 c5639104):
- Mac tests with CI's flags and `MEOW_REQUIRE_SECURITY_TESTS=1`: 4787 run, 0 failed, 3 skipped
  (Accessibility, Screen Recording, opt-in live windows).
- iOS app, generic iOS Simulator destination: builds.
- net-lab (6000 kbps, 150 ms, 96 KB; steady and a 12 s link pause; one run each): base 841abbf2, Codex
  49d6f129 and head a05e8df2 match (median age 317–319 ms; latency 12 fps, balanced 24 fps); no
  regression. The link pause keeps the sender active, so it does not exercise #401's idle-resume path;
  a case with an idle sender is still needed to measure it.
- Hosted iPad screenshots (run 49334889598) showed the session identical in both appearances; fixed in
  c11b5e00 (iPad control discs, Demo capsules) and awaiting a new screenshot run.

Hardware checks still needed (short): with both devices signed in to Built-In Tailscale and no session
since, the Mac shows Ready and Connect works; the same after renaming the Mac; Liquid Glass legible and
smooth over live video on iPhone and iPad.

## 1. Integration order

A trial merge of all 15 PRs onto `dev` 710451ec, in this order, had no conflicts (worktree `23-s11-trial`,
not pushed). The app code it produces is the same as QA branch `codex/23-session9-qa` 0b054098. That
branch lacks only CI and release tooling (#387, #392).

| # | PR | Branch | Head | Base now | What | Review | CI |
| ---: | --- | --- | --- | --- | --- | --- | --- |
| 1 | #385 | codex/23-adaptive-feedback | aefe7116 | dev | send-gate loss and thermal limits on reconnect | owner range review listed in SESSION-7-QA; no Codex review | green |
| 2 | #387 | codex/ci-producer-attempt | 78b45022 | dev | CI: keep the producer attempt for reused simulator builds | self only | green |
| 3 | #389 | fix/23-pane-header-row | 311476ff | dev | pane menu bar in its tab row (P2) | self only | green |
| 4 | #388 | fix/23-video-delivery-window | c0fd4f9b | dev | receipt-driven delivery window (P1) | Codex, 7 findings fixed | green |
| 5 | #395 | fix/23-receipt-silence | 1b31f33b | #388 | window stays in charge through receipt silence | **needs review** | green |
| 6 | #396 | fix/23-latency-slack | 4428a09e | #395 | Latency slack 40 to 80 ms (owner decision) | **needs review** | rerun (see 2) |
| 7 | #397 | fix/23-receipt-start | 9a30ac32 | #396 | receipts advertised in the hello; window holds from the first frame | **needs review** | see 2 |
| 8 | #375 | feature/23-embedded-tailscale | 26ed0150 | dev | built-in Tailscale node, off by default | R-007 to R-020 | green; **owner authorization still needed** |
| 9 | #398 | fix/23-tailnet-test-record-order | 3b8e29b9 | #375 | test-only: fixes #391's IntegratedTailnetTests race | **needs review** | see 2 |
| 10 | #382 | feature/23-tailscale-release-integrity | 6f6f8c64 | #375 | Tailscale packaging checks bound to the shipped bytes | R-017 | green |
| 11 | #392 | fix/23-verifier-linkedit | a4501d06 | #382 | verifier accepts a team-signed `__LINKEDIT` reservation (P5) | **needs review** (Codex hit its limit) | green |
| 12 | #390 | fix/23-remote-address-picker | a7fa95d5 | #375 | every shared address, resent on change (P3) | **needs review** | green |
| 13 | #391 | feat/23-tailscale-account | 16612665 | #375 | masked signed-in account (P4) | **needs review** | red until #398 lands in its base |
| 14 | #393 | feat/23-route-test-policy | 78904c2e | #375 | Debug-only route policy and QUIC pre-adoption check | **needs review** | rerun (see 2) |
| 15 | #394 | feat/23-device-qa | 295b360c | codex/23-session8-qa | device QA harness, net-lab, docs | **needs review** | see 2 |

Retargeting:
- After #388 merges, retarget #395 to `dev`, then #396 after #395, and #397 after #396. Each diff should
  then show only its own commit.
- #398, #390, #391 and #393 go to `dev` after #375. #392 goes after #382.
- #394's base is a QA integration branch. Retarget it to `dev` after items 1–14. Its diff should then be
  only the device-qa, net-lab and interop-wait commits (12 commits, `tools/`, `docs/testing/`,
  `scripts/tailscale/`).
- After each retarget, wait for that PR's own CI before you merge it.

Do not merge: #374 and #378 (old integration candidates; close them once the stack is in). #360 (2.2
promotion to `main`) and #298 (Android clipboard counters) are not part of 2.3. The owner decides on them
separately.

## 2. CI at the time of writing

- Green: #385, #387, #388, #389, #390, #392, #395, #382, #375.
- #396 (`apple-builds`, `mac`) and #393 (`tailnet-apps`): these jobs were **cancelled**, not failed. The
  run was superseded by another push. Both reruns were requested on 2026-12-11.
- #391: `mac-tests` failed on `IntegratedTailnetTests.testInboundConnectionsReachTheLoopbackServiceAndNameTheirTailnetPeer`.
  This is a test race, not a product defect (R-020): the test looked up the peer before the relay had
  started. #398 fixes it (31 tests × 50 iterations, 0 failures locally). #391 goes green once #398 is in
  `feature/23-embedded-tailscale` or `dev`.
- #394, #397, #398: CI was running when this was written.
- `dev` after the stack: the full Tests run on the last merge commit must be green, including `ios-duo`
  and `promotion-gate`.

## 3. Independent reviews (Codex, available after 2026-12-12 16:32)

In this order, each review on its own commit range:
1. #395 + #396 + #397 together: delivery window, receipts, hello field (`Shared/VideoDeliveryWindow.swift`,
   `Mac/MacSenderPipelineState.swift`, the hello handler in `Mac/MacSender.swift`, the hello builder in
   `Shared/StreamReceiver.swift`, PROTOCOL.md 8.3).
2. #391 + #398 (account display and the test fix).
3. #390 (address list).
4. #392 (verifier `__LINKEDIT`, release integrity).
5. #393 (Debug-only hooks; confirm Release has none, as section 4 found).
6. #394 (tooling only; lowest risk).
7. If the owner wants it: #385 (range in SESSION-7-QA.md) and #389 (self-reviewed only).

Record each review in REVIEWS.md as R-021 onwards. Fix findings with new commits, not amends or
force-pushes.

## 4. Evidence already in hand (no phone)

- Release binaries (unsigned Release builds from 7b2ef0a5) contain none of the QA hooks: no MEOW_QA_,
  route-policy, QATestHooks, QAAutopilot, qaShaper or admitsInbound strings or symbols. Repeat this check
  on the final release commit.
- Tailscale interop suite: all checks pass on the shipped 9000114 framework.
- QUIC route check: a real loopback QUIC dial is refused under `builtin` and `local`, and adopted under
  `automatic`.
- net-lab, real libtailscale over local DERP:
  - #395 recovers from an 8 s outage in about 2 s (#388 took more than 6 s).
  - Latency 80 ms: +22% fps under radio sleeps, and a 4 Mbit/s link is no longer starved.
  - #397 removes the start-up backlog (Latency p95 from 1.3–2.3 s to about 0.3 s on a deep-queue link).
- Focused MacTests on the QA branch: 196 pass (window, pipeline, hello, codecs, adaptive, Android 2.0
  compatibility, diagnostics, route policy). IntegratedTailnetTests: 50 × 31 pass.
- These are Mac measurements. None of them is a measurement of iPhone performance.

## 5. Short final physical QA (owner's iPhone, about 10 minutes)

Candidate **9000116** from `codex/23-session9-qa` 0b054098, which includes #397. It is in
`/Volumes/XcodeBuilds/QA/9000116` (see PROVENANCE.txt). Install it in place with rollback; do not
uninstall or re-pair.
1. `smoke`: connect, stream, input, disconnect.
2. `builtin-latency`: the Latency hold rate should drop from about 20% (40 ms slack) and fps should not
   fall. Compare with `mac9000112-latency`.
3. A reconnect over built-in Tailscale. In the Mac log, `vr` should be requested at the hello, and
   there should be no seconds-long delay right after connecting.
4. Roll back to the installed builds if anything regresses (the current installs and rollback copies
   are listed in SESSION-9-CHECKPOINT.md; the copies hold Tailscale node keys, so treat them as sensitive).

## 6. Release gates (owner only)

- [ ] Owner approves each merge in section 1 (and authorizes #375).
- [x] Section 3 reviews are done and their findings closed (2026-12-14, R-021–R-025).
- [ ] Section 5 phone check passes.
- [ ] `dev` Tests run is green on the final merge commit.
- [ ] Release-binary hook check (section 4) repeated on the release commit.
- [ ] Version 2.3.0, release notes and website changes prepared through the normal release process.
- [ ] Production release workflows, App Store submission, Homebrew and website publish are run by the
  owner. None of them were run during these sessions.

## 7. Known items deferred past 2.3

- Mac-to-Mac and in-process sender/receiver tests, device farms, live simulator sessions (SESSION-10).
- Latency's hold rate on a real phone with 80 ms: confirm in section 5, then tune only if the data asks.
