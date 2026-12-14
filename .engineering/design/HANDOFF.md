# First review · Mac, iPhone and iPad

Start with the first gallery below. The direction and the complete copy are in [DIRECTION.md](DIRECTION.md). The owner decides what ships. These edits are confined to the design worktree.

## Integrate

Leave Classic as the default. On the Mac choose **Settings → System → Interface → New (Preview)**, then **Show Setup…**. On iPhone and iPad choose **Settings & Help → General → Interface → New (Preview)**. Appearance is separate. Check both Classic material and, on iOS 26, Liquid Glass. Switch Interface back to Classic to compare on the same pins, permissions and preferences. A build that includes built-in Tailscale exposes **Use away from home** after pairing.

There are **four new Swift files**. The app targets currently include their source folders. Add the following four explicit sources to **OpenSidecarMacTests** in project.yml and the local equivalent before regenerating. The existing snapshot and presentation tests reference them. The iOS files in this table belong in the Mac test target only for rendering, never in the shipping Mac app.

| New file | Targets | Contents |
| --- | --- | --- |
| Shared/DisplayPreview.swift | Shared folder and Mac tests | Mirror / Extend study and shared code comparison |
| Shared/JourneyRemote.swift | Shared folder and Mac tests | Pure Tailscale surface without an account, URL or peer list |
| iOS/JourneyHome.swift | iOS folder and Mac tests | Home states, callbacks, layout and help |
| iOS/JourneySession.swift | iOS folder and Mac tests | Comparison states, picture waits, tip placement and control guide |

No new package, image asset, entitlement, default grant or wire field. I left project.yml, the generated project and string catalogs to your normal integration pass. Keep the old DeviceLink source for its existing comparison snapshots. It no longer drives setup.

### Other edits

| Files | Purpose |
| --- | --- |
| Mac/SetupWindowView.swift, Mac/SetupWindowController.swift | One selected destination, admission versus attempt, mode preview, interruption and permission recovery |
| Mac/PermissionGuideView.swift, Mac/SystemSettingsView.swift | Exact row, one-shot pointer, pane names, request history and explicit Show Steps |
| Mac/OpenSidecarMacApp.swift | Reuse USB pairing for deliberate retry. Present missing access on admission, approved control or loss. Preserve invitation, owner authentication and grant paths. |
| Mac/SecurityPresentationCoordinator.swift | Same comparison at both ends. Existing protected panels still own every decision. |
| Mac/MenuBarQuickView.swift, Mac/OverviewSettingsView.swift | Setup entry, per-session mode, remove the preview’s misleading mandatory Accessibility warning |
| Mac/RemoteAccessSettingsView.swift, iOS/RemoteAccessSettingsView.swift | Preview travel flow and verification. Classic retains the detailed editor. |
| Shared/IntegratedTailscaleSection.swift, Shared/AutomaticRemoteAccessToggle.swift | Adapt the installed service and share the existing address-sharing preference |
| Shared/StreamReceiver.swift, iOS/ReceiverSetupFacts.swift | Latch a positive existing frame-rate sample per live session. Clear on generation change or disconnect. No new frame callback, timer or published telemetry. |
| Shared/ReceiverGlass.swift, iOS/ReceiverAppearance.swift | Clear control glass over dimming in the opt-in interface, retain existing solid/system fallback |
| Shared/SessionInvitationViews.swift | Clarify the scope of accepting or declining a Mac’s request |
| iOS/OpenSidecarPhoneApp.swift | Route Home to pure views, reuse HomeMacList and WakeConnectCoordinator, suppress redundant prompts, keep the session behind Home, fit the first-use tip around existing chrome |
| iOS/PairingConfirmationSheet.swift, iOS/MacPermissionCover.swift | Current comparison and cancellable waits, blocked capture and slow first picture |
| iOS/ReceiverSettings.swift | Independent Interface selector and replay of Essential Controls |
| MacTests/DesignSnapshotTests.swift, MacTests/SetupProgressTests.swift | Render fixtures and tests for permission precedence and tip placement |
| .engineering/design/DIRECTION.md, .engineering/design/HANDOFF.md | New design and review documents |

