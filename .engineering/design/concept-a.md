# MeowDisplay · Concept A

## 1. Audit

**Put the two devices on one page.** Someone holding an iPad wants to know three things. Which Mac am I using? What can I do with it now? If something needs my attention, which device do I pick up? The Mac should answer the same questions from the other side of the desk.

Evidence below comes from the supplied CI renders and the worktree at `1619d409`. Source paths are relative to that worktree. The session render shows the sample desktop. It provides evidence about the arrangement of controls, not measurements of live video performance.

| # | What happens today | Why it matters |
|---|---|---|
| 1 | The first-run sheet says “One more app to go” without knowing whether the Mac app is installed. Its third step promises automatic streaming. `iOS/OpenSidecarPhoneApp.swift:3273` | Someone with both apps open gets installation advice when the next action may be comparing codes or accepting a connection. |
| 2 | Closing that sheet sets a dismissal preference. A connection sets a second, device-wide preference and retires the sheet. `iOS/OpenSidecarPhoneApp.swift:1209`, `:1661`, `:1711` | Dismissing help halfway through and getting a usable first picture are different outcomes. Neither flag identifies the Mac involved. |
| 3 | A normal interactive launch with the Mac menu icon present can stay windowless. The empty popover reads “No active display” and “Idle,” with Settings as the way in. `Mac/OpenSidecarMacApp.swift:90`, `Mac/MenuBarQuickView.swift:14` | A person who starts on the Mac can install the app and still have no idea how to invite their iPad. Quiet launch at login is worth preserving. |
| 4 | Both phone Homes show a green “Ready to connect” above a spinner searching an empty list. The disconnected branch treats its ordinary idle case as healthy. **iPhone Home**, `iOS/OpenSidecarPhoneApp.swift:2562`, `:2787` | The two messages answer different questions without naming either. Nothing tells me what to do if my Mac never appears. |
| 5 | Choosing an appearance moves the brand, changes the Home grouping and reorders Demo and Remote Access. On the landscape iPad, the content still occupies one narrow column with the footer a long way away. **iPhone Home**, **iPad Home**, `iOS/OpenSidecarPhoneApp.swift:2405`, `:2474`, `:2671` | Changing materials costs spatial memory. The larger screen has room to show a selected Mac beside the device list. |
| 6 | For a nearby paired Mac without a wake hint, the named row's primary Connect calls the untargeted `requestConnect()`. Its Mirror and Extend menu actions pass the peer ID. `iOS/OpenSidecarPhoneApp.swift:2983`, `Shared/StreamReceiver.swift:5637` | With two paired Macs in range, “Connect to Studio” should express exactly the same target for the default action as it does for the alternate modes. |
| 7 | Connections teaches people to save a Mac address for remote use, while Remote Access explains automatic setup without an address. Its separate first-pair form sends the reader through two Mac Settings locations. `iOS/ReceiverSettings.swift:1478`, `iOS/RemoteAccessSettingsView.swift:75`, `iOS/RemotePairingView.swift:27` | A paired owner can spend time looking up an IP that Built-In Tailscale can find. A first-time owner can mistake that convenience for a way to bypass pairing. |
| 8 | Mac Overview and Devices both list active, known and nearby devices. Overview offers a subset of their actions. `Mac/OverviewSettingsView.swift:59`, `:110`, `Mac/DevicesSettingsView.swift:16`, `:161` | Two lists can agree on status and still leave people guessing where they can change a particular iPad's settings. |
| 9 | Overview presents missing Accessibility and Screen Recording together as “More Permissions Required”, even for someone who only wants to watch. `Mac/OverviewSettingsView.swift:15`, `Mac/MacSender.swift:2422` | The design pressures viewers to allow control of their Mac before they have a reason to do so. |
| 10 | System offers “Grant…” and “Open Settings” side by side. The difference is in a tooltip. The monitor polls every three seconds, and the capture startup message says “see Permissions below.” `Mac/SystemSettingsView.swift:214`, `Mac/OpenSidecarMacApp.swift:4474`, `Mac/MacSender.swift:2366` | A dismissed system prompt or a grant requiring a restart leaves the user to work out which button or window to return to. |
| 11 | Wake for Network Access sits in the same Permissions section. Its disabled state gets a red cross even though the row's own explanation says wake is optional. `Mac/SystemSettingsView.swift:58`, `Mac/WakeSetupView.swift:20`, `:47` | An owner can leave a working setup to fix a power setting they will never use. |
| 12 | Mobile Settings declares fourteen categories, including separate Input, Gestures and Controls. General mixes a device name, appearance, reconnection, haptics and screen sleep, with paragraph-length notes. **iPhone Settings > General**, `Shared/MobileSettingsCategory.swift:6`, `iOS/ReceiverSettings.swift:294` | The name used for discovery is hard to find from Home, and the consequence of changing a setting is buried among unrelated explanations. |
| 13 | The iPad sample session has a top stack and two arcs of symbol buttons, including secondary keys, before a new user has chosen a tool. In the Glass render several symbols nearly blend into their faces. **iPad session**, `iOS/ReceiverControls.swift:3103` | “Where do I type?” is a visual search. The render calls for a contrast test on moving desktops as well as on black. |
| 14 | Keeping the connection while going Home is exposed via a hold on the session Settings control or a button in Settings > Connections. `Shared/ReceiverSessionActions.swift:3`, `iOS/ReceiverSettings.swift:1465` | Leaving the picture and ending the connection have very different costs. The least disruptive exit deserves a visible name. |
| 15 | A successful pairing briefly shows “Paired Successfully” and “You can now connect to this Mac.” `iOS/RemotePairingView.swift:117`, `iOS/OpenSidecarPhoneApp.swift:1320` | That toast disappears precisely when the owner needs a persistent answer about this Mac. Pairing establishes identity. A reachable route, admission and a picture still have to follow. |

## 2. Design language · Pocket Edge

The app icon shows a display tucked into a blue pocket. Borrow one detail from it: the visible lip below the display. On Home, two small outlined devices share that edge. On the Mac the same drawing accompanies its iPad. In a session, the lip becomes the place to reach for tools. This makes the product recognizable at menu-bar scale without adding a mascot or a decorative layer over the desktop.

### Five principles

