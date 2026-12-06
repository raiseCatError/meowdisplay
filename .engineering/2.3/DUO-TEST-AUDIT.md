# Duo UI test audit (session 2, 2026-12-06)

The question for each of the 33 CI Duo UI tests (`AdaptiveLayoutTests`, `DemoModeSmokeTests`,
plus `StagePeekAllApps` which extends `DemoModeSmokeTests`): what product behavior it checks, which
regression it catches, whether that needs UIKit/SwiftUI/accessibility on a simulator, and what host
test already covers the logic. Times are from run 9 (47550087870, hosted Duo, after the settle).

Key finding: almost all the *logic* these tests exercise already lives in `Shared/` and is
host-tested in `OpenSidecarMacTests` (hundreds of tests). What the UI tests add is the *wiring*:
that the iOS views use that logic, that UIKit delivers touches and gestures to it, and that the
scene and presentation behave on iOS. One wiring check per seam is enough at the integration
gate. The rest are repeats of the same seams in other orientations or layouts.

## Tiers

| Tier | Where | What |
| --- | --- | --- |
| Host | every PR (`mac`) | `OpenSidecarMacTests`: the geometry, policies, models and state machines, on a simulated clock where time matters |
| Platform | push to dev (the integration gate, batched) | the 7 tests marked **P** below, one shard, about 9.4 min of tests |
| Comprehensive | PRs into and pushes to main and release/*, manual runs | every CI test, two shards, as in #363 (the promotion gate requires it) |
| Targeted | PRs into dev that change a UI test file | the classes that file defines (unchanged from #363) |

Pull requests that change fold geometry (`Shared/ControlFoldGeometry.swift`,
`Shared/ControlTrayGeometry.swift`) no longer start the Duo: `ControlFoldGeometryTests`,
`CompactTrayFoldTests` and `OverviewChromeFoldTests` cover the geometry on every PR, and the
platform suite's fold test covers the wiring at the dev gate.

## AdaptiveLayoutTests

| Test | s | Behavior and regression | Needs the platform? | Host coverage of the logic | Tier |
| --- | ---: | --- | --- | --- | --- |
| testReceiverChromeFramesStayStableInPortrait | 149 | Controls and rails keep their frames while panes, tabs, floats and video change; rails expand on a drag through a Trackpad pane | Yes: SwiftUI composition, UIKit scroll gestures on the rails | ControlTrayGeometry, ReceiverControlsTests (178), WorkspaceOverlayPlacementTests, EdgeAutoPanTests | **P** |
| …InLandscapeLeft | 187 | Same, landscape left | Only the composition, already checked in portrait | ReceiverControlsTests landscape tray side, notch side (`testLandscapeLeftMapsToTrailingNotchSide`, `testLandscapeTrayHugsChosenSideAndCentersVertically`) | C |
| …InLandscapeRight | 170 | Same, landscape right | As above | As above | C |
| testNaturalTouchClicksWithForegroundRailsAndTrackpadTab | 52 | A tap, a double tap, a hold and a drag on the surface become the right pointer buttons; local controls and revoked input never click the Mac | Yes: UIKit touch delivery into the gesture engine | PointerGestureEngineTests (86), ReceiverHoldGesturesTests | **P** |
| testAppMenuBarCanCollapseAndFollowsControlInactivity | 98 | App menu bar collapse, Auto-hide fades it and the tray, **one touch reveals them** and reaches the Mac | Yes: the touch-to-reveal wiring | ControlAutoHideCountdownTests (new: countdown, holds, one-activity reveal, 300 random sequences), PadControlLayoutTests `ControlAutoHidePolicy` | **P** |
| testRoomyPhoneUsesTheIPhoneTrayAcrossTheFullCanvas | 33 | An unfolded phone keeps the iPhone tray; the canvas and a Trackpad tab span the window | Composition only | DuoAdaptiveControlsTests (20), ReceiverAdaptiveLayoutTests | C |
| testDividedReceiverCanvasReachesBothWindowEdges | 31 | With a fold, the canvas still spans the window and the rails keep off the fold | Composition only | CompactTrayFoldTests, ControlFoldGeometryTests | C |
| testDemoStreamControlsStayInsideTheWindowInBothOrientations | 48 | Settings and Exit Demo inside the window in portrait and landscape | Subset of the every-orientation test | — | C |
| testControlsSettingsFollowTheWindowSizeClasses | 154 | Control Layout offered on roomy windows, Landscape Tray Side on compact ones | No: on the Duo (phone idiom) `isRoomy` is always false, so this checks one branch of a Shared decision | PadControlLayoutTests `showsPhoneTrayPlacement`, DuoAdaptiveControlsTests | C |
| testSettingsPresentationFollowsTheWindowSizeClasses | 29 | Compact: Settings is a sheet a drag dismisses; roomy: full screen | The `.sheet`/`.fullScreenCover` binding only | DuoAdaptiveControlsTests `SettingsPresentationStyle` (style, latched resolution) | C |
| testControlsStayInsideTheWindowThroughEveryOrientationIncludingUpsideDown | 58 | The scene really rotates to all four orientations and the controls stay inside it | Yes: scene orientation, Info.plist masks | — | **P** |
| testControlsKeepOffAVerticalFoldInEveryLayout | 26 | No control on a (synthetic) book fold | Yes: the views read `ControlReservedRegion` | ControlFoldGeometryTests (11), CompactTrayFoldTests (9) | **P** |
| testControlsKeepOffAHorizontalFoldInEveryLayout | 42 | Same, tabletop | Same seam as the vertical test | As above | C |
| testSettingsThroughARotationWithAFoldThenControlsKeepOffIt | 44 | Settings survives a size change; controls avoid the fold afterwards | SwiftUI presentation state across a size change | SettingsPresentationStyle latching (DuoAdaptiveControlsTests) | C |
| testDisplayOverviewStaysOpenThroughAResize | 25 | A width change keeps Stage Peek while the overview is open | The resize notification only | StagePeekTests `testWidthChangeKeepsAPeekWhileAGalleryScreenIsOpen` | C |
| testStagePeekStillClosesOnAResizeWithoutTheOverview | 14 | A width change closes a plain peek | As above | `testWidthChangeClosesAPeekWithNoGalleryScreenOpen` | C |
| testWhatsNewScrollsClearOfContinueAndClosesInBothOrientations | 30 | The last row clears the Continue bar | Yes: sheet layout | — | C (low risk; a visible, non-functional regression) |
| testOverviewPaneIsAddedFromStagePeekAndItsMenuListsTheDisplays | 27 | Stage Peek adds an Overview pane; its menu lists displays | Navigation wiring | WorkspaceClientTests (Overview tab, displays action) | C |
| testLiveOverviewTabOpensDirectlyFromDisplays | 18 | Same, as a tab | As above | `testDisplaysActionTurnsAStandaloneOverviewIntoATab` | C |
| testOverviewChromeSplitsAroundAVerticalFold | 17 | Overview bars split around a fold | Composition | OverviewChromeFoldTests | C |
| testOverviewChromeKeepsOneLineWithoutAFold | 14 | Bars on one line without a fold | Composition | OverviewChromeFoldTests | C |
| testOverviewWithControlKeepsTwoPaneActions | 15 | With control granted, two pane actions | Composition | DisplayOverviewModelTests | C |
| testOverviewSelectionZoomPanFitAllAndTapTargeting | 30 | Tap selects, pinch zooms, drag pans, Fit All, double tap, taps land on the display under the finger | Yes: UIKit gesture recognizers into the overview camera | OverviewCameraTests (40), OverviewInteractionTests (30), OverviewCursorTests | **P** |

## DemoModeSmokeTests

| Test | s | Behavior and regression | Needs the platform? | Host coverage | Tier |
| --- | ---: | --- | --- | --- | --- |
| testExploreDemoSettingsAndExit | 148 | App Review path: Try the Demo, every Settings category opens, About links the privacy policy, Exit Demo | Yes: SwiftUI navigation end to end | DemoSessionTests, MobileSettingsCategory rules | **P** |
| testExploreDemoSettingsAndExitLandscape | 131 | Same in landscape | Same navigation code; orientation covered by **P** | — | C |
| testPaneTitlesAreTheirOwnControlsInDemoWindowView | 34 | Pane titles are title-sized; holding one opens its menu | Hit regions | PaneLabelInteractionTests | C |
| testWindowSwitcherDefaultsToStagePeekAndRailPersists | 96 | Default switcher, edge choice only for Stage Peek, Rail remembered across relaunch | Persistence across relaunch | StagePeekTests `testStagePeekIsTheDefaultSwitcherAndOldBlobsKeepEverythingElse`, preferences repository tests | C |
| testTouchStyleShowsSmartTouchForClassicAndIsRemembered | 23 | Smart Touch rows follow Touch Style | Skips on the Duo (phones start in Trackpad): runs nothing in CI | InputDefaultsTests | C (skips) |
| testStagePeekAllAppsFromTheGridsLastIconCoversThePeekAndGoesBack | 74 | All Apps from the grid's last icon | Navigation | StagePeekAllAppsTests | C |
| testStagePeekOnALiveMac, testConnectsToThePairedMac, testTwistTurns…, testRotatesAPane… | 0 | Need a live Mac; always skip in CI (`MEOW_NO_LIVE_MAC=1`) | Physical device | — | none in CI (on-demand) |

## What the platform tier gives up at the dev gate, and where it is caught instead

- Landscape-specific composition (left/right camera side), Settings rows, the horizontal fold and
  Stage Peek resize paths: the logic on every PR (host), the views at the promotion gate
  (comprehensive). A view-wiring regression in one of these lands on dev and is caught before it
  reaches main or a release.
- What's New layout: comprehensive tier only.

## First touch (D-010 reconsidered: D-011)

The old helper touched up to three times and turned the extra touches into warnings, so a real
"the first touch after a rotation doesn't show the controls" regression passed. Now:

- The countdown's rules are host-tested: one activity always shows the controls, from any state
  (`testOneActivityRevealsIdleControlsAtOnce`, and the random sequences).
- The UI tests launch with `MEOW_UITEST_TOUCH_PROBE=1`; the app counts touches that reach the
  receiver surface (`uitestSurfaceTouches`). After a touch, if the app counted it and Settings did
  not become reachable, the test fails at once (a product failure). Only a touch the app never
  received may be repeated (an infrastructure failure: the simulator dropped it while a rotation
  or dismissal settled), and each repeat is reported.