## First gallery

Use the existing Mac offscreen harness and its MEOW_DESIGN_SNAPSHOTS output setting in your normal locked build. No local simulator. The new test methods are **testJourneyHome**, **testJourneyPairingAndSession** and **testAdditionalMacSteps**. Also render **testSetupWindowSteps** and **testPermissionGuides**. Run **SetupProgressTests** and **JourneyPresentationTests** separately from the optional snapshot suite.

1. **First impression** · home-welcome, home-found and home-paired at 393 × 852 and 1032 × 1376, light and dark. Put the Mac setup welcome, pair and connect beside them. Keep the display art at rendered size. I want to judge whether the same little print reads as a recognizable window at phone size, and whether Extend is obvious without reading the caption.
2. **The comparison** · Show the same fictional code side by side in the Mac panel and iPhone sheet. Include the waiting state. Verify that the code is the first visual fact after the name and that the cancel action is easy to find. Redact real codes and identities in review material.
3. **The handoff** · Mac Screen Recording before the request, after a denial and after access changes. Place the phone permission cover next to it. Include a short capture of one pointer movement and a Reduce Motion still.
4. **First picture** · Hosted iOS or a physical device with a real, non-sensitive test desktop, using portrait phone, landscape phone and iPad. Capture the first stable picture with the tip, the guide, the picture after dismissal and a view-only request. I need the real toolbar, margins and safe areas to judge placement. An isolated tip render cannot answer that.
5. **Stress** · Long names, largest accessibility size, Arabic or Hebrew, landscape 852 × 393, split width 600 and just below/above 780. Show a permission guide alongside System Settings on macOS 14 and a newer release. Check the app row in both a release and a Dev build.

## State recipes

All names, IDs and codes below are fictional. Values are local fixtures only. No snapshot needs discovery, a keychain, consent, screen capture or a signed-in service. Native controls in the Mac harness have Mac metrics. Use hosted iOS for the final type and touch pass.

### Home

Use JourneyHome(state: state, mode: .constant(.mirror)). Start with JourneyHomeState(deviceName: "Arun’s iPhone") or "Travel iPad". Default callbacks are inert. Change mode to .constant(.extend) for the second preview. On a live host use a binding to exercise the change. For each row use JourneyHomeState.Mac(id: "one", name: "Studio Mac", paired: false, detail: "Not paired", action: .pair). Use unique IDs when combining rows. Unspecified values use their defaults.

| State | Plain values |
| --- | --- |
| Welcome and continuous discovery | macs = [], demoAvailable = true, remoteAvailable = false. Render both modes. |
| Wi-Fi discovery | macs = [one] with the unpaired row above, mode = .extend |
| Starting pairing | one.detail = "Starting pairing…", action = .none, paired = false |
| Interrupted | Unpaired row and pairingInterrupted = true. Also try macs = [] after loss. |
| Paired nearby | paired = true, detail = "Nearby · ID 403B", action = .connect, remoteAvailable = true |
| Several Macs | Above plus id = "two", name = "Max’s MacBook Pro", paired = true, detail = "Not nearby", action = .wake. Add another unpaired Mac. |
| Offline without wake data | paired = true, detail = "Not nearby", action = .connect |
| In progress | paired = true, detail = "Waking…" or "Contacting your Mac…", action = .cancel. Other rows use .none. |
| No answer | paired = true, detail = "Couldn’t reach your Mac", action = .retry, issue = "Keep your Mac awake and check that Tailscale is on for both devices." |
| Mac network denial | paired = true, detail = "Check Local Network on the Mac", issue = "In System Settings, open Privacy & Security, then Local Network. Turn on MeowDisplay.", action = .retry |
| Account in the background | detail = "Switch to your account on this Mac.", action = .none |
| Identity mismatch | paired = true, detail = "A different Mac answered", issue = "Nothing connected. Check the Mac nearby before trying again.", action = .none |
| Trust removed on Mac | paired = true, detail = "This Mac didn’t recognize this device", issue = "Check the pairing on your Mac. If it was removed, pair again nearby.", action = .none |
| Kept session | sessionKept = true, demoAvailable = false, paired = true, detail = "Connected", action = .resume. Other rows use .none. The live wrapper adds the real session/clipboard card. |
| Appearance | glass = true on a supported OS and false for solid. Verify accessibility fallbacks in the actual app. |
| Help | JourneyConnectionHelp() in a sheet with Done. Use 393 × 700 and 540 × 720. |
| Long-name test | Use "Ananya’s MacBook Pro — Editorial and colour review" as name, then add a second row with the same name and a different short ID. |

