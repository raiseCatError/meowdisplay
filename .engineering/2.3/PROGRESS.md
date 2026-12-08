# Progress log

## 2026-12-05, session 1

- Records initialized on `mission/2.3`. CI baseline measured from 200 runs (CI-BASELINE.md).
- CI redesign (PR #363 into dev, draft). The `mac` check is now an aggregator over `mac-tests` and
  `apple-builds`. The Simulator products are built once and handed to ios-duo, and the calculator
  tour leaves the Duo suite.
  - First measured run 47511597459: `mac` check 9.2 min (baseline median 16.0), `apple-builds`
    7.7 min, `mac-tests` 8.9 min, `android` 4.9 min. Duo waited about 3 min longer than needed
    for the whole build job; fixed in d75775f8 (wait for the upload step only).
  - Codex review R-001: two findings fixed (5c651c97: device build restored, Duo tied to the
    products it tested), one rejected with a reason (REVIEWS.md).
  - Fold-snapshot fix (CI-04) stacked onto the PR (514b170b).
- Android: the released v2.0.0 core tests run against today's fixtures, 996 of 997 passing on this
  Mac (the one failure binds 127.0.0.2, which macOS lacks). CI guard on
  `ci/23-android-20-fixture-guard` (4b727695). It runs the released tests whenever fixtures/ change.
- CI-05, slow macOS unit tests (`test/23-fast-reconnect-tests`, each change checked by a mutation
  that the test must catch):

  | Test | CI before | Local before | Local after |
  | --- | ---: | ---: | ---: |
  | testRecoveryKeepsKnockingOverRemote… | 25.6 s | ~25 s | 3.2 s |
  | testNoExtendedRecoveryWithoutASavedRemoteAddress | 23.6 s | ~23 s | 1.2 s |
  | testCheckpointsSurviveAStrideChange | 21.7 s | 9.6 s | 0.7 s |
  | testAssignmentHeavySheetsKeepFewStates | 7.5 s | 3.8 s | 0.2 s |
  | testStoppingWhileWaitingForTheMacClosesAtOnce | 5.1 s | 5.0 s | 1.0 s |

  Expected on CI: about 75 to 80 s less of the 274 s test phase. Considered and left alone:
  - QUICGoodbyeOrderingTests' 20-iteration race test (15.5 s). Its iteration count is its
    detection power.
  - testALPNMismatchFails (7.5 s). It runs out a 6 s bound because a mismatched ALPN surfaces no
    client error. Shortening it needs a server-side signal: candidate.
- Product observation for PERF: a full evaluation of a 2,500-line assignment sheet takes about
  1.4 s on this Mac (superlinear: 512 lines take about 0.1 s). Edits reuse checkpoints, so typing
  redoes at most one stride of lines. Not a user-facing problem at normal sheet sizes; noted for
  the Performance Lab follow-up.
- Tailscale: upstream state and blockers, and the transport fit from reading the code (TAILSCALE.md).


## 2026-12-07, session 7 takeover

- Verified release isolation at the approved Finder source and merged #383 after current-base CI. #384 contains only the approved clipboard test, fixture and Kotlin replay. Current checks and merge evidence are tracked in SESSION-7-CHECKPOINT.md.
- Corrected send-gate attribution and thermal state at reconnect in `aefe711610c74f58551de7a4134d54f5739cbda7`. See SESSION-7-ADAPTIVE.md for the independent findings, deterministic scenarios and hardware limits.
- Prepared the isolated hotfix plan, owner environment migration and consolidated device QA. T7's free-space guard currently blocks further local builds. Hosted development CI remains available.

## 2026-12-08, session 7 QA handoff

The two Android PRs merged. #375, #382 and #385 remain drafts. Combined 3576db03 passed full development CI. See [SESSION-7-REPORT.md](SESSION-7-REPORT.md) for exact heads, reviews, benchmarks, owner gates and the device QA plan.


## 2026-12-08, integration review and owner QA preparation

Reverified all four open draft heads, the complete candidate tree, the exact adaptive file/blob comparison and five successful CI runs. Added the exact reviewer ranges, the separate #387 approval packet and the confirmed MacBook/iPhone run order to SESSION-7-QA.md. SESSION-7-OWNER-BUILD.md provides guarded, fail-closed development builds for all three apps and preservation checks. Candidate CI retained only simulator test products. Space guard refused local work at 2,966,552 KiB free on T7Tmp. The owner build instructions were checked against the pinned source and shell syntax, without executing a build. The 2.2.2 plan and environment migration retain their separate approvals. No new CI run, device action or release action was needed.
