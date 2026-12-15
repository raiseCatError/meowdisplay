# 2.3 release readiness and PR integration checklist (2026-12-11)

This is for the owner. Nothing here has been merged, published or installed. Each merge needs the
owner's approval. Merge into `dev` with a merge commit (no squash, no auto-merge), one PR at a time, in
the order below. Before each merge, check that the PR still shows the head listed here. If the head has
changed, stop and re-read the PR.

Base: `origin/dev` = `710451ec`, `origin/main` = `a4e9f38d`.

## 0. Final QA candidate (2026-12-15, feature freeze)

**Final candidate (2026-12-15 evening): `integration/2.3-final-candidate` `5f12e9e4`** = 380516cc plus
#422 785ab22d as one merge commit, with no conflicts. The owner decided to take #422 into 2.3 (audit A-01).
- Each Mac app now keeps its own Built-In Tailscale node state, `Tailnet/<bundle identifier>`. Before,
  every Mac app shared `Tailnet/node`. iOS is unchanged.
- Diff against 380516cc: `Shared/TailnetNode.swift` and `MacTests/TailnetRelayTests.swift` only.
- Exact-head Tests: run 49529696643 on #421 (head 5f12e9e4). The classifier selected the full suite,
  `tailnet-apps` included.
- **Exact-head result: passed, every job** (attempt 2).
  - `tailnet-apps` passed (32 min), and so did `mac-tests`, `apple-builds`, `android`, both Duo shards
    (36 and 38 min), `ios-duo`, `mac`, `conventional`, `release-tooling`, `press-kit` and
    `promotion-gate`.
  - In attempt 1, GitHub cancelled Duo shard 2 after 15 minutes with no steps run, so `ios-duo` failed.
    Only those two jobs were rerun (`gh run rerun --failed`), on the same head and base.
- QA build **9000120** of this head is built but **not installed**. 9000119 stays installed on both
  devices.
  - Location: `/Volumes/XcodeBuilds/QA/9000120` (SOURCE-SHA 5f12e9e4, PROVENANCE).
  - MeowDisplay Dev.app (`.mac.debug`) and OpenSidecariOS.app are both 9000120 and signed (team
    CZ8BW9J896).
  - The framework matches pins.sh (4 patches), and `verify-app-bundle` passes for both apps.
  - Build script: T7 `scratch/23-mission/audit-2026-12-15/qa-9000120-build.sh`.
- Installing 9000120's Mac app changes where the Mac's node lives. MeowDisplay Dev then starts signed out
  in `Tailnet/com.raisecaterror.meowdisplay.mac.debug`.
- The old `Tailnet/node` folder and its machine in the Tailscale admin console are left alone. Delete or
  remove them only if the owner decides to.

**Previous consolidated candidate: `380516cc`** = `integration/2.3-remote-candidate` 0d6095c6 plus #418,
#419 and #420 as merge commits, with no conflicts.
Exact-head CI: draft PR #421 (do not merge), Tests run 49494379825 on 380516cc: **every job passed**
(changes, conventional, mac, mac-tests, apple-builds, tailnet-apps, ios-duo, duo-tests 1 and 2, android,
release-tooling, press-kit, promotion-gate). QA build **9000119** of this head is **installed on the owner's Mac and iPhone** (2026-12-15 14:13, for the
owner's manual QA; rollback `/Volumes/XcodeBuilds/QA/rollback-before-9000119`, mode 700, holds the phone
node's key): `/Volumes/XcodeBuilds/QA/9000119` (SOURCE-SHA
380516cc, PROVENANCE). MeowDisplay Dev.app and OpenSidecariOS.app are both 9000119, signed (team CZ8BW9J896);
the framework matches pins.sh (4 patches) and `verify-app-bundle` passes for both. The binaries carry
#418's, #419's and #420's code and patch 0004's marker.
`integration/2.3-remote-candidate` stays at 0d6095c6 as the stabilized core without the three UX and
tooling PRs. Onboarding and the redesign are in neither.

| PR | Head | What | Verified |
| --- | --- | --- | --- |
| #418 | f0adc935 | Remote Access hides Tailscale addresses and the account until Show Network Details | local: 42 focused Mac tests, iOS and Mac Receiver builds; hosted CI green |
| #419 | 50a19e74 | Restart MeowDisplay beside Quit (Mac) | local: AppRestartTests 9, real-process helper checks; hosted CI green (`tailnet-apps` finished 2026-12-15) |
| #420 | 081d3da8 | test tooling: the Performance Lab records whether its fixture was visible; hidden runs are BLOCKED | local: 36 focused Mac tests (7 new), 46 perf-lab Python tests, iOS build; hosted: Tests run 49494277085 on 081d3da8, every job passed |
| #422 | 785ab22d | each Mac app keeps its own Built-In Tailscale node (audit A-01) | local: 48 focused Mac tests (1 new), Mac Receiver build; hosted: Tests run 49522887829, required checks green (`tailnet-apps` skipped there; it runs in the exact-head run) |

None of the four has had a rendered-UI check or a device run; the owner's manual checklist covers them
(`MANUAL-QA-2.3.md`).

### Merge and release runbook (prepared and checked, not executed)

The owner runs this, one PR at a time, approving each merge. Use merge commits only: no squash, no
auto-merge, no force push. A trial merge of every head below onto `dev` 710451ec, in this order, gives
exactly the candidate's tree. The one conflict is in step 3 (audit A-03, `AUDIT-2026-12-15.md`).

