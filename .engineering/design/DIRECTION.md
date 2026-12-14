# MeowDisplay · One window, two screens

**The first useful thing you can do in MeowDisplay is move a window onto another screen. Let people see what that means before they give us access to anything.**

On the phone, change Mirror to Extend. A small sunset print leaves a document visible on the Mac. On the Mac, the same print explains the same choice. When the picture arrives, the illustration has done its job. The person’s own windows take its place.

This is the direction for the opt-in interface. The first implementation covers setup through first use. The wider navigation and workspace decisions below guide subsequent passes. The owner decides what ships.

## What needs to change

- **iPhone Home.** Both versions say “Ready to connect” while they have no Mac to offer. The green dot gives a false answer to the most important question. The spinner can wait forever. In Classic, the most prominent action leads to a demo. In Glass, the instructions are at the far end of a mostly empty screen. Neither makes it obvious that there is a second app to install. The useful part is the single list of Macs. Keep that.
- **iPad Home.** A small island of phone controls floats in a sea of grey. The instructions and list should be visible together, within one sweep of the eyes. The extra width is a chance to explain the product at its actual scale.
- **General.** The Auto-Reconnect footnote reads like a regression test. The Appearance footnote is a specification for fallback behavior. A name field, material choice, power management and recovery all compete for attention. Use defaults, brief consequences and a way to learn more.
- **Session.** Fifteen equally loud circles give a modifier key the same importance as control, navigation and exit. A competing Window View prompt arrives before the person knows what they’re seeing. The black around a landscape desktop in portrait is honest. The missed opportunity is to use that margin for a few readable actions and preserve the whole picture.
- **Previous Mac setup.** The App Store QR is worth keeping. The five dots count guesses. They advance with an attempt, regress on a restart and imply the same amount of work for an existing pair and a new one. The example pairing code makes people compare twice. The tiny cable changes colour while the important change is who needs to act. A glowing line does not tell anyone where to click. The miniature Settings window spends most of its ink on unrelated rows, animates forever and looks granted in a still. “You’re set” gives no evidence of a picture. Choosing the first discovered device is especially dangerous when two are in reach.

## Design decisions

1. **Lead with the work.** Keep the blue pocket icon for the app and the actual Settings row. Use a quiet wordmark on Home. The distinctive graphic is a pair of desktops, drawn locally in SwiftUI. One warm photograph against cool blue screens gives the eye a single window to follow. No mascots, network diagrams, stage numbers or decorative pulse.
2. **Name the next action and its location.** “Check Travel iPad” is more helpful than “Connecting…” when a request is waiting there. Say “your Mac” if no trustworthy name is available. Display discovery names as labels only. Never treat a name or its position in a list as proof of identity.
3. **Keep the person in control.** Preview is local. Pairing establishes trust. A session has its own invitation and policy. Input has a separate decision. A system permission enables a capability. No one decision substitutes for another. Preserve the user’s existing explicit policies.
4. **Remove completed work.** A pin suppresses pairing for that peer. A granted permission removes the guide. A real picture retires the wait. A first-use tip has a lasting dismissal and a permanent home in Settings. A change to one device must never restart a tour on its partner.
5. **Respect the platform.** Native sheets, buttons, menus, segmented controls, system authentication and a real macOS window. The shared assets are the illustration, comparison, vocabulary and state rules. Screen geometry determines the layout. Interface and material are independent. Classic remains the fallback and default. Both platforms use Interface → New (Preview). Liquid Glass stays an optional iOS 26 appearance.

## Where things belong

