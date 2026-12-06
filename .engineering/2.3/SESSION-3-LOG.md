# Session 3 working log (2026-12-06, in progress)

Checkpoint file for session 3; SESSION-3-REPORT.md is written when the session ends. Newest first.

## Heads (verified 2026-12-06)

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) |
| --- | --- | --- | --- |
| `fix/370-launch-runloop-reentry` | 2ce176c1 | #372 (draft) | `23-fix370` |
| `perf/23-streaming-bench` | 39eb325f | #373 (draft, opened this session) | `23-perf` |
| `ci/23-validation-redesign` | 4382419e | #363 | `23-ci` |
| `feature/23-embedded-tailscale` | df99d591 | none | `23-tailscale` |
| `integration/23-session3` | 27614bec | #374 (draft, DO NOT MERGE) | `23-integration` |
| `test/23-host-behavior` | 43edac96 | #371 (unchanged) | `23-host` |
| `test/23-fast-reconnect-tests` | 5ddcaa0f | #364 (unchanged) | |
| `fix/23-capture-recovery-test` | 81e28cef | #365 (unchanged) | `23-p1` |
| `ci/23-android-20-fixture-guard` | 208c1275 | #368 (unchanged) | `23-android` |

origin/dev 83d3b467 and origin/main a4e9f38d unchanged since session 2. Storage at start: internal 9.6 GiB
free, T7 33 GiB. No storage-floor override used.

## Done

1. **#370 (Mac 2.2.0 crashes at launch on macOS 27.2.1)**: real. `SenderController.init` (built by
   `@StateObject` inside SwiftUI's scene construction) reads `pmset -g` on the main thread, and
   `Process.waitUntilExit()` spins the main run loop; Sparkle (started in `AppDelegate.init`) can show a window
   during that spin, SwiftUI updates re-entrantly, AttributeGraph aborts. Same class as the earlier
   WakeInspector bug. Fix: `RunLoopFreeSubprocess` (termination handler + semaphore). Host harness: the
   production wait ran queued main-run-loop work 0/3 times, the `waitUntilExit()` mutant 3/3. Unit tests
   added; first full-target run is #372's CI (local `xcodegen` in T7 worktrees is refused by the repo rules,
   so no local `xcodebuild test`). Not reproduced on 27.2.x; the Sparkle trigger is inferred from the stack.
   The writer (osascript, quit path) still uses `waitUntilExit()`: off the launch path; blocking there would
   beachball during the admin prompt. Residual, recorded in #372.
2. **libtailscale R-007 A2/A7**: both reproduced on the pin by `scripts/tailscale/patches/test` (A2: the
   earlier connection's Go side stays open after its fd number is reused; A7: a descriptor received with a
   truncated record leaks). Upstream has open, unmerged fixes: tailscale/libtailscale#69 (A2) and #76 (A7),
   no upstream commits after the pin. `patches/0001-fd-ownership.patch` = #76 verbatim + #69 ported to the
   pin (#69 was cut from an older base), with both PRs' tests. Applied to a `git archive` export of the
   verified checkout, SHA-pinned in the build script, recorded in BUILD-INFO. Patched: 12/12 tests pass
   (`scripts/tailscale/test-libtailscale-patches.sh`); 3 mutations caught; interop 21/21 checks
   (41 MiB/s, reconnect 311 ms, no login URL in output). One uncaptured `TestConn` failure in ~17 runs of
   upstream's own test (flake; 12 later runs clean). Retire the patch when the pin includes #69 and #76.
3. **Packaging**: universal Mac slice (arm64 + x86_64), `MeowTailnet.xcframework` (dynamic framework per
   platform, only `_tailscale_*` exported, stripped, PrivacyInfo with FileTimestamp C617.1 and
   SystemBootTime 35F9.1 from the binary's real imports, NOTICES.txt for all 25 linked modules + Go +
   libtailscale; all BSD/MIT/Apache-2.0). Go 1.27's linker stamps macOS 13.0 minimum: the Mac receiver
   (12.0) needs a run-time gate. iOS has no `c-shared` in Go, so the framework wraps the c-archive
   (`-all_load`); the apps embed it unlinked and `dlopen` it when the feature is enabled (ADR-003, to write).
   Sizes (stripped, per arch): macOS 18.4 (arm64) / 19.8 (x86_64) MB, iOS 17.6 MB. Build 84 s from a warm
   module cache. Every slice fails the build if it links the real logtail (mutation: removing
   `ts_omit_logtail` failed the build listing logtail symbols) or exports more than the C API.
4. **CI semantics** (4382419e on #363): (a) a complete-suite failure is cleared only by a complete pass
   (`dev_anchors.complete_owed`, suite read from the ios-duo verify step name, unknown = complete, planner
   needs an explicit "false"); (b) skips: only `duo_shards.ALLOWED_SKIPS` (5 tests: 4 live-Mac, 1 Touch Style
   on phones = coverage gap) may skip; any other skip fails; no platform test may skip. 196 CI-script tests,
   2 mutations caught, release-tooling 202 tests, shell logic simulated (4 cases). Touch probe reviewed:
   bounded (3), a touch that reached the app fails at once, retries are warnings.
5. Integration: all seven branches merge cleanly onto dev in the order #371 → #363 → #364 → #365 → #368 →
   #373 → #372 (#371 ⊂ #363; #364 touches no file #371 touches, but calculator tests vs calculator
   internals). Draft #374 runs CI on the combination.

## Next

- Watch #363 (4382419e) and #374 runs; record durations and the Duo skip notices.
- Tailscale app integration (ADR-003): dlopen loader for the adapter, settings state (off by default),
  node lifecycle controller, observed-source + per-peer limits in the receiver's admission, endpoint
  advertisement, Remote Access UI.
