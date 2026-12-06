# Decisions

## D-001 (2026-12-05): keep the `mac` check name as an aggregator job

The `mac` job becomes two parallel macOS jobs, `mac-tests` (Mac app build plus the unit tests)
and `apple-builds` (iOS simulator build-for-testing, the SDK gate and the macOS receiver build).
A cheap ubuntu job named `mac` needs both and fails unless each one succeeded or was skipped
because the classifier said `false`.

- Why: the dev, main and release rulesets require a check named `mac`. Changing a ruleset needs
  the owner's approval. An aggregator keeps the check identity and the same meaning. It also always
  runs, so it can't pass by being skipped.
- Rejected: three macOS jobs (Mac app build, unit tests, iOS build). That gives a shorter path, but
  a run would take up 4 of the account's 5 concurrent macOS jobs with Duo.

## D-002 (2026-12-05): build the iOS simulator products once, on `apple-builds`; ios-duo waits for them

ios-duo boots its simulator at once. Meanwhile `apple-builds` compiles the receiver and its UI tests
for the simulator (no simulator booted, about 5 min) and uploads the products as an artifact (tar).
ios-duo polls the run's jobs API until `apple-builds` has finished, downloads the products and runs
`xcodebuild test-without-building -xctestrun`.

- Why: the same compile takes 16 min on the Duo runner and about 4 to 5 min elsewhere. The boot keeps
  overlapping the build, as #183 needs.
- The iOS compile check in PR CI changes from a generic-device build to a simulator build. Only one
  `targetEnvironment(simulator)` branch exists in iOS/ and Shared/. Device builds still run in
  release-candidate and app-store-candidate.
- Rejected: `needs: apple-builds` on ios-duo. That would serialize the boot after the build.
- Rejected: compile caching and per-class coverage selection. The 2026-11-14 campaign measured them
  (no gain, low yield).

## D-003 (2026-12-05): LocalCalculatorTourTests leaves the CI Duo suite

It costs about 6.5 min a run and caused 14 of the 30 recorded Duo test failures. The cause was the
hosted Duo reporting a wrong accessibility frame, not a product bug. Host-native tests in
OpenSidecarMacTests already cover what it checks: exact decimals, precedence and percent
(LocalCalculatorTests), hidden by default, independent of input grants, and placement
(LocalCalculatorPlacementTests). The only UI-level checks left are that the panel opens from its
button and that its state survives closing. Structure covers the second: `LocalCalculatorModel` is
owned by `ReceiverControlStore`, and `isOpen` is separate from the keypad. The tour stays in the
repository as an on-demand screenshot tour (`-only-testing`).

## D-004 (2026-12-05): build the receiver for devices again, last in `apple-builds` (review R-001 #1)

D-002 moved the PR's iOS compile check to a Simulator build. Codex pointed out that code behind
`#if !targetEnvironment(simulator)` then compiles only in the release candidate, after merge. The
device build now runs after the Simulator products are uploaded and after the macOS receiver build.
It lengthens `apple-builds` (to be measured), but Duo does not wait for it.

- Rejected: a device build scoped to PRs that touch MetalVideoRenderer.swift. It saves time only
  when Duo is skipped, and a wrong scope would hide a break.

## D-005 (2026-12-05): the promotion gate ties Duo's pass to the products it tested (review R-001 #2)

Each job reports the attempt number of the products. The gate requires the two numbers to match.
This was chosen over the suggested artifact IDs because the artifact name already carries the
attempt.

## D-006 (2026-12-05): the fold-snapshot fix ships with the CI redesign (PR #363)

Both changes fix #358. Measuring them together on one PR saves a full macOS run each time. The
change touches only iOSUITests/AdaptiveLayoutTests.swift.

## D-007 (2026-12-05): the Duo suite runs in two shards; `ios-duo` becomes their verdict

Run 1 showed about 30 min of intrinsic test time on one hosted Duo, with no memory pressure left
(2 MB swap). Shard 2 runs `duo_shards.SHARD_TWO`, the six slowest tests (about 960 s). Shard 1
runs every other test method of the selected classes, read from iOSUITests/, so a new test
lands in shard 1. Each shard names its methods one by one, and each must have passed or
skipped. `ios-duo` is an ubuntu job with the shards' `if`. It needs `apple-builds` and
`duo-tests`, and checks through the jobs API that each shard's test step passed on
`apple-builds`' latest attempt: the step's name carries the attempt it downloaded. It keeps the
outputs the promotion gate and the dev anchors read.

- Cost: a full run uses 4 macOS jobs at once (mac-tests, apple-builds, two shards) of the
  account's 5. Full runs are dev pushes (batched), promotions and PRs that touch UI tests or CI.