| Place | First job | Longer-term organization |
| --- | --- | --- |
| Mac menu bar | Show the active device, current mode, pause, reconnect and disconnect. Open setup or Settings. | Put urgent actions immediately below their device. Keep “Use This Mac as a Display” a distinct role. Point a receiver Mac at the same choice of paired and nearby Macs. Never inherit sender trust or permissions across roles. |
| Mac setup | Get the other app, select a device, resolve a specific obstacle and start sharing. | One ordinary window. Reopen it for the missing permission. Keep sensitive decisions in the independent protected panels. |
| Mac Settings | Persistent choices and advanced recovery. | Overview, Devices, Displays, Control, Remote Access, Privacy & Permissions, System. Device-specific overrides live on the device. Keep diagnostics and updates under System. |
| iPhone Home | Get to a picture. Show this device’s advertised name, session if kept, paired Macs, nearby Macs and useful help. | A single scrolling page. Choose a layout, then the Mac. Gear opens searchable Settings. Name opens This Device. Forget stays behind More and requires confirmation. |
| iPad Home | Compare layouts next to the devices that can use them. | Two columns at 780 pt when text permits. Collapse in Split View and at accessibility sizes. No duplicate sidebar for a two-item list. |
| Mobile Settings | Change a preference or find help without leaving the session. | General, Macs & Connections, Display & Sound, Touch & Keyboard, Controls, Remote Access, Privacy, Help & Diagnostics. Compact pushes, regular uses the existing split view. Keep search and deep links. Interface stays in General. |
| Live picture | View first, then control or arrange. | A small session menu for Home, mode, pause and Disconnect. A second group for Touch or Trackpad, Keyboard and Request Control. Reveal modifiers with keyboard use, and arrangement tools with panes. One active pane, named with a focus outline. A zoomed view gets Reset View. Put destructive actions away from frequently tapped keys. Preserve existing custom layouts. |

The full Settings regrouping, Mac receiver redesign and new live control layout are later work. This pass uses the real trays, existing gestures, live control request, actual demo and current pane manager. It removes the competing automatic Window View and Natural Touch introductions from the preview.

## The journey, from either side

### Starting on the Mac

1. Open setup. With no destination, show the two displays and the App Store QR. It encodes only the public listing. A previously paired but absent device gets recovery and the store link. No one has to wait out a carousel.
2. Observe the controller’s combined Wi-Fi and USB entries. One candidate can be named directly. More than one requires a choice. Selecting a row does no pairing or sharing. A missing selection returns to a wait, never silently to a different device.
3. A known destination skips pairing. Otherwise use Pair, or respond to the existing USB request. The protected comparison panel owns the real six digits. The owner compares both groups, confirms on both devices and authenticates locally when asked. The Mac’s panel does not take focus on arrival. Keep the existing hardware approval checks, arm delay, cancellation and timeout.
4. A successful pairing can already start a session invitation. Follow it. Where a connection hasn’t started, show the Screen Recording guide for the selected pair if needed, then the layout choice. When a request is already running, show who must approve it. Capture cannot proceed through a pending invitation.
5. After admission, any missing Screen Recording permission gets the guide on this Mac. The receiver can now show the Mac’s reported obstacle. Continue automatically once macOS reports access. If the process restarts, recover from the pins, real permissions and new session. Reconnect explicitly if the session ended and automatic reconnect is off.
6. Only frames sent to the selected, admitted display earn “Sharing with …”. Done closes setup and leaves sharing alone. Disconnect ends only that session. The menu bar can change its mode later.
7. Offer Accessibility when control is actually approved or the owner opens its guide. Watching stays available. Remote Access remains an independent option.

### Starting on iPhone or iPad

