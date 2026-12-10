# Handoff (read this first when resuming)

## Sessions 9-10 (11 December): start here

[RELEASE-READINESS.md](RELEASE-READINESS.md) is the current merge order, CI, review queue, the short phone
check and the release gates. Work log: [SESSION-10-PHONE-FREE.md](SESSION-10-PHONE-FREE.md), then
[SESSION-9-CHECKPOINT.md](SESSION-9-CHECKPOINT.md). Nothing merged or published.

## Session 8 (10 December): owner QA findings

Start with [SESSION-8-REPORT.md](SESSION-8-REPORT.md): branches, heads, tests, the QA build and the owner
QA steps. Latency cause and evidence: [SESSION-8-LATENCY.md](SESSION-8-LATENCY.md). Design-only notes:
[multiple accounts](SESSION-8-MULTI-ACCOUNT.md), [biometric Mac unlock](SESSION-8-REMOTE-UNLOCK.md).
Branches pushed; draft PRs #388–#392; nothing merged; QA build 9000111 not installed. Codex usage is exhausted until 12 December: the address, verifier and
account branches still need their independent review. T7Tmp is at ~5 GiB free (t7run's floor).

## Session 7 QA handoff

**Installation, 8 December:** see [SESSION-7-INSTALL.md](SESSION-7-INSTALL.md). all three QA apps are installed; owner QA is next.

**Integration review and owner prep, 8 December.** Use the [independent review ranges and two-device sequence](SESSION-7-QA.md#owner-pass--8-december-2026) and [development-signed build procedure](SESSION-7-OWNER-BUILD.md). Hardware confirmed for this pass: M2 MacBook Air and iPhone 14 Pro Max. No installable device artifact was retained by the verified CI run. T7Tmp is below its floor. First clear the storage prerequisite through owner-managed space, then compare existing signing identities before preparing an in-place update. The next independent verdict, physical installation, enrollment and integrations each remain pending.

Start with [SESSION-7-REPORT.md](SESSION-7-REPORT.md). The combined candidate is `codex/23-session7-qa` at `3576db03b354223ca8a93585512c3e2992dc738d`. Full development CI passed. Both Android compatibility PRs merged into `dev` at `710451ec8d9eff0f369dbd9dff8eb30609ac6230`. Drafts #375, #382 and #385 are ready for owner review. Draft #387 separately fixes the CI artifact lookup on partial reruns. The next action is to review the exact ranges and run [physical QA](SESSION-7-QA.md) on this candidate.

The earlier session snapshots below are retained for provenance.

## Session 6 heads

dev = **04835458** (the authorized 9-PR stack, merged in order; integration run 47757079595 all green incl. Duo).

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) | State |
| --- | --- | --- | --- | --- |
| `perf/23-quic-media-assembly` | da4d4c43 | #379 (draft) | `23-perf-quic` | green; held (memory finding) |
| `perf/23-quic-assembly-release` | d2102a14 | #381 (draft, stacked on #379) | `23-perf-quic2` | green; needs owner approval |
| `feature/23-embedded-tailscale` | 8ad59b03 | #375 (draft) | `23-ts375` | a77e72ef green (47701552701); 8ad59b03 replaces the scanned dummy key (needs CI); not authorized to merge |
| `feature/23-tailscale-release-integrity` | 9fc28b90 | #382 (draft, base #375's branch) | `23-tailscale` | 9fc28b90 fixes the bash 3.2 SIGTRAP in the notices build; CI pending |
| `android/23-granted-remote-finder` | 6b33f78a | #383 (draft, base dev) | `23-android` | Swift + Kotlin pass locally |
| `android/23-clipboard-transfer` | 7b8f2877 | #384 (draft, base #383's branch) | `23-android` | Swift + Kotlin pass locally |
| `fix/23-tailnet-peer-record-first` | 17184cc5 | none, **not pushed, dropped** | `23-ts07` | TS-07 closed by analysis (R-020) |

Do not merge: #374, #378 (stale integration candidates), #375 (owner), #379/#381 (owner decision on #381).

Local runners this session:
- Released Android core: T7 `scratch/23-mission/released-android/AndroidReceiver` (v2.0.0 extract). Copy the
  fixtures and `scripts/ci/released-android/*.kt` in, then run
  `t7run ./gradlew --no-daemon :core:test --tests 'com.raisecaterror.meowdisplay.core.MacToAndroid20Test'`.
- Xcode in `23-android`: the project is generated with the pinned xcodegen (`scripts/ci/install-xcodegen.sh`).
  DerivedData is `/Volumes/XcodeBuilds/DerivedData/23-android`.

## Session 5 heads

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) |
| --- | --- | --- | --- |
| `feature/23-embedded-tailscale` | a77e72ef | #375 (draft) | `23-tailscale` |
| `ci/23-pinned-xcodegen` (base `ci/23-validation-redesign`) | 53f54de4 | #377 (draft) | `23-xcodegen` |
| `integration/23-session5` | 60d844f1 | #378 (DO NOT MERGE) | `23-integration5` |
| `perf/23-quic-media-assembly` | da4d4c43 | #379 (draft) | `23-perf-quic` |