- Rejected: parallel test workers on one runner (7 GB; the 2026-11-14 campaign found the Duo
  memory-bound); class-level split (1,347 s against 500 s); `-only-testing:Class` plus
  `-skip-testing:Class/method` (xcodebuild gives -only-testing precedence).

## D-008 (2026-12-05): the device build is the iOS compile check; the Simulator build only feeds Duo

`apple-builds` builds the receiver and its UI tests for devices (build-for-testing, as dev did
before) on every iOS change. It builds them for the Simulator, first in the job, only when the
Duo shards run. A PR without Duo pays for one iOS build, not two, and the required `mac` check
stays near the 9-minute mark.

## D-009 (2026-12-05): the Duo shards wait until the simulator has been booted 15 minutes

Context: runs 3 to 6 failed on accessibility queries that timed out while the app was idle, in 6 of 8 shards.
Their tests started 4 to 8 min after the boot, at load 600 to 780 and rising. Dev's serial job builds first
and starts its tests about 18 min after the boot; its full suite passed on the same runners at the same time
(control 47529482028). Decision: a settle step until the boot is 900 s old, logging the load every 30 s; the
job timeout goes to 60 min. Run 7 passed with no timeouts. Cost: Duo is about 35 min, not about 25. Rejected
for now: a load-threshold trigger (saves at most about 2 min, one sample) and a third shard (uses all five macOS
slots, and the settle still dominates).

## D-010 (2026-12-05): a missed wake touch on the hosted Duo is a warning, not a failure

Runs 1, 3, 4 and 5 lost tests to one stream touch that did not wake the tray right after a rotation or a Settings
dismissal on slow hosted runners. The UI tests now touch up to three times (`wakeUntilSettingsReachable`), and the
Duo shard step turns each extra touch into a `::warning::`. Risk (R-004 A1, R-005 #2): a real first-touch
regression after a rotation would pass with a warning. One-touch wake on an idle stream stays asserted by
`testAppMenuBarCanCollapseAndFollowsControlInactivity`. Owner decision: keep warnings, or fail on any extra touch.

## D-011 (2026-12-06, session 2): Duo tests in tiers; a received touch is never retried (replaces D-010)

Audit: DUO-TEST-AUDIT.md. Almost all of the logic the 33 CI Duo tests exercise is host-tested in
`OpenSidecarMacTests`; what the simulator adds is the wiring. Tiers:
- every PR: the host tests (`mac`). PRs into dev that change a UI test file still run its classes.
- push to dev (the batched integration gate): the platform suite, 7 tests (one per seam that needs
  UIKit, SwiftUI or the scene), in one shard (`duo_shards.PLATFORM_SUITE`). Its `classes` output is
  `platform-suite`, which the promotion gate rejects.
- PRs into and pushes to main and release/*, manual runs, and a dev push whose changes job failed: the
  complete suite in two shards, as before. The promotion gate still requires it.
Fold geometry no longer starts the Duo on a PR (`ui_selection.FOLD_GEOMETRY` removed); the host fold
tests run on every PR.

First touch: the receiver counts the touches that reach its surface (DEBUG seam
`MEOW_UITEST_TOUCH_PROBE`). `wakeUntilSettingsReachable` fails at once when the app received the touch
and Settings did not become reachable. It touches again (at most twice, each logged) only when the
count did not change: the simulator dropped the touch. An unreadable count counts as received. The
one-activity reveal itself is host-tested (`ControlAutoHideCountdownTests`, 300 random sequences).

Cost and coverage given up: a view-wiring regression in landscape composition, Settings rows, the
horizontal fold, Stage Peek resize paths or What's New can land on dev and is caught at the promotion
gate (the logic behind each is host-tested on every PR).

## D-012 (2026-12-06): calculator names are indexed by their leading word run

Changes PERFORMANCE Lead 1 from "owner decision" to done, because the brief asks for it. The index
keeps canonical-equivalence matching (a candidate is protected only if `String.contains` finds it, as
before) and is checked against the old whole scan on 2,000 random sheets with combining marks.
`CalculatorContext ==` ignores the index (it derives from `variables`).

## D-013 (2026-12-06): mac-tests keeps building the Mac app

Measured in run 9: the test bundle finished compiling at 17:54:30 and waited for the app until 17:55:43
(1.2 min). A test-only scheme would move the app's compile check to `apple-builds`, which is already the
longer half of `mac` when the Simulator build runs (11.2 min against 9.9) and about 7.7 min without it;
the app adds 3 to 4 min there. Net: the same or slower `mac`. Rejected; the lever for `mac-tests` is the
test phase (#364) and compile time.
