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