1. Home is the welcome. Try Mirror and Extend locally, send the Mac download link using the system share sheet, or run the local demo. Discovery continues with the existing receiver. The system owns Local Network consent. There is no extra pre-alert or fabricated denial.
2. Open MeowDisplay on the Mac. On the same Wi-Fi choose its row, or use a data cable and choose this device on the Mac. A USB-only path can start from the Mac even when no Wi-Fi row appears. The header shows the name to look for. If nothing appears, help is available immediately.
3. A nearby unpaired Mac offers Pair. The same sheet also handles an incoming pairing. Accept only a request you recognize after comparing both screens. If either person cancels, a code differs, authentication fails or time runs out, the attempt ends. A retry gets a new comparison. A local confirmation alone never changes a row to Paired.
4. A previously paired Mac goes straight to the layout choice and Connect, Wake & Connect or Try Again. The request targets that pin. A Mac can offer its own session after pairing. In that case the invitation explains the actual mode, which can differ from a local preview. Never send a second connection just to reconcile the two. When asked on the Mac, the owner chooses how to share.
5. Admission and picture are separate. Only a report from the current trusted session can direct someone to the Mac for Screen Recording. An older sender or a slow picture gets neutral guidance. If the Mac disconnects on relaunch, retire the old report. Existing rejoin, lock, sleep, unavailable-display and video-off policies remain in charge.
6. Show the picture at once. The controls tip waits for a positive frame sample in this session, a usable surface and room outside the controls. It never opens automatically. Close or open once to retire it. Reopen in General → Essential Controls. The Keyboard lesson demonstrates Command-B locally. The demo remains a safe place to practice an entire session.
7. For control, choose Request Control. The Mac can decline or restrict requests. A Mac approval and macOS Accessibility are different. Keep viewing while the owner finishes there. Do not infer Accessibility from an input approval.
8. For travel, open Use away from home after pairing. Sign into built-in Tailscale on both devices and leave the Mac awake. Show approval waits on the affected device. Only show Ready for a paired Mac after verification succeeds. Keep the switch optional, show what is shared, and allow sign-out. No addresses, account enrollment links or unpaired network inventory on Home.

### What can cross the gap

| Evidence | What the UI may say | If it disappears |
| --- | --- | --- |
| Discovery or cable | A device is present. It can be selected. | Keep saved peers. Offer help, USB or wake. Never manufacture a Local Network denial. |
| Both confirmations and a finalized pin | Paired with that specific peer. | If only one side remembers, compare a fresh code through the normal re-pair flow. Never replace a changed identity silently. |
| Live request or approval | Who needs to answer. | On cancellation, clear the code and the wait. Refusal leaves trust intact unless the person explicitly blocks or forgets. |
| Admitted welcome | The reported missing Screen Recording permission, actual mode and other supported session facts. | Drop session-only facts on disconnect. No sync of credentials, permissions, authentication results, screenshots, account identity or teaching receipts. |
| Frames sent / positive receiver frame sample | The Mac is sending / a picture has arrived. | A static desktop can report zero later. Reset on session replacement. A prior connection or cached video dimensions alone cannot introduce controls. |
| A verified remote route | That paired Mac is ready to try remotely. | Distinguish sign-in, administrator approval, search, a Mac that isn’t answering and identity failure. A saved route alone proves no identity. |

There is no replicated setup checklist. The two sides can truthfully show different things at the same instant. The sender knows it sent frames. Only the receiver can tell that frames arrived. A prior frame receipt can retire the menu reminder, never prove the present session. No protocol expansion is needed for this pass.

## Permission choreography

The guide names the benefit, gives the exact Privacy & Security path in text and demonstrates a **single labelled example row**. The pointer moves to the switch once. Its illustrated state is never the permission status. No replica of a system alert. No countdown, grant by animation, direct preferences edit or programmatic system click.

| Permission | Point of need | Action and recovery |
| --- | --- | --- |
| Screen Recording | Selected paired display or admitted session blocked on capture | Continue calls the existing system request. Later, Open System Settings opens the Screen Capture pane. Watch the preflight result on activation and through the existing monitor. Use Screen Recording on macOS 14 and Screen & System Audio Recording on newer systems. |
| Accessibility | An approved input request or explicit settings visit | Continue requests the system prompt. Later open Accessibility. Watch the trusted-process result. Granting OS access never approves an input request. If control is revoked, guide the Mac owner again while leaving the picture alone. |
| Local Network | A real denied Mac network path or an explicit check | Explain discovery, offer the existing pane opener and recheck the local path while the guide is up. An unknown path is inconclusive. USB is a way out. On iOS, Open Settings uses the app’s public settings URL. |

One in-content button precedes a system request. The native window remains a normal macOS window. A request receipt changes which action is useful next. It cannot mark access granted. The current checks cannot distinguish an off switch from every “on but needs a restart” case. Give conditional Quit & Reopen instructions, preserve the open window across the system restart, and re-read access. Never tell someone the switch is on based on the time they spent in Settings.

## Visual and interaction rules

