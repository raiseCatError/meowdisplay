# CI results after the redesign

Same runner image (`xcode-27`), same repository. Baseline: CI-BASELINE.md (200 runs, 2026-11-21 to 12-03).

## Run 1: 47511597459 (PR #363 at 4d412944, full Duo suite as the PR touches CI)

| Job | Minutes | Baseline median |
| --- | ---: | ---: |
| `mac` check (aggregator done) | 9.2 | 16.0 (the serial `mac` job) |
| mac-tests | 8.9 | - |
| apple-builds (iOS Simulator build 3.8, macOS receiver 2.7) | 7.7 | iOS build on the Duo runner: 16.3 |
| android | 4.9 | 5.0 |
| ios-duo | 40.7 | 47.0 |

ios-duo steps: boot 3.3 min; wait for `apple-builds` 4.4 min (about 1.4 min with the step wait in
d75775f8); download and unpack 0.1 min; UI tests 32.2 min.

- The UI tests start 8 min after the boot. At that point uptime is 11 min and the load averages
  are 715/476/244 (swap 2 MB). Per-test durations still match the baseline: 1,633 s against
  1,644 s over the 26 tests that passed in both. Three tests ran 1.6 to 2.8 times slower. The post-boot load does
  not slow the suite overall.
- 2 failures, both in the hosted runner's known flake class (each appears in the baseline):
  - `testControlsSettingsFollowTheWindowSizeClasses`: "Settings is reachable after a touch" timed out.
  - `testReceiverChromeFramesStayStableInLandscapeLeft`: XCUITest "Failed to terminate" the app.
- Fold tests passed (without the CI-04 fix, which is in the next run).

Conclusion: the `mac` check meets the PR target (under 10 min). Duo's critical path is now the
suite itself (about 28 to 30 min of tests). The comprehensive target (15 to 25 min) needs the suite
split across two Duo runners (D-007).

## Run 2: 47515217617 (514b170b: step wait, device build last, fold fix); cancelled for run 3

- The step wait works: the upload finished 11:41:55, and ios-duo's wait ended at 11:42:10 (one
  15 s poll). In run 1 it waited about 3 min for the rest of apple-builds.
- apple-builds took 14.9 min: Simulator build 5.3 (3.8 in run 1), macOS receiver 3.8 (2.7),
  device `build` 4.1. The required `mac` check waits for apple-builds, so it was back at about 15
  min. That led to D-008. Runner speed varies a lot between runs: mac-tests took 12.1 min (8.9 in
  run 1), with the test step at 11.0 min.
- The reserved-region gate failed on the device app, but the app does reference the symbol. The
  cause was the `set -euo pipefail` I added: `grep -q` exits early, `nm` gets SIGPIPE, and
  pipefail turns a found symbol into "missing". Reproduced and fixed locally with an Xcode 27.1
  device build (f23dd81e).

## Run 3: 47516883726 (f23dd81e: device-first builds, Duo in two shards)

Created 11:54:55Z. Times in minutes from job start unless stated.

| Job | Minutes | Notes |
| --- | --- | --- |
| `mac` (required) | **10.8 from run creation** (passed 12:07:00) | baseline median 16.0. Waits for apple-builds |
| mac-tests | 8.9 | test step 8.2 |
| apple-builds | 10.5 | resolve 0.6, Simulator build 3.4, package+upload 0.15, device build 2.65, macOS receiver 2.7, SDK gate 0.35 |
| duo-tests (1) | 36.1 | boot 3.7, wait 2.1, download 1.6, tests 28.5 (1,506 s), 1 failure |
| duo-tests (2) | 23.4 | boot 1.85, wait 2.8, download 0.2, tests 18.0 (982 s), 1 failure |
| ios-duo verdict | failed closed in 4 s | "duo-tests is failure"; the jobs-API verify step did not run |

- The SDK gate inspected both apps: `iphoneos SDK 27.1: declared=yes referenced=yes` and the same for
  `iphonesimulator`.
