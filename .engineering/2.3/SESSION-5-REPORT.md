# Session 5 report: shipment blockers and consolidation (2026-12-06/07)

Detail and evidence: REVIEWS.md R-010 to R-015, TAILSCALE.md session 5, MERGE-MANIFEST.md, CI-RESULTS.md,
PERFORMANCE.md, COMPATIBILITY.md. Nothing was merged, released or published. No simulator was booted locally.
No device was used and no tailnet was enrolled. No production secret or signing identity was touched.

## 1. R-009 (P0): the `TestGetRemoteAddr` short read

**Mechanism shown.** Darwin's in-flight descriptor collector (`unp_gc`) can flush a socket that only an
SCM_RIGHTS message in transit references. libtailscale's accept loop closed its copy right after `sendmsg`, so C
sometimes received a live descriptor that read EOF. A C reproducer without Go shows it: 34 to 538 EOFs per
100,000 transfers when the sender closes first, and 0 in 400,000 when the sender keeps its copy until receipt.
Patch 0001 closes more sockets sooner, so the collector runs more often. That is why 0001 raised the rate
(5 → 11 failures per 100 runs); 0001 itself is not wrong. Controlled comparisons, round-robin, 100 runs each:
unpatched 5, 0001 alone 11, 0002 alone 0, 0001+0002 12, all three 0 (Fisher p = 0.0003). The race detector
found one race, in a test. Patch 0001 was kept. No retries, sleeps or weaker assertions were added.

**Fix: patch 0003, five Codex review rounds.** The sender keeps its copy until C has received the record. The
rounds found 5, 6, 6, 3 and 1 issues (REVIEWS.md R-010, R-012 to R-015). Two of them were regressions of my own
from the round before: the app's early reopen race, and a close that could start the node. Every finding is
fixed, documented in `tailscale.h`, or accepted with a stated reason:

- No lock is held across a send.
- Records carry sequence numbers, and a damaged record is terminal with no read after it.
- Reads are serialized.
- Teardown waits for an accept under way.
- A closed server publishes no listener and starts nothing: one start gate covers every call that can start
  it, and close waits for that gate.
- `TsnetUp` is cancelled by close, and the error state is guarded.
- The app closes a dead listener and reopens its services, and drops a late listener of a failed attempt.

**Round 5 verdict: R-009 is resolved, and the ownership patches are safe to ship behind the off-by-default option,
pending physical-device and real-tailnet QA.** Accepted residuals:
- One listener failure closes the bridge, so active sessions end. This is rare.
- Drained, never-accepted pumps wait for the peer, as upstream did.
- A C-only deadlock with a blocking log fd that is never drained. The apps never set one.

Evidence on #375 66d3f468:
- 29 patch tests pass, and each failure path has a deterministic test.
- 16 of 16 mutations each fail their own test (log saved).
- `TestGetRemoteAddr` passes 10/10 in the script and 100/100 in separate runs on each of the four reworks.
- The race detector is clean.
- The framework is rebuilt and verified, packaging passes 32/32, and the Swift tailnet tests pass 29/29.

## 2. Pinned XcodeGen (3.1)

#377 (base `ci/23-validation-redesign`; retarget to dev after #363): XcodeGen 2.49.0 from the release zip,
SHA-256 checked, in `tests.yml`, `release-mac.yml` sign and `release-ios.yml` upload. The checker refuses mutable
installs (brew, pip, npm, gem, go install, npx) in environment-bound jobs, and any xcodegen before the
installer. It also refuses a version command that fails (53f54de4). Green: run 47682324144.

## 3. Fail-closed DMG check and packaging (3.2, 3.3)

#375:
- The final Mac DMG is compared with the verified MeowTailnet reference. When a reference exists,
  `verify-shipped-app.sh` must be present.
- Signature, runtime and timestamp are checked per architecture.
- Notices come from every architecture, an empty license is refused, and Go build info is parsed strictly.
- BUILD-INFO is bound to each slice's SHA-256 and is written only by a run that makes the xcframework
  (Medium 4).
- The hardened-runtime check runs at export (Medium 7).

The packaging suite catches 32 of 32 damaged builds. Codex packaging review: REVIEWS.md R-011.

Open (owner):
- Bind publication's digest exception to the bytes `verify-artifacts` checked.
- Verify the iOS IPA in a fresh job.
- Compare notice text with the module license files.
- Have the workflow checker require entry points instead of text order.

Needs a real signed release candidate: Developer ID export behaviour, notarization, real DMG mounting.
No reproducibility claim is made.

## 4. Framework-enabled validation (4)

CI's `tailnet-apps` job builds the framework, runs the patch tests (now including the race step) and builds
the three apps with the framework embedded. Session 4 run 47668306112 was green on e7323b5c.
Session 5 runs: section 9.

## 5. Consolidation (5)

The integration candidate #378 (dev + #371 #363 #377 #364 #365 #368 #373 #372 #376, no conflicts) was green,
including both Duo shards (run 47682464003). #368's red `ios-duo` on its own branch is the old workflow's
touch/wake flake; it did not recur under #363's workflow. Merge-approval manifest: MERGE-MANIFEST.md (order,
heads, checks, overlaps, #377's retarget). #379 and #375 merge clean onto the candidate. #374 stays DO NOT MERGE.

## 6. Performance (6)

#379: the receiver copied each QUIC media frame's buffered bytes on every 256 KiB chunk (copy-on-write through
a dictionary-held struct). Host benchmark of the real assembler: a 1.5 MB keyframe 798 → 183 µs (4.4×), a 6 MB
keyframe 4.16 → 0.79 ms (5.3×), a P-frame unchanged. Not measured on a device.

## 7. Android 2.0 gaps (7)

Not closed. Each gap needs a production seam, so they are planned with a seam per gap in COMPATIBILITY.md:
- Granted Remote Finder needs a root-set injection.
- Clipboard transfer needs a consent presenter that is compiled out of release builds.
- Window mode needs a capture-engine protocol.

Remote Finder and clipboard come next, each in its own reviewed PR.

## 8. CI and storage (8, 9)

- CI: the patch-test step now fails closed on a data race. The build refuses a patch marker that upstream
  already defines. The mutation driver counts only a named test's failure.
- Storage: all work stayed on T7 (`scratch/23-mission`, worktrees under `worktrees/meowdisplay`). No
  storage override was renewed. The internal disk was at 7 GiB free early in the session, under
  t7run's 8 GiB floor, and 10 GiB at the end. No local Xcode project builds were made: host tests ran with
  swiftc and xctest, and the framework was built with stable Xcode 27.1's toolchain. T7 has 13 GiB free.

## 9. Results that came in at the end

(filled below)

## 10. Owner decisions

1. Approve the merge stack in MERGE-MANIFEST.md, PR by PR.
2. Tailscale (#375): whether R-009 is resolved enough to ship behind the off-by-default option, after a
   physical device and real-tailnet check (TAILNET-QA-CHECKLIST.md).
3. The open packaging items in section 3, which change credentialed release jobs.
4. The Android seams in section 7.