**Safeguards for every PR:**

- **Exact head.** Merge with

  ```bash
  gh pr merge N --repo raiseCatError/meowdisplay --merge --match-head-commit SHA
  ```

  using the SHA in the tables below. If GitHub refuses because the head moved, stop and re-read the PR.
  Never merge a head that was not reviewed and tested.
- **Drafts.** Every PR here is a draft except #415, #417, #418, #419, #420 and #422. Run
  `gh pr ready N` just before merging.
- **Fresh base after a retarget.**
  - Retargeting (`gh pr edit N --base dev`) starts no Tests run. The workflow runs only on `opened`,
    `synchronize` and `reopened`.
  - `gh run rerun` repeats the **old** run: the same merge commit with the **old** base. Use it only to
    clear a job that was cancelled or never got a runner. It does not test the PR against `dev`.
  - To test against `dev`, close and reopen the PR:

    ```bash
    gh pr close N --repo raiseCatError/meowdisplay
    gh pr reopen N --repo raiseCatError/meowdisplay
    ```

    Reopening starts Tests on a fresh merge with the current `dev`, and the PR stays a draft until
    `gh pr ready`. Pushing a commit has the same effect.
  - Before merging a retargeted PR, its reopened run must show `mac`, `conventional`,
    `release-tooling` and `android` green.
  - Required checks are not strict (`strict_required_status_checks_policy: false`). GitHub would accept
    old green checks, so this rule is a discipline the ruleset does not enforce.
- **`dev` runs.** Pushes to `dev` do not cancel each other, but GitHub keeps only one *pending* run. When
  several merges land close together, the commits in between may get no complete run. The final merge
  commit's run (step 7) is the one that counts.
- **Stop rule.** If a required check is red, or a merge conflicts anywhere except step 3, stop. Leave
  `dev` as it is and re-read this section.

**Steps:**

1. Items 1–15 of section 1, in order, with the heads there: #385 aefe7116, #387 78b45022, #389 311476ff,
   #388 c0fd4f9b, #395 1b31f33b, #396 4428a09e, #397 9a30ac32, #375 26ed0150, #398 3b8e29b9,
   #382 6f6f8c64, #392 a4501d06, #390 a7fa95d5, #391 16612665, #393 78904c2e, #394 295b360c.
   - Retarget as section 1 says, with a fresh-base run after each retarget.
   - #391 stays red until #398 is in its base. After that, its fresh-base run must be green.
2. #401 3f0899c9, then #399 46b27203 (retarget each from `codex/23-reviewed-integration`).
3. #400 e4796e70. **It conflicts after #401** in `scripts/ci/classify_pr_paths.py`, because both edit
   the `RELEASE_WORKFLOWS` line.
   - Merge `dev` into `codex/23-native-appearance` and keep both entries, as the candidate does:
     `"appearance-screenshots", "net-lab", "pr-title", ...`
   - Push. That push starts Tests on the new head, which is the fresh-base run.
   - Merge with the **new** head SHA. Then merge #402 c5639104.
   - A wrongly resolved line is low risk: a workflow missing from the list only means full CI for its
     changes.
4. Retarget, then merge, in this order (section 0's layer 3): #404 2e30f305, #408 d95f5ed7,
   #405 08465deb, #406 902551b6, #407 8f9990c1, #403 a0e6dd0a, #409 34462151, #410 f7157da1,
   #411 45740f29, #412 6b324b45.
5. #415 98359c91, #417 6350eed8, then #414 798635f3. #414 still needs the check with two paired Macs
   (section 5, item 8).
6. Retarget #418 f0adc935, #419 50a19e74, #420 081d3da8 and #422 785ab22d from
   `integration/2.3-remote-candidate` to `dev`. Give each a fresh-base run, then merge them in that
   order.
7. Check that `dev` is the tested candidate:

   ```bash
   git fetch origin && git diff --stat origin/dev 5f12e9e4
   ```

   This must print nothing (5f12e9e4 is the final candidate, section 0). Then `dev`'s own Tests run on
   that merge commit must pass every job, `tailnet-apps` included.
8. Release (`docs/release/RELEASE.md`, section 6):
   1. Cut `release/2.3.0` from that `dev` commit.
   2. Merge `main` into it (audit A-04). Expect two conflicts and take the release side in both:
      - `.github/workflows/tests.yml`: main gave the single Duo job 90 min; 2.3 has two 60-min shards,
        which took 37 and 38 min in run 49494379825.
      - `scripts/ci/classify_pr_paths.py`: the release line is a superset of main's.

      The same was done for 2.2.0 (c60f3ad9).
   3. Run the release preflight from `main`, and the Release hook check
      (`scripts/ci/check-release-hooks.sh`) on the release commit's Release apps.
   4. The owner runs the publish workflows.

Do not merge #416 or #421 (verification only), #413 (the redesign, a later milestone), #423 into the
product, #374 or #378.

**Rollback:**

- Before step 1, `dev` is 710451ec. Undo a wrong merge with a revert PR (`git revert -m 1 <merge>`).
  `dev` forbids force pushes.
- The owner's devices go back with `/Volumes/XcodeBuilds/QA/rollback-before-9000119`. Keep it; it holds
  the phone node's key.
- A published release never changes. A bad release is replaced by the next version.

**Idle-recovery measurements, local (2026-12-15, completed).** net-lab on the owner's Mac (T7 scratch,
local DERP, real libtailscale from 9000118, the build lock held so nothing else compiled). Shape: 6 Mbit/s,
96 KB queue; the round trip steps from 150 to 300 ms (or 200 to 400 ms) at 6 s, then the sender is
idle for 12 s from 10 s. Builds: base 841abbf2,
Codex 49d6f129, candidate 0d6095c6 (same streaming code as 380516cc). 34 runs, no errors. Results:
`/Volumes/T7Tmp/ai-dev/scratch/23-mission/s13/idle/results-0d6095c6.txt`.