1. **Lead with the other device's name.** “Studio Mac” makes a better heading than “Connection.” Keep its job, state and next action close enough to read together.
2. **Put the verb where the hand goes.** “Compare codes” belongs on both devices. “Allow screen sharing” belongs on the Mac. The iPad can say where to look while it waits.
3. **Earn every change of tense.** “Asking to connect,” “Connected” and “Showing your screen” require three different observations. A quiet empty state can be honest without looking broken.
4. **Give the picture its space.** Anchor tools at one reachable edge. Open the keyboard, pointer tools or window picker when the person asks for them.
5. **Use the platform's own furniture.** Lists, toolbars, search, keyboard shortcuts, security panels and system permission dialogs keep their platform behavior. The paired drawing, vocabulary and ordering travel between platforms.

### Tokens for implementation

| Role | iPhone and iPad, standard content size | Mac, standard size |
|---|---|---|
| Page title | SF Pro large title 34 bold on a root, title 2 at 22 bold in a detail | SF Pro 22 semibold in content, 13 semibold toolbar title |
| Device name | 20 semibold in selected detail, 17 semibold in a list | 17 semibold detail, 13 semibold row |
| Action / body | 17 semibold / 17 regular | 13 medium / 13 regular |
| State / explanation | 15 regular, 13 footnote for supplementary detail | 12 regular, 11 for supplementary detail |
| Comparison code | 34 semibold monospaced digits, one accessible digit sequence | 28 semibold monospaced digits, same spoken order |

Use semantic text styles, scalable metrics and the system font. Sizes above are reference points. Wrap the device name, move the action below it, then switch to one column before shrinking meaningful text. Allow large AX sizes and long translations to determine sheet height. Keep human-entered names verbatim and isolate them for bidirectional text.

| Token | Decision |
|---|---|
| Spacing | 4 pt unit. Use 4 between name and state, 8 inside tool groups, 12 between icon and text, 16 phone margins and row padding, 24 between sections, 32 regular-width outer margins. Mac rows use 8 pt vertical padding. |
| Shapes | 8 pt continuous radius for a selected list row, 12 for an inline guide, 16 for a tool shelf. The paired drawing uses a 1.5 pt outline and one 3 pt lower edge at 32 pt size. Reserve capsules for short floating controls. Use native sheet and window corners. |
| Palette | System background, grouped background, label, secondary label and separator for content. Pocket blue for the joining edge and local primary action, starting sRGB light `#0056B3`, dark `#79B9FF`. Mac native controls follow the user's accent. Use semantic green + check for verified success, amber + attention symbol for a recoverable block, red + explicit text for failed trust or destructive action. Idle is neutral. |
| Surface | Opaque content owns names, explanations and comparison digits. Classic is the default with bordered controls and a solid charcoal session shelf. Opt-in Liquid Glass on iOS 26+ applies one tinted system glass surface to the floating group and native glass to eligible buttons. Keep the same positions, labels, routes and hit areas. Older OS, Reduce Transparency or Increase Contrast selects opaque surfaces, strong separators and native bordered controls throughout. Mac uses native toolbar/sidebar materials and an opaque content area. |
| Motion | Press feedback uses the system interaction. Reveal a local tool over 180 ms ease-out. Connect two device edges over 220 ms ease-in-out after admission. Crossfade state text in 120 ms. No ambient loops, simulated progress or animation tied to frame arrivals. Reduce Motion uses immediate placement and text replacement. |
| Symbols | One SF Symbol per action family, regular or medium weight matched to its text. Use `display` for picture, `hand.point.up.left` for control, `keyboard` for typing. Draw the pocket detail only on the device illustration and tool shelf. Check symbol availability at the deployment floor. Mirror directional navigation in RTL and keep device identities labelled. |
| Interaction | At least 44 × 44 pt iOS touch targets including the collapsed handle. On Mac use standard control sizing, at least 28 pt for custom pointer rows, keyboard focus rings and menu commands. Every gesture has a button or accessibility action. Target 4.5:1 for normal text and 3:1 for meaningful symbols, including on white video. |

## 3. Information architecture

### Receiver

```text
Macs                                   [Add Mac] [Settings]
  Selected Mac                          [Pair / Connect / Resume]
    Connection · Display · Access       [Connect away from home…]
  Add Mac                               Nearby / USB / Away from home
  Settings                              This Device / Display & Sound /
                                        Controls / Sharing & Privacy / Help
Session with Studio Mac                 [Session] [Controls]
  Session menu                          Macs (keep connected) / Disconnect…
  Controls                              Touch or Trackpad / Keyboard / More
```

**First visit on a phone.** Title “Macs.” Beneath the paired drawing, “Open MeowDisplay on your Mac.” Supporting sentence “Use the same Wi-Fi, or plug this iPhone into your Mac.” Show **Get the Mac app** as a link and **Try a sample session** below it. A detected Mac immediately takes this space with a named **Pair** button. If there are known Macs, lead with their rows whether reachable or away. Only use “Looking nearby…” during an active browse. After an initial 8 s without a result, add **Can't find your Mac?** without stopping discovery. That help opens cable, network and remote options in the same Add Mac destination.

**Returning on a phone.** Rows expose the primary action directly. Tapping the name opens detail in the navigation stack, with route and display mode beside the action. The overflow holds Rename where supported and Forget with its existing confirmation. Put a live or kept session first with **Resume**. Connecting to a second Mac while a display is active uses the existing session-switch policy and names the session affected before ending it.

**On iPad.** When the window fits a 260 pt device list, a divider, margins and at least 360 pt of detail, keep them side by side. The selected Mac occupies the reading pane, with a maximum 560 pt text measure. At narrower split widths or accessibility sizes, push the same detail. Preserve selection across rotation and Stage Manager resizing. In a short phone landscape window keep the action in the first viewport and allow the whole detail to scroll.

**During a session.** The Mac picture stays mounted in its existing canvas. A small **Session** control names the Mac and exposes Home, display source/mode, window overview and Disconnect. The **Controls** shelf serves the hand. Touch points at the displayed position, Trackpad moves the Mac pointer relatively, and local pan/zoom only changes this device's view. Name the chosen target when gestures could affect either device. Keep existing Pencil, pointer, keyboard, shortcut wheel and hardware-key paths. Video Off can retain a working trackpad. In window mode, start with the window picker when no window is selected. In Mirror with no display available, offer the supported Wait / Extend choice. Demo has an explicit **Sample session · Exit** and its own control store.