The harness covers the five core Home fixtures per device and appearance. The additional combinations above are targeted follow-ups. Construct fresh rows for each case. Their properties are immutable.

### Comparison, wait and first use

| Surface | Values |
| --- | --- |
| Comparison | JourneyPairing(state: .compare(name: "Studio Mac", code: "038 641", identity: .new, authenticating: false)). Repeat with .known and .changed, then with authenticating = true. Compare at sheet sizes 393 × 528 and 540 × 620. |
| Mac comparison body | PairingComparison(name: "Travel iPad", code: "038 641"). Repeat with repeatPairing = true and identityChanged = true. The actual protected panel owns approval controls, arm delay and authentication. |
| Other end still deciding | JourneyPairing(state: .waiting(name: "Studio Mac", committing: false)). Repeat with committing = true to remove Cancel. |
| Receiver cover | JourneyWaiting(reason: .permission, mac: "Studio Mac", home: {}). Also .picture and .delayed. Omit home for the no-return variant. The delayed copy appears after 12 seconds without initial geometry. |
| Tip | JourneyControlTip(glass: false), then true over a bright and dark desktop. On the live device a fresh frame sample, an interactive desktop, an unconsumed hint and a clear placement are required. |
| Lessons | JourneyControlGuide(lesson: .touch, viewOnly: true, natural: true). Repeat with natural = false. Use .trackpad, .keyboard and .session with viewOnly = false. Press ⌘ B twice and verify only the example changes weight. |
| Replay | General → Essential Controls. The preference journey.controlsIntroduced is only a teaching receipt. Opening or dismissing retires the first-use invitation. Test with a clean preference domain or a separate test install. |
| Remote | JourneyRemote(phase: .off, enabled: .constant(false)). Repeat with .starting, .signIn, .approval, .running and .retrying using true. Then .unavailable with false and .off with signOutFailed = true. Repeat .running with onMac = true. |
| Remote rows | On device, compare sharing off, checking, not found, not answering and verified Ready from the existing verifier. Keep account details, addresses and URLs out of captures. |

For real sessions, include admission before picture, permission denied, no geometry, first frame, loss, reconnection, lock, sleep, paused, headless Mirror, intentional video off, open keyboard, Picture in Picture and session kept on Home. The last group exercises the existing live policies. They should never acquire a second setup wizard or obscure a higher-priority decision.

### Mac

Render SetupWindowView(content: content) at its intrinsic 548 × 488 content size. Begin with var facts = SetupFacts(role: .mac), then var content = SetupWindowContent(progress: SetupProgress(facts), deviceName: "Travel iPad"). Set content.appIcon to the real icon. Build progress after editing the facts. Unless specified, use the default false/zero/nil values. For the layout choice use SetupWindowView(content: content, mode: .extend) as well as .mirror.