Unchanged this session: #371 43edac96, #363 4382419e, #364 5ddcaa0f, #365 81e28cef, #368 78b9f330,
#373 2c2df386, #372 2ce176c1, #376 89adec89. #374 stays DO NOT MERGE (stale).

R-009 work (T7 `scratch/23-mission/s5/r009/`): `kern/` C reproducer, `cfg/{U,P1,P2,P12,P123}` the five source
configurations, `cmp/` the round-robin comparison, `v5/` the patched source the current 0003 is generated from
(`git diff --no-index cfg/P12/F v5/F` for tailscale.go, tailscale.h, tailscale_accept_test.go, fd_other.go,
fd_linux.go), `mutate-v5.sh` (16 mutations, named `--- FAIL` only; output `mutate-v5.log`). Codex briefs and outputs: `scratch/23-mission/reviews/s5-*`.
Codex: pass `< /dev/null`, and tell it to work from local files only (its provider stopped a run that searched
kernel sources on the web).

#375 after the round-5 verdict: 283608c8 fixed the relay's peer-record ordering (CI failure on 66d3f468) and the
test-script comment ("four reworks"). a77e72ef added a deterministic test for that ordering (REVIEWS.md R-016).
The libtailscale patches and the framework did not change after 66d3f468. Relay scripts: T7 `scratch/23-mission/s5/relay/`.

The verified framework build is `23-tailscale/build/tailscale` (rebuilt for 66d3f468 with
`DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer`: xcode-select points at the beta).

## Session 4 heads

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) |
| --- | --- | --- | --- |
| `feature/23-embedded-tailscale` | e7323b5c | #375 (draft) | `23-tailscale` |
| `perf/23-streaming-bench` | 2c2df386 | #373 (draft) | `23-perf` |
| `ci/23-android-20-fixture-guard` (local name `android/23-sender-messages`: push with `HEAD:ci/23-android-20-fixture-guard`) | 78b9f330 | #368 | `23-android` |
| `fix/23-display-scaling-hint` | 89adec89 | #376 (draft) | `23-scaling` |
| `integration/23-session3` | 27614bec on origin; local merges not pushed | #374 (DO NOT MERGE) | `23-integration` |

Unchanged this session: #371, #363, #364, #365, #372.

Tailscale build: the verified in-repo build is `23-tailscale/build/tailscale` (Go toolchain and module cache
in its `.work`). The session 3 output `scratch/23-mission/s3/ts-out` keeps only its xcframework (its `.work`
was removed for space). Local host tests: `scratch/23-mission/s3/xct.sh` / `run-full.sh` (swiftc + xctest,
no Xcode project). Internal disk is at the 8 GiB floor: no local Xcode builds.

## Session 3 heads

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) |
| --- | --- | --- | --- |
| `feature/23-embedded-tailscale` | 2f05ab38 | #375 (draft) | `23-tailscale` |
| `fix/370-launch-runloop-reentry` | 2ce176c1 | #372 (draft) | `23-fix370` |
| `perf/23-streaming-bench` | 39eb325f | #373 (draft) | `23-perf` |
| `ci/23-validation-redesign` | 4382419e | #363 | `23-ci` |
| `ci/23-android-20-fixture-guard` | 9c0cfc4a | #368 | `23-android` |
| `integration/23-session3` | 27614bec | #374 (DO NOT MERGE) | `23-integration` |

Tailscale scratch: build output `scratch/23-mission/s3/ts-out` (rebuild:
`scripts/tailscale/build-libtailscale.sh OUT macos ios ios-sim xcframework`; patch tests:
`scripts/tailscale/test-libtailscale-patches.sh OUT`; interop: `scripts/tailscale/interop.sh OUT WORK`). Local
host tests without Xcode project generation: `scratch/23-mission/s3/run-full.sh WORKTREE NAME TESTFILES...`.
Pass `-module-cache-path` on T7 to every local `swiftc` (its default cache is on the internal disk).

## State

