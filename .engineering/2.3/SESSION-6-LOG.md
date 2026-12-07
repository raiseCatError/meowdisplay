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

Integration validation: Tests `workflow_dispatch` on dev 04835458 = run 47757079595: **all green**
(changes, mac-tests, apple-builds, duo-tests (1) and (2), mac, android, release-tooling, press-kit). This is
the complete suite, the full iPhone Duo UI suite in both shards, on the exact merged dev commit.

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
- Codex R-017 on a77e72ef..bfcebe0e (brief/output T7 `scratch/23-mission/reviews/s6-release-integrity-*`): no High.
  M1 the iOS build job held the App Store Connect key; M2 malformed digest lines pass plain `shasum -c`
  (confirmed locally: exit 0 with a malformed line, exit 1 with `--strict`); M3 checker gaps (`|| :`, commented
  commands, default shells, verify-ipa outputs, bound-upload conditions, expression names, job/workflow env);
  M4 the recorded build number was the build job's claim, not read from the IPA. Lows: overlay in `go list`;
  notice header ambiguity and artifact-name collisions on rerun (both fail closed: accepted, documented).
- 02ddd99d fixes all four Mediums and the overlay Low: `number` job (key only) / `build` (signing only, no ASC
  key, read-only match) / `verify-ipa` (reads bundle id, version, build from the IPA; outputs bound to its check
  step; artifact id must be numeric) / `upload` / `record` (records what verify-ipa read); `--strict` and
  64-hex digest checks in record, sign-feeds and publication; checker rules for every M3 gap with regression
  tests. Checker passes the real workflows; workflow checker tests 37 (the commit message says 42: wrong, 37 is
  right); release suite 212 runs, 0 failures; check-notices OK on all three slices; packaging 37/37.
- Pushed; draft PR #382 (base `feature/23-embedded-tailscale`), CI run 47762872191.
- Left for the owner: `build` still runs in environment `ios-upload` (it references no ASC secret, enforced by
  the checker); a signing-only environment is a repository settings change.

## 4. TS-07 (relay peer-record race): closed by analysis, no product change

A record-first redesign was built and tested (`fix/23-tailnet-peer-record-first`, 2a5e559d and 17184cc5 on
a77e72ef, worktree T7 `worktrees/meowdisplay/23-ts07`): bind 127.0.0.1:0, publish a pending record, connect,
mark it live; lookups wait up to 1 s on a pending record. Mutants failed its tests 20/20 and the relay class
passed 100/100. Codex found a Medium in each version (R-018: a wildcard `SO_REUSEADDR` bind can take the bridge's
port, fixed in 17184cc5; R-019: a waiting lookup can cross connection lifetimes on a reused tuple, plus a
synchronous wait on the main actor or `receiver.video`).

Then the question changed: can any production lookup observe the baseline's gap? Codex R-020 confirmed no.
The Mac's connect-request and the receiver both look up the peer at TLS `.ready` or later. The receiver holds
connections until TLS is ready, and `.ready` needs bytes that flow only after the record exists. R-016
finding 2's "refuses a connection" was wrong: nothing refuses, and no label shows the gap even briefly.
**Outcome: no bridge change. TS-07 closed by analysis; the redesign is dropped** (patches in T7
`scratch/23-mission/s6/ts07/redesign/`, branch not pushed).

## 5. Android 2.0 seams

- **Remote Finder, granted** (AND-04a): draft PR #383 (`android/23-granted-remote-finder`, 6b33f78a, base dev).
  - A DEBUG-only `MacSender.useRemoteFileRootsForTesting`; the product path is unchanged.
  - The recording now covers the test folder granted read-only (`state: "ready"`), a listing, a download and a
    ranged read. It then covers revocation, asking again and declining.
  - Kotlin checks these against the v2.0.0 core: the roots, the read-only grant, entry kinds, sizes and dates,
    the download's mime type, and the reassembled bytes with 2.0's range digest.
  - No consent presenter was injected: the owner's grant goes through `FileBrowserService`'s own decision.
  - CI run 47764818735: success (PR title). The Tests run was queued at the time of writing.
