# Handoff (read this first when resuming)

Last updated: 2026-12-05, session 1 (about 12:00Z).

## State

- origin/dev = 83d3b467 (merge of #362). origin/main = a4e9f38d. Released: Mac 2.2.0, iOS 2.2.1
  (release/2.2.1@dbcb8069, no tag), Android 2.0.0 (tag v2.0.0).
- The main checkout `~/Projects/MeowDisplay` is on `feature/press-kit-2.0` with someone else's
  uncommitted changes. Leave it alone and work in T7 worktrees.
- Open PRs not created by this mission: #360 (docs promotion to main, owned by another automation)
  and #298 (Android clipboard bound).
- Nothing of this mission is merged. Merging into dev is the owner's call (no auto-merge).

## Branches (all pushed to origin, worktree `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-ci`)

| Branch | Head | PR | What |
| --- | --- | --- | --- |
| `ci/23-validation-redesign` | 6e9f6b3f (run 6) | #363 (draft, into dev) | CI-02/03/04 + Duo shards (D-001..D-008), reviews R-001 and R-002 addressed |
| `test/23-fast-reconnect-tests` | 5ddcaa0f | #364 (draft, into dev) | CI-05: three slow macOS unit tests made fast, each checked by a mutation; R-003 B1/B2 fixed |
| `fix/23-capture-recovery-test` | 81e28cef | #365 (draft, green) |
| `ci/23-duo-control` | 3b424d96 | #366 (draft control, never merge) | #258: seeded capture-ownership sequence test (worktree `.../23-p1`) |
| `ci/23-android-20-fixture-guard` | 4b727695 | none yet | AND-02: the released 2.0 core tests against changed fixtures |
| `ci/23-duo-fold-snapshot` | c368b3d4 | none | superseded: cherry-picked into #363 (514b170b) |
| `mission/2.3` | this | none | records (worktree `.../23-mission`) |

## Measurements so far

CI-RESULTS.md: run 1 (`mac` 9.2 min vs 16.0; Duo 40.7 vs 47.0, of which 32 min was the unsharded suite) and run 2
(step wait works, gate false negative found and fixed). Run 3 = 47516883726 on f23dd81e: the
first sharded run. Record its timings in CI-RESULTS.md: apple-builds steps, shard boot, wait,
test minutes, and ios-duo's verdict output.

## Next actionable tasks

1. **Duo reliability on #363 is the open P0 question.** Runs 1, 3, 4 and 5 failed on the hosted
   Duo: single wake touches after a rotation (now behind a logged three-touch helper) and
   accessibility queries that time out with the app idle. Load average at shard test start is 600 to
   780 and rising (runs 3 to 5). Run 6 (47529466464, 6e9f6b3f) logs the busiest processes at test
   start. Control PR #366 runs dev's unchanged workflow with the full suite (47529482028), on the same
   runners at the same time. Compare: if dev's suite passes and the shards don't, test later after
   boot (a settle step) or find the busy process; if both fail, it is the runners.
2. Close control PR #366 after its run (it is a measurement, never merged). Delete its branch only
   with the owner's say-so? No: it is this mission's own isolated branch; closing the PR is enough.
3. CI-05 #364 and #258 #365 are green drafts. AND-02 (`ci/23-android-20-fixture-guard`) needs a draft
   PR once #363 is idle (it touches tests.yml, so it runs the full suite: 4 macOS jobs).
4. A comparable non-Duo PR `mac` measurement on the new workflow (expect about 9 min, bounded by
   mac-tests).
5. Final report.

## Rules that bit this session

- 2026-12-05 ~12:50Z the internal disk fell to 7 GiB free (not from this mission: DerivedData is on T7).
  The owner said to override the storage floor "for now": local builds used `T7_INTERNAL_MIN_KB=4194304`.
  Ask again in a new session before overriding it.

- `$TMPDIR` outside `t7run` is internal `/var/folders`: use `/Volumes/T7Tmp/ai-dev/scratch/23-mission/tmp`.
- `codex exec` needs `< /dev/null` or it waits on stdin. Tell it never to boot simulators.
- `grep -q` after a pipe under `set -o pipefail` gives false negatives (SIGPIPE).
- The release workflow checker forbids `git fetch ... refs/tags` in tests.yml: fetch tags into FETCH_HEAD.