- origin/dev = 83d3b467 (merge of #362). origin/main = a4e9f38d. Released: Mac 2.2.0, iOS 2.2.1
  (release/2.2.1@dbcb8069, no tag), Android 2.0.0 (tag v2.0.0).
- The main checkout `~/Projects/MeowDisplay` is on `feature/press-kit-2.0` with someone else's
  uncommitted changes. Leave it alone and work in T7 worktrees.
- Open PRs not created by this mission: #360 (docs promotion to main, owned by another automation)
  and #298 (Android clipboard bound).
- Nothing of this mission is merged. Merging into dev is the owner's call (no auto-merge).

## Session 2 additions (2026-12-06)

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) |
| --- | --- | --- | --- |
| `ci/23-validation-redesign` | 23e34f9a | #363 | `23-ci` |
| `test/23-host-behavior` | 43edac96 | #371 (draft) | `23-host` |
| `ci/23-android-20-fixture-guard` (local name `android/23-sender-messages`) | 208c1275 | #368 | `23-android` |
| `perf/23-streaming-bench` | 39eb325f | none | `23-perf` |
| `feature/23-embedded-tailscale` | a30417af | none | `23-tailscale` |

Tailscale scratch (not in git): build output and Go toolchain/module cache at
`/Volumes/T7Tmp/ai-dev/scratch/23-mission/tailscale/out` (rebuild with
`scripts/tailscale/build-libtailscale.sh OUT macos ios ios-sim`; the iOS slices there predate the quiet-logs
overlay, rebuild before linking them). Interop: `scripts/tailscale/interop.sh OUT WORK` (about 70 s).
Codex briefs and logs: `/Volumes/T7Tmp/ai-dev/scratch/23-mission/reviews/s2-round{1,2}-*`.

## Session 1 branches (all pushed to origin, worktree `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-ci`)

| Branch | Head | PR | What |
| --- | --- | --- | --- |
| `ci/23-validation-redesign` | 602a4b24 (runs 7, 8, 9 green) | #363 (draft, into dev) | CI-02/03/04, Duo shards and settle (D-001..D-010), reviews R-001 to R-005 addressed |
| `test/23-fast-reconnect-tests` | 5ddcaa0f | #364 (draft, into dev) | CI-05: three slow macOS unit tests made fast, each checked by a mutation; R-003 B1/B2 fixed |
| `fix/23-capture-recovery-test` | 81e28cef | #365 (draft, green) | #258: seeded capture-ownership sequence test (worktree `.../23-p1`) |
| `ci/23-duo-control` | 3b424d96 | #366 (closed) | same-time control run of dev's workflow |
| `ci/23-and02-probe` | a9ff460c | #367 (closed) | AND-02 probe (worktree `.../23-probe`) |
| `ci/23-mac-probe` | cf3f2418 | #369 (closed) | non-Duo `mac` probe (worktree `.../23-macprobe`) |
| `ci/23-android-20-fixture-guard` | 4b727695 | #368 (draft) | AND-02: the released 2.0 core tests against changed fixtures |
| `ci/23-duo-fold-snapshot` | c368b3d4 | none | superseded: cherry-picked into #363 (514b170b) |
| `mission/2.3` | this | none | records (worktree `.../23-mission`) |

## Measurements

CI-RESULTS.md ends with a summary table. `mac` 10.0 to 13.0 min (baseline 16.0); non-Duo PR about 11.3 min;
`ios-duo` 35.6 to 37.9 min (baseline 47.0), green in runs 7, 8 and 9 with the 15-min settle. The 15 to 25 min
comprehensive target and the 60 % cut are not met (FINAL-REPORT.md section 1).

## Next actionable tasks

1. Owner decisions in SESSION-2-REPORT.md section 5 (they replace FINAL-REPORT.md section 9's D-010 and
   ADR-001 items).
2. If `dev` moves: merge `origin/dev` into each draft branch (no force-push), rerun CI, record the run.
3. Android: audio and max FPS are recorded (session 3); workspace, clipboard and files need receiver-initiated
   requests in the recorder.
4. Tailscale, if the owner approves shipping it: stage the xcframework in the release jobs, a full Xcode build
   with it embedded, then a manual check on the owner's tailnet (#375).

## Rules that bit this session

- 2026-12-05 ~12:50Z the internal disk fell to 7 GiB free (not from this mission: DerivedData is on T7).
  The owner said to override the storage floor "for now": local builds used `T7_INTERNAL_MIN_KB=4194304`.
  Ask again in a new session before overriding it.

- `$TMPDIR` outside `t7run` is internal `/var/folders`: use `/Volumes/T7Tmp/ai-dev/scratch/23-mission/tmp`.
- `codex exec` needs `< /dev/null` or it waits on stdin. Tell it never to boot simulators.
- `grep -q` after a pipe under `set -o pipefail` gives false negatives (SIGPIPE).
- The release workflow checker forbids `git fetch ... refs/tags` in tests.yml: fetch tags into FETCH_HEAD.
