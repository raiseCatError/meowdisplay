# Session 6 report (2026-12-07): merge stack, integration, #379, release integrity, TS-07, Android 2.0

Details and evidence: SESSION-6-LOG.md. Reviews: REVIEWS.md R-017 to R-020.

## 1. Merge stack and dev

All nine authorized PRs were merged into `dev` in the authorized order. Each was a merge commit, made with
`--match-head-commit` on the manifest head, after the base, mergeability and required checks were verified
on that exact SHA. No protection was bypassed.

| PR | Head | Merge commit |
| --- | --- | --- |
| #371 | 43edac96 | f8df325a |
| #363 | 4382419e | bfc8bf18 |
| #377 | 53f54de4 | 236a46fe |
| #364 | 5ddcaa0f | cf63ea4d |
| #365 | 81e28cef | 950150f7 |
| #368 | 78b9f330 | 1077205c |
| #373 | 2c2df386 | e00c3cf6 |
| #372 | 2ce176c1 | 295adb9a |
| #376 | 89adec89 | 04835458 |

**dev = 04835458** (tree b522c001). It equals the tree predicted before the last three merges.

Not merged, as instructed: #374 and #378.

## 2. Combined integration verification

Tests `workflow_dispatch` on dev 04835458 is run **47757079595**, all green:
- changes, mac-tests, apple-builds;
- both iPhone Duo UI shards;
- mac, android (the released v2.0.0 core against the fixtures), release-tooling, press-kit.

This is the full suite on the exact merged commit.

## 3. #379

Head da4d4c43 is unchanged. Its latest run, 47758164671, was green, Duo included, on a refreshed merge ref (dev
04835458 + da4d4c43). The earlier `ios-duo` failure did not recur.

The combined behaviour with #373 was reviewed and is correct:
- the assembler is taken out and put back synchronously inside the actor;
- framing errors still clear every assembler;
- a generation change clears all of them.

**Not merged.** Memory use was a merge condition, and #379 alone keeps a 6 MB keyframe's allocation (7,328 KiB)
until the buffer next drains. The fix is draft **#381** (d2102a14, stacked on #379), run 47759755478 green:
1 KiB held, and the 6 MB keyframe takes 1.59-1.85 ms against 3.6-5.5 ms on dev. The fix changes the head's
code substantively, so it needs your approval. Merging #379 alone would land the retention.

## 4. Tailscale packaging (#375) and TS-07

- #375: a77e72ef was green (run 47701552701). Its head is now **8ad59b03**: the test's dummy `TS_AUTHKEY`
  value, which secret scanning flagged (alert #1, a false positive: never a real key), is now
  `invalid-auth-fixture`. The focused scrub test passes. History was not rewritten and the alert is open
  for you to close. 8ad59b03 needs its own CI run. Not merged (not authorized). Details: SESSION-6-LOG.md
  section 7.
- Release-integrity corrections are in draft **#382** (`feature/23-tailscale-release-integrity`, base #375's
  branch):
  - af2cd118: the notices hold every linked module's license files and PATENTS. `check-notices.sh`
    rebuilds them from the verified module cache and requires an exact match.
  - bfcebe0e: Mac digest binding from verify-artifacts to publication; the iOS build, verify-ipa and
    upload are split; the checker rules check entry points.
  - 02ddd99d (fixes every Medium in Codex R-017):
    - the App Store Connect key is out of the build job;
    - `shasum --strict` and 64-hex line checks;
    - a checker rule and test for each gap;
    - the IPA's bundle id, version and build are read from the IPA itself;
    - the overlay is applied in `go list`.
  - The pinned XcodeGen and the verified dependency architecture are kept.
  - Local results: release suite 212 runs with 0 failures; workflow checker 37 tests; packaging 37/37;
    check-notices OK on all three slices.
  - No production release workflow was run.
