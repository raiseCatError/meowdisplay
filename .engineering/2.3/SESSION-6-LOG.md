# Session 6 log (2026-12-07): merge stack, #379, release integrity, performance, Android

Owner authorization for this session: the 9-PR stack in MERGE-MANIFEST.md (merge commits, in order, each
head verified), #379 at da4d4c43 after its checks and combined validation, release-tooling corrections for
#375 (no production release runs), TS-07, performance, Android 2.0 seams. Not authorized: #374, #378, #375
merge, anything to main, releases, simulators, devices, tailnet enrollment.

## 1. Merge stack (done)

Each merge: head SHA checked against the manifest, base `dev`, GitHub `MERGEABLE CLEAN`, required checks
(`mac`, `conventional`, `release-tooling`, `android`) successful on that exact SHA, then
`gh pr ready N` and `gh pr merge N --merge --match-head-commit <full sha>`. Helper: T7
`scratch/23-mission/s6/verify-pr.sh PR SHA`.

| # | PR | Head | Merge commit | Notes |
| ---: | --- | --- | --- | --- |
| 1 | #371 | 43edac96 | f8df325a | |
| 2 | #363 | 4382419e | bfc8bf18 | dev tree = #363 head tree (6d15d8f0) |
| 3 | #377 | 53f54de4 | 236a46fe | retargeted to dev after #363; dev+#377 tree = 53f54de4 tree (f5b13340), tested green in run 47688551951 |
| 4 | #364 | 5ddcaa0f | cf63ea4d | |
| 5 | #365 | 81e28cef | 950150f7 | `android` path-skipped (MacTests only), counts as passing |
| 6 | #368 | 78b9f330 | 1077205c | new-workflow run 47749449946 on merge ref 0086f016 (dev 950150f7 + head): all green incl. both Duo shards |
| 7 | #373 | 2c2df386 | e00c3cf6 | |
| 8 | #372 | 2ce176c1 | 295adb9a | |
| 9 | #376 | 89adec89 | 04835458 | |

Resulting dev: **04835458** (tree b522c001). Before merging #373, the predicted final tree (dev + #373 +
#372 + #376 via `git merge-tree`) was computed: it differs from the green candidate #378 (60d844f1) only by
#377's newer head (scripts/ci/install-xcodegen.sh, scripts/ci/test_install_xcodegen.py, exactly
`git diff 29d9d9bd 53f54de4`). After the last merge, dev's tree equals the prediction.

Rule learned (#368, #379): **GitHub does not refresh a PR's merge ref when its base moves.** The first
close/reopen ran the stale merge (old dev, old workflow: jobs `mac`, `ios-duo` only). Check
`gh api repos/R/pulls/N -q .merge_commit_sha` and that commit's parents before trusting a run; the
first close/reopen refreshes the ref, the second runs on it. Stale runs 47749195662 and 47758072019 were
cancelled.

Rule learned: a `workflow_dispatch` Tests run on dev shares the `tests-refs/heads/dev` concurrency group
and displaced the pending dev push run for the same commit (47757053339, cancelled).

Integration validation: Tests `workflow_dispatch` on dev 04835458 = run 47757079595 (see section 1b).

## 2. #379 (QUIC assembly): held, finding

Head da4d4c43 unchanged. New-workflow run on merge ref 0071f04a (dev 04835458 + da4d4c43): 47758164671.

Code review of the combined behaviour with #373 (`ReceiverFramePipeline.ingestQUICMedia`): synchronous in
the actor (no `await` between taking the assembler out and putting it back, so no reentrant call sees a
missing assembler); the framing-error path clears every assembler through `failQUIC` as before; the
mid-frame check at stream end reads the re-inserted assembler; generation change clears all (line 237).

**Memory finding**: in place, removing the delivered prefix keeps the buffer's allocation. When a frame
straddles reads, a 6 MB keyframe's allocation (7,328 KiB) stays until the buffer next drains (112 KiB on
dev's pattern). A drained buffer is released. Measured with `malloc_zone_statistics`
(T7 `scratch/23-mission/s6/qmem/`). Because memory use was a merge condition, #379 was **not merged**.

Fix: PR #381 (`perf/23-quic-assembly-release`, d2102a14, stacked on #379, base dev): the remainder (at
most the chunk just appended) goes into a fresh buffer. 1 KiB held; 6 MB keyframe 1.59-1.85 ms vs
1.00-1.04 ms for #379 alone (regrowth), dev 3.6-5.5 ms. Reserving the declared length was faster (0.86 ms,
64 KiB held) but rejected: 4 header bytes would allocate up to 32 MiB. New test fails without the fix
(2,637,824 bytes held). Needs owner approval (substantive head change).

## 3. Release integrity for #375 (branch `feature/23-tailscale-release-integrity`, based on a77e72ef)

- af2cd118 notices: NOTICES.txt lacked the licenses of vendored packages the slices link
  (klauspost/compress internal/snapref, zstd/internal/xxhash) and the PATENTS grants (Go, golang.org/x,
  tailscale.com). Now every license/notice/patents file at module root and between linked packages and
  the root; `check-notices.sh` rebuilds the text independently from the `go mod verify`-checked cache and
  requires it byte for byte; BUILD-INFO records each NOTICES.txt digest for verify-framework.sh.
  Packaging suite 37/37 (5 new cases). Framework rebuilt in `23-tailscale/build/tailscale` (outside
  `t7run`: under t7run the build died with SIGTRAP, exit 133, after `go mod verify`).
- bfcebe0e release workflows: Mac digest binding (mac-verified-dmgs artifact from verify-artifacts;
  publication matches it before MEOW_TAILNET_CHECKED_BY_DIGEST; record checks all four files against
  verify-artifacts/verify-feeds outputs), iOS build / verify-ipa / upload split (fastlane
  `build_candidate`, `upload_verified_ipa`), checker entry-point rules (unconditional required steps,
  no PATH xcodegen in credentialed jobs, bound artifacts uploaded once, never overwritten). Release
  tooling suite 207 runs, 0 failures; workflow checker tests 32.
- Codex review: brief/output T7 `scratch/23-mission/reviews/s6-release-integrity-*`.