| Existing receiver destination | New home |
|---|---|
| `IdleView`, `OnboardingView`, `HowToConnectSheet` | **Macs** is the ongoing Home. Fold setup and targeted help into its empty state or selected device. Remove the welcome sheet and bottom link strip. |
| `ThisDeviceSheet`, General, Connections, Paired Macs | One **This Device** name editor under Settings. Put active route, pair policy and reconnection beside the selected Mac. Keep the global auto-reconnect preference labelled “All Macs” where it is edited. |
| Display, Audio, General's screen-awake toggle | **Display & Sound**, with separate display, sound and while-viewing sections. Per-Mac exceptions show their scope in device detail. |
| Input, Gestures, Controls, General's haptics | **Controls**, grouped as Pointer, Keyboard, Gestures and Layout. Keep advanced mappings under the input method they affect. Preserve existing custom layouts and disabled controls. |
| Remote Access, `RemotePairingView`, `RemoteEndpointEditorView` | **Away from home** in Add Mac for initial pairing, **Connect away from home** in device detail for an existing pair. Both open the same flow at the applicable state. Keep manual address under Advanced. |
| Clipboard, Permissions, Diagnostics, About, Developer | **Sharing & Privacy** holds clipboard consent and local privacy help. **Help** holds troubleshooting, demo, diagnostics, release notes and About. Developer retains its current visibility gate. Appearance is in This Device. |

### Mac

```text
Menu bar                 Studio iPad · Mirroring over USB       [Pause]
                         Open Devices… / Settings… / Quit
Devices window           Devices list | selected iPad and next action
                         Add Device   | display mode, route, access
Settings (⌘,)            General / Display & Sound / Control & Sharing / Help
```

Reuse the existing AppKit-managed window and its back/forward stack for Devices and preferences. **Open Devices…** selects the operational root. **⌘,** selects preferences. On an explicit first launch with no known peers, open Devices to “Open MeowDisplay on your iPhone or iPad,” with the receiver download link. Keep login launch quiet. With the menu icon hidden, reopening the app always reaches the window. The popover remains quick: one entry per active display, effective route and control state, Pause/Resume where supported. A pending action links straight to the relevant device.

| Existing Mac destination | New home |
|---|---|
| Overview, Devices, menu-bar Active Display | One **Devices** selection model backed by `SenderController.activeDisplayEntries`, `knownDeviceEntries` and `deviceEntries`. Move per-peer trust, approvals, reconnect, Forget and remote details here. Retire Overview. Keep multiple simultaneous displays individually actionable. |
| Displays, Streaming | **Display & Sound**, with default mode, arrangement, scaling, audio and quality. Advanced contains codec, frame rate and diagnostics links. Show the effective per-device override in Devices. |
| Input, Clipboard, approved folders in Displays, System's privacy shield | **Control & Sharing** holds Mac-wide permissions, master control switch, clipboard and file-sharing defaults. Per-device exceptions live in device detail. Retain each security prompt. |
| Remote Access, Pair over Remote, Wake setup | **Away from home** from Devices. Global listener/sign-in controls say “On this Mac.” A saved address belongs to its peer. Wake guidance appears only when configuring Wake or recovering from a wake attempt. |
| This Mac as a Display, System, Developer | **General** owns app presence, login, reconnect and **Use this Mac as a display**. Keep its receiver-specific peer store and settings separate, and explain that this role pauses sending. **Help** owns updates, diagnostics and gated Developer. |

Search indexes the new paths and retains aliases for old category names. Existing links and search anchors route to the actual control with its peer scope. Modal presentation has an order: a locally actionable security decision first, then a user-requested editor, then optional teaching or release notes when idle. Preserve cancellation, keyboard focus and the Mac's independent non-activating security panel. Errors go beside the failed action. Reserve confirmation alerts for consequential decisions such as forgetting a device or ending another active session.

## 4. One setup, seen from either device

### What the owner sees

An iPad called **Travel iPad** and a Mac called **Studio Mac** illustrate the journey. Device names are examples. A USB arrival can start the existing explicit pairing ceremony automatically. On Wi-Fi the person can select the peer from either list. A person returning with a working pair enters at the first action their current task actually needs.

| Moment | On Studio Mac | On Travel iPad |
|---|---|---|
| Either app opens first | Devices says “Open MeowDisplay on your iPhone or iPad.” Offer **Get the iPhone & iPad app**. A secondary link opens USB instructions. | Macs says “Open MeowDisplay on your Mac.” Offer **Get the Mac app** and the local sample. Both download links lead to the actual distribution destination. |
| A candidate appears | “Travel iPad · Nearby” or “Travel iPad · USB.” **Pair** when a ceremony is available. If only a USB device is attached, ask to open the app on it. | “Studio Mac · Nearby,” **Pair** when advertised. For a cable discovered first on the Mac, keep “Check your Mac” until the phone has its own incoming ceremony. |
| Pairing needs a decision | The existing local panel identifies Travel iPad and shows comparison digits. **Codes match** / **Cancel**. Handle owner authentication when required. | Its existing sheet names Studio Mac and shows the same comparison challenge. “Compare all six digits. If they differ, cancel.” VoiceOver spells them individually on demand. |
| Only one person has confirmed | The side that confirmed reads “Waiting for Travel iPad” or continues its local authentication. Keep Cancel until commit becomes irreversible. | If still pending here, the comparison and both decisions stay visible. Neither side needs a countdown to pressure a decision. |
| Paired, no session | Device detail retains “Paired” and offers **Connect** when there is a usable route, or “Open MeowDisplay on Travel iPad” when it can't be reached. | Same relationship under Studio Mac. With auto-connect enabled a real attempt can replace Connect. Use the normal admission prompt wherever existing policy requires it. |
| Person wants a picture | The sender obtains admission and checks capture access. If needed, “Share your screen with Travel iPad” opens the local guide below. Otherwise start the chosen Mirror, Extend or Window operation. | Before authenticated admission, say only “Waiting for Studio Mac.” After a current authenticated report, say “Allow screen sharing on Studio Mac.” There is no permission button on the iPad. |
| First usable session | “Sharing with Travel iPad” once capture is running. On capable peers the receiver's first-picture report can add “Picture ready on Travel iPad.” | Present the real picture. Offer the short inline hint “Open Controls to type or use the trackpad.” The Session menu exposes **Macs · Keep connected** alongside Disconnect. The Mac owner can stop sharing independently. |
| Person asks for control | Process the existing session input request. If locally authorized and Accessibility is missing, show its guide. On refusal, continue sharing the picture. | **Request control** is explicit. Show “Waiting for Studio Mac,” “View only,” or effective **Trackpad / Keyboard** controls according to the confirmed result. Discard blocked taps and keystrokes. |
| Optional, any time | In device detail, **Connect away from home** offers Built-In Tailscale when available, or the Tailscale app. The Mac owns its remote-listener switch. | Choose the method here too. On a paired, signed-in built-in path, “Finding Studio Mac…” becomes **Connect** when the verified route resolves. A later remote session confirms the route actually worked. |

