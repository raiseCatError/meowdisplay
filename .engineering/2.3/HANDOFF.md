# Handoff (read this first when resuming)

Last updated: 2026-12-06, end of session 2. **Read SESSION-2-REPORT.md next** (then FINAL-REPORT.md for session 1).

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
| `ci/23-android-20-fixture-guard` (local name `android/23-sender-messages`) | 06e42b4d | #368 | `23-android` |
| `perf/23-streaming-bench` | 39eb325f | none | `23-perf` |
| `feature/23-embedded-tailscale` | b159b540 | none | `23-tailscale` |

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
3. Android: extend the sender-message recording to window workspace, audio, clipboard and file messages.
4. Tailscale, if the owner approves shipping it: app wiring (setting, observed-source and per-host limits,
   remoteEndpoints discovery), xcframework + PrivacyInfo, x86_64 slice, then a manual check on the owner's tailnet.

## Rules that bit this session

- 2026-12-05 ~12:50Z the internal disk fell to 7 GiB free (not from this mission: DerivedData is on T7).
  The owner said to override the storage floor "for now": local builds used `T7_INTERNAL_MIN_KB=4194304`.
  Ask again in a new session before overriding it.

- `$TMPDIR` outside `t7run` is internal `/var/folders`: use `/Volumes/T7Tmp/ai-dev/scratch/23-mission/tmp`.
- `codex exec` needs `< /dev/null` or it waits on stdin. Tell it never to boot simulators.
- `grep -q` after a pipe under `set -o pipefail` gives false negatives (SIGPIPE).
- The release workflow checker forbids `git fetch ... refs/tags` in tests.yml: fetch tags into FETCH_HEAD.