- **#382 CI:** `tailnet-apps` failed in "Build MeowTailnet.xcframework from the pins" (run 47762872191). The
  exit was 133 (SIGTRAP) with no output.
  - Root cause, from the macOS crash report: `/bin/bash` 3.2 itself died with "BUG IN CLIENT OF LIBMALLOC:
    memory corruption of free block" on the child side of `fork`.
  - af2cd118's notices walk forked `find` for every directory level of every linked package, hundreds of
    them, and grew a shell string.
  - It reproduced locally under `t7run`, twice.
  - Fix 9fc28b90 (pushed): awk lists the directories in one pass, and `find` reads them in one xargs batch.
  - The file set was checked equal to the old algorithm's (35 files, from a 312-row package list).
  - The full build now passes under `t7run`, and three more macOS-slice builds passed with no new crash
    report. The release suite passes (212 runs, 0 failures).
  - NOTICES.txt is byte-identical to the earlier good build on
    all three slices, and `check-notices.sh` and `verify-framework.sh` pass.
- **TS-07: closed by analysis, no product change.** A record-first redesign was built and tested, and Codex
  found a Medium in each version (R-018, R-019). Codex R-020 then confirmed that no production lookup can
  see the baseline's gap: every lookup runs at TLS `.ready` or later, and that needs bytes the relay
  carries only after the record exists. The redesign was dropped (patches on T7), so the bridge stays as
  it was. Refusal behaviour and peer identity checks are unchanged.
- Unchanged and kept: the manual route, off by default, identity pinning, pairing, admission and input
  authorization, and the three ownership patches. No tailnet enrollment was done.

## 5. Performance (reproducible on the host)

| Change | Measure | Before | After | Where |
| --- | --- | ---: | ---: | --- |
| Annex-B scan (#373, merged) | receiver scan per frame | every byte | NAL headers only | PERFORMANCE.md lead 3 |
| Sender packaging, one copy (#373, merged) | per-frame packaging | see PERFORMANCE.md session 4 | | `scripts/perf/` |
| QUIC assembly CoW (#379, held) | 6 MB keyframe | 4.16 ms | 0.79 ms | `scripts/perf/quic-media-assembly-bench.swift` |
| QUIC retention (#381, needs approval) | held after a 6 MB keyframe | 7,328 KiB | 1 KiB | T7 `scratch/23-mission/s6/qmem/` |

Checked without change: the TCP deframer copies once per frame, and send backpressure is bounded.

Adaptive bitrate, fps and resolution were not tuned. The simulations show weak spots under jitter and thermal
ramps, but there is no device evidence; that needs the #123 hardware protocol.

## 6. Android 2.0

- **Granted Remote Finder:** draft #383, 6b33f78a. The seam is DEBUG-only; consent is decided as in
  production.
- **Clipboard transfer, both directions:** draft #384, 7b8f2877, stacked on #383. No seam or presenter
  was needed: the owner's stored Always Allow policy is the production grant path.
- Each is recorded from a real MacSender and replayed against the v2.0.0 core:
  - Swift compare mode passed 3/3;
  - Kotlin passed 5/5 locally;
  - a digest mutant fails.
- **Window Mode: deferred.** It needs a capture and window-source protocol across `WindowWorkspaceEngine` and
  `WindowBrowserService`, which is a redesign and not a narrow seam.
- No consent presenter was added to any build. Android product work and F-Droid stayed deferred.

## 7. Outstanding gates

Release gates (owner; none was run this session):
1. Merge decisions:
   - #381, then #379 (or both together);
   - #375, after physical QA;
   - #382, after its CI is green;
   - #383 and #384.
2. A real signed release candidate: Developer ID export, notarization, mounting the real DMG, and the iOS
   IPA through verify-ipa with real signing.
3. Move `build` out of the `ios-upload` environment into a signing-only environment. This is a
   repository settings change.
4. Promote dev to main, publish, submit to the App Store, deploy the website, release-publish: all for the
   owner.
5. Close secret scanning alert #1 as a false positive (a test fixture). It stays open because earlier
   commits keep the old string, and history was not rewritten.

Physical QA gates (owner devices; none was run):
1. TAILNET-QA-CHECKLIST.md, items 1-18, on a real tailnet: enrollment, trust, connections, resource use,
   diagnostics.
2. #123 per-stage latency on a physical Mac with an iPad/iPhone and an Android device. This is what the
   adaptive tuning needs.
3. Android 2.0 on a real device against a 2.3 dev Mac: granted Remote Finder, clipboard both ways, Window
   Mode.
4. The #379/#381 QUIC path on a device: keyframe latency and memory over a long session.