### What the software can prove

Proposed `SetupProjection` is a pure view of evidence for one local role, one peer and one requested task. Its output is a headline, responsible device, available commands and explanation. Keep trust, transport, admission, capture, input and remote access as independent fields. They can arrive in different orders and some can regress. The projection can select or explain an existing command. It has no authority to grant it.

| State or transition | Authoritative input | Presentation rule |
|---|---|---|
| Local app ready / looking | Local lifecycle, listener/browser readiness or failure, and selected role. Receiver starts in `ReceiverModel.start()`. Mac uses `SenderController`. | Show local availability or its specific failure. Absence of a peer means its install/open status is unknown. A download tap proves only that a link opened. |
| Candidate found / lost | `StreamReceiver.discoveredMacs` and `nearbyMacGroups`; sender `deviceEntries` or USB discovery at `Mac/OpenSidecarMacApp.swift:3363`. | A current advertisement indicates an app service was seen. A cable alone proves attachment. A fresh response means the app answered. A missing advertisement makes the route uncertain again. Honor switched-out Mac login sessions. |
| Comparing → waiting → committing | `PairingPromptModel.pending`, `confirmedLocally`, `isCommitting` and the owned attempt token. Use `PairingConfirmationSheet` and `SecurityPresentationCoordinator.presentPairing`. | Only the active local comparison UI renders the digits. Cancel rejects this attempt. A confirmation on this device never marks the other screen checked. Preserve the non-key Mac panel, arming delay, physical-consent and owner-auth checks. |
| Paired locally | Successful `PairingFinalizer.complete` with verified peer confirmation and a stored pin. At launch consult the role's `TrustStore.pinnedPeers()`. | Show remembered identity even while unreachable. A local pin survives some asymmetric failures. The next pinned mutual-TLS session establishes whether both identities still agree. |
| Connection requested → admitted | Bind the chosen row to `connectPrimary(peerID:mode:)`, or to existing peer-scoped wake/remote action. The Mac dials. Honor `SessionInvitation` decisions. On the receiver `admitSession(invitationID:peerID:)` opens the admission gate and emits the connected workspace event. | A delivered request, TLS handshake or plain `connected` flag alone cannot declare a session usable. Mark first connection only at authenticated admission for that peer. Refusal and explicit disconnect retire the attempt. |
| Capture permitted / blocked | Mac-local `CGPreflightScreenCaptureAccess()` at use time. An actual capture start and stream error/stop are separate signals from `MacSender`. | With a current authenticated report, the receiver can attribute an action to the Mac. Otherwise wait neutrally. A positive preflight permits a start attempt. A failed start has its own recovery. |
| Picture ready / first session | A current admitted session plus visible-surface evidence for its generation. Add a one-shot receiver event on the system display-layer path when a fresh sample is available for display on the attached surface, or the existing Metal presented callback. Window mode needs the selected window's first visible content. | `freshFrameSinceVideoReset` starts true and enqueue can precede display (`Shared/StreamReceiver.swift:957`, `:5051`). Require fresh output for this peer, generation and surface. A sample desktop or cached still cannot fulfill first viewing. For intentional video-off use, mark first control session on actual activation of an authorized input surface. |
| Control requested / effective / withdrawn | Mac master switch, current device policy and admission, console/lock policy, session decision and `AXIsProcessTrusted()`. Receiver already processes `onAllowInputStateChange` and `BlockedInputAttemptPolicy`. | Show View only until the effective capability for this connection is confirmed. A paired identity, an Accessibility grant, or Always Allow Requests by itself confers no live control. Clear effective input on disconnect or revocation. |
| Essential tools used | Locally observe actual Controls shelf open, keyboard shown or trackpad selected, and Home with session kept. Keep small, per-install teaching receipts for those events; never store typed text or gestures. | Teach one tool at its point of use. Suppress its hint across peers once learned. Dismissal only suppresses teaching and can be reversed in Help. Viewing never requires practising control or disconnecting. |
| Remote available / working | Local `IntegratedTailnet.phase`: off, unavailable, starting, needsLogin, needsApproval, running or failed. A paired peer plus enabled sharing and `AutomaticRemoteRoutes.receiverEndpoint(forPeerID:pin:)` with `requiresBuiltIn` identifies the built-in route. `PairedNodeVerifier.finding` distinguishes looking, absent and not answering. An admitted session's `connectionPath` proves use. | Keep “Signed in,” “Found Studio Mac” and “Connected remotely” distinct. On sign-out or loss, recalculate. With the external app, use an eligible existing route or Advanced address when needed. Local discovery, pairing and viewing can all complete without remote access. |

**Selecting the next action.** Resolve an outstanding security prompt first. Then resolve any live session interruption. Otherwise serve the selected intent (view, control, connect remotely) from the first missing dependency, with at most one primary action per peer. For viewing, ready-to-start means a candidate route and remembered pair suitable for a request. Ready-to-view means an admitted, effective capture with a usable receiver surface. For a working viewer, missing Accessibility has no effect on readiness. On Home after disconnect, keep the learned tools and the pair while recomputing live capability.

**A narrow synchronization contract.** Add an optional capability negotiated in the existing authenticated hello/welcome exchange. After pinned TLS **and** the normal session admission on both ends, exchange a bounded snapshot on the existing control channel. Model it after the admission guard for remote endpoint sharing in `Shared/StreamReceiver.swift:5579`. The Mac may report only task-relevant states such as capture needs local action / starting / active and control unavailable / available for this session. The receiver owns first picture ready and first control surface used. Both use existing session events for identity and route. An optional “controls introduced” receipt lets the Mac retire its “look on the iPad” hint.

