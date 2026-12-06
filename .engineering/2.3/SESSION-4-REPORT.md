# Session 4 report: consolidation, production packaging and performance (2026-12-06)

Detail and evidence: SESSION-4-LOG.md, CI-RESULTS.md, REVIEWS.md R-009, PERFORMANCE.md, COMPATIBILITY.md,
TAILSCALE.md, TAILNET-QA-CHECKLIST.md. Nothing was merged, released or published. No simulator was booted
locally, no device was used, no tailnet was enrolled.

## 1. Integration status and heads

origin/dev 83d3b467 (unchanged). All ten mission PRs are open drafts and GitHub reports each mergeable. Merge order still holds, no new overlaps: #371 → #363 → #364 → #365 → #368
→ #373 → #372. #374 (integration/23-session3, 27614bec on origin) stays DO NOT MERGE; its local merges of
#368 and #375 were clean but are now stale and were not pushed. #375 (draft) and #376 (draft) are new work
outside the merge order: #376 is independent (one string); #375 waits on the owner decisions in 8 and 9.

| PR | Branch | Head | This session |
| --- | --- | --- | --- |
| #371 | test/23-host-behavior | 43edac96 | unchanged |
| #363 | ci/23-validation-redesign | 4382419e | unchanged |
| #364 | test/23-fast-reconnect-tests | 5ddcaa0f | unchanged |
| #365 | fix/23-capture-recovery-test | 81e28cef | unchanged |
| #368 | ci/23-android-20-fixture-guard | 78b9f330 | Remote Finder and clipboard answers recorded and replayed |
| #373 | perf/23-streaming-bench | 2c2df386 | sender packaging with one copy |
| #372 | fix/370-launch-runloop-reentry | 2ce176c1 | unchanged |
| #375 | feature/23-embedded-tailscale | e7323b5c | framework CI path, release path, packaging fixes |
| #376 | fix/23-display-scaling-hint | 89adec89 | new: Displays tab explains Display Scaling |

## 2. #368's Duo failure and #375's CI

- **#368, run 47634011645 (9c0cfc4a)**: `ios-duo` failed in a UI test #368 does not touch (it changes no iOS
  source). It is the old workflow's Duo flake class that #363's settle and wake retry address. Resolution:
  merge #363 before #368, not a rerun. The new head 78b9f330 (run 47661559601): `mac` and `android` green
  (the `android` job runs the new Kotlin replay); `ios-duo` failed again in the same class
  (`AdaptiveLayoutTests`, "Settings is reachable after a touch"). Same resolution: #363 first.
  #373 2c2df386 (run 47658069971): all green.
- **#375**: 3e202ed2 failed `tailnet-apps` because the patches were never applied in-repo (fixed bece10d6).
  bece10d6 (run 47658305643): patches applied, then `TestGetRemoteAddr` failed (see 8); every other job green.
  6119fc52 (run 47663377401): every job green, including #363-style Duo shards, except `tailnet-apps`: the
  patch-test step ended silently (the retry's reason grep found nothing under `-v` and `set -e` stopped the
  script). Fixed in e7323b5c and checked with a stand-in `go` for all four outcomes. e7323b5c (run
  47668306112): `tailnet-apps` green, see 3.

## 3. A verified app build with the framework

Run 47668306112, #375 head e7323b5c, job `tailnet-apps` **green** (33.6 min; cache miss, so it built the
framework: 3.5 min, patch tests 2.3 min, app builds 25.6 min). Unsigned CI builds, not release builds.

| App | Size | MeowTailnet | Minimum OS (app / framework) |
| --- | ---: | ---: | --- |
| MeowDisplay.app (Mac sender, arm64 + x86_64) | 101,532 KiB | 37,552 KiB | 14.0 / 13.0 |
| MeowDisplay Receiver.app (Mac, arm64 + x86_64) | 81,872 KiB (44,320 without) | 37,552 KiB | 12.0 / 13.0 |
| OpenSidecariOS.app (iphoneos arm64) | 65,872 KiB | 17,304 KiB | 16.4 / 16.4 |

- Each bundle: the verified slice embedded, headers stripped, not linked (dlopen only), architectures checked.
- Loader on the built apps (runner): arm64 load 22 to 78 ms, +5.2 to +5.6 MiB, threads 2 to 9; x86_64
  (Rosetta) 1.6 to 1.9 s, +4.4 to +4.6 MiB. A receiver copy without the framework reports `notInThisBuild`;
  truncated binary and iOS slice give `loadFailed`; a missing symbol gives `missingSymbol`.
- Both Mac apps launched for 15 s with the option off: MeowTailnet not mapped, no Tailnet state, no
  Tailscale log lines (sender RSS 84 MiB, receiver 117 MiB).
- The Mac receiver supports macOS 12, the framework 13: on 12 the option must be unavailable (by design,
  ADR-003; owner QA item 5). Not run on macOS 12.