- **Clipboard transfer** (AND-04b): draft PR #384 (`android/23-clipboard-transfer`, 7b8f2877, stacked on #383).
  - The owner's stored Always Allow policy is the real grant path: no prompt, no presenter. The hub uses its
    own pasteboard and defaults suite, never this Mac's clipboard.
  - The recording covers join, ready, a small inline copy, and a 28,000-byte copy that Android reads as a
    range. It also covers a 28,000-byte copy on Android: the Mac reads it back and it lands on the hub's
    pasteboard.
  - Event `at` is replaced by a fixed moment.
  - Swift compare mode passed 3/3.
  - Kotlin against v2.0.0 (locally, as CI runs it) passed 5 tests. A corrupted range digest fails it.
  - Kotlin checks:
    - the events parse and apply in order through `ClipboardSync`;
    - the range is reassembled through `ClipBlobFetch`, with the range and whole digests;
    - the Mac's read is one that 2.0's `ClipBlobWire.answer` serves.
- **Window Mode: deferred, needs its own design.**
  - `WindowWorkspaceEngine` and `WindowBrowserService` call ScreenCaptureKit and Accessibility directly. The
    test host also has no screen-capture permission.
  - Recording a 2.0 Window Mode session needs a capture and window-source protocol injected into both.
    That is a capture-engine refactor, not a narrow seam.
  - Today's coverage: the welcome's `workspaceFeatures`, and the layout vectors (`fixtures/workspace`) that
    the 2.0 core replays.
  - Not covered: the Window Mode message flow (window lists, workspace state, menus).

## 6. CI at the end of the session

- dev 04835458, integration run 47757079595: all green, both Duo shards included.
- #379 da4d4c43: latest run 47758164671 success, Duo included. The earlier `ios-duo` failure did not recur.
  Still **held** for the memory finding (section 2).
- #381 d2102a14: run 47759755478 success. Needs owner approval.
- #375 a77e72ef: run 47701552701 success. **Not merged** (owner).
- #382 02ddd99d: run 47762872191 `tailnet-apps` failed in "Build MeowTailnet.xcframework from the pins": exit 133
  (SIGTRAP), no output, about 2.5 min after `go mod verify`, on a cache miss.
  - This was af2cd118's bug, not the runner's. The same crash happened locally under `t7run` (section 3 had
    noted it as a t7run quirk).
  - `~/Library/Logs/DiagnosticReports/bash-2026-12-07-*.ips` shows `/bin/bash` 3.2 with
    `EXC_BREAKPOINT` / "BUG IN CLIENT OF LIBMALLOC: memory corruption of free block" in a fork child.
  - The process died during `notices()`: NOTICES.txt was cut off after the gvisor section.
  - Fix 9fc28b90: awk walks the directories and `find` runs in one xargs batch; no per-directory forks and
    no growing string.
  - Its output equals the old algorithm's (a Python re-implementation over the 312-row package list:
    35 = 35 files).
  - Full build (macos ios ios-sim xcframework) under `t7run`: exit 0. NOTICES.txt is byte-identical to
    the 10:12 build on all three slices; check-notices and verify-framework are OK. Build output: T7
    `scratch/23-mission/s6/ts-build`.
- #383 6b33f78a and #384 7b8f2877: Tests runs queued.

## 7. Secret scanning alert #1: false positive, fixture replaced

- **Alert.** GitHub secret scanning alert #1 (`tailscale_api_key`, opened 2026-12-06) points at
  `MacTests/IntegratedTailnetTests.swift:495` in commit 2f05ab38.
- **What it is.** The value was `tskey-auth-should-never-be-used`, a made-up string in
  `testTailscaleEnvironmentVariablesNeverReachTheNode`. That test sets `TS_AUTHKEY` and checks that
  `TailnetLibrary.scrubTailscaleEnvironment()` removes it. It was never a real key. It only had a key's
  `tskey-auth-` prefix. **This is a false positive.**
- **Fix.** 8ad59b03 on `feature/23-embedded-tailscale` (#375's head is now **8ad59b03**) uses
  `invalid-auth-fixture`. The scrub removes every `TS_*` variable by name, never by value, so the
  assertions check the same thing. No other `tskey` string is on the branch.
- **Test.** `IntegratedTailnetTests/testTailscaleEnvironmentVariablesNeverReachTheNode` passes. It was built
  with the full MacTests source set (`scratch/23-mission/s6/ts375-full-only.sh`, log `s6/ts375-full.log`).
- **Not done, by instruction.** History was not rewritten, so the old string stays in earlier commits. Secret
  scanning was not disabled. The alert was left open: closing it as a false positive or "used in tests" is
  the owner's call in GitHub's UI.
- **Effect on #375.** Its head changed, so it needs a new CI run. #382's branch is based on a77e72ef and
  still carries the old line in its tree. Merging into #375's branch takes the new line, because #382 does
  not touch that file.