Send a full snapshot on admission and changed fields on semantic transitions. Bind it to the active authenticated peer, session generation and a monotonically increasing sequence. Ignore stale, duplicate, oversized, unknown or wrong-role messages. On reconnection request a fresh snapshot. Drop live fields on loss or role change. Historical receipts originate in observed events, are idempotent and scoped to a relationship for cross-device use. Store their association locally with the role and current identity binding. Remote receipts can silence teaching only. Exclude comparison digits, keys, credentials, sign-in URLs, network addresses, names of other peers, screenshots and input contents from progress payloads, logs and notifications. No network traffic for setup before admission beyond the existing discovery, pairing and connection protocols.

**Bootstrap detail.** `MacSender.awaitStartup()` currently waits for capture preflight *before* awaiting admission. Do not make either device depend on a setup snapshot to reach admission. Split connection/admission from capture startup, verify that invitation traffic can finish with capture blocked, then surface the local guide when capture is actually requested. Keep every media source behind both existing admission and privacy gates, including previews. Older peers or paths that cannot admit yet get precise instructions locally and “Check MeowDisplay on your Mac” on the receiver.

### Interruption and recovery

| Condition | Outcome on return |
|---|---|
| Other app unavailable | Keep Add Device and the sample available. Offer a data-capable cable, unlock/trust instructions if the OS asks, or the same Wi-Fi. An empty browse never diagnoses a missing app or a denied Local Network permission. Show a specific permission diagnosis only for an authoritative error. |
| Already configured / several peers | Derive rows from current pins and routes. Skip install and pairing for a matching identity. Distinguish identical names by device type, route and opt-in Mac login-session label. Target the selected peer and role in every command. |
| Pair interrupted, declined or codes differ | Close only the attempt that ended. Clear both comparison views on cancellation/expiry, retain existing valid pairings and offer **Pair again** with a fresh comparison. If one side committed before the other disappeared, re-read the store and use the existing same-key re-pair path if needed. |
| Sleep, background, cable unplugged or explicit stop | Preserve chosen device and intent locally, expire live reports and recompute on activation. Use bounded `ReceiverSessionState` recovery for transport loss. Respect the user's auto-reconnect policy and deliberate Disconnect. A selected row or a teaching receipt cannot create a new request. |
| Access revoked during use | Mac owns the correction. Remove affected capability, clear stale picture or cancel input as appropriate, and offer the relevant guide. Keep pairing. An input-only failure leaves viewing available. |
| Upgrade / older peer | Keep current pin stores, admission policies, routing hints, custom controls, appearance and role preferences. Treat old `onboardingDismissed` only as a wish for quiet. `hasConnectedBefore` can suppress a generic welcome but proves nothing about this peer. A peer without the new capability pairs and connects normally. Remote facts remain unknown. |
| Reinstall / identity change / Forget | Re-read the actual local Keychain and role namespace. Surviving matching identities can resume. If the other device presents a changed key, stop and explain that its identity changed. Require the existing explicit local recovery policy. For remote mismatch, Forget followed by a fresh comparison is required. Purge this relationship's hints/receipts on Forget. |
| Built-in unavailable, waiting for approval or sharing off | Hide the unsupported method or explain its availability in detail. Pending admin approval says who must act. If sharing was deliberately disabled, present **Review address sharing** or Advanced. Do not silently re-enable it. Never equate a matching device name, saved address or directory entry with verified reachability. |
| Remote first pair | The Mac owner explicitly opens the existing time-limited remote-pairing window. The receiver may need the address for this initial rendezvous with the external network route. Both devices run the usual code comparison. Afterwards a verified built-in path finds that paired Mac automatically. |

## 5. Mac permission guides

Use a small inline guide in the selected device's detail. Each guide contains one sentence explaining the capability, a labelled **Example** illustration of the relevant pane, a text breadcrumb and a primary action. Keep the guide available when System Settings takes focus. It never floats above a system dialog or operates System Settings for the user. Build examples from static shapes and localized text. Choose the pane label verified for the installed OS, including “Screen Recording” or “Screen & System Audio Recording.” The app's own actions remain enabled without waiting for the illustration.

### Screen Recording · first request for a picture

| Frame | What the owner sees | Trigger and meaning |
|---|---|---|
| 0 · at intent | “Share your screen with Travel iPad.” “MeowDisplay needs Screen Recording to show your Mac there.” **Allow screen sharing…** / **Later**. | Preflight at capture intent. With existing access, skip this guide and start capture. No system prompt at launch, discovery or pairing. |
| 1 · 0–350 ms | In the Example, outline **Privacy & Security**, then reveal the name of the recording pane to its right. | Shows where to navigate. In Reduce Motion, display the whole breadcrumb immediately. |
| 2 · 350–900 ms | Outline the **MeowDisplay** row under screen recording. A pointer stops next to its off switch. The caption reads “Turn on MeowDisplay.” Hold this frame. | Shows the exact switch. Never animate it turning on on the user's behalf. If absent, offer the OS-provided add-app path where available. |
| 3 · user's click | **Allow screen sharing…** calls `CGRequestScreenCaptureAccess()` once for this explicit action. When the OS offers a Settings button, use it. If the request returns without access, reveal **Open System Settings** and the breadcrumb. | Opening a pane, dismissing a dialog or clicking Later cannot mark the task complete. The guide can wait while the user authenticates to macOS. |
| 4 · real change | On positive preflight, replace the switch example with “Starting your display…” and resume the pending capture if its peer and intent are still current. | Capture starts only under existing session/privacy guards. The device row changes to sharing on capture success. The receiver shows the picture on its own evidence. |
| 5 · restart or failure | When macOS offers **Quit & Reopen**, explain “MeowDisplay will reconnect after it opens again” only if an authorized reconnect can occur. Otherwise say “Open MeowDisplay again, then choose Connect.” | Keep the selected peer and last intent. If a permitted capture still fails, inspect the capture error. Offer Retry or **Quit MeowDisplay** with the effect on active displays stated. Never infer a restart requirement from one negative preflight. |

### Accessibility · first request to control the Mac

