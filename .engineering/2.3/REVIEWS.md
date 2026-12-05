# Reviews

## R-001 (2026-12-05): Codex, CI redesign `origin/dev..d75775f8`

Reviewer: Codex (`codex exec -s read-only`), told not to boot simulators. Brief and full output:
T7 `scratch/23-mission/reviews/ci-redesign-{brief,codex}.md`. The reviewer reviewed GitHub Actions
behavior statically. It could not run the Python suite in its read-only sandbox (it needs temporary
repositories). That suite passes here (164 tests after the fixes).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | The required checks no longer build the iOS receiver for devices. A compile error inside `#if !targetEnvironment(simulator)` (MetalVideoRenderer's presented handler) would pass `mac` and `promotion-gate`. | **Fixed** in 5c651c97. `apple-builds` builds the receiver unsigned for `generic/platform=iOS` as its last step, so Duo never waits for it. The reserved-region gate checks the device app and the Simulator app. `dev_anchors.IOS_BUILD_STEPS` requires the device build. |
| 2 | Medium | A failed-jobs re-run can rebuild `apple-builds`' products and keep an earlier Duo pass. The promotion gate would accept a Duo result for products it never tested. | **Fixed** in 5c651c97 with a simpler mechanism than the suggested artifact IDs. Artifacts are already named by attempt. `apple-builds` outputs `products_attempt` (the attempt it uploaded), `ios-duo` outputs the attempt it downloaded, and `promotion_gate.judge` requires them to be equal. `promotion-gate` needs both jobs, so it re-runs whenever `apple-builds` does. `verify` (release publication) requires `promotion-gate`'s success in the newest attempt, so it inherits the check. New tests: `test_duo_must_have_tested_this_runs_simulator_products` and `test_both_jobs_report_the_products_attempt`. |
| 3 | Medium | `mac` can pass when `changes` fails. | **Rejected.** When `changes` fails, every worker job falls back to a full run (`needs.changes.result != 'success'`). A pass then means strictly more coverage than a classified run. The pre-split `mac` job had the same fallback and the same result. Failing the required check on a classifier fault would block merges with no gain in coverage. |

Confirmed by the reviewer: the required check names are preserved. A CI-file change forces a full
run against an old-layout anchor, and the new anchor reader requires worker evidence. `actions: read`
is the only new permission, and no new secret is added.