- The patch tests hit the flake on CI too (attempt 1: conn 79, short read 0) and passed on attempt 2.
- The +~37 MiB per Mac app and +~17 MiB on iOS is the download cost of shipping the option, even when off.
- Not covered: signing, notarization, App Store processing, a device.

## 4. Framework CI and release readiness

- CI: `tailnet-apps`, required by the promotion gate, runs when `scripts/tailscale/`, `TailnetLibrary.swift`,
  `project.yml` or `.xcode-version` change. Cache keyed by every framework input, including the patch tests.
- Release: a `tailnet-framework` job per platform without secrets builds and verifies the framework; signing
  jobs fail closed on a missing or changed archive, keep a verified reference copy, build with
  `MEOW_REQUIRE_TAILNET=YES`; fastlane `check_tailnet` checks the signed export and IPA against the reference
  (signed mode, expected platform). Checked dry only: release workflow checker, Ruby release tests 202/0
  failures, Python CI tests 197 OK. **Not release-ready**: see 8 and 9.
- Two verifier bugs found and fixed: in-repo builds silently skipped both patches (`git apply` inside our
  checkout), and the logtail check could never fail (`grep -q` under pipefail). The verifier now requires a
  function each patch adds in every architecture. Packaging mutation tests: 15/15 caught.

## 5. Streaming optimizations with measurements

Host benchmarks only (Apple silicon, -O, best of 5), byte-identical output checked in every case:

| Sender packaging (#373, 2c2df386) | Before | After |
| --- | ---: | ---: |
| P-frame 40 KB, 1 slice | 4.0 µs | 1.1 µs |
| P-frame 40 KB, 4 slices | 5.1 µs | 1.2 µs |
| Keyframe 1.5 MB, 1 slice | 130 µs | 23 µs |
| Keyframe 1.5 MB, 8 slices | 131 µs | 24 µs |
| Keyframe 6 MB | 570 µs | 100 µs |

Also fixed: a non-contiguous `CMBlockBuffer` was read past its first segment. Receiver Annex-B numbers from
session 3 are in PERFORMANCE.md. At 60 fps these savings are small next to encode and network time (a 40 KB
P-frame saves about 3 µs per frame); the benefit is fewer allocations and less memory traffic on keyframes.
Adaptive streaming: not changed; needs device measurements (PERF-01, blocked on hardware). Nothing was
measured on a device.

## 6. Android coverage and gaps

Recorded from the Mac and replayed in the released 2.0 core (tag v2.0.0): Remote Finder off, asking,
declined, listing after decline; clipboard join with sharing off; the display list in its own asynchronous
step. Found and fixed: the recording depended on Screen Recording permission (state messages landed in
random steps on a Mac that can capture). 10/10 local runs. Gaps (COMPATIBILITY.md): a granted Remote Finder
session, clipboard transfer and a granted clipboard (need seams), Window-mode workspace (needs
ScreenCaptureKit), QUIC (2.0 does not offer it).

## 7. Duo findings

- HiDPI: Display Scaling (Desktop Size) stays authoritative. Supporting System Settings' resolution would
  mean publishing several modes and treating WindowServer mode changes as the user's choice, which brings back
  the stale saved-mode restores the enforcement exists for. The Displays tab now says so (#376, CI green).
- Theoretical, recorded only: if a mode change reported success without sticking, the 2 s re-select would not
  back off.
- 180° rotation: physical QA.

## 8. Outstanding security and packaging findings

- **R-009 `TestGetRemoteAddr` flake (shipping gate)**: upstream's end-to-end test fails without our patches
  (8/100) and more often with them (22/100; with patch 0001 14/100 vs 4/100 without, p ≈ 0.02). 0001 makes
  connection cleanup run for every connection where upstream skipped it after fd reuse. Mechanism not proven.
  CI retries only the documented failure, up to three times, so the gate stays visible.
- **Codex High 3 (owner decision)**: XcodeGen from mutable Homebrew in the jobs holding signing and upload
  credentials. Pre-existing design.
- **Codex High 2, rest**: the final Mac DMG has no MeowTailnet identity check; CI compares with the build
  directory, not a reference copy.
- Codex Medium 4 (BUILD-INFO after platform-only rebuilds), Medium 8 (notices completeness), Medium 7 not
  verified against a real Developer ID export.
- Binaries are not byte-identical across build directories: no reproducibility claim.

## 9. Remaining owner and physical-QA gates

1. Merge the stack in order (owner; no auto-merge). #374 stays unmerged.
2. Decide R-009: fix or explain patch 0001's effect, or ship without 0001.
3. Decide Codex High 3 and the rest of High 2 before any release with the framework.
4. Real-tailnet QA: TAILNET-QA-CHECKLIST.md (19 items, owner's account and devices).
5. Physical QA: Duo 180° rotation, Display Scaling footer, sender packaging on a device (frame pacing,
   keyframe latency), Android 2.0 receiver against the stack.
6. A release run of the new `tailnet-framework` jobs (release-candidate, not `release-publish`).