| Token | Specification |
| --- | --- |
| Type | System Large Title bold for the single task, Title 2 for a sheet question, Headline for section and device names, Body for instructions, Callout or Subheadline for status. Caption only for secondary metadata. Use semantic text styles and Dynamic Type. Six digits use monospaced Large Title semibold, two groups of three, left-to-right and spelled individually. |
| Space | 4 pt base. Use 4–8 within a label, 12–16 between related elements, 20–24 between groups. Home margins 22 compact, 44 wide. Wide column gap 52. Compact content caps at 560, wide at 1040. Mac content inset 36 within 548 × 488. Scroll when height or translation demands it. |
| Shape | 18–20 pt continuous corners for a grouped surface, 14–16 for a practice area or comparison, capsule only for floating actions. Use native geometry for system controls. Minimum mobile target 44 × 44. Prefer wrapping and stacking to truncating a name or action. |
| Colour | Primary and secondary labels follow the system. Home canvas uses 97.5% white in light and 6.5% in dark, with white or 13% grouped surfaces. The system accent marks the intended action. Cobalt, cyan, indigo and one apricot sunset belong to the illustration. Status must be legible without colour. |
| Materials | Opaque content. System glass only for selected navigation and controls with the supported OS and appearance. Clear glass over video with a local 35% black underlay. Draw symbols above the material. Solid fallback for reduced transparency or increased contrast. No full-picture blur. |
| Motion | A 320 ms eased preview change moves the pointer, changes the window arrangement and settles. The example waits 350 ms, moves for 700 ms, then switches over 180 ms. Reduce Motion shows the result directly. Never animate codes, loop a search illustration or keep a timeline alive over a stream. |
| Access | Name the device and action together. Make the visible word a Voice Control target. Use text with symbols, selected traits, headings, clear focus and explicit cancellation. Secure requests remain outside ordinary navigation. Preserve lock covers, hidden background accessibility and input suppression. Test spoken codes with a leading zero, long names, right-to-left layout, largest text and no colour. |

## Voice and screen copy

Use the verb the person will perform. Name the device where they must do it. Use sentence case for guidance, standard system names and familiar button labels. Avoid protocol terms. Braces below stand for a real device name, pane or short identifier. Operating-system dialogs keep their own text.

### Welcome and discovery

| Surface | Copy | Actions |
| --- | --- | --- |
| Mac welcome | **Give your Mac another screen** · Open MeowDisplay on your iPhone or iPad. Use the same Wi-Fi or plug in a USB cable. | Get the app · Scan with your iPhone or iPad camera. · Open in the App Store |
| Device welcome | **Your Mac on this screen** · **Looking for your Mac** · Open MeowDisplay on your Mac. Use the same Wi-Fi or plug in a USB cable. With USB, choose this device on your Mac. | Send Mac download link · Can’t find your Mac? · Try the Demo |
| Preview | **Mirror** · See the same thing on both screens. **Extend** · Drag a window off your Mac onto the second screen. | Mirror · Extend |
| On-device help | **Find your Mac** · **Get the Mac app** · On your Mac, visit meowdisplay.app/downloads. Install MeowDisplay and open it from Applications. **Over Wi-Fi** · Join the same Wi-Fi and keep both apps open. In Privacy & Security on each device, check that Local Network is on for MeowDisplay. | Send Mac download link · Open Settings · Done |
| Cable and recovery | **With a cable** · Use a USB cable that carries data. Unlock this device, then choose it in MeowDisplay on your Mac. **Already paired?** · Wake your Mac and sign in. If someone else is using the Mac, switch back to your account. | Done |
| Mac list | **Choose a display** · Select the device you have with you. | {Name} · {USB or Wi-Fi} · Paired or Nearby |
| Device missing | **Looking for your device** · Open MeowDisplay on your iPhone or iPad. Check that both devices are on the same Wi-Fi or connect a USB cable. If it still doesn’t appear, check Local Network for MeowDisplay in Privacy & Security on both devices. | Get MeowDisplay in the App Store · Choose Another Device when available |
| Phone or tablet list | **Nearby Macs** · Choose your Mac. You’ll compare a code on both screens. **Paired Macs** · **Choose a display mode** | Pair · Connect · Wake & Connect · More · Use away from home |
| Ordinary row states | Not paired · Starting pairing… · Nearby · Not nearby · Remote · Connected · Switch to your account on this Mac. | Cancel during a cancellable attempt · Try Again after failure |

