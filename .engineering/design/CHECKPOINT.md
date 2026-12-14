# Design overhaul checkpoint

Branch `design/unified-experience` (PR #413, draft, base `integration/2.3-remote-candidate`). Kept apart
from the 2.3 release candidate; nothing here merges into it until reviewed.

## Where it stands (2026-12-15)
- Two independent concepts: `concept-a.md`, `concept-b.md`. Apple HIG notes (read 2026-12-15):
  `apple-hig-notes.md`. Convergence round in progress; decisions are recorded below as they settle.
- Built and tested (Mac tests, local): `Shared/SetupProgress.swift` (setup derived from live facts,
  no stored "done" flag; 12 unit tests in `MacTests/SetupProgressTests.swift`).
- Rendered offscreen (Mac): `Mac/PermissionGuideView.swift` (Screen Recording / Accessibility guide),
  `Shared/DeviceLinkView.swift` (the link motif), `Mac/SetupWindowView.swift` (Mac first-run window).
  Wired (opt-in): Settings > System > Interface: New (Preview) (`Shared/DesignExperience.swift`,
  Classic default). `Mac/SetupWindowController.swift` feeds the window from SenderController,
  TrustStore pins and the now-shared `PermissionMonitor` (1 s, publishes on change, refreshes on
  activation). Opens on a deliberate first launch of a never-set-up Mac, never at login; returns
  after macOS's Quit & Reopen (`setup.windowOpen`); menu bar "Finish Setup…" while incomplete.
  Not yet exercised in the running app (needs an owner-driven run).
- iOS baseline tour: `iOSUITests/ProductTourScreenshotTests.swift`, run by the `Appearance screenshots`
  workflow on #413 (label `screenshots`).

- Permissions incomplete, seen from the device: the Mac's welcome carries `captureBlocked:
  screenRecording` while it lacks Screen Recording (`Shared/CaptureBlockedWire.swift`); the
  device shows `iOS/MacPermissionCover.swift` until the first picture. In the new experience the
  Mac opens setup at that moment. The Android 2.0 fixture records the key (stand-in), so CI runs
  the released Android parser over it. Appearance-independent (fixes a silent black screen).
  Full Mac suite: 4821 run, the fixture test regenerated and passing.

- iOS groundwork for the new Home: `iOS/HomeMacList.swift` (the Mac list rules, moved out of the
  Classic `IdleView` unchanged so both Homes share them) and `iOS/ReceiverSetupFacts.swift` (the
  device's `SetupFacts` from live state). Device-sized offscreen renders: `renderDevice` in
  `MacTests/DesignSnapshotTests.swift`.
- Design lead from 2026-12-15 04:37: Astra 6.3 works on branch `design/onboarding-journey`
  (worktree `design-journey`), writing DIRECTION.md, HANDOFF.md and the iOS journey; renders and
  builds go through the shared lock.

## Decisions so far
1. Setup state is derived (`SetupProgress`); only teaching receipts are remembered.
2. The receiver never claims a Mac permission is missing without a report from an admitted session.
3. Required steps: other device → pair → screen recording → connect → first picture. Control
   (Accessibility) and Remote are optional and offered after setup, never pushed.
4. Permission guides follow Apple's pre-alert rule: one "Continue" (never "Allow"), no cancel/close;
   the example shows System Settings, never the system alert. After the request, the button becomes
   "Open System Settings" and the footer waits for the real grant.
5. Liquid Glass only on controls/navigation (HIG); clear + dimming over video.

## Open decisions
- Merged identity motif (link vs pocket edge); how the redesign is selected beside Classic (label);
  session controls: restyle clusters first vs shelf. See `round2` responses when available.

## How to render
Mac (offscreen, no window shown): from the worktree, after `t7run xcodegen generate`,
`TEST_RUNNER_MEOW_DESIGN_SNAPSHOTS=<folder> xcodebuild test ... -only-testing:OpenSidecarMacTests/DesignSnapshotTests`
under `lockf -k /Volumes/T7Tmp/ai-dev/locks/heavy-build.lock`. iOS: push to #413; download the
`appearance-screenshots` artifact.

## Note for merging
`project.yml` gained Mac test sources (SetupProgress, PermissionGuideView, SetupWindowView,
DeviceLinkView): sync `project.local.yml` in the main checkout before regenerating there.
