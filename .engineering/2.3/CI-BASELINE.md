# CI baseline (measured 2026-12-05)

## Sample

- 200 newest runs of `.github/workflows/tests.yml` (2026-11-21 to 2026-12-03), all events.
  Job and step timings come from the Actions API (`jobs?filter=all`, so every attempt counts).
- Conclusions: 88 PR cancelled, 39 PR success, 17 PR failure; 25 dispatch cancelled, 9 success,
  1 failure; 13 push cancelled, 5 success, 3 failure.
- Per-test timings come from the logs of the 5 newest successful `ios-duo` jobs and the newest
  successful `mac` job. The failure causes come from the logs of all 20 failed `ios-duo` jobs.
- Limits: superseded runs are cancelled on purpose, so the cancelled counts include normal
  supersession. Runners are GitHub-hosted `xcode-27-arm64` images (macOS 27.0.1, 3 vCPU, 7 GB)
  and the repository is public, so macOS minutes cost no money. The real limits are wall-clock
  time and the account's 5 concurrent macOS jobs.
- Reproduce: `python3 tools/ci_baseline_analyze.py` in a folder with `runs.json` and `jobs/*.json`
  (see MISSION.md for how they were fetched).

## Jobs (minutes)

| Job | Runner | Success median | p90 | Max | Queue p90 | Outcomes (non-skipped attempts) |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| ios-duo | macOS | 47.0 | 59.8 | 90.9 | 5.1 | 37 success, 20 failure, 114 cancelled |
| mac | macOS | 16.0 | 18.2 | 55.9 | 5.2 | 123 success, 14 failure, 61 cancelled |
| android | ubuntu | 5.0 | 6.5 | 7.5 | 0.1 | 156 success, 33 cancelled |
| release-tooling | ubuntu | 0.6 | 1.5 | 1.9 | 0.1 | 191 success, 5 failure |
| press-kit | ubuntu | 0.6 | 0.7 | 0.7 | 0.1 | |
| changes, gates | ubuntu | 0.1 | 0.2 | | | |

First-attempt wall clock of successful runs, from creation to the last job's end:
- pull_request: n=32, median 33.3, p90 57.4, max 79.7
- push: n=5, median 42.5, p90 99.8
- workflow_dispatch (complete suite): n=9, median 46.2, p90 60.5

macOS runner minutes in the sample: 2151 in successful runs, 1080 in failed runs, 4780 in
cancelled runs. About 60% of macOS minutes went to runs that were later cancelled.

## Critical path

`ios-duo` is the critical path whenever it runs (every dev push, every PR into main or release/*,
every dispatch, PRs into dev that touch UI tests or fold geometry). Otherwise `mac` is.

### ios-duo steps (successful jobs, n=37)

| Step | Median | p90 |
| --- | ---: | ---: |
| Boot the iPhone Duo simulator | 2.8 | 3.9 |
| Build the receiver and its UI tests (simulator, Duo booted) | 16.3 | 20.7 |
| UI tests on iPhone Duo | 28.6 | 38.5 |
| Setup (checkout, XcodeGen, packages) | < 0.5 | |

The same iOS targets build in 3.9 min (median) as the `mac` job's generic-device step. On the
Duo runner they take 16.3 min, because the booted Duo simulator competes for 3 cores and 7 GB
(2026-11-14 campaign: the Duo swaps 1 to 1.6 GB).

### Duo UI tests (newest successful log, 35 tests, 37.5 min of test time)

| Test | Seconds |
| --- | ---: |
| AdaptiveLayoutTests.testReceiverChromeFramesStayStableIn{LandscapeLeft,LandscapeRight,Portrait} | 202 + 201 + 173 |
| LocalCalculatorTourTests.testCalculatorTour{Portrait,Landscape} | 196 + 192 |
| AdaptiveLayoutTests.testControlsSettingsFollowTheWindowSizeClasses | 160 |
| DemoModeSmokeTests.testExploreDemoSettingsAndExit{,Landscape} | 124 + 128 |
| 27 further tests | 14 to 90 each |

Test-time totals in the 5 logs: 34.3, 37.5, 40.4, 42.2, 43.8 min.

### Duo failures (20 failed jobs)

| Failed test (count) | Cause seen in the log |
| --- | --- |
| LocalCalculatorTourTests, both orientations (7 + 7) | "the panel opens": the button reported the whole window as its frame on the hosted Duo, so the tap missed (the test's own diagnostic) |
| AdaptiveLayoutTests fold tests (5 + 4 + 2) | "Failed to get matching snapshot: No matches found for Element at index N": the controls fade out while the test enumerates them by index |
| Other AdaptiveLayoutTests (1 each) | menu-bar state, "Failed to terminate", missing Command control |
| 1 job | Swift package resolution (HTTP 502), fixed later by #350 |

Every failure is in the UI test step (except the package one). None was a product regression.
Issue #358 records the same pattern.

### mac (newest successful log)

| Phase | Minutes |
| --- | ---: |
| Build the Mac app and the test bundle | 5.5 |
| Run 4662 tests (serial) | 4.6 (274 s) |
| Build the macOS receiver | 1.8 |
| iOS receiver build-for-testing (generic device) | 5.0 |
| Setup | 0.5 |

Slowest unit tests (seconds): ReceiverPipelineAuthorityTests (25.6, 23.6, 4.0, 3.0),
CalculatorSmartAnswersTests (21.7, 7.5), QUICGoodbyeOrderingTests (15.5, 5.1, 3.0),
QUICSecureTransportTests (7.5, 6.7, 2.1). About 140 s of the 274 s is in 15 tests.

## Main bottlenecks

1. The Duo runner compiles the iOS app while its own simulator boots and settles (16 min, not 4 to 5).
2. The UI suite is serial, about 30 min, and two of its classes cause most failures.
3. Failed Duo runs are re-run by hand: each rerun costs another 45 to 70 min.
4. The `mac` job runs four independent phases in series (about 17 min).