- The upload-step wait works per shard: shard 2 started its download 16 s after the upload. Shard 1
  booted later (3.7 min) and found the products ready.
- Without the Simulator build (PRs that don't run Duo) apple-builds is about 7 min, so the `mac`
  check is bounded by mac-tests (about 9 min). That measurement is still to be taken on a PR.
- **Both failures are the hosted runner's accessibility-query timeout** ("Timed out while
  evaluating UI query"), a class that is in the baseline twice (jobs 137158833459 and 141327964857):
  - shard 2, `testReceiverChromeFramesStayStableInPortrait`: after "Show Full Desktop" the app
    stopped answering accessibility queries for 2.5 min, inside a plain `waitForExistence`.
  - shard 1, `testControlsSettingsFollowTheWindowSizeClasses`: the wake touch left Settings asleep
    (the same test and cause as run 1), and the failure diagnostic, which queried buttons by index,
    hung for 2.5 min.
- Shard balance: comparable tests ran 15 to 35 % slower than in run 1, and the two hangs added about
  4 min each. On run 1's timings the shards were 1,012 s and 835 s (the split was off by one test).

Follow-up in 8d7397ac (run 4): `openSettings` touches up to three times; the diagnostic reads one
snapshot; `testWindowSwitcherDefaultsToStagePeekAndRailPersists` moves to shard 2 (926 s / 921 s
on run 1's timings). The R-003 fixes (6403a449) are in the same push.

## Run 4: 47520521125 (8d7397ac: wake retry in openSettings, snapshot diagnostic, 26/7 shards)

Created 12:36:05Z. `mac` passed at 12:46:39 (**10.6 min**). mac-tests 8.95 min; apple-builds 10.3 min
(Simulator build 4.0, device 3.1, macOS receiver 1.8, gate 0.15).

| Shard | Boot | Wait | Download | Tests | Result |
| --- | --- | --- | --- | --- | --- |
| 1 (26 tests) | 4.5 | 1.75 | 0.25 | 28.1 min (1,542 s) | 2 failures |
| 2 (7 tests) | 4.0 | 3.75 | 0.85 | 28.4 min | 2 tests lost to the time allowance |

- The runners were much slower than in run 1: the chrome-frame tests took 253 s and were still
  running at 358 s and 380 s when the 300 s default allowance killed them (xcodebuild restarted
  the runner, and the shard's "did not run" check failed the job, as designed).
- Shard 1: `testControlsStayInsideTheWindowThroughEveryOrientationIncludingUpsideDown` ("Settings
  after requesting 1") and `testSettingsThroughARotationWithAFoldThenControlsKeepOffIt` ("Settings
  is reachable after Settings and rotation"). Both are one wake touch right after a rotation, the
  same pattern as runs 1 and 3. `openSettings` needed no extra touch this time.
- `ios-duo` failed closed in 6 s.

Follow-up in 1084d2d8 (run 5): one logged wake helper (up to three touches, a workflow warning per
extra touch) for openSettings, the fold check and the orientation loop; 600 s allowance for the
three chrome-frame tests. PR #364 (CI-05) ran on dev's serial workflow: `mac` 12.9 min, all checks
green.

## Run 5: 47524073179 (1084d2d8: one wake helper, 600 s for chrome tests)

Created 13:16Z. `mac` passed at 13:27:36 (**11.5 min**; mac-tests 10.3, apple-builds 11.2: the
runners were slow again). Shards: boot 2.7, wait 2.1, download 1.0/0.05, tests 24.3 and 22.1 min.

- Chrome-frame tests all passed under the 600 s allowance. No wake helper retry was logged.
- Failures (3):
  - `testDemoStreamControlsStayInsideTheWindowInBothOrientations`: "Settings in 3", one more
    single-touch wake right after a rotation (a site the helper does not cover yet).
  - `testStagePeekAllAppsFromTheGridsLastIconCoversThePeekAndGoesBack` and
    `testExploreDemoSettingsAndExitLandscape`: "Timed out while evaluating UI query", then the
    5-minute allowance.
- Five of five Duo runs on this branch failed (baseline: 20 of 57 completed Duo jobs). Every Duo run
  today is on this branch, so draft PR #366 runs dev's unchanged workflow and suite as a same-day
  control.

## Run 6 (47529466464, 6e9f6b3f) and the same-time control (47529482028, dev's workflow)

Both started 14:15Z on the same day's runners.

| | Tests start after boot | Load at test start | Result |
| --- | --- | --- | --- |
| Control: dev's serial `ios-duo`, full suite (35 tests) | 18 min (it builds first: 18 min) | not logged | **passed**, 0 accessibility-query timeouts; tests 45 min, job 68 min |
| Run 6 shard 1 (26 tests) | 4 min | 645 / 404 / 198 | failed: `testControlsSettingsFollowTheWindowSizeClasses` (query timeout, 5-min allowance), `testDemoStreamControlsStayInsideTheWindowInBothOrientations` |
| Run 6 shard 2 (7 tests) | 3.5 min | 738 / 448 / 218 | failed: `testReceiverChromeFramesStayStableInLandscapeLeft` (query timeout) |

- Busiest processes at test start (run 6): CoreSimulator runtime processes (43 %, 17 %, 14 % CPU and many
  more), diagnosticd, lsd, fskitd. 830 to 856 processes. CPU is not saturated: the load is hundreds of
  simulator processes that are still runnable after the boot.
- Accessibility-query timeouts per shard: runs 3, 5 and 6: one in each shard; run 4: none (but two tests
  lost to the time allowance and two to single wake touches). Control: none.
- `mac` passed at 14:25:29 (**10.0 min** from the push).

**Conclusion.** Moving the build off the Duo runner (CI-02) made the shards start their tests while the
simulator is still settling, and that is what breaks the accessibility queries. The old flow got that time
for free from its build. Run 7 (160a440f) tests this: the shards wait until the boot is 15 min old and log
the load every 30 s. The wait can then be tuned from the curve, or replaced with useful work on the runner.

## Run 7: 47538831524 (160a440f: shards wait until the boot is 15 min old) — **first green Duo**

Created 15:53:47Z. Runners were slow again (mac-tests 12.2 min).

| Job | End (from creation) | Notes |
| --- | --- | --- |
| `mac` | **12.6 min** | mac-tests 12.2, apple-builds 12.0 |
| duo-tests (1) | 35.1 | boot 1.8, wait 2.8, download 0.85, settle 11.6, tests 16.9 (946 s, 26 tests, 0 failures) |
| duo-tests (2) | 35.4 | boot 2.5, wait 2.2, download 1.1, settle 11.65, tests 16.7 (931 s, 7 tests, 0 failures) |
| ios-duo | **35.6** | "every shard passed on apple-builds attempt 1's products" (the jobs-API verdict's first real run) |

- No accessibility-query timeouts and no extra wake touches in either shard.
- 1-minute load during the settle (samples every 30 s): shard 1 rose to 628 at 740 s and fell to 260 by 921 s;
  shard 2 peaked around 595 at 427 s and fell to 160 at 793 s, 30 at 914 s. The simulator settles about
  13 to 15 min after its boot. A load trigger would save at most about 2 min on one shard, so the fixed
  15 min stays (simpler, and it bounds the wait).
- Against the baseline: `mac` 12.6 min vs 16.0 median (10.0 to 11.5 in runs 3 to 6); Duo 35.6 min vs 47.0
  (job median). The comprehensive target (15 to 25 min) is not met: boot plus the 15-min settle plus
  about 15.5 min of tests is the floor with two shards.

Second sample: all jobs re-run (attempt 2), which also checks that the shards test attempt 2's products.

### Run 7, attempt 2 (all jobs re-run, 16:30:44Z)

- `mac` passed at 16:41:47 (**11.0 min**). The shards named attempt 2's products in their test step (the
  re-run check works on real runs).
- Shard 2 passed (7 tests, 1,095 s). Shard 1: 25 of 26 passed; no accessibility-query timeouts in either shard
  (the settle holds on a second sample).
- The one failure was a new race in `testDemoStreamControlsStayInsideTheWindowInBothOrientations`: Settings
  was woken at 27 s, the loop spent 5 s finding Exit Demo, and reached Settings after the tray's 9 s
  auto-hide. 2aa2e901 checks Settings first in both orientation loops (run 8, 47546413181).
- ios-duo failed closed (shard 1 failed).

## Run 8: 47546413181 (2aa2e901: Settings checked first) — **green**

Created 17:11:48Z. `mac` **13.0 min** (mac-tests 10.35, apple-builds 12.7: slow builds this hour);
`ios-duo` **36.8 min**.

| Shard | Boot | Wait | Download | Settle | Tests |
| --- | --- | --- | --- | --- | --- |
| 1 (26 tests) | 3.5 | 1.4 | 1.7 | 11.9 | 17.2 min (962 s), 0 failures |
| 2 (7 tests) | 1.7 | 2.65 | 1.9 | 10.4 | 16.8 min (936 s), 0 failures |

No accessibility-query timeouts and no extra wake touches. With the settle: run 7 (pass), run 7 attempt 2
(25 of 26 + 7 of 7, one race fixed in 2aa2e901, no timeouts), run 8 (pass). Run 9 (602a4b24, R-005 fixes)
is the next sample.

## Non-Duo PR probe: #369, run 47550716408 (cf3f2418: one comment line in MacTests, base = #363's branch)

The classifier selected `mac` only: no Duo, no Android. Created 17:56:16Z, while run 9 held four of the five
macOS slots.

| Job | Queue | Run | Notes |
| --- | --- | --- | --- |
| apple-builds | 0.1 | 5.4 min | resolve 0.6, macOS receiver 4.15. No Simulator or device build (no iOS change) |
| mac-tests | **3.5** (no free macOS slot) | 11.1 min | resolve 0.65, test step 9.95 |
| `mac` | | passed 18:11:07 | **14.9 min from creation; about 11.3 min without the queue** |

`mac` is bounded by `mac-tests`, as predicted. Comparable job time: `mac-tests` 11.1 min against the serial
`mac` job's 16.0 median (−31 %). The test step itself (9.95 min here, 8.2 to 11.0 in runs 1 to 9) is now the floor
of every PR; CI-05 (#364) takes about 1.3 min out of it. Probe PR closed after the run.

## Run 9: 47550087870 (602a4b24: R-005 fixes) — **green**

Created 17:49:43Z. `mac` passed at 18:01:15 (**11.5 min**; mac-tests 9.9, apple-builds 11.3). `ios-duo` passed at
18:27:39 (**37.9 min**).

| Shard | Boot | Wait | Download | Settle | Tests |
| --- | --- | --- | --- | --- | --- |
| 1 (26 tests) | 1.95 | 2.5 | 0.8 | 11.9 | 15.1 min: 21 passed, 5 skipped by design (no live Mac on CI; Trackpad input mode) |
| 2 (7 tests) | 4.5 | 2.1 | 2.0 | 10.8 | 17.3 min: 7 passed |

No accessibility-query timeouts, no extra wake touches, no warnings. The same five skips as run 8.

## Session 2, run 10: 47607833724 (02dc8fc4: tiers, touch probe, host behavior merged) — **green**

Comprehensive tier (the PR changes CI files). Created 04:21:48Z. `mac` passed at 04:34:16 (**12.5 min**;
mac-tests 7.7, down from 9.9 in run 9 with #371's host tests in; apple-builds 12.2). `ios-duo` passed at 05:03:35
(**41.7 min**).

| Shard | Boot | Wait | Settle | Tests |
| --- | --- | --- | --- | --- |
| 1 (26 tests) | 6.3 | <0.4 | 15.2 | 18.9 min: 21 passed, 5 skipped by design |
| 2 (7 tests) | 2.0 | 3.8 | 11.0 | 15.6 min: 7 passed |

Touch probe: 0 wake retries in either shard (the warning step never fired); no accessibility-query timeouts.
Shard 1's slow boot (6.3 min against 2.0) plus the fixed 15-min settle put `ios-duo` 3.8 min over run 9: on the
comprehensive tier the critical path is boot + 15-min settle + the larger shard, about 35 to 42 min. The
comprehensive tier runs only on PRs into and pushes to main and release/*, manual runs, and CI-file changes; a
routine PR into dev runs host tests only (`mac`, about 12.5 min) and dev pushes run the 7-test platform suite.
The 15 to 25 min comprehensive target is **not met**; the settle (D-009) is the largest single cost.

## Session 2, run 11: 47611626320 (23e34f9a: window count, `full` output, attribute parsing) — **green**

Comprehensive tier. Created 05:08:55Z. `mac` passed at 05:21:37 (**12.7 min**; mac-tests 10.3, apple-builds 12.4).
`ios-duo` passed at 05:43:12 (**34.3 min**, the fastest comprehensive verdict so far).

| Shard | Boot | Wait | Settle | Tests |
| --- | --- | --- | --- | --- |
| 1 (26 tests) | 2.5 | 2.6 | 12.7 | 14.6 min: 21 passed, 5 skipped by design |
| 2 (7 tests) | 3.7 | 1.6 | 13.2 | 14.3 min: 7 passed |

First run of the probe's window counter (R-006 #2): no wake retries, no failures, no warnings, so the
recognizer does not disturb touch delivery on the hosted Duo. mac-tests took 10.3 min here against 7.7 in run 10
(same tests; runner variance).

## Summary of the redesign runs

| Run | Head | `mac` | `ios-duo` | Duo result |
| --- | --- | ---: | ---: | --- |
| 1 | 4d412944 | 9.2 | 40.7 | 2 failures (unsharded) |
| 3 to 6 | f23dd81e to 6e9f6b3f | 10.0 to 11.5 | failed | accessibility-query timeouts (tests started 4 to 8 min after boot) |
| 7 | 160a440f | 12.6 | **35.6** | green (first run with the 15-min settle) |
| 7, attempt 2 | 160a440f | 11.0 | failed | 1 race (Settings vs Exit Demo), fixed in 2aa2e901; no timeouts |
| 8 | 2aa2e901 | 13.0 | **36.8** | green |
| 9 | 602a4b24 | 11.5 | **37.9** | green |
| probe #369 (no Duo) | cf3f2418 | 11.3 (+3.5 queue) | skipped | - |
| 10 (session 2) | 02dc8fc4 | 12.5 | **41.7** | green, 0 wake retries (probe) |
| 11 (session 2) | 23e34f9a | 12.7 | **34.3** | green, 0 wake retries (surface + window probe) |

Baseline medians: `mac` 16.0, `ios-duo` 47.0. Since the settle: 0 accessibility-query timeouts in 8 shard runs.

## Session 4 (2026-12-06)

| Run | PR / head | Result | Notes |
| --- | --- | --- | --- |
| 47634011645 | #368 9c0cfc4a | `ios-duo` failed | Read from logs: the old workflow's Duo flake class (#368 changes no iOS source). Resolution is #363 first, not a rerun |
| 47646025983 | #375 ddb3f5d0 | cancelled | superseded by the next push (PR runs cancel superseded runs) |
| 47646322405 | #375 3e202ed2 | `tailnet-apps` failed | patch tests: patches were never applied in-repo (`git apply` inside our checkout; fixed bece10d6) |
| 47658305643 | #375 bece10d6 | `tailnet-apps` failed; every other job green | build with patches applied (sizes equal local); `TestGetRemoteAddr` failed (upstream flake, see SESSION-4-LOG.md) |
| 47658334944 | #376 89adec89 | green | display-scaling hint |
| 47658069971 | #373 2c2df386 | **green** (ios-duo 61 min) | sender packaging |
| 47661559601 | #368 78b9f330 | `ios-duo` failed; `mac`, `android` (new Kotlin replay), `release-tooling` green | Duo: `AdaptiveLayoutTests.testDemoStreamControlsStayInsideTheWindowInBothOrientations`, "Settings is reachable after a touch": the old workflow's touch/wake flake class again (#368 changes no iOS source). Same resolution: #363 first |
| 47663377401 | #375 6119fc52 | `tailnet-apps` failed; every other job green, including both #363-style Duo shards (29 and 35 min) | the patch-test step exited 1 with no output: with `-v`, go test prints the failure reason before `--- FAIL`, the reason grep found nothing and `set -e` + pipefail ended the script silently. Fixed e7323b5c (whole-log search, `|| true`), checked with a stand-in go for all four outcomes |
| 47668306112 | #375 e7323b5c | `tailnet-apps` **green** (33.6 min, cache miss) | first framework-enabled app build: sizes, load and launch in SESSION-4-REPORT.md 3. Flake hit on attempt 1, passed on 2 |

## Session 5 (2026-12-06 UTC)

| Run | PR / head | Result | Notes |
| --- | --- | --- | --- |
| 47682464003 | #378 60d844f1 (integration candidate: dev + #371 #363 #377 #364 #365 #368 #373 #372 #376) | **green**, 57 min wall | `mac-tests` 9, `apple-builds` 12, `android` 8 (includes #368's Kotlin replay), `duo-tests` 49 and 43 min. #368's Duo flake did not recur under #363's workflow. Ran alongside #377's run, so the Duo shards shared macOS runners |
| 47682324144 | #377 29d9d9bd | **green**, 38.5 min wall | pinned XcodeGen; Duo shards 37 and 32 min |
| 47688551951 | #377 53f54de4 | **green**, 39 min wall | the failing-version-command refusal; Duo shards 35 and 39 min |
| 47689825047 | #379 da4d4c43 | `mac` green (runs the new QUIC test); `ios-duo` **red** | QUIC assembly. #379 is based on dev, so it runs the old single-job Duo workflow. The failure is `AdaptiveLayoutTests.testControlsKeepOffAHorizontalFoldInEveryLayout:790`, "No matches found for Element at index 8": a control went away between the query snapshot and the element read (controls auto-hide). That is the same file and flake class as #368's red run. #379 changes no iOS or UI code (`ReceiverFramePipeline.swift`, a Mac test, a bench script). Not re-run, to save Duo minutes: it re-runs under #363's sharded workflow once #363 merges. Require green before merging |
| 47682679599 | #375 a32eee06 | cancelled | superseded by a later push |
| 47690285227 | #375 5212d203 | cancelled | v2 rework, superseded |
| 47692568604 | #375 a373b373 | cancelled | v3, superseded |
| 47694334754 | #375 928a1361 | cancelled | v4, superseded |
| 47695763109 | #375 66d3f468 | **red** (`mac-tests`, so `mac`); everything else green, including `tailnet-apps` (24 min: framework, patch tests with race step, three apps with the framework) and both Duo shards | `TailnetRelayTests.testThePeerRecordEndsWithTheConnection:155`: the app saw EOF while the peer record still named 100.64.0.9. A real ordering bug from session 3 (2f05ab38), not a flake: the first relay direction to end shut both sockets down, and the record went only when the second direction ended. Widening that window by 100 ms in a scratch copy fails the test 20 of 20 runs. Fixed in 283608c8 (record removed under the relay lock before either shutdown). Locally: 300 of 300 runs pass, 20 of 20 pass with the same window widened, the mutation (removal after shutdown) fails 20 of 20, and the 53 tailnet host tests pass |
| 47700828609 | #375 283608c8 | running at checkpoint; superseded by a77e72ef | the relay ordering fix |
| 47701552701 | #375 a77e72ef | **running at checkpoint** (queued 2026-12-07) | the deterministic relay-ordering test. Read this run before deciding on #375: `mac-tests` must now pass |
