# Concept B: "Two halves, one desk"

## 1. Audit (most important problems, with evidence)
1. iOS first run is a static sheet ("One more app to go", iOS/OpenSidecarPhoneApp.swift:3273) with three
   numbered instructions and Close. It never reacts: it shows the same text whether a Mac is already
   on the Wi-Fi, paired, or streaming. Its only exit is Close, and it teaches a hidden gesture
   ("shake the iPad to open Settings").
2. The Mac has no first run at all. Permissions surface as a banner in Settings > Overview ("More
   Permissions Required ... MEOW needs ...", Mac/OverviewSettingsView.swift:21) whose button opens a
   generic System page. Nothing guides the System Settings step or notices when it is done (the
   monitor polls every 3 s, Mac/OpenSidecarMacApp.swift PermissionMonitor, but nothing advances).
3. Two products' worth of names: "MEOW", "MeowDisplay", "the Mac app", "Connection menu". The voice
   swings from friendly to shell commands ("caffeinate -i ... Press Ctrl-C", SystemSettingsView.swift:123).
4. Setup knowledge is scattered: How to Connect (iOS ReceiverSettings.swift:1478 lists USB/Wi-Fi/Remote
   as long sentences), Remote Access, Paired Macs, Connections, Permissions are five places for one job.
5. iOS Settings has 13 top-level categories (Shared/MobileSettingsCategory.swift) for an app whose main
   job is one screen; Diagnostics and Developer sit beside Display and Input.
6. Home (render: iphone-home) is a centred logo + "Ready to connect" + an empty "Looking for Macs..."
   row. "Ready to connect" is shown while nothing can be connected to: status text contradicts state.
7. Liquid Glass is applied to content (Home's per-Mac cards) which Apple's HIG reserves for the
   controls layer; over video the controls use regular glass with a tint instead of clear + dimming.
   (The glyphs-under-glass defect is fixed in 2.3.)
8. Floating session controls are 15+ identical discs (render: ipad-session) with no grouping by
   meaning (navigation vs modifiers vs system), so the Mac is buried under chrome.
9. Errors and recovery speak in transport terms in places (routes, relays, QUIC, tailnet) while the
   user's question is always "can I use my Mac now, and if not, what do I do?".
10. Pairing is correct and safe but presented as a security ceremony rather than a moment of
    progress; neither device shows the other's half of the journey.

## 2. Design language
**One motif: the link.** A Mac glyph and the iPhone/iPad glyph joined by a line whose state is the
product's state: dotted and drifting = looking; solid = paired; a light travelling along it =
connecting; a steady glow = streaming; broken with a small gap = needs attention. The same motif
scales from the setup hero, to each Mac row on Home, to the Mac menu bar popover header. It replaces
"Ready to connect" text with something that cannot lie: it is driven by the same state.

Principles
1. The Mac is the hero. In a session, chrome recedes; glass only on controls, clear over video.
2. State, not steps. Every setup screen renders live state; nothing is ticked by tapping Continue.
3. Two halves, one setup. Each device shows its own next action and what the other device is doing.
4. One thing to do. Every problem states what happened and offers the single best action.
5. Motion explains. An animation shows cause and effect (a link forming, a switch being turned);
   Reduce Motion swaps it for a crossfade plus the same text.

Tokens (shared names, platform values)
- Spacing (4-pt): 4, 8, 12, 16, 24, 32, 48. iOS screen margins 20; Mac window margins 24.
- Radii (continuous): iOS rows/cards 22, buttons capsule, sheets system; Mac cards 12, rows 8.
- Type: iOS large title 34 bold for setup headlines, title3 semibold for section heads, body 17,
  footnote 13 secondary. Mac setup headline 26 semibold, body 13, secondary 11. Numbers in
  monospaced digits (latency, resolutions). Dynamic Type everywhere on iOS.
- Colour roles: accent = app blue (icon); status green/amber/red reserved for the link and badges
  only; everything else system semantic colours (dark mode, Increase Contrast for free).
- Materials: content on system backgrounds and standard materials; Liquid Glass (iOS 26 / macOS 26)
  only for floating controls, toolbars, the session banner; clear + 35% dim over video; fallback =
  `.ultraThinMaterial` + scrim on older OS. Glyphs always above the glass.
- Motion: one spring (response 0.35, damping 0.85) for layout; link drawing 0.6 s ease-out; status
  pulses 1.6 s; nothing loops while a stream is visible except the link glow (static under Reduce
  Motion).
- Icons: SF Symbols, one weight (regular) per screen, hierarchical rendering; device glyphs from
  SF Symbols (macbook, ipad, iphone) so they track the user's actual device class.

## 3. Information architecture
iOS (receiver)
- Home = "Your Macs": a list of Macs, each with the link motif, its state in words, and one primary
  action (Connect, Resume, Pair, Finish setup on Mac). Remote Access is a row state, not a menu.
  Demo stays as a secondary action ("Try without a Mac").
- Setup is not a sheet: until the first session, Home *is* the setup screen (hero link + the one next
  step). After the first session it collapses into the normal list. Reopen from Settings > Help.
- Settings (13 -> 6): Macs & Connections (paired Macs, connections, Remote Access), Display &
  Appearance, Touch & Keyboard (input, gestures, controls), Sound, Clipboard & Privacy (clipboard,
  permissions), Help & About (setup again, What's New, diagnostics under Troubleshooting; Developer
  only in Debug).
Mac (sender)
- Menu bar popover: link header (state of the active device), devices with one action each, a
  "Finish setup" row while anything required is missing, Settings.
- First launch opens a compact Setup window (not Settings): Welcome -> Get MeowDisplay on your
  iPhone or iPad (QR to the App Store page, live "waiting for your device" link) -> Pair -> Allow
  screen sharing (when the first stream needs it) -> Control from your iPad (Accessibility, when
  input is first used, skippable: view-only works) -> Ready.
- Settings sidebar regrouped to mirror iOS: Devices, Displays, Input, Remote Access, General, About.

## 4. Coordinated setup state
A pure `SetupProgress` value derived on each device from live signals; only cosmetic facts persist
("intro seen", "tips seen"). Completion is never a stored flag.
| Step | Proven on Mac by | Proven on iOS by |
| other app present | a receiver discovered (Bonjour/USB) or any pin | a Mac discovered or any pin |
| paired | TrustStore.shared pinnedPeers non-empty | TrustStore.receiverRole pinnedPeers |
| screen sharing | CGPreflightScreenCaptureAccess() | synced `setupStatus` from the Mac |
| control | AXIsProcessTrusted() | synced `setupStatus` |
| connected | controller has a session | StreamReceiver connection phase |
| first session | a session reached streaming | first frame presented |
| remote (optional) | IntegratedTailnet running + paired | RemoteAccessSetup / PairedNodeVerifier ready |
Edge cases: other device absent -> show how to get the app (QR / App Store) and keep watching;
already configured -> skip straight to connected/Home; permission revoked -> the step reappears in
the menu bar and on the receiver ("Your Mac needs screen sharing again"); pairing interrupted ->
pairing is atomic already, the step just remains; upgrade -> existing pins/sessions prove the steps,
so existing users never see setup; reinstall of iOS app -> pins gone, Mac still shows the old pin
as "not reachable" until the user pairs again.
Sync: a new optional capability message Mac -> receiver after an authenticated session:
`setupStatus {screenSharing: granted|missing|relaunchNeeded, control: granted|missing}`. No names,
addresses or secrets. Older peers simply never send it (receiver shows the generic hint).

## 5. macOS permission guidance (storyboard)
Screen sharing (Screen Recording):
- Card: headline "Let MeowDisplay show your screen", one sentence why, one button "Continue".
- Continue calls CGRequestScreenCaptureAccess() the first time (system alert); afterwards opens
  `x-apple.systempreferences:...?Privacy_ScreenCapture`.
- While System Settings is frontmost, a small floating guide panel docks beside it: a miniature row
  "MeowDisplay" with a switch that animates on (0.6 s), repeating every 3 s; text "Turn on
  MeowDisplay". Not a picture of the alert.
- Detection: poll 1 s while the guide is visible + on app activation. If macOS requires a relaunch,
  the card turns into "One more step: reopen MeowDisplay" with a Reopen button.
Control (Accessibility): same pattern; the guide also offers the app icon as a drag source
(drag into the list is a supported System Settings action). Auto-advance on AXIsProcessTrusted().
Denied/revoked: no nagging; the menu bar shows a single amber "Finish setup" row.

## 6. Signature interactions
- Connect: tapping a Mac row draws light along its link to the Mac glyph, which expands into the
  session (matched geometry). Failure snaps the link with a gap and one action.
- Session controls: three clusters by meaning (pointer & zoom; keys & modifiers; session), clear
  glass over video, auto-hide after 3 s idle, appear where the thumb is.
- Status: one status capsule at the top of the session, link motif in miniature; tap for details
  (quality, route in plain words: "Wi-Fi", "USB", "Remote").

## 7. Voice
Rules: second person, present tense; say what happened then what to do; name things the user sees
(Wi-Fi, USB, Remote), not mechanisms (Bonjour, QUIC, tailnet, pin); one idea per sentence; no
"please", no exclamation marks; the app is always "MeowDisplay", the devices "your Mac", "this iPad".
Rewrites:
- "One more app to go" -> "MeowDisplay works with your Mac"
- "You also need the MeowDisplay Mac app, open on your Mac." -> "Open MeowDisplay on your Mac. This iPad finds it by itself."
- "MEOW needs Screen Recording and Accessibility permissions to work fully." -> "Finish setup to share your screen and control it from your iPad."
- "More Permissions Required" -> "Finish setup"
- "Ready to connect" (no Mac found) -> "Looking for your Mac"
- "Keep this app open — streaming starts on its own" -> "Keep MeowDisplay open. Your Mac appears here when it's ready."
- "Remote: on another network, turn on Tailscale on both devices and save the Mac's address in Remote Access." -> "Away from home? Turn on Remote Access on both devices."

## 8. Plan (small reviewable PRs)
1. Foundation: `SetupProgress` (Shared, pure, unit-tested on Mac), design tokens (Shared/Design*),
   voice guide. No visible change.
2. Mac Setup window + permission guide with auto-advance and relaunch; offscreen-rendered snapshots.
3. iOS Home-as-setup with the link motif, replacing OnboardingView in the new design.
4. `setupStatus` capability message and its UI on both sides.
5. Settings regrouping (iOS, Mac) and the copy pass.
6. Session chrome: clear glass, clustered controls, status capsule.
Classic keeps today's views; the new design is a second presentation over the same models.
