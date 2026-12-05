# MeowDisplay 2.3 mission: final report (session 1, 2026-12-05)

Nothing in this report is merged, released or deployed. Every change is on a pushed development branch
with a draft PR into `dev`. Merging is the owner's decision. Details are in the other files of
`.engineering/2.3/` on branch `mission/2.3`.

## 1. CI before and after (P0)

Baseline: 200 runs of `tests.yml`, 2026-11-21 to 12-03 (CI-BASELINE.md). After: PR #363's runs on the same
hosted image, 2026-12-05 (CI-RESULTS.md).

| | Baseline | After (PR #363) | Change | Target |
| --- | --- | --- | --- | --- |
| `mac` check, the required PR check | 16.0 min median (p90 18.2) | 10.0 to 13.0 min (runs 3 to 9) | −19 % to −38 % | 5 to 10 min: met on the fastest runs only |
| Duo verdict `ios-duo` (comprehensive) | 47.0 min median (p90 59.8) | 35.6 to 37.9 min (runs 7, 8, 9) | −19 % to −24 % | 15 to 25 min: **not met** |
| Duo failure rate | 20 of 57 finished jobs failed | 0 accessibility-query timeouts since the settle in 8 shard runs (runs 7, 7b, 8, 9) | | |
| Critical path cut | | −19 % to −24 % (Duo); −19 % to −38 % (`mac`) | | 60 %: **not met** |

What changed (PR #363, decisions D-001 to D-010):

- `mac` is an aggregator over two parallel jobs: `mac-tests` (Mac app build and unit tests) and
  `apple-builds` (iOS device compile check, macOS receiver, SDK gate, and the iOS Simulator products only
  when Duo runs). The ruleset keeps requiring `mac`.
- The Duo runner no longer compiles. Two `duo-tests` shards (26 and 7 tests, balanced by measured time)
  download the products of the latest `apple-builds` attempt and run `test-without-building` per method.
  `ios-duo` is the verdict and checks, through the jobs API, that each shard tested those products.
- `LocalCalculatorTourTests` left the CI Duo suite (6.5 min a run, 14 of 30 recorded Duo failures; host
  tests cover it).
- Root cause of the hosted Duo flakes (D-009): tests that start less than about 13 to 15 min after the
  simulator boots meet a still-settling simulator (load 600 to 780) and accessibility queries time out
  with the app idle. Dev's serial job got that time from its 18-min build. A same-time control run of dev's
  workflow (PR #366) passed while the shards failed. The shards now wait until the boot is 15 min old.
- Why the Duo target is not met: boot (2 to 4 min) + settle (to 15 min after boot) + tests (about 15.5 to
  17 min a shard) is the floor. A third shard would use all five macOS slots and still pay the settle.
  Faster options need a different runner (a self-hosted Mac or Xcode Cloud, which the owner already wants
  for Duo) or a simulator that is booted before the build finishes.
- Non-Duo PRs (measured with probe #369, a Mac-only change): `apple-builds` 5.4 min, `mac-tests` 11.1 min,
  `mac` about 11.3 min without queueing (14.9 min with a 3.5 min wait for a macOS slot). `mac` is bounded by the
  macOS unit-test step (8.2 to 11.0 min across runs); CI-05 (#364) takes about 1.3 min out of it.

## 2. Test changes

| Change | Branch / PR | Evidence |
| --- | --- | --- |
| Five slow macOS unit tests no longer wait out real timers (about 75 to 80 s of a 274 s test phase) | `test/23-fast-reconnect-tests` 5ddcaa0f, #364 | Each change checked by a mutation the test must catch; green on CI |
| #258: seeded model test of capture start, stop, rebuild, system stop and late callbacks (100 seeds × 300 steps, 0.1 s) | `fix/23-capture-recovery-test` 81e28cef, #365 | Catches three hand-made mutations; green on CI |
| Duo UI tests: one-snapshot fold and chrome checks (#358), a logged three-touch wake helper, 600 s allowance for chrome tests, Settings checked before Exit Demo | in #363 | Runs 7, 8, 9 |
| CI tooling tests: shard planner, step wait, verdict, gates | in #363 | 180 Python tests pass |
| Released Android 2.0 core tests run against changed `fixtures/` | `ci/23-android-20-fixture-guard` 4b727695, #368 | Probe #367 ran them in CI (BUILD SUCCESSFUL, 1 min 21 s) |

## 3. Duo and correctness (P1)

RELIABILITY.md has the issue-by-issue table. Summary:

- #358 (Duo CI flakes): fixed in #363 (root cause above). Three consecutive green full runs (7, 8, 9).
- #258: host test added (#365). The static audit and the sequence test find no leaked stream.
- #281: audited; every orientation mask allows all four orientations, and Desktop Size answers the
  resolution part. No code change. Needs a physical check.
- #345 and #219 are fixed in released builds (iOS 2.2.1; Mac 2.1). #236 is intended behavior. These need
  the owner to close or decide.
- #263, #92, #142, #128, #137, #255, #291: fixed or logged earlier; each waits on physical QA.

## 4. Performance (P1)

PERFORMANCE.md. No streaming numbers: the Performance Lab protocol (#123) needs devices, which this
mission may not use. Two host-side results:

- CI-05 (above) removes about 75 to 80 s of real waiting from the macOS unit tests.
- Lead, not changed: a calculator sheet with thousands of variable assignments evaluates in O(n²)
  (`Shared/CalculatorExpression.swift`, the per-line `variables.filter { s.contains($0) }`). About 1.4 s
  for 2,500 assignment lines; normal sheets are unaffected. A fix must keep canonical-equivalence matching.
  Owner decision.

## 5. Tailscale (P2)

TAILSCALE.md and ADR-001-integrated-tailscale.md. Status: design proposed, no code. The design keeps an
embedded node off by default, behind a `TailnetNode` protocol with a fake for host tests, and bridges tsnet
sockets into the existing TLS paths so pairing, pin checks and input authorization stay end to end. Being on
the tailnet grants nothing. Interactive login only; no auth keys or OAuth secrets ship. libtailscale would be
built from a pinned commit with a verified Go toolchain, with nothing downloaded during CI. No account,
tailnet or login was used.

## 6. Android 2.0 compatibility

COMPATIBILITY.md. `git diff v2.0.0 origin/dev -- fixtures` is empty, and the Mac tests still reproduce the
cross-platform vectors. The released v2.0.0 core tests pass against today's fixtures (996 of 997 on a Mac;
the one failure binds 127.0.0.2, which macOS lacks; Linux CI passes). PR #368 makes CI run them whenever
`fixtures/` changes. Gap: no test parses the Mac's current control messages with the released Kotlin
parser (medium evidence; a design is needed). No Android code was changed.

## 7. Branches, SHAs and PRs (all on origin, none merged)

| Branch | Head | PR | State |
| --- | --- | --- | --- |
| `ci/23-validation-redesign` | 602a4b24 | #363 draft into dev | CI redesign, Duo shards and settle, UI test robustness |
| `test/23-fast-reconnect-tests` | 5ddcaa0f | #364 draft | green |
| `fix/23-capture-recovery-test` | 81e28cef | #365 draft | green |
| `ci/23-android-20-fixture-guard` | 4b727695 | #368 draft | AND-02 guard |
| `ci/23-and02-probe` | a9ff460c | #367 closed | probe; branch can be deleted |
| `ci/23-mac-probe` | cf3f2418 | #369 closed | non-Duo `mac` probe; branch can be deleted |
| `ci/23-duo-control` | 3b424d96 | #366 closed | control run; branch can be deleted |
| `ci/23-duo-fold-snapshot` | c368b3d4 | none | superseded by #363; branch can be deleted |
| `mission/2.3` | this commit | none | records |

`origin/dev` is still 83d3b467, so the PRs need no rebase today. The PRs are independent; #363 is the
largest and should be reviewed first.

## 8. Limitations

- Duo timings rest on three green runs and one re-run on hosted runners whose speed varies by 30 % or more within a day.
- The wake helper (D-010) can hide a real first-touch regression after a rotation; each extra touch is a
  warning only.
- No device, simulator or streaming measurement was made locally. No UI test ran locally (type-checked only).
- The non-Duo `mac` time is one sample (#369), taken while the macOS slots were busy.
- Local builds used a lowered internal-disk floor (`T7_INTERNAL_MIN_KB=4194304`) with the owner's
  permission "for now". Ask again before reusing it.

## 9. Owner approval gates

1. Review and merge #363, #364, #365 and #368 (no auto-merge). #363 changes required-check jobs; check the
   ruleset still reads `mac` and `ios-duo` after merge.
2. D-010: keep extra wake touches as warnings, or make them fail the shard (one line).
3. Accept the Duo time (about 36 min), or set up the Duo suite on Xcode Cloud or a self-hosted Mac to reach
   the 15 to 25 min target.
4. ADR-001: ship an embedded Tailscale node in 2.3 or only the boundary and fake; accept the binary size
   and a Go build in the release pipeline; name a tailnet and account for one manual check.
5. Close #345 and #219; decide #236 (intended behavior) and #263 (recovery, low priority).
6. The calculator O(n²) lead: fix or leave.
7. Delete the closed probe, control and superseded branches.

## 10. Physical QA checklist (for the owner's own release QA; not requested by this mission)

- [ ] iPhone Duo, unfolded, Rotation Lock off: all four orientations with live Extend and Settings open (#281).
- [ ] iPhone Duo: one touch on the stream after a rotation wakes the controls (the D-010 risk).
- [ ] Pane outline stays in sync while panes move (#92), iOS and Android.
- [ ] Changing the Streaming Profile does not flicker (#142).
- [ ] Mac-side Connect to an iPhone (#128).
- [ ] Two-finger double-tap resets zoom (#137).
- [ ] Two Macs over Thunderbolt show the USB/LAN label correctly (#291).
- [ ] Released Android 2.0 receiver (Play build) with a Mac built from dev after the merges: pair, stream,
      audio, remote control, Stage Peek.
- [ ] Performance Lab protocol v0 (#123) on Mac + iPad/iPhone + Android: per-stage latency, frame pacing, drops.

## 11. Resume instructions

1. Read HANDOFF.md, then this report. Records live on `mission/2.3` (worktree
   `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-mission`).
2. `t7run --check` first. Ask the owner before lowering the internal-disk floor again.
3. Check the open drafts: `gh pr list --repo raiseCatError/meowdisplay --author @me --draft`.
4. If `dev` moved, merge `origin/dev` into each branch (no force-push), rerun CI, and add the run to
   CI-RESULTS.md.
5. Next work, in order: any owner decision from section 9; the Android
   control-message fixture design (COMPATIBILITY.md); the Tailscale boundary and fake if the owner approves
   ADR-001.
