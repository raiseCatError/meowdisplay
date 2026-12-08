# Session 7 checkpoint (2026-12-07 ~07:30Z): stopped early, usage limit

The owner asked to stop at 99% weekly usage and checkpoint. The session is NOT finished. No SESSION-7-REPORT.md
exists yet: write it when session 7's work is actually done. The authorization boundaries are unchanged from the session 7 prompt:
- #381, #383 and #384 may merge after exact-head verification.
- #375 and #382 must not merge.
- No main, release, publication, enrollment, physical or simulator work.

## Done

| Item | Evidence |
| --- | --- |
| #381 merged into dev | head d2102a140a0f278940269dc71a9fec4cd5d170e2, merge commit **039ece896cb1669ccee87b4528b6011237672e66**, `--match-head-commit`. |
| #381 pre-merge checks | Base dev 04835458. Run 47759755478 ran on merge ref 6739884 (dev 04835458 + d2102a14), all green including Duo. Required checks (mac, conventional, release-tooling, android) passed on the head. |
| #381 code check | `ingestQUICMedia` takes the assembler out and puts it back synchronously, with no await between. The error path goes through `failQUIC`, the generation reset clears every assembler (removeAll), and the end-of-stream mid-frame check reads the assembler after it is put back. The declared length is checked against the cap before buffering. maxBufferedBytes is still enforced. The remainder copy is smaller than the appended chunk. Interleaved channels and buffer release have tests (QUICReceiverAuthorityTests, QUICStreamProtocolTests). No new code, so no new Codex round. |
| #379 | GitHub marked it MERGED, because its commit da4d4c43 is in dev through #381. A comment on #379 says so. It never landed alone, so the retention regression never reached dev. |

