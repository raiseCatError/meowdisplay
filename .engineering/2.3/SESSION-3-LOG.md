# Session 3 working log (2026-12-06, in progress)

Checkpoint file for session 3; SESSION-3-REPORT.md is written when the session ends. Newest first.

## Heads (verified 2026-12-06)

| Branch | Head | PR | Worktree (`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/...`) |
| --- | --- | --- | --- |
| `fix/370-launch-runloop-reentry` | 2ce176c1 | #372 (draft) | `23-fix370` |
| `perf/23-streaming-bench` | 39eb325f | #373 (draft, opened this session) | `23-perf` |
| `ci/23-validation-redesign` | 4382419e | #363 | `23-ci` |
| `feature/23-embedded-tailscale` | 2f05ab38 | #375 (draft, opened this session) | `23-tailscale` |
| `integration/23-session3` | 27614bec | #374 (draft, DO NOT MERGE) | `23-integration` |
| `test/23-host-behavior` | 43edac96 | #371 (unchanged) | `23-host` |
| `test/23-fast-reconnect-tests` | 5ddcaa0f | #364 (unchanged) | |
| `fix/23-capture-recovery-test` | 81e28cef | #365 (unchanged) | `23-p1` |
| `ci/23-android-20-fixture-guard` | 9c0cfc4a | #368 | `23-android` |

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

6. **Integrated Tailscale in the apps** (ADR-003, `feature/23-embedded-tailscale` fc7fd06f + wiring commit):
   lazy `dlopen` loader (`TailnetLibrary`), adapter moved to `Shared/`, status with device approval and peers,
   HTTPS-only login URL; `IntegratedTailnet` controller (off by default, lifecycle, retry, service listeners,
   routing only to peers, sign-out logs the running node out); per-peer bound (4) in the bridge; macOS
   framework now a versioned bundle, every slice ad-hoc signed + `codesign --verify --strict`, platform keys in
   Info.plist; `embed-framework.sh` post-build phase (no-op without the xcframework; simulated for macOS, iOS,
   absent). Wiring: Mac sender dials tailnet peers through the node (TCP only, explicit QUIC refused), route
   classification and cost evidence for relayed connections, knock dial-back maps the relayed loopback source
   to its tailnet peer (unknown loopback → no address), receiver classifies relayed media as Remote (not USB),
   knock and remote pairing dial through the node, `remoteEndpoints` report adds node addresses, launch hooks
   in the three apps, shared settings section shown only when the framework is embedded.
   Verified: `TailnetRelayTests` 12 + `IntegratedTailnetTests` (fake node) green; 2 controller mutations caught;
   interop through the dlopen path (two real nodes, peers listed, relays, reconnect, logout, no login URL in
   output); the 255-file hostless test-target source set type-checks with 0 errors; new Tailnet files
   type-check for macOS 12, macOS 14, iOS 16.4. Not verified: full Xcode app build with the framework embedded.
7. **#281 resolution half**: mechanism confirmed. The virtual display publishes one mode
   (`VirtualDisplay.swift` ~153) and `selectHiDPIMode` re-selects @2x on its 2 s enforcement tick, so a lower
   mode chosen in System Settings is reverted within ~2 s. By design; Desktop Size is the control. No change.
8. CI measurement (#363 run 47631044258): routine PR tier `mac` required check 7 min 28 s wall
   (09:03:13 → 09:10:41 UTC; `mac-tests` and `apple-builds` in parallel ~7 min 10 s). #374's `conventional`
   failure is its DO NOT MERGE title (intended).
9. **Duo with the new semantics** (#363 run 47631044258, #374 run 47631068335): all green. Shard 1 ran 26 + 7
   tests (#363 31 min 40 s, #374 36 min 38 s), shard 2 7 + 4 + 3 (#363 34 min 33 s, #374 35 min 58 s). Exactly
   the 5 `ALLOWED_SKIPS` skipped, each with its `::notice` (4 live-Mac, Touch Style on phones); nothing else
   skipped; no touch-probe retries logged. Logs: T7 `scratch/23-mission/s3/duo/`.
10. **Codex review R-008 of the Tailscale integration** (REVIEWS.md): 1 High (a tailnet peer could reach
   another local service on 9001/9004 while MeowDisplay's listener was down), 7 Medium, 1 Low. All fixed
   except the Low (by design). Includes a second carried libtailscale patch (`0002-listener-cleanup.patch`,
   listener socket leak on number reuse) with a regression test that fails on the old cleanup. Patch tests
   13/13.
11. **Android 2.0 coverage** (#368 9c0cfc4a): audio off/on and max FPS recorded and replayed in the v2.0.0 core
   (COMPATIBILITY.md). Workspace, clipboard and files remain unrecorded: receiver-initiated.

12. **Storage**: internal disk fell from 9.6 to 8 GiB during the session; ~400 MiB of it was the clang module
   cache that `swiftc` writes under the user cache folder by default. Not deleted (shared cache). The local
   scripts (`tc2.sh`, `xct.sh`, `interop.sh`) now pass `-module-cache-path` on T7. T7 13 GiB free.

## Next

- Write SESSION-3-REPORT.md.