### Trust and connection

| Surface | Copy | Actions |
| --- | --- | --- |
| Mac before pairing | **Pair with {device}?** · Keep both apps open. You’ll compare a code on both screens, then confirm your identity on this Mac. Pairing lets the devices recognize each other. Control requires separate permission. | Pair |
| Protected comparison | **Pair with {name}?** · Compare all six digits. If you started pairing and the codes match, confirm on both devices. Otherwise, cancel. | Codes Match · Cancel |
| Known or changed identity | **Pair again with {name}?** · The saved identity has changed. Cancel unless you know why. Show the warning only for an actual change. | Pair Again or Re-pair · Cancel |
| Mac setup behind the protected panel | **Compare the codes** · Check the pairing request on both devices. Cancel if you didn’t start pairing or the codes differ. | The protected panel owns the only comparison. |
| Authentication | **Confirm it’s you…** · Use Touch ID or enter your password to finish pairing. On the device, “Finish confirming your identity on this device.” | Use the system prompt. Cancel remains available until commitment. |
| Local confirmation | **Check {name}** · Confirm the matching code on the other device. On iOS, “Confirm the code on your Mac. If asked, use Touch ID or your Mac password there.” | Cancel |
| Commitment | **Finishing pairing** · Keep both apps open. | No cancellation after the commit point. Announce “Paired.” on success. |
| Stopped | **Setup stopped** · Keep both apps open and try again. If you’re asked to pair, compare the new code. On iOS, “Pairing stopped. Choose Pair to compare a new code.” | Try Again · Pair |
| Mac ready | **Show this Mac on {device}** · Try both layouts below. You can switch during a session. | Mirror · Extend · Connect |
| Contact | **Contacting {device}** · Keep MeowDisplay open on the other device. | Disconnect once a session exists |
| Incoming on device | **{Mac} wants to share its display with this device.** · Mirror shows the same picture on both screens. Or, “Extend adds this screen to your Mac’s desktop.” | Accept Once · Always Accept from This Mac · Block This Mac · Decline |
| Incoming on Mac | **Share this Mac’s screen with {device}?** · Choose how to share this time. Control requires separate permission. Future requests from this device connect automatically. Change anytime in Settings. | Allow & Mirror · Allow & Extend · Always Accept from This Device · Decline · Block This Device |
| Approval waits | **Check {device}** · Review the connection request there to start sharing. **Review the request on this Mac** · Check which device is asking before you share your screen. On iOS, “Waiting for {Mac} to accept…” | Cancel or Disconnect according to the outstanding request |
| Connection failure | **Couldn’t connect to {device}** · Open MeowDisplay on the other device and check for a request when you try again. On iOS, “Wake your Mac and open MeowDisplay. Check Wi-Fi or try a USB cable.” | Try Again |
| Mac Wi-Fi blocked | **Check Local Network on the Mac** · In System Settings, open Privacy & Security, then Local Network. Turn on MeowDisplay. | Try Again after the change |
| Forgotten pairing | **Forget “{Mac}”?** · You’ll need to pair with this Mac again before connecting. | Cancel · Forget |

### Access and first picture