**dev = 039ece89** (= 04835458 + #379 + #381).

## In flight (CI started before this session; none was started in session 7)

| PR | Head | Run | State at checkpoint |
| --- | --- | --- | --- |
| #383 | 6b33f78a | 47764818741 (merge ref on dev 04835458) | Required checks green: mac, android, release-tooling, conventional, plus mac-tests and apple-builds. Duo shards in progress. |
| #384 | 7b8f2877 (base `android/23-granted-remote-finder`) | 47766058007 | Duo running. mac-tests and apple-builds queued. |
| #375 | 8ad59b03 | 47768711338 | Queued (macOS jobs). changes, android, release-tooling and press-kit green. |
| #382 | 9fc28b90 (base #375's branch) | 47768745987 | Queued (macOS jobs, including tailnet-apps, the SIGTRAP fix check). changes, android, release-tooling and press-kit green. |

## Open finding blocking the #383 merge (review in progress, not yet fixed)

The #383 Mac/MacSender.swift seam is only partly DEBUG-gated:
- `private var remoteFileRootsForTesting` (about line 1022) is not inside `#if DEBUG`.
- `func useRemoteFileRootsForTesting(_:home:)` (about line 9448) is not inside `#if DEBUG`.
- Only the code that applies the override (about line 8995) is inside `#if DEBUG`.

In release builds the override has no effect, but the setter exists. The owner's condition was "the seam cannot exist in release builds", so it is not met yet.

Proposed fix: wrap both declarations in `#if DEBUG`. MacTests builds Debug, so the tests are unaffected. Check that the Release build still compiles. Push it as a new #383 head.

Owner decision needed: is that small change still inside the #383 authorization, or does the new head need a fresh approval? Per the prompt ("Do not merge … materially changed heads"), the safe default is to ask the owner. Not yet reviewed:
- the clipboard consent path in #384 (7b8f2877 vs 6b33f78a: tests and fixtures only, no production Swift);
- the Kotlin replay.

## Owner authorization recorded after the checkpoint (2026-12-07)

The owner's words:

> #383 remains approved if the only additional change is fully isolating the test seam behind #if DEBUG.
> Verify that no test-only property, setter or override exists in release builds, preserve production consent
> and access controls, and require green CI on the corrected head before merging.
>
> The existing conditional approval for #384 remains valid.

What this means:
- #383's new head may merge without asking again, on four conditions:
  - the only change from 6b33f78a puts `remoteFileRootsForTesting`, `useRemoteFileRootsForTesting` and the override's use inside `#if DEBUG`;
  - a Release-configuration check shows none of them exists in release builds;
  - production consent and access controls are unchanged;
  - CI is green on that exact head.
- #384's approval is unchanged: verify its exact head (after the merge with the corrected #383 and the retarget to dev), its checks and the review findings.
- The owner said not to resume implementation in this session. The next session (Claude or Codex) starts from "Exact next steps" below.

## Not started this session

- Section 2: Tailscale reconciliation. Merge origin/dev 039ece89 into #375, then into #382 (no force-push), and build the combined candidate.
- Sections 3-4: the adaptive-streaming audit and simulation, and the QA plan.
- Environment-separation instructions for the owner.

## Worktrees (T7 `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/`)

All are clean, with no local edits made in session 7.

| Worktree | Branch at head |
| --- | --- |
| `23-perf-quic2` | `perf/23-quic-assembly-release` at d2102a14 (merged; can be retired) |
| `23-perf-quic` | `perf/23-quic-media-assembly` at da4d4c43 (merged; can be retired) |
| `23-android` | `android/23-clipboard-transfer` at 7b8f2877. #383's branch `android/23-granted-remote-finder` is 6b33f78a on origin. |
| `23-ts375` | `feature/23-embedded-tailscale` at 8ad59b03 |
| `23-tailscale` | `feature/23-tailscale-release-integrity` at 9fc28b90 |
| `23-mission` | `mission/2.3` (records) |

The main checkout `~/Projects/MeowDisplay` (`feature/press-kit-2.0`) holds someone else's uncommitted changes. Leave it alone.

Storage at the start of the session:
- internal disk: 9 GiB free (the floor is 8 GiB, so no local Xcode builds);
- T7: 7.2 GiB free.

## Exact next steps, in order

1. Read the results of runs 47764818741 (#383), 47766058007 (#384), 47768711338 (#375) and 47768745987 (#382):
   `gh run view <id> --json jobs`.
2. #383: apply the DEBUG-gating fix in `23-android`.
   - Check out `android/23-granted-remote-finder`; #384's branch is stacked on it.
   - Commit and push the fix. Then merge it into `android/23-clipboard-transfer` (no force-push).
   - Approved in advance (see the owner authorization above): verify the diff from 6b33f78a is DEBUG-gating only and that the symbols are absent from a Release build, then wait for green CI on the new head.
   - After the merge, retarget #384 to dev (`gh pr edit 384 --base dev`). Verify its diff is the tests and fixtures only, then verify its checks and merge with `--match-head-commit`.
   - Confirm the #384 clipboard tests use the stored Always Allow policy path and never touch NSPasteboard.general.
3. Tailscale: merge dev into #375, then #375 into #382. Prepare the exact heads and the combined run for owner approval. Do not merge either.
4. Adaptive streaming (prompt section 3), the QA plan (section 4), then SESSION-7-REPORT.md.

## Takeover checkpoint — approved Android sources and current-base verification

Fetched origin. dev is 039ece896cb1669ccee87b4528b6011237672e66. The original #383 finding above is disproved: at 6b33f78a7d8b3edbecf94904d8940d86465adea3, directives at lines 1018, 8995 and 9321 enclose the property, override and setter. Debug compatibility tests passed 2/2. The unsigned Xcode 27.1 Release sender built successfully after t7run --preflight xcode passed under the unmodified 8 GiB floor. Debug Mach-O had 7 and 9 occurrences of the two respective identifier strings; Release had zero of each. Every source reference was also checked under its active directive. Consent, protected paths and root selection outside the test seam are untouched.

Run 47764818741 passed on 5c8ac524cec14a57253fcefab1f205801d1a77ca (base 04835458). Reopening #383 refreshed the GitHub merge ref, but even successful run 47773068611 checked out 5c8ac524 according to job 146473801417, despite run metadata listing base 039ece89. Do not count either as current-base CI. Pushed empty verification commit 563b905c07d0a25c0c5e03af10d994dfbe75a253; its tree equals the approved head exactly. Check the new checkout log, both parents, rules, reviews and fresh run before merging with a head match. #384 locally incorporates that verification commit in f16787bd9e3eedeeaffc1fd2a033a9dbac9ef34b with the exact 7b8f2877 tree. Push that head and confirm actual current-base checkout after retargeting to dev. Original #384 run 47766058007 failed at both Duo artifact waits (2400 s for apple-builds; job 146451439848), before the UI tests, while the artifact producer ultimately succeeded.

Original #375 run 47768711338 and #382 run 47768745987 both passed including tailnet-apps and both Duo shards. Their CI predates reconciliation. The notices fix passed. No basis to reopen TS-07 or R-009. New documents SESSION-7-HOTFIX.md, SESSION-7-ENVIRONMENTS.md and SESSION-7-QA.md cover owner decisions and hardware work.

Adaptive worktree 23-adaptive-feedback, branch codex/23-adaptive-feedback from 039ece89. Host XCTest reproduced a send-gate attribution error and stale thermal evidence on reset. The two new tests failed seven assertions before the changes and passed afterwards with the full controller/simulation set (44 tests). The 300 s synthetic comparison was identical before and after. Independent review pending. No field measurements. Main checkout retained its existing press-kit and other changes.

### Remote continuation after the Finder merge

#383 merged at cfcb8752802cc22ca8cfbfc4d0d10308b2243147. Tests run 47804441416 checked out ac4fbd45b64084fe3e401b506213242094282e4b (dev 039ece896cb1669ccee87b4528b6011237672e66 + head 563b905c07d0a25c0c5e03af10d994dfbe75a253), as verified in changes job 146578578349. All required and Duo checks passed. Merged with --match-head-commit after a clean merge state.

#384 is retargeted to dev. Reproduced the local merge object f16787bd9e3eedeeaffc1fd2a033a9dbac9ef34b exactly through the Git data API and fast-forwarded its branch. The complete approved delta is one Swift test file, one fixture and one Kotlin replay file. Two focused macOS compatibility tests passed on the identical tree. ClipboardHub.evaluateGrant reads the paired device's stored .always policy, written with no effective input; the injected named NSPasteboard is used throughout, including the inbound content check and teardown. Kotlin runs against the v2.0.0 core and checks inline content and digests, the full 28,000-byte range and readEnd, and the reverse request and answer. The Swift recorder checks the resulting reversed text on the private pasteboard. Check run 47865920391 for synthetic merge 245b4312a1cf0df9d453105ab6dc161dfe109e02 (cfcb8752 + f16787bd), verify latest required checks, then head-match merge.

Adaptive head aefe711610c74f58551de7a4134d54f5739cbda7 on codex/23-adaptive-feedback. Xcode 27.1 ran seven focused host suites with 147 tests, zero failures. Performance Lab software selftest passed 44 tests and matched the golden report. Additional CLI review of the revised code hit its usage limit; no second-pass verdict. Prior independent findings, fixes, and their red/green tests are in SESSION-7-ADAPTIVE.md. The ad-hoc IPA fixture invoked the unmodified verify-ipa stage and verification shell blocks from 9fc28b90, validated the pinned reference and fixture digest, and finished with exit 0 (T7 lifecycle manifest 20261207-163251-o8Jr90). This is packaging evidence, not distribution signing.

t7run now refuses new runs because T7Tmp has 3,830,880 KiB free (5 GiB floor). Continue via GitHub APIs and hosted non-publishing CI. Preserve existing local worktrees. After #384 merge, merge the new dev baseline into #375 then #375 into #382 and verify on exact heads. Do not merge either into dev.

### Android merge and combined QA branch

#384 merged at 710451ec8d9eff0f369dbd9dff8eb30609ac6230, with the approved test-only head f16787bd9e3eedeeaffc1fd2a033a9dbac9ef34b. Current-base test run 47865920391 checked out 245b4312a1cf0df9d453105ab6dc161dfe109e02. #375 now has parents 8ad59b03b5a735a3cc9bf62b644d03becb4b852e and 710451ec8d9eff0f369dbd9dff8eb30609ac6230 at 26ed01507ae8084e481ba9508712223e93d425ee. #382 now has parents 9fc28b90fc2dfe92a46a4ee44c6c050f49c41a3f and 26ed01507ae8084e481ba9508712223e93d425ee at 6f6f8c64131c648378fc8da735e17de87c55a53a. Both PRs are open drafts.

The combined branch `codex/23-session7-qa` at 3576db03b354223ca8a93585512c3e2992dc738d has parents 6f6f8c64131c648378fc8da735e17de87c55a53a and aefe711610c74f58551de7a4134d54f5739cbda7. All three manifest comparisons passed. An in-memory three-way replay compared the path, mode and blob ID of every file, independently composing nonoverlapping hunks across both parents. Shared files at the first merge were tests.yml, MacSender.swift and project.yml. Only tests.yml had two-sided edits in the integrity merge. Adaptive had no two-sided edits. Whole-tree SHA-256 fingerprints (sorted JSON path/mode/blob inventory) are ad2de44f24df5fe8a5517df959b5b449b4d7b440dd9a72dd602d2e767876c8f1, 9d0e807a6e38a9ff5dc657e48af06e0227f068d444d9a64e5c9b6ac907b9d06a, 8a6df26ad191beb711a0fbd75e265ca5516f543e3663eb178e6df13774c10130 respectively. This also binds the unchanged integrity packaging scripts and framework pin inputs to the original dry verification. Next gate: hosted development Tests on the refreshed PRs and the exact combined branch.

### Exact-head hosted verification

Refreshed #375 Tests run 47881151865, #382 Tests run 47881167403, combined QA at 3576db03b354223ca8a93585512c3e2992dc738d: [Tests 47890743849](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849). The combined, nonpublishing workflow was dispatched after the two pull-request Apple build jobs completed. Check conclusions and checkout identities before sign-off.

### Combined suite passed on the candidate

[Tests 47890743849](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849) checked out 3576db03b354223ca8a93585512c3e2992dc738d. Both Duo shards, Android, Mac, Apple builds and release tooling passed. [Framework job 146880107777](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849/job/146880107777) built from the pins, ran the carried patch regressions and notices check, verified all app bundles, exercised fallback and off-by-default startup, and passed the real mounted fixture DMG checks. The complete scripts/tailscale tree (d56efa41de788f6dbb5d9c48dc52f549fc19bd83) and release-ios.yml (a07f113fe65bcd13cc5a1206371f489363fef599) match the isolated IPA rehearsal at 9fc28b90. The rehearsal used an ad-hoc fixture with a real framework. Final distribution artifacts require separate verification. The combined commit retains #372, #381, both Android changes and invalid-auth-fixture in MacTests/IntegratedTailnetTests.swift.

#375 passed on checkout 91f4d0469e9a779df794679752821980e21c8936. #385 passed its selected tests in run 47873115796 on checkout eb03528107a83d6bb4652440218ebb7acb2790d7. For #382 attempt 1, GitHub's annotations say the hosted runner was never acquired for tailnet-apps, apple-builds and Duo shard 1. Shard 2 correctly failed closed when its required producer was cancelled. The dev push independently lost one Duo shard to the same runner assignment issue. Retried only the affected jobs and their dependents on the original runs. Check attempts 2 of 47881167403 and 47881121854, then complete SESSION-7-REPORT.md.

### Reproduced partial-rerun artifact lookup

The dev retry reached the artifact download and failed before UI tests. Apple's original producer job 146846170727 and copied job 147219674024 have identical execution and upload timestamps. GitHub labels the latter attempt 2. The only artifact is 16090580609, ios-sim-products-1, on the expected dev commit. Shard 147219637690 requested ios-sim-products-2. This exposes a CI correctness defect distinct from the original runner-assignment failure.

[Draft #387](https://github.com/raiseCatError/meowdisplay/pull/387), `codex/ci-producer-attempt` at `de2d3c8eda06e419a854bbf06f2d4e8621f7599a`, records the producing attempt on the upload step and reads it only after success. Fifteen focused waiter and workflow checks passed in memory, including invalid/future labels. Baseline reproduced wrong attempt 2 with the real copied job record. Applying the proposed recorded upload label to the same record selected attempt 1. Validate actual rerun behavior after [the first hosted run](https://github.com/raiseCatError/meowdisplay/actions/runs/47991430502) finishes by rerunning just a consumer. The previously verified product candidate is unchanged. A retry of only the failed old dev shard would repeat its invalid lookup. A fresh attempt scheduling producer and consumers together is required to clear that historical run on its immutable workflow.

#382 passed on attempt 2 at reconciled head 6f6f8c64131c648378fc8da735e17de87c55a53a, including tailnet-apps and both Duo shards. #387's hosted release-tooling job ran 204 CI tests successfully. The dev push is rebuilding producer and consumer together on attempt 3. The remaining tooling proof is a consumer-only rerun of 47991430502 and a successful download of attempt 1's artifact under the copied producer record.

The historical dev run passed on attempt 3. On #387's first revision a real consumer-only rerun successfully downloaded attempt 1 under copied job attempt 2 and passed UI tests, but ios-duo's verdict independently compared the copied job's run_attempt. Corrected both consumers to use the same successful upload step in `78b45022a3fea93ea1694f77520ba342d3317790`. Replaying the actual failed aggregator's job records now passes on attempt 1. Eight in-memory verdict tests passed. One earlier local CLI regression created and automatically removed a temporary output under macOS TMPDIR before the test was excluded from subsequent local runs. The full CLI test runs in hosted CI. Check 48003763347 at the final head, then rerun just ios-duo to confirm the copied-record verdict. Product QA head stays 3576db03.

### Session 7 handoff

#382 passed on attempt 2. Dev passed on attempt 3. The final #387 aggregate-only rerun passed on attempt 2. See [SESSION-7-REPORT.md](SESSION-7-REPORT.md) for final verification and owner actions.
