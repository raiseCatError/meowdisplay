# Merge-approval manifest: 2.3 non-Tailscale stack (session 5, 2026-12-06 UTC)

This manifest is for the owner. Nothing here is merged. Each line needs the owner's approval. Merge with a
merge commit into `dev` (no squash, no auto-merge), in this order, one PR at a time. After each merge, the
next PR must still show the heads below: if a head has changed, stop and re-read the PR.

Base: `origin/dev` = 83d3b467. Combined candidate: #378 (`integration/23-session5`, head 60d844f1, DO NOT
MERGE). It is dev plus every PR below, merged in this order with no conflicts. Tests run 47682464003 on 60d844f1 was
**green**: `mac`, `mac-tests`, `apple-builds`, `android`, `release-tooling`, `press-kit`, `duo-tests (1)`,
`duo-tests (2)`, `ios-duo` and `promotion-gate` all passed.

| # | PR | Branch | Head | Base | What | Own CI | Notes |
| ---: | --- | --- | --- | --- | --- | --- | --- |
| 1 | #371 | test/23-host-behavior | 43edac96 | dev | Auto-hide countdown host tests; calculator sheets in linear time | green | none |
| 2 | #363 | ci/23-validation-redesign | 4382419e | dev | mac job parts side by side; Duo runner stops compiling; Duo shards and settle | green | Contains #371's files (built on it). Merge after #371 |
| 3 | #377 | ci/23-pinned-xcodegen | 53f54de4 | **ci/23-validation-redesign** | pinned, digest-checked XcodeGen 2.49.0 in CI and the credentialed release jobs | 29d9d9bd green; 53f54de4 running | **Retarget to `dev` after #363 merges.** Then its diff is only the XcodeGen installer, `xcodegen.env`, the checker rule and the workflow steps. The candidate #378 includes 29d9d9bd. 53f54de4 adds one refusal (version command that fails) and its test |
| 4 | #364 | test/23-fast-reconnect-tests | 5ddcaa0f | dev | three slow macOS unit tests made fast, each checked by a mutation | green | none |
| 5 | #365 | fix/23-capture-recovery-test | 81e28cef | dev | seeded capture-ownership sequence test (#258) | green | none |
| 6 | #368 | ci/23-android-20-fixture-guard | 78b9f330 | dev | released Android 2.0 receiver tested against changed fixtures and today's sender messages | `ios-duo` red (run 47661559601) | The red job is the old workflow's Duo touch/wake flake (`AdaptiveLayoutTests`, "Settings is reachable after a touch"). #368 changes no iOS source. Under #363's workflow, in #378, both Duo shards passed. Merge after #363; GitHub then re-runs #368's checks under the new workflow. Require green before merging |
| 7 | #373 | perf/23-streaming-bench | 2c2df386 | dev | Annex-B handling on the receiver and the sender | green | Touches `Mac/MacSender.swift` (also #368) and `Shared/ReceiverFramePipeline.swift` (also #379): merged clean in #378 |
| 8 | #372 | fix/370-launch-runloop-reentry | 2ce176c1 | dev | closed-lid setting read without running the main run loop (#370) | green | none |
| 9 | #376 | fix/23-display-scaling-hint | 89adec89 | dev | Settings says where Extend display resolution is set | green | one string, independent |

Overlaps that the order handles (from `git diff --name-only origin/dev...<branch>`):

- `project.yml`: #371, #363, #377, #373 (and #375). Merged clean in #378.
- `.github/workflows/tests.yml`: #363, #377, #368 (and #375). Merged clean in #378.
- `Mac/MacSender.swift`: #368, #373 (and #375). `Shared/ReceiverFramePipeline.swift`: #373, #379.
- #363 and #377 carry #371's files because they were built on it. After #371 merges, those files drop out
  of their diffs.

## Not in this stack

| PR | Status | Why |
| --- | --- | --- |
| #379 perf/23-quic-media-assembly | draft, new this session, CI running | QUIC frame assembly without the quadratic copy (PERFORMANCE.md). Merges clean onto #378 (`git merge-tree`). Can go after #373, or as a 10th item once its CI is green |
| #375 feature/23-embedded-tailscale | draft, head a373b373 | Tailscale workstream. Needs the owner's decisions in SESSION-5-REPORT.md (R-009 review rounds in REVIEWS.md). Merges clean onto #378. Carries #363, #371 and #377 by merge, so it goes after them |
| #374 integration/23-session3 | DO NOT MERGE | stale session 3 candidate; close it when the owner is done with it |
| #378 integration/23-session5 | DO NOT MERGE | this manifest's candidate; close it after the stack merges |

## Check after the stack merges

1. `dev`'s Tests run on the last merge commit is green, including `ios-duo`.
2. `git diff 60d844f1 origin/dev` shows only #377's newer head (53f54de4: the version-command check) and
   nothing else. If it shows more, a PR moved after this manifest was written.