| Surface | Copy | Actions |
| --- | --- | --- |
| Screen Recording | **Share your screen** · MeowDisplay needs Screen Recording to send the picture from this Mac to your display. | Continue |
| Accessibility | **Use touch and typing** · Accessibility lets MeowDisplay move the pointer and type on this Mac when you approve control. You can keep watching without it. | Continue |
| Local Network | **Find devices on Wi-Fi** · Local Network lets MeowDisplay find nearby devices and connect over Wi-Fi. You can also use a USB cable. | Open System Settings |
| Guide | In System Settings, open Privacy & Security, then {pane}. **Turn on {app name}.** · Example | Open System Settings after the request |
| Waiting and relaunch | Leave this window open. It updates when access changes. For capture, “If macOS asks, choose Quit & Reopen. If the switch is already on, quit MeowDisplay and open it again.” | Permission granted advances automatically. |
| Receiver permission cover | **Continue on your Mac** · MeowDisplay needs Screen Recording to show you the picture. On your Mac, open MeowDisplay and follow the steps in System Settings. If macOS asks, choose Quit & Reopen. Keep this app open. If the session ends, tap Connect again. | Back to Home when supported · Disconnect |
| Sender starting | **Starting the display** · Keep MeowDisplay open on {device} while this Mac sends the first picture. | Disconnect |
| Receiver waiting | **Waiting for the picture** · You’re connected. Keep this app open. | Back to Home · Disconnect |
| Slow picture | **Still waiting for the picture** · Check that your Mac is awake and look for a message in MeowDisplay. If nothing changes, disconnect and try again. | Back to Home · Disconnect |
| Live | **Sharing with {device}** · Open MeowDisplay in the menu bar to switch displays or stop sharing. To use touch or the keyboard, choose Request Control on the other device. Hide that last line once approved. | Done · Disconnect |
| Paused or video off | **Sharing is paused** · Resume from MeowDisplay in the menu bar. **Video is off** · Turn video on to see the picture, or keep using your device as a trackpad. | Disconnect |
| Kept session | **Your session is still open** · Resume to see the picture. Disconnect before switching Macs. | Resume · Disconnect |

### First session and travel

| Surface | Copy | Actions |
| --- | --- | --- |
| Invitation to learn | **Explore controls** | Open · Dismiss controls tip |
| Guide | **Essential controls** · Try the buttons here. Nothing goes to your Mac. When applicable, “Viewing only. To click or type, choose Request Control in your session and check your Mac.” | Touch · Trackpad · Keyboard · Session · Done |
| Touch | Tap to click. Swipe to scroll. Press, then move to drag. Touch and hold to right-click. For Classic Touch, “Tap to click where you touch. Change how you scroll and drag in Settings under Input.” | Select a lesson |
| Trackpad | Choose Trackpad in Settings under Input. Slide one finger to move the pointer, then tap to click. | Select a lesson |
| Keyboard | Click a text field on the Mac, then tap the keyboard button to type. Tap ⌘ before a letter to use a shortcut. Try making this line bold. | ⌘ B |
| Session | Tap the gear for Settings. Touch and hold it for Session Actions. Back to Home keeps the session open. Disconnect ends it. | Done |
| Optional remote setup | **Use away from home** · Tailscale lets your paired devices find each other on different Wi-Fi networks. Only MeowDisplay uses this connection. You can always connect nearby without Tailscale. | Use Built-In Tailscale |
| Sign-in | Starting Tailscale… · Sign in on both devices with the same Tailscale account. | Sign In with Tailscale |
| Approval | Signed in. Ask your Tailscale administrator to approve this device. | Sign Out of Tailscale… |
| Running | Signed in here. On your Mac, open MeowDisplay Settings, choose Remote Access and sign in there too. On Mac, “Signed in on this Mac. On your other device, open Remote Access and sign in there too.” Keep the Mac awake with MeowDisplay open. Connect once nearby to help the devices find each other later. | Home → Connect |
| Verification | Looking for this Mac… · Ready · Found, but MeowDisplay isn’t answering. Open it on the Mac and turn on Remote Access. · Sign in to Built-In Tailscale on your Mac with the same account. | Connect only to a pinned Mac |
| Trust mismatch | **A different Mac answered** · Nothing connected. Check the Mac nearby before trying again. **This Mac didn’t recognize this device** · Check the pairing on your Mac. If it was removed, pair again nearby. | No blind retry for a failed identity check |
| Service failure | Tailscale stopped. MeowDisplay will try again while this is on. · Built-In Tailscale isn’t available here. Use the same Wi-Fi or a USB cable. | Switch off or continue nearby |
| Sharing and sign-out | Paired devices exchange connection details so they can find each other later. Turning this off forgets the details they shared. **Sign out of Tailscale?** · This turns off Built-In Tailscale here. You’ll need to sign in again to use it. | Sign Out · Cancel |