| State | Facts or overrides |
| --- | --- |
| Get app | screenRecording = .missing, deviceName = nil |
| Choose | pause = .choose. devices = [.init(id: "one", name: "Travel iPad", transport: "USB", paired: true), .init(id: "two", name: "Arun’s iPhone", transport: "Wi-Fi", paired: false)] |
| Absent | pause = .unavailable, pairedDevices = 1. Also try a single remaining candidate with a different ID. |
| Pair | otherDeviceNearby = true, screenRecording = .missing, pairedDevices = 0 |
| Pairing or interruption | As above with pause = .requesting, .pairing or .interrupted |
| Permission | pairedDevices = 1, screenRecording = .missing. guideState = .waiting, requested = false then true. Also render guideState = .needsRelaunch for the conditional instruction. |
| Connect / retry | pairedDevices = 1, screenRecording = .granted. Repeat with connectionFailed = true. |
| Invitation | As Connect with pause = .checkMac or .checkDevice and canStop = true. Keep connected = false. |
| First picture pending | As Connect with connected = true, canStop = true, liveMode = .mirror or .extend |
| Sharing | As pending with pictureShown = true. Repeat with controlGranted = true. Check that Done and Disconnect are distinct. |
| Parked | As sharing with pause = .paused or .videoOff |
| Permissions in isolation | PermissionGuideView(kind: .screenRecording, state: .waiting, appIcon: icon, requested: false, frozenPhase: 0.2). Repeat at 0.47 and 0.8, requested = true, state = .needsRelaunch and .granted. Also .accessibility and .localNetwork. The latter uses requested = true. Use nil for a live one-shot animation. |
| Direct permission repair | Set content.permission to .screenRecording, .accessibility or .localNetwork to override the ordinary step in a Settings-launched guide. |

## Verification and limits

- Standalone Swift 6 type checks passed for the pure views and the offscreen and presentation test sources at macOS 14, the pure mobile views and glass styling at iOS 16.4, and the new shared presentation files and glass helper at macOS 12. All edited Swift files passed frontend parsing and the tracked diff passed whitespace validation.
- The first SDK-path lookup invoked Xcode’s internal metadata helper. Subsequent checks used the Swift frontend directly. No project build, test execution, simulator, render, commit or push was performed. The target-specific live wrappers still need the locked app builds. The new tests await execution.
- Use two real devices for the complete invitation and privacy sequence. Test either starting first, one-sided trust, two identically named Macs, a change of destination while waiting, cable retry after Cancel, denial, returning from System Settings, Quit & Reopen and revocation in a session. Confirm that cancelling an incoming request closes only that request and that a user’s stored policies remain unchanged.
- The current capture preflight can stay false until relaunch. The guide gives conditional instructions and relies on macOS and the person for Quit & Reopen. There is no automatic process kill, grant inference or synthetic relaunch flag. Verify the existing System Settings links on each supported Mac version. A local path probe can be inconclusive, especially off Wi-Fi.
- A positive existing receiver frame-rate report can trail the first visible frame. This delays the tip only. The initial wait yields as soon as video geometry is available. A retained video size is never sufficient to earn a tip. Confirm the very-low-frame-rate and resumed-session cases on hardware.
- The Mac’s existing successful pairing can start an invitation immediately with its existing mode. The local illustration is a preview until an explicit Connect. Test invitation copy and the Mac’s final mode, especially when a different mode was previewed.
- Core unit coverage to include in the locked run comprises setup progress, invitation admission, pairing cancellation, USB pairing policy, capture-blocked welcome handling, wake/connect cancellation, receiver interruption and input gates. Verify a paused stream and a static desktop have no new recurring overlay work. The only new timed network recheck belongs to an open Mac Local Network guide.
- Review the first gallery before redesigning the rest of the Settings categories, the workspace trays, pane manipulation or the Mac receiver window. Those surfaces remain in their current structure in this pass.

## Owner decisions

1. **First explicit connection.** I chose Mirror for the initial preview because a familiar desktop is easy to recognize. Should a previously chosen per-device mode be shown instead when both ends can prove it? The existing Mac invitation stays authoritative.
2. **Remote setup.** I put built-in Tailscale after pairing and kept manual addressing out of the preview. Do experienced users need a way to start a first pairing while away, and can that be delivered with a private invitation that requires no typing?
3. **Return to Home.** The preview keeps the session when the person chooses Back to Home. Should the next workspace pass give this action a visible place beside Disconnect, in addition to the existing gear hold?
4. **Interface name.** I retained New (Preview) for review and kept the material preference separate. For release, would “Standard” and “Classic” be clearer than a permanent “New” label?