| Case | Build | Runs | First 2 s after resume: frame age p50 (median of runs) | Frames in those 2 s | Age p95 after 5 s (median) | fps |
| --- | --- | ---: | --- | --- | --- | ---: |
| Latency, 300 ms | base | 5 | 1565 ms | 6, 1, 11, 1, 6 | 1561 ms | 8.6 |
| Latency, 300 ms | Codex | 5 | 1548 ms | 1, 14, 14, 6, 6 | 389 ms | 8.6 |
| Latency, 300 ms | candidate | 5 | 1562 ms | 1, 6, 11, 1, 6 | 1562 ms | 8.6 |
| Latency, 400 ms | Codex | 5 | none delivered | 0 in all 5 | 1583 ms | 6.3 |
| Latency, 400 ms | candidate | 5 | 1188 ms (1 run) | 0, 0, 6, 0, 0 | 2091 ms | 6.2 |
| Balanced, 300 ms | base | 3 | 1554 ms | 6, 14, 1 | 1541 ms | 16.0 |
| Balanced, 300 ms | Codex | 3 | 1566 ms | 1, 1, 6 | 398 ms | 15.8 |
| Balanced, 300 ms | candidate | 3 | 1569 ms | 6, 6, 6 | 1566 ms | 15.9 |

- **No regression against the base:** the candidate matches 841abbf2 at 300 ms in both priorities.
- Every build shows first frames about 1.55 s old after the idle: R-026 (the embedded node's TCP restarts
  slow-start after idle), as recorded. The delivery-window variants differ only in what they do while
  TCP catches up.
- Codex's 49d6f129 has a lower p95 after 5 s because it delivers fewer of the stale frames (often 1
  instead of 6), not because fresh frames arrive sooner.
- b3ac6157 (in the candidate) says that at 400 ms the first resumed frames no longer stall until the
  probe. These runs do not show that: frames arrived within 2 s in 1 of 5 runs, against 0 of 5 for
  49d6f129, and the p95 after 5 s was higher (2091 against 1583 ms). At this round trip, TCP's restart
  alone takes longer than 2 s.
- Not changed in the freeze: no confirmed defect against the base, and these are Mac measurements over
  a shaped local relay, not iPhone measurements. R-026 stays deferred (section 7).