| Frame | What the owner sees | Trigger and meaning |
|---|---|---|
| 0 · at intent | “Control Studio Mac from Travel iPad.” “Accessibility lets your iPad move the pointer and type on this Mac.” **Allow Accessibility…** / **Keep viewing**. | Resolve the Mac's master switch, device policy and local request decision first. A blocked device cannot summon a system permission prompt. Already trusted means skip the OS guide. |
| 1 · 0–350 ms | An outlined pointer and keyboard beside Travel iPad identify the requested ability. Highlight **Privacy & Security › Accessibility** in the Example. | Relates the OS's broad permission name to the action the owner just requested. |
| 2 · 350–900 ms | Reveal **MeowDisplay** in the app list. A focus ring settles on its switch. “Turn on MeowDisplay. Return here when you're ready.” Stop. | If the row is missing, explain how to add MeowDisplay from Applications with the plus button where offered. |
| 3 · user's click | Call `AXIsProcessTrustedWithOptions` with `kAXTrustedCheckOptionPrompt` set to true. Its prompt is asynchronous. If still untrusted, show **Open System Settings** and the exact path. | `InputInjector.ensureAccessibilityPermission()` is the existing request entry. A return value of false immediately after prompting does not establish a final denial. |
| 4 · real change | Once `AXIsProcessTrusted()` becomes true, re-evaluate the same session's input authorization. Only a still-valid grant enables “Travel iPad can control this Mac.” Otherwise stay in View only and allow a fresh request. | Do not replay the original touch or keystroke. If access is withdrawn, stop injection, cancel held inputs, publish View only and leave the picture up. |

**Detection and pane opening.** Give `PermissionMonitor` one app-lifetime owner and publish only changes. Refresh on app activation, guide reappearance, session start, returned system request and capability failure. While the guide is open, poll nonprompting APIs about once per second even while Settings is frontmost. Stop the guide timer when resolved or dismissed. Retain lightweight live-session revocation detection and the existing low-level capture/input guards. A user choosing Later sees a persistent action in device detail, with no timed re-prompt. If policy or OS UI prevents changes, keep view-only/help paths available and describe what remains unavailable.

