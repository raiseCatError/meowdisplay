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