**Candidate: `integration/2.3-remote-candidate` `9eea3826`** (80a6094c plus the confirmed-defect fixes below;
18eeb46f + #415). Only confirmed defects are fixed from here on. QA build **9000117** is this head (section 5).
It contains, in layers:
1. Items 1–15 below, consolidated by Codex as `codex/23-reviewed-integration` 841abbf2 (on `dev` 710451ec).
2. `codex/23-integration-candidate` c2ac0592: #401 3f0899c9, #399 46b27203, #400 c11b5e00, #402 c5639104.
3. Astra's #403–#412, merged in this order: #404 2e30f305, #408 d95f5ed7, #405 08465deb, #406 902551b6,
   #407 8f9990c1, #403 a0e6dd0a, #409 34462151, #410 f7157da1, #411 45740f29, #412 6b324b45.
   No textual conflicts. Reviews: R-027 (#403–#409), R-028 (#410–#412) in REVIEWS.md; no defects.

Confirmed defects fixed after the freeze (2026-12-15):
- #400 `e4796e70`: in Liquid Glass every session-control glyph and window card was washed out (hosted
  screenshots 49352787880: glyph contrast about 1.4:1, Classic about 11:1). A `GlassEffectContainer` drew
  the glass above glyphs that sit outside the glass views. Removed in the controls and the gallery.
- #414 `fix/home-connect-target`: Home's primary Connect on a nearby paired Mac sent an untargeted
  request, which admits whichever paired Mac dials first for 30 s; with two paired Macs nearby it could
  connect the other one. Now `connectPrimary(peerID:)`, like its Mirror/Extend choices. Since 2026-09.
Both: iOS builds locally. #414 needs a physical check with two paired Macs.
- #415 `98359c91` (test-only, `fix/libtailscale-fd-test-isolation`): a libtailscale patch test counted
  open descriptors before the previous test's connection had closed, so `tailnet-apps` failed at random
  (seen on #414). The test now waits for that cleanup. PR CI green.
- #417 `fix/tailnet-follow-system-routes` 6350eed8 (R-029, **resolved and physically verified with WARP connected on
  9000118, 2026-12-15**; PR open, merged into the candidate as **0d6095c6**): Built-In Tailscale never
  started while Cloudflare WARP was connected. tsnet's netns pinned the node's control and DERP sockets
  to en0, and WARP refuses traffic outside its tunnel, so the node never reached the control server
  ("Built-In Tailscale stopped (timed out)"). Patch 0004 turns netns off, as tailscaled does with
  userspace networking. The defect has been there since the built-in node (#375); it is not a regression
  in #399 or #403–#410. Patch tests, interop and a throwaway node with WARP connected pass locally,
  and with the candidate's unmodified scripts on 0d6095c6 (xcframework, verify-framework, 30 patch
  tests with the race detector, interop). PR CI green (`tailnet-apps`, `mac`).
- QA build **9000118** (0d6095c6) is ready: `/Volumes/XcodeBuilds/QA/9000118`, with SOURCE-SHA and
  PROVENANCE. MeowDisplay Dev.app (`com.raisecaterror.meowdisplay.mac.debug`) and OpenSidecariOS.app
  (`com.raisecaterror.meowdisplay.ios`) are both 9000118 and signed (team CZ8BW9J896). The framework
  matches pins.sh (4 patches), `verify-app-bundle` passes for both, and both bundled frameworks carry
  patch 0004's marker. The iPhone half first waited on the storage guard (internal disk under 8 GiB).
  It was finished after the owner authorized clearing regenerable caches, not by bypassing the guard.
  Nothing is installed: 9000117 stays on both devices until the owner approves a device run.
- #418, #419 and #420: see the final consolidated candidate above.

Device run of 9000117, 2026-12-15 (stopped after about 12 minutes at the owner's request): install
with rollback passed (`/Volumes/XcodeBuilds/QA/rollback-before-9000117`), and both apps are on 9000117.
builtin-latency and builtin-balanced failed with "no session reached the Mac". The cause is R-029: WARP
was connected on the Mac for the whole run. It is not the harness, discovery, route selection or recovery.
Evidence is in `/Volumes/XcodeBuilds/QA/investigation-9000117-no-session` (private). 9000114's last
passing device run was on 2026-12-10, before WARP was blocking; 9000114 carries the same framework
binary.

Exact-head verification of 9eea3826, through draft PR #416 (do not merge; base
`codex/23-reviewed-integration` so net-lab compares 2.3 builds):
- Tests 49431047741: **every job passed on the first attempt** (changes, mac, mac-tests, apple-builds,
  tailnet-apps with the release-hook scan, ios-duo, duo-tests 1 and 2, android, release-tooling, press-kit,
  promotion-gate).
- net-lab 49432108373 (hosted Mac, built-in Tailscale behind a shaped relay, 6 Mbit/s, 150 ms, 96 KB;
  one run each; base 841abbf2 / Codex 49d6f129 / candidate):
  - Steady: latency 11.3 / 11.2 / 11.1 fps, balanced 21.5 / 21.8 / 21.9 fps, median frame age 334–341 ms,
    balanced p95 395 / 363 / 362 ms.
  - 12 s link pause: balanced 11.4 / 12.3 / 12.4 fps, p95 7375 / 5161 / 5918 ms; latency 6.9 / 6.7 / 6.9 fps.
  - Sender idle 12 s after a delay step: balanced p95 996 / 416 / 477 ms; latency p95 364 / 363 / 532 ms.
    The latency idle figure swings between runs (#401's run 49364617351: base 1712, #401 1553 ms after
    5 s); it is R-026 (TCP restart after idle, every version), deferred in section 7.
  - No regression against the base. These are hosted-Mac measurements, not iPhone measurements.
- Release preflight (49431061438) refuses any ref but `main` by design ("Run this from main"). It is
  run from `main` at release time (section 6); not a candidate defect.

Merge order into `dev` after items 1–15: #401, #399, #400, #402; then retarget #403–#412 from
`codex/23-integration-candidate` to `dev` and merge them in the order of layer 3, then #415, then #417, then
#414 (#415 first: without it #414's and #417's `tailnet-apps` can hit the descriptor-count flake). Merge commits, one at a time,
owner approval each.

PR CI state on 2026-12-15 07:10, and what to do before each merge:
- Real failures: none in the 2.3 code. #391's `mac-tests` (exit 65) is the IntegratedTailnetTests race #398
  fixes; it goes green once #398 is in its base. #414's `tailnet-apps` is the flake #415 fixes.
- Cancelled, never ran (runner shortage overnight): #403 #405 #408 `mac-tests`, #406 #411 #412
  `apple-builds`, #404 `tailnet-apps`, #394 `mac-tests`. The same code passed on the candidate's exact head.
- `conventional` shows red on #403–#409, #374, #378: stale. The title check failed before the titles were
  fixed, and passed on the same commit minutes later.
- Retargeting a PR's base does not start Tests (the workflow runs on opened, synchronize and reopened).
  After each retarget, rerun that PR's Tests (`gh run rerun <id>` or `gh workflow run tests.yml --ref
  <branch>`) and merge only when it is green.

Local verification on 80a6094c (owner's Mac, T7 scratch, Xcode 27.1, shared build lock, no simulator booted):
- Mac tests with CI's flags and `MEOW_REQUIRE_SECURITY_TESTS=1`: 4801 run, 0 failed, 3 skipped
  (Accessibility, Screen Recording, opt-in live windows).
- iOS app, generic iOS Simulator destination: builds; only the two known warnings
  (OpenSidecarPhoneApp.swift:591 and :1591).
- scripts/ci unit tests and check-release-workflows.rb: pass.
- net-lab against 1290b88e (includes #399): measures normally after #401 3f0899c9.

net-lab findings (one run each, 6000 kbps, 150 ms, 96 KB):
- Steady and a 12 s link pause: base 841abbf2, Codex 49d6f129 and #401 match (median age 317–319 ms;
  latency 12 fps, balanced 24 fps). No regression.
- Sender idle 10–22 s, then resume: every version, and the tailnet path without the window, shows first
  frames about 1.5 s old. Cause: TCP slow-start restart in gVisor after idle (R-026). Not a 2.3 regression
  and not configurable in Tailscale; deferred (section 7), needs real-device data before any change.

Hosted CI (exact head) still open when this was written:
- Exact-head Tests on the final candidate 18eeb46f: run 49377226795, **passed** (one rerun of a job
  that never got a hosted runner). Per-PR Tests passed: #400 e4796e70 (49368640707), #401 3f0899c9
  (49364617080), #402 c5639104 (49318555090). #402's first attempt had one Duo UI failure
  (AdaptiveLayoutTests, Settings not reachable after rotating upside down); it did not recur in three
  reruns or on the candidate. Treat as a known flake to watch, not a blocker. #414 Tests 49371937922:
  after a runner-starved first attempt, `tailnet-apps` failed twice (attempts 2 and 3) in the carried
  libtailscale patch tests: `TestSplitRecordIsAcceptedWithItsDescriptor` saw 12 open descriptors,
  wanted 13. Not #414's change. Root cause: the preceding reuse test returned without waiting for
  connection B's asynchronous Go-side close, which then landed inside the next test's count. Fixed
  in #415 (`fix/libtailscale-fd-test-isolation`, test-only): B ends like A and the test waits for
  its cleanup. Merge order: #415 before #414's rerun.
- #400 screenshots: c11b5e00 inspected (Home and Settings fine; the session glyph defect above). Fix confirmed on
  e4796e70 (run 49368640704): session glyphs read as in Classic on iPhone and iPad (iPhone brightest
  glyph pixels 255 in both appearances, 88 before the fix). Known design debt for the overhaul, not 2.3: Home's per-Mac glass
  cards are content-layer glass, which Apple's HIG reserves for controls.
- #401 net-lab on 3f0899c9: run 49364617351 passed with real measurements (steady links: median frame
  age 332–345 ms, latency 11 fps, balanced 21 fps; outage cases peak during the 12 s pause as expected).
  The job now fails closed (it used to pass with every probe failing: stock macOS has no `timeout`).
- Tests on #400, #401 and #402: queued behind runner shortages; only failed jobs are rerun.

Owner blockers: authorization of #375 (Built-In Tailscale); each merge into `dev`; the short physical QA in
section 5; release gates in section 6. Hardware checks to add to section 5: with both devices signed in to
Built-In Tailscale and no session since, the Mac shows Ready and Connect works; the same after renaming the
Mac; re-authorization (log out, log back in) restores inbound without relaunch; Liquid Glass legible over
live video on iPhone and iPad.

## 1. Integration order

A trial merge of all 15 PRs onto `dev` 710451ec, in this order, had no conflicts (worktree `23-s11-trial`,
not pushed). The app code it produces is the same as QA branch `codex/23-session9-qa` 0b054098. That
branch lacks only CI and release tooling (#387, #392).

| # | PR | Branch | Head | Base now | What | Review | CI |
| ---: | --- | --- | --- | --- | --- | --- | --- |
| 1 | #385 | codex/23-adaptive-feedback | aefe7116 | dev | send-gate loss and thermal limits on reconnect | owner range review listed in SESSION-7-QA; no Codex review | green |
| 2 | #387 | codex/ci-producer-attempt | 78b45022 | dev | CI: keep the producer attempt for reused simulator builds | self only | green |
| 3 | #389 | fix/23-pane-header-row | 311476ff | dev | pane menu bar in its tab row (P2) | self only | green |
| 4 | #388 | fix/23-video-delivery-window | c0fd4f9b | dev | receipt-driven delivery window (P1) | Codex, 7 findings fixed | green |
| 5 | #395 | fix/23-receipt-silence | 1b31f33b | #388 | window stays in charge through receipt silence | **needs review** | green |
| 6 | #396 | fix/23-latency-slack | 4428a09e | #395 | Latency slack 40 to 80 ms (owner decision) | **needs review** | rerun (see 2) |
| 7 | #397 | fix/23-receipt-start | 9a30ac32 | #396 | receipts advertised in the hello; window holds from the first frame | **needs review** | see 2 |
| 8 | #375 | feature/23-embedded-tailscale | 26ed0150 | dev | built-in Tailscale node, off by default | R-007 to R-020 | green; **owner authorization still needed** |
| 9 | #398 | fix/23-tailnet-test-record-order | 3b8e29b9 | #375 | test-only: fixes #391's IntegratedTailnetTests race | **needs review** | see 2 |
| 10 | #382 | feature/23-tailscale-release-integrity | 6f6f8c64 | #375 | Tailscale packaging checks bound to the shipped bytes | R-017 | green |
| 11 | #392 | fix/23-verifier-linkedit | a4501d06 | #382 | verifier accepts a team-signed `__LINKEDIT` reservation (P5) | **needs review** (Codex hit its limit) | green |
| 12 | #390 | fix/23-remote-address-picker | a7fa95d5 | #375 | every shared address, resent on change (P3) | **needs review** | green |
| 13 | #391 | feat/23-tailscale-account | 16612665 | #375 | masked signed-in account (P4) | **needs review** | red until #398 lands in its base |
| 14 | #393 | feat/23-route-test-policy | 78904c2e | #375 | Debug-only route policy and QUIC pre-adoption check | **needs review** | rerun (see 2) |
| 15 | #394 | feat/23-device-qa | 295b360c | codex/23-session8-qa | device QA harness, net-lab, docs | **needs review** | see 2 |

Retargeting:
- After #388 merges, retarget #395 to `dev`, then #396 after #395, and #397 after #396. Each diff should
  then show only its own commit.
- #398, #390, #391 and #393 go to `dev` after #375. #392 goes after #382.
- #394's base is a QA integration branch. Retarget it to `dev` after items 1–14. Its diff should then be
  only the device-qa, net-lab and interop-wait commits (12 commits, `tools/`, `docs/testing/`,
  `scripts/tailscale/`).
- After each retarget, give the PR a fresh-base run (close and reopen it; `gh run rerun` re-tests the old
  base) and wait for it before you merge. See the runbook in section 0.

Do not merge: #374 and #378 (old integration candidates; close them once the stack is in). #360 (2.2
promotion to `main`) and #298 (Android clipboard counters) are not part of 2.3. The owner decides on them
separately.

## 2. CI on 2026-12-11 (history; section 0 is current)

- Green: #385, #387, #388, #389, #390, #392, #395, #382, #375.
- #396 (`apple-builds`, `mac`) and #393 (`tailnet-apps`): these jobs were **cancelled**, not failed. The
  run was superseded by another push. Both reruns were requested on 2026-12-11.
- #391: `mac-tests` failed on `IntegratedTailnetTests.testInboundConnectionsReachTheLoopbackServiceAndNameTheirTailnetPeer`.
  This is a test race, not a product defect (R-020): the test looked up the peer before the relay had
  started. #398 fixes it (31 tests × 50 iterations, 0 failures locally). #391 goes green once #398 is in
  `feature/23-embedded-tailscale` or `dev`.
- #394, #397, #398: CI was running when this was written.
- `dev` after the stack: the full Tests run on the last merge commit must be green, including `ios-duo`
  and `promotion-gate`.

## 3. Independent reviews (Codex, available after 2026-12-12 16:32)

In this order, each review on its own commit range:
1. #395 + #396 + #397 together: delivery window, receipts, hello field (`Shared/VideoDeliveryWindow.swift`,
   `Mac/MacSenderPipelineState.swift`, the hello handler in `Mac/MacSender.swift`, the hello builder in
   `Shared/StreamReceiver.swift`, PROTOCOL.md 8.3).
2. #391 + #398 (account display and the test fix).
3. #390 (address list).
4. #392 (verifier `__LINKEDIT`, release integrity).
5. #393 (Debug-only hooks; confirm Release has none, as section 4 found).
6. #394 (tooling only; lowest risk).
7. If the owner wants it: #385 (range in SESSION-7-QA.md) and #389 (self-reviewed only).

Record each review in REVIEWS.md as R-021 onwards. Fix findings with new commits, not amends or
force-pushes.

## 4. Evidence already in hand (no phone)

- Release binaries (unsigned Release builds from 7b2ef0a5) contain none of the QA hooks: no MEOW_QA_,
  route-policy, QATestHooks, QAAutopilot, qaShaper or admitsInbound strings or symbols. Repeat this check
  on the final release commit.
- Tailscale interop suite: all checks pass on the shipped 9000114 framework.
- QUIC route check: a real loopback QUIC dial is refused under `builtin` and `local`, and adopted under
  `automatic`.
- net-lab, real libtailscale over local DERP:
  - #395 recovers from an 8 s outage in about 2 s (#388 took more than 6 s).
  - Latency 80 ms: +22% fps under radio sleeps, and a 4 Mbit/s link is no longer starved.
  - #397 removes the start-up backlog (Latency p95 from 1.3–2.3 s to about 0.3 s on a deep-queue link).
- Focused MacTests on the QA branch: 196 pass (window, pipeline, hello, codecs, adaptive, Android 2.0
  compatibility, diagnostics, route policy). IntegratedTailnetTests: 50 × 31 pass.
- These are Mac measurements. None of them is a measurement of iPhone performance.

## 5. Focused physical QA (owner's iPhone, about 25 minutes)

**2026-12-15: 9000117's run failed on R-029 (section 0).**

**2026-12-15 13:00 IST: 9000118 (with #417) passed, with Cloudflare WARP connected** (owner-approved,
10 minutes; 8 min 33 s of phone time). Prerequisites: WARP connected and healthy, default route through
its tunnel (utun5), and the control server refused en0-pinned connections in 3 ms (the R-029 condition).
Preflight passed (iPhone unlocked). Install with rollback took 16 s
(`/Volumes/XcodeBuilds/QA/rollback-before-9000118`, mode 700: it holds the phone node's key).
Built-In Tailscale started on the Mac. The app held connections to the control server
(2606:b740:49::112, port 80) and to what is likely a DERP relay (443), from WARP's tunnel address.
Results in `/Volumes/XcodeBuilds/QA/results/9000118-r029`:

| Case | Status | Route | fps | Mbit/s | receipt p50 / p95 / max (ms) | oldest unreceipted | held |
| --- | --- | --- | --- | --- | --- | --- | --- |
| builtin-latency | PASS (p95 limit 300) | Remote, Built-In Tailscale (Mac: requested=builtin actual=Remote node=true), TCP | 35 | 0.65 | 12 / 111 / 224 | 1621 ms | 180 s, 0 reconnects |
| builtin-balanced | PASS (p95 limit 350) | same | 14 | 0.17 | 12 / 108 / 200 | 1887 ms | 180 s, 0 reconnects |

**Balanced's frame rate (14 fps) is not a valid measurement.** Investigated from existing logs only
(Mac app log, the run's journal and trial files, macOS unified log):
- Trials measured 13:05:00–13:05:30, 13:05:50–13:06:20 and 13:06:44–13:07:14. The test pattern drew at
  60 Hz in all three (1926, 1933 and 1995 frames).
- The Mac captured 1–3 new frames a second from 13:05:00 until 13:06:31, then about 40 a second from
  13:06:37. Nothing was outstanding in the delivery window and nothing was dropped.
- macOS's own front-app record (launchservicesd): MeowDisplay Dev came to the front at 13:04:49 when the
  harness opened the test pattern. Firefox came to the front at 13:04:52 and stayed there until
  13:06:37, when another window was picked through Mission Control (Dock: 13:06:36.4–13:06:37.1). The
  capture rate rose within half a second.
- Latency also saw app switches and Mission Control (13:01–13:03), with Firefox in front only briefly,
  and averaged 41 captured frames a second.
- The owner reports moving windows and using Mission Control during the run.

So the low capture rate matches Firefox being in front, most likely with its window over the test
pattern. It is not proven: no window positions were recorded, and the iPhone did not read the pattern's
frame IDs (it uses the system display layer, where they cannot be read), so even trial 3's 40 fps is not
proven to be the pattern. Nothing in the logs points to an app defect, but Balanced's fps, bitrate and
receipt latency (small static frames) say nothing about Balanced streaming. A rerun with the pattern
visible needs the owner's approval. Harness fix: `test/perf-lab-fixture-visibility` (below).

**Balanced rerun on 9000119, 2026-12-15 14:13 IST: PASS, with the test pattern visible** (owner-approved,
5-minute limit; 4 min 11 s of phone time including the install; the owner left the window uncovered; WARP
was disconnected). Results in `/Volumes/XcodeBuilds/QA/results/9000119-balanced`.

| Measure | Trial 1 | Trial 2 | Trial 3 |
| --- | --- | --- | --- |
| Test-pattern visibility samples (#420) | 128, 0 hidden | 128, 0 hidden | 138, 0 hidden |
| Pattern drawn (fps) | 59.9 | 59.7 | 60.0 |
| Mac capture, frames admitted (fps) | 59.5 | 59.3 | 59.6 |
| iPhone arrivals (fps) | 58.7 | 59.2 | 59.6 |
| Video payload (Mbit/s) | 0.18 | 0.18 | 0.18 |
| Frames dropped for send backpressure | 1 | 4 | 8 |

- Whole case: route Remote / Built-In Tailscale (Mac: `requested=builtin actual=Remote node=true`), TCP,
  round trip about 11 ms. Held 180 s with 0 reconnects. Receipts p50 10 ms, p95 99 ms (limit 350), max
  244 ms; no second with p95 over 1 s.
- The bitrate is low because the frame-counter pattern changes little between frames; it is not a limit.
- The longest wait for a receipt (2.4 s) came at 14:17:28, after the measurement, when the UI test closed
  the iPhone app.
- macOS's front-app record agrees with the samples: MeowDisplay Dev (the pattern) was in front from
  14:14:21 to the end, with no other app brought forward.
- #420 on the device: every trial carried visibility samples (about four a second), the report printed
  the visibility line, and all three trials counted as complete. Only the visible path ran on the device;
  the hidden path (BLOCKED) is covered by unit tests.
- This replaces 9000118's invalid Balanced figure (14 fps). WARP was set back to disconnected afterwards, at the owner's
request.

Candidate **9000117** from `integration/2.3-remote-candidate` 9eea3826 (18eeb46f + #415). It replaces
9000116, which was never installed. Apps: `/Volumes/XcodeBuilds/QA/9000117` (PROVENANCE.txt,
SOURCE-SHA). Build folder with the UI test runner: `/Volumes/XcodeBuilds/DerivedData/23-final-qa`.
Installed today on the Mac: MeowDisplay Dev 9000114. Release apps are not touched.

Before: the iPhone is unlocked and awake, Auto-Lock is Never for the run (back afterwards), and both
apps are signed in to Built-In Tailscale. Procedure and limits: `docs/testing/device-qa.md`.

Automated (the Mac drives the phone; about 12 minutes):
1. Install with rollback; `install` saves the replaced apps and the phone's app data first:
   `python3 -I tools/device-qa/meowqa.py install --qa /Volumes/XcodeBuilds/DerivedData/23-final-qa/qa --rollback /Volumes/XcodeBuilds/QA/rollback-before-9000117 --mac --iphone`
   then `identity` with the same `--qa`. The rollback folder holds Tailscale node keys: keep it private.
2. `run --suite smoke` (LAN and built-in Tailscale: connect, stream, input, disconnect), with
   `--xctestrun /Volumes/XcodeBuilds/DerivedData/23-final-qa/iphone/Build/Products/OpenSidecariOS_iphoneos27.1-arm64.xctestrun --out /Volumes/XcodeBuilds/QA/results/9000117-smoke`.
3. `run --cases builtin-latency,builtin-receipt-gap-balanced,builtin-quic-refused` (out
   `.../9000117-latency`): the Latency hold rate should be lower than `mac9000112-latency` and fps
   should not fall; QUIC stays refused on the built-in route.

By hand (about 10 minutes):
4. Automatic Tailscale with no prior session: quit both apps, open the iPhone app with no saved
   address. The Mac shows as Ready over Built-In Tailscale and Connect works without typing an address
   (#409, #403, #405).
5. Rename the Mac (System Settings › General › About), then repeat 4. It still connects, and pairing is
   not asked again: trust is the pinned certificate, never the name or tailnet membership.
6. Sign the Mac's Built-In Tailscale out and back in without relaunching. The phone reconnects (#407).
7. Appearance: Settings shows Classic selected. Switch to Liquid Glass during a live session: the
   controls are legible over moving video. Switch back to Classic.
8. Only with a second paired Mac nearby: Connect on one Mac's row from Home. Only that Mac's session
   is admitted (#414). Without a second Mac, record it as not checked on hardware.

Pass: every automated case PASS (BLOCKED is not a pass) and 4–7 as described. A failure stops the
merge of the PRs it names. Rollback: `install` again from `rollback-before-9000117`.

## 6. Release gates (owner only)

- [ ] Owner approves each merge in section 1 (and authorizes #375).
- [x] Section 3 reviews are done and their findings closed (2026-12-14, R-021–R-025).
- [x] Section 5 physical QA passes on a QA build that includes #417: 9000118, builtin-latency and
  builtin-balanced with WARP connected (2026-12-15). Balanced's frame rate was invalid there (pattern
  hidden); rerun on 9000119 with the pattern visible: PASS, about 59 fps (section 5).
- [ ] Owner's manual QA (`MANUAL-QA-2.3.md`): sections A–D on 9000119 (installed on both devices);
  section E (#422) needs 9000120's Mac app, which is installed only with the owner's approval.
- [ ] #417 (R-029) is merged. R-029 itself is resolved and physically verified on 9000118 with WARP
  connected (Exclude-only mode, the configuration that failed); other VPNs were not tested.
- [x] Exact-head Tests and net-lab on the candidate 9eea3826 pass (section 0).
- [x] Exact-head Tests on the final candidate 5f12e9e4 (380516cc + #422) pass every job, `tailnet-apps`
  included (#421, run 49529696643, attempt 2; section 0).
- [x] Exact-head Tests on the previous candidate 380516cc pass (#421, run 49494379825), and
  #418, #419 and #420 each pass their own Tests.
- [ ] `dev` Tests run is green on the final merge commit.
- [ ] Release preflight run from `main` before the release.
- [ ] Release-binary hook check (section 4) repeated on the release commit.
- [ ] Version 2.3.0, release notes and website changes prepared through the normal release process.
- [ ] Production release workflows, App Store submission, Homebrew and website publish are run by the
  owner. None of them were run during these sessions.

## 7. Known items deferred past 2.3

- **A-02, a Built-In Tailscale dial has no deadline** (`AUDIT-2026-12-15.md`). A dial to a peer that is
  listed but gone blocks for 127 s and holds one of 8 dial slots. It fails closed and recovers by itself.
  Research, not in 2.3: branch `research/tailnet-dial-deadline` 4cd3e325 adds patch 0005, a 15 s bound
  on `TsnetDial`, with a regression test.
  - Measured locally: a dial to a gone peer ends at its bound (3.00 s for a 3 s test bound, 3 of 3
    runs), and a live connection outlives the bound.
  - A mutation that removes the bound fails the test.
  - Not yet built into the framework. See `docs/research/RESEARCH_TAILNET_DIAL_DEADLINE.md` on that
    branch.
- **R-026, resume after a still screen over Built-In Tailscale.** gVisor's TCP restarts slow start after
  idle; frames are about 1.6–2.1 s old for about 2 s after a pause on slow remote paths.
  - Options and their costs are in the audit, section 4: keep-warm, a gVisor patch, or QUIC over the
    tailnet.
  - No keep-warm traffic and no transport change in 2.3 (owner, 2026-12-15).

- Mac-to-Mac and in-process sender/receiver tests, device farms, live simulator sessions (SESSION-10).
- Latency's hold rate on a real phone with 80 ms: confirm in section 5, then tune only if the data asks.
- **The Standard interface redesign and the coordinated Mac + iPhone/iPad onboarding are not part of
  2.3** (owner, 2026-12-15). Checked: neither `design/*` branch nor any setup, permission-guide or
  journey file is in 18eeb46f. It is a separate future
  milestone on `redesign/standard-interface` (cut from 18eeb46f), with its own PRs (#413 and the
  `design/*` branches), testing and release readiness. That includes the Mac setup window, the
  permission guides and the "Mac needs Screen Recording" welcome field and iOS cover from #413.
  Only independently verified fixes relevant to 2.3 enter this candidate; the redesign must not
  delay or widen 2.3.