The supported first route is the relevant Core Graphics or Accessibility request and the OS's own Settings action. `PermissionMonitor.openPrivacyPane` currently constructs a preference URL with a pane anchor. Treat such anchors as best-effort compatibility conveniences only. A public `NSWorkspace.open` call does not guarantee that a particular pane anchor works. For a supported-only fallback, resolve and open System Settings through `NSWorkspace` and leave the localized click path visible. If resolution fails, give the Apple menu path. Verify actual pane names, buttons and relaunch behavior on each supported Mac release. [Capture request](https://developer.apple.com/documentation/coregraphics/cgrequestscreencaptureaccess%28%29) · [Capture preflight](https://developer.apple.com/documentation/coregraphics/cgpreflightscreencaptureaccess%28%29) · [Accessibility request semantics](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions) · [Apple's recording guide](https://support.apple.com/guide/mac-help/mchld6aa7d23/mac) · [Apple's Accessibility guide](https://support.apple.com/guide/mac-help/mh43185/mac)

**Revocation and relaunch.** Screen capture denial or an OS stop must promptly remove access to stale desktop imagery, including cached window previews, and release affected capture resources. Distinguish an intentional Stop Sharing from a transient capture error. A deliberate stop waits for fresh intent. On launch, reread both grants and revalidate role, pin, admission, user reconnect policy and lock state before any resumption. Retire completed instructions. Reduce Motion uses a static two-step illustration for both guides. VoiceOver reads the breadcrumb and action in order, announces each real capability change once and never narrates the animation.

## 6. Three signature interactions

### 1 · Join the two edges

**Scene.** The iPad owner chooses Studio Mac while another Mac is also nearby.

1. **At rest.** The detail shows the Mac outline above the iPad's pocket edge, with a small gap. Alongside it: “Studio Mac,” “Paired · Nearby” and **Connect**. A clearly labelled display-mode menu offers Mirror or Extend.
2. **On tap.** The row keeps its position and changes to “Asking Studio Mac to connect…” with **Cancel**. One peer-scoped attempt owns the row. If a wake packet was actually sent, “Wake request sent” explains the longer wait. No elapsed-time estimate.
3. **On admission.** Close the gap once in 220 ms and say “Connected · USB,” for example, using the effective path. If capture is still starting, the row says so. Show any outstanding local or other-device action underneath it.
4. **On fresh content.** Open the actual session surface. If a mode change or interruption wins the race, discard the old transition by generation. On error, the drawing stays still and the inline action changes to a remedy. An identity mismatch offers **Review device** and stops automatic retries.

In Reduce Motion the device labels acquire a shared static underline. VoiceOver announces the selected peer and the actionable outcome once. Keyboard focus stays with the selected row until the session takes focus.

### 2 · Pull tools from the pocket

**Scene.** The owner wants to type into a Mac window without giving up the rest of the screen.

1. **At rest.** One labelled **Controls** handle sits along a reachable safe edge. Place it in letterbox space when available. Collapsed tools yield their hit area to the Mac except for the visible handle. Keep the separate Session control reachable with the shelf closed.
2. **Tap or activate Controls.** Reveal a single shelf from that edge in 180 ms. It contains the current touch mode, **Keyboard**, and **More**. If effective control is missing, show **Request control** with “You can still view this screen.” Do not open a keyboard that silently drops text. Focus the first enabled item.
3. **Choose Keyboard.** Anchor the shelf to the keyboard's top edge using its actual frame. Replace the mode choices with the modifier keys and **Hide keyboard**. A selected modifier has a filled face, readable label and selected accessibility trait. In Trackpad mode the same space labels relative pointer movement. Keep exact-key dispatch, chord release and hardware shortcuts on the existing input path.
4. **Put tools away.** Tap the handle again, Escape or use the accessibility escape action. Return focus to the handle. Pinned shortcuts remain available to experienced users. A separate **Move controls** command selects left/right/bottom without dragging. Long press and drag are optional accelerators. Pause auto-hide while keyboard navigation, a menu or accessibility focus is inside the shelf.

On compact phones, use the bottom/side that clears the notch and OS gestures. On roomy iPads, keep the shelf near the chosen hand. Reserve space for split panes, Stage Peek and the existing scroll rail. Use the existing control reservation geometry and actual keyboard occlusion. In Reduce Motion the shelf appears at its final edge. Never animate the video bitmap to make room for it.

### 3 · Keep your place through a break

**Scene.** A cable is unplugged during a session. The same status location explains a pause, a recoverable interruption or a deliberate end.

1. **Transport loss.** Immediately stop remote input and release held state. On a neutral covered canvas, the Session control expands into “Reconnecting to Studio Mac…” with the last route labelled as such. The canvas cannot receive touches through this message. Hide private frames immediately on lock or loss of access.
2. **While recovery owns the attempt.** Reflect the existing bounded reconnect state. Show **Back to Macs** so the owner can leave the waiting surface. Preserve their reconnect preference. Warn about an effect on a live session only if the chosen action actually ends it. Do not launch parallel retries from a countdown.
3. **Recovered.** Recheck admitted peer, latest route and content generation. Collapse the message to the Session control in 180 ms when the new picture is ready. “Connected over Wi-Fi” explains the cable-to-network handoff when the live path confirms it.
4. **Recovery ended.** For an exhausted retry, “Studio Mac didn’t answer” with **Try again** and **Back to Macs**. For intentional pause, “Paused on Studio Mac” and where to resume. For incompatibility, show which app needs updating if known and offer update help. For a deliberate disconnect, return to Macs and wait for explicit Connect.

Each phase is announced once. Reduce Motion replaces the card in place. A kept session returns to its previous Home or session presentation, honoring the owner's last navigation decision.

## 7. Voice

1. Name the actor and the place to act. “On Studio Mac, open MeowDisplay” works even if the reader is holding the other device.
2. Use **Pair** for remembering identity, **Connect** for starting a session, **Share** for showing the screen and **Control** for input. Keep **Mirror** and **Extend** beside plain explanations at first choice.
3. Describe what was observed. If a request timed out, say the Mac didn't answer. Leave the cause open until there is evidence.
4. Give one next action and its visible result. Keep consequences beside the relevant button. Put long troubleshooting instructions behind Help.
5. Keep OS and provider labels exact when the reader has to find them. Use **Accessibility**, **Screen Recording** or the installed pane title, and **Built-In Tailscale**. Use “your Tailscale network” in ordinary prose.
6. Address the person directly. Use sentence case, localized device names, natural plurals and complete translatable sentences. Give destructive buttons a specific verb. Use an ellipsis on Mac commands when a further decision follows.

**Twenty replacements.** The Before column quotes English source keys exactly. Context distinguishes replacements that belong in different states or beside different actions. Use localized interpolation for the sample peer names in production.

| # | Before | After | Source and placement |
|---|---|---|---|
| 1 | One more app to go | Open MeowDisplay on your Mac | `iOS/Localizable.xcstrings:1424` · first visit |
| 2 | Keep this app open — streaming starts on its own | Keep MeowDisplay open on both devices. | `iOS/Localizable.xcstrings:1160` · discovery help |
| 3 | Ready to connect | Waiting for a Mac | `iOS/Localizable.xcstrings:434` · empty idle state |
| 4 | Looking for Macs on this Wi-Fi… | Looking for nearby Macs… | `iOS/Localizable.xcstrings:356` · active local search |
| 5 | Try the Demo | Try a sample session | `iOS/Localizable.xcstrings:1115` · empty state |
| 6 | This Device | Name on your Mac | `iOS/Localizable.xcstrings:1100` · link to the name editor |
| 7 | Paired Successfully | Paired with Studio Mac | `iOS/Localizable.xcstrings:1484` · after committed pairing |
| 8 | Pair over Remote | Pair using an address… | `iOS/Localizable.xcstrings:1466` · advanced first pair |
| 9 | Before You Start | What you need away from home | `iOS/Localizable.xcstrings:233` · remote setup help |
| 10 | Offline · timed out | Studio Mac didn’t answer | `iOS/Localizable.xcstrings:398` · selected Mac |
| 11 | Connect with Mirror | Mirror your Mac screen | `iOS/Localizable.xcstrings:632` · mode choice |
| 12 | Connect with Extend | Add a second display | `iOS/Localizable.xcstrings:629` · mode choice |
| 13 | Auto-Reconnect | Reconnect automatically | `iOS/Localizable.xcstrings:503` · connection preference |
| 14 | Settings & Help | Settings | `iOS/Localizable.xcstrings:1847` · toolbar |
| 15 | No active display | No display connected | `Mac/Localizable.xcstrings:681` · idle menu bar |
| 16 | Known Devices | Paired devices | `Mac/Localizable.xcstrings:573` · identity-backed rows only |
| 17 | More Permissions Required | Allow screen sharing on this Mac | `Mac/Localizable.xcstrings:654` · blocked capture only |
| 18 | Grant… | Allow screen sharing… | `Mac/Localizable.xcstrings:507` · recording request button |
| 19 | Required for touch input from the device. | Accessibility lets your iPad move the pointer and type on this Mac. | `Mac/Localizable.xcstrings:954` · control guide, localize device kind |
| 20 | Open Pair over Remote | Allow pairing for 3 minutes… | `Mac/Localizable.xcstrings:741` · Mac opens the time-limited window after an explanation |

## 8. Implementation and review

Deliver small vertical changes. Every review can run against the current transport and renderers. New type names below are proposals. The first release can already improve targeting, truthful idle copy and local navigation while a peer still runs an older version.

| PR | Scope and ownership | What a reviewer should be able to prove |
|---|---|---|
| 1 | Fix the default nearby row target in `IdleView.connectButton` to use `StreamReceiver.connectPrimary(peerID:mode:)`. | With two paired Macs, Connect targets the named one. Alternate modes, wake and explicit reconnect still follow their intended paths. |
| 2 | Replace the ambiguous idle/search and remote timeout strings at their call sites and in both catalogs as applicable. Keep keys with different contexts separate. | Empty Home, searching, listener failure, deliberate disconnect and remote timeout each get the appropriate text. |
| 3 | Add `Shared/SetupProjection.swift` with value types for observed facts, selected intent and next action. Feed deterministic fixtures into tests before connecting UI. | Out-of-order events, stale identities, two active devices and revoked grants cannot promote a session to ready. |
| 4 | Move `PermissionMonitor` out of `OpenSidecarMacApp.swift` to one app-owned observable dependency. Introduce a testable request/preflight adapter. Wire `MacSettingsView` to the same instance. | No prompt on launch/activation. The guide can detect a change while Settings is frontmost and stops its short timer on dismissal. |
| 5 | Decouple admission from capture preflight in `MacSender.awaitStartup()`. Move the check immediately before the operations that actually need capture, including requested window capture. | A permission-blocked Mac can negotiate admission safely. A pre-admission session gets zero media, stills, previews, telemetry about setup or input authority. Check legacy negotiation and cancellation. |
| 6 | Ship the capture guide in `Mac/PermissionGuideView.swift`. Connect its retry to the existing sender lifecycle and its blocked state to Overview / device detail. | Denial, OS Settings handoff, grant, capture failure and user-directed relaunch all lead to distinct outcomes. Closing the guide keeps the action reachable. |
| 7 | Add the Accessibility guide to the existing request/consent path. Reuse `InputControlConsent`, `SecurityPresentationCoordinator` and `InputInjector`. | A viewer can decline and continue watching. Master-off, per-peer denial and revoked AX permission stop input. An old request never takes effect after reconnection. |
| 8 | Implement local setup adapters on each platform and event-backed teaching receipts. Add the one-shot picture-ready event to the active presenter/surface boundary for each renderer and window mode. | A comparison sheet closing, a first decoded sample, a retained still and a demo session each fail to count as first viewing. Relaunch resumes from current facts without replaying learned controls. |
| 9 | Add a versioned optional setup snapshot to `Shared/StreamReceiver.swift` and the existing Mac control handler. Gate sends and receives on advertised capability, pinned peer and session admission. | Mixed-version peers connect unchanged. Stale generations and reports from another peer have zero effect. Duplicates are idempotent. Snapshot receipt cannot change trust, TCC or input policy. |
| 10 | Add shared appearance roles and a paired-device illustration. Centralize the effective material decision in `iOS/ReceiverAppearance.swift` and `Shared/ReceiverGlass.swift`, including button styles. | Classic stays default and selectable. CI examples with Glass, Reduce Transparency and Increase Contrast retain the same hierarchy and show the correct solid fallback. |
| 11 | Replace the receiver Home body with device list/detail and the inline local setup state. Keep `ReceiverScreen`'s modal arbitration and demo/kept-session routing. Retire `OnboardingView` once feature parity is verified. | Both appearances and both device sizes get the same actions. A new installation, a configured pair and a kept session each open in the right place. Security sheets win over release notes. |
| 12 | Merge Mac Overview and Devices in the existing window. Update `MenuBarQuickView`, `MacSettingsView`, `SettingsCategory` and interactive launch routing. | First interactive launch has a visible starting point. Login remains quiet. Multi-display pause/resume and receiver-role switching work with either icon visibility setting. |
| 13 | Consolidate mobile preferences and aliases in `MobileSettingsCategory`, `MobileSettingsSearch` and `ReceiverSettings`. Move the Mac sections without changing bindings. Split by platform for review if needed. | Old search terms still find settings. Stored raw preferences, per-device policies and telemetry-free diagnostics stay scoped correctly. Typing a device name keeps focus during stream updates. |
| 14 | Rework the two `RemoteAccessSettingsView` entry points and reuse `IntegratedTailscaleSection`, `AutomaticRemoteRoutes`, `PairedNodeVerifier` and `RemotePairingView`. | Built-in off, admin approval, paired peer found, sharing off, no reply, external-app setup and manual address are independently testable. Sign-out immediately invalidates a built-in route. |
| 15 | Implement the shelf as a presentation of `ReceiverControlStore` and `ReceiverControlOverlay`. Expose `ReceiverSessionActionsPolicy` on a named Session button. Keep existing placements available and give migrated users their saved layout. | Direct touch, trackpad, keyboard, Pencil, VoiceOver and pointer hit testing remain correct across rotation, split-screen, auto-hide and keyboard dismissal. No input leaks behind the shelf. |
| 16 | Bind reconnect and kept-session presentations to `ReceiverSessionState` and the existing interruption overlay. Complete copy, teaching receipts, accessibility and localized screenshot review. | Confirm each storyboard in Classic and Glass, with an old peer and a current peer. Explicit disconnect stays disconnected. Paused, lost and locked preserve their distinct policies. |

### Constraints and release criteria

- **One source for each decision.** SwiftUI consumes coarse, equatable projections on the main actor. UIKit/AppKit retain their native input, focus and window responsibilities. The setup reducer never owns network work, capture, credentials, preference writes or retries. Keep security surfaces usable when the popover, Home or Settings closes.
- **Minimum OS coverage.** Build view composition with `NavigationStack`, adaptive list/detail and existing observable objects on iOS 16.4 and the AppKit-managed window on macOS 14. Gate every Glass symbol/style with compile-time platform checks and runtime availability. Shared files also compile in other receiver targets. Keep their current defaults.
- **Streaming budget.** No second video surface, preview capture, per-frame SwiftUI publication, full-screen blur or polling of frame counters for UI. Observe the first usable sample/presentation once per generation. Use the existing Metal callback. Attach or disarm system-layer observation at surface changes. Suspend illustrative motion offscreen. If glass costs frame time over video, fall back to a single opaque shelf for the session.
- **Compare like for like.** On physical iPhone and iPad, compare baseline and candidate across identical resolution, refresh rate, transport, thermal state and renderer. Record time to first picture, dropped/presented frames, p95 input-to-display latency, CPU/GPU time, energy and SwiftUI invalidations with the shelf closed, open and typing. Capture repeated traces before setting numeric regression limits. Ship the shelf only when steady-state behavior falls within baseline variation and its controls introduce no missed inputs.
- **Run acceptance against actual state.** Extend pairing/admission, remote-route, settings-search, `LiveSessionHomeTests` and `ReceiverControlsTourTests` coverage. Exercise simultaneous requests, lock during comparison, background during sign-in, denied/revoked permissions, one-sided reinstall, mismatched peer, returning keyboard user, no usable mirror display and a remote-only pair. Test OS pane navigation and any quit/reopen requirement on a signed Mac app. CI fixtures alone cannot establish system-grant behavior.
- **Judge the design at the desk.** Give a first-time tester either device and the task “show this Mac on this iPad.” Observe where they first look, whether they can tell which device needs action, and whether they can type, go Home with the session kept, then end it deliberately. Repeat with large text, Reduce Motion and VoiceOver. A pass requires correct attribution and completion without coaching, accidental control grants or loss of the user's chosen connection.

The first comparison prototype should show one pair in three conditions: unseen peer, admitted session waiting on Mac screen access, and live picture with the tool shelf open. Those three frames test the organizing idea before anyone invests in polishing all the settings.
