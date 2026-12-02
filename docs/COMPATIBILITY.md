# Mac ↔ receiver compatibility

How the Mac sender and receiving apps remain compatible while the apps
update on **different schedules**, who detects a mismatch, and what pairings
we support. This design originally came from OpenDisplay's iOS/Mac
compatibility work
([upstream #132](https://github.com/peetzweg/opendisplay/issues/132) release
orchestration, [upstream #135](https://github.com/peetzweg/opendisplay/issues/135)
force update, and the wire-protocol handshake). It is a protocol-evolution
and planning reference, **not a store-release status report**: current
versions and download links are in
[README.md](../README.md#platform-availability).

MeowDisplay has receiving apps on iPhone, iPad, Android and Mac. The main Mac
app both shares and receives; the separate Receiver-only app runs on macOS 12
or later. Android 2.0 (Google Play) works with the Mac app 2.0 and later.
The Mac's updater (Sparkle) has one feed, so it offers Mac 2.1 to every Mac
2.0 install, including Macs used with Android, and Android 2.0 keeps working
with it over the same protocol (pv 22, pairing 13). It doesn't get the 2.1
features. While a Mac 2.1 is locked, it sends Android 2.0 no picture and
accepts none of its input: the Android screen shows video off (dark) with no
lock notice, can't show or operate the lock screen, and resumes once the Mac
is unlocked at the Mac. All
receivers negotiate the same shared wire protocol but have different
platforms, release channels and capability limits.

New Window mode, Stage Peek, Files and Clipboard capabilities require peers
that implement them. Protocol version alone is not a promise of identical UI
or transport support. Read [PARITY.md](PARITY.md) for current receiver
features and [PROTOCOL.md](architecture/PROTOCOL.md) / [SECURITY.md](../SECURITY.md) for live
wire-security guarantees. The iOS-specific proposed remote configuration and
update flow below is not a blanket claim that it ships on every receiver.

The wire protocol itself — framing, discovery, the video format, and the
full control-message catalog — is specified in [PROTOCOL.md](architecture/PROTOCOL.md).
This document is the companion policy for *evolving* it.

> Status: **draft / partially implemented.** Version negotiation and the pv 11
> secure-transport boundary are implemented. Sections marked _(planned)_
> describe target behavior.

## Operating systems: minimum and tested

**Minimum supported.** Each app is built to run on this version or later
(the deployment targets in `project.yml` and `AndroidReceiver/app/build.gradle.kts`):

| App | Minimum |
| --- | --- |
| MeowDisplay for Mac (share and receive) | macOS 14 |
| MeowDisplay Receiver (receiver-only Mac app) | macOS 12 |
| MeowDisplay for iPhone and iPad | iOS / iPadOS 16.4 |
| MeowDisplay for Android | Android 10 (API 29) |

**Tested.** What has actually been run, as of the 2.1 release candidate:

- **CI, every pull request:** the Mac app, MeowDisplay Receiver and the
  iOS app are built and the Mac tests run on GitHub's hosted macOS runner,
  currently macOS 27.0.1 (26A434) with Xcode 27.1 (`xcode-27-arm64` image). The iPhone Duo UI
  tests run in an iOS 27 simulator, and the Android tests on the JVM. CI
  doesn't run on older macOS or iOS versions.
- **Physical devices, 2.1 release QA:** a Mac on macOS 27.0 sending to an
  iPhone 14 Pro Max (iOS 27.0.1) and an iPad (9th generation, iPadOS 27.0.1).
  The receiver-only Mac app and receiving on a second Mac haven't been tested
  on hardware.

Every version from the minimum up is supported, including ones we haven't
run: macOS 14 to 26 for the Mac app, iOS / iPadOS 16.4 to 26, and every
version for MeowDisplay Receiver, which so far is only built in CI. Problems
on those versions are bugs: please
[report them](https://github.com/raiseCatError/meowdisplay/issues/new/choose)
with your macOS or iOS version.

**Known issues**

- **Mac app quits after approving pairing on macOS 14 and 15**
  ([#219](https://github.com/raiseCatError/meowdisplay/issues/219)). Reported
  with Mac 2.0.0 on macOS 15.7.7 and an iPhone on the same Wi-Fi. Right after
  pairing, the Mac sets up QUIC from the iPhone's Bonjour service, and macOS 15
  rejects that ("Endpoint Bonjour is of invalid type for multiplex group");
  macOS 27 accepts it, which is why our testing didn't catch it. Mac 2.1
  includes a proposed fix ([#226](https://github.com/raiseCatError/meowdisplay/pull/226)):
  the service is resolved to an address first, and if that doesn't work, Auto
  uses the secure TCP connection instead. It's tested on macOS 27 only and
  **not yet verified on a Mac running macOS 14 or 15**. The reporter saw the same
  failure over Tailscale; that route dials an address directly, so this cause
  doesn't explain it, and the Tailscale failure remains unexplained. A second
  user reported the same quit on an Intel Mac running macOS 14.8.9 (before 2.1,
  app version not stated); no logs yet, so it's not confirmed to be the same cause.

---

## 1. The problem

MeowDisplay coordinates a Mac and mobile release, but distribution
is not simultaneous:

| | Update channel | Time to reach a user |
|---|---|---|
| **Mac** | Sparkle appcast (`meowdisplay.app/appcast.xml`, `appcast-receiver.xml`) | within a day once the user allows automatic checks (Sparkle asks); installs when the user accepts, unless they opted into automatic installs |
| **iOS** | App Store (review + user tapping Update) | days → weeks, with a **long tail** |
| **Android** | Google Play (testing/review tracks and user updates) | review, eligibility and rollout can differ from iOS |

So at any moment the field holds many version pairings. The dominant one is
**new Mac + old iPhone** (Mac raced ahead via Sparkle). But the reverse also
happens: iOS auto-update is on for most users, so a phone can jump to a build
whose Mac counterpart the user hasn't installed yet — **new iPhone + old Mac**.

We cannot assume every receiver updates in lockstep with the Mac.
An old upstream example of version-adoption statistics was removed here
because it is **not verified MeowDisplay usage data**.

## 2. Two different versions

Keep these separate — conflating them is the trap:

- **App version** (`MARKETING_VERSION`, e.g. `2.0.0`) — what users see, tied to
  the App Store / Sparkle release. Bumped every release.
- **Protocol version** (`pv`, an integer) — the wire contract between the apps.
  Bumped **only when the wire changes**, not every release. A release that only
  touches UI leaves `pv` untouched, so it never triggers a compatibility event.

**Absent `pv` = protocol `1`** for legacy compatibility. This is
a rule for older peers, **not** a claim that current MeowDisplay releases
predate the handshake. Newer builds announce their negotiated protocol
version; consult [PROTOCOL.md](architecture/PROTOCOL.md) for the current integer and
capabilities.

Each side also declares **`minPeer`** — the oldest peer `pv` it still supports.
Both start at `1` (support everything). We only raise a `minPeer` as the second
half of a deliberate two-phase breaking change (§6).

### Secure transport boundary

Protocol 11 requires prior pairing and pinned mutual TLS 1.3 for LAN/AWDL
media. Pairing, TLS negotiation, and pin failures never fall back to the
historical plaintext Bonjour transport. Current MeowDisplay also requires
paired, pinned mutual TLS over iOS USB; there is no plaintext USB exception.
Bonjour names, addresses, interfaces, and TXT records are discovery hints,
not identities.

Mac system audio (`pv` 12, PROTOCOL.md section 5A) is media on this same
single connection: it inherits whatever transport security that connection
already has — pinned mutual TLS over LAN/AWDL and over the usbmux USB tunnel —
with no separate channel, no separate Bonjour service, and no
authentication of its own to get wrong. There is deliberately no wire path
for unauthenticated or unencrypted audio at any protocol version.

### Optional QUIC transport (`pv` 22)

QUIC (PROTOCOL.md section 2.4) is purely **additive**:

- `WireProtocol.version` is 22; `minSupportedPeer` stays **1**. No peer is
  asked to update for QUIC.
- A peer is QUIC-capable only when its **authenticated** `hello`/`welcome`
  lists `"quic"` in `transports` with `qv` 1. A missing field — every
  pv ≤ 21 build — means TCP only, and QUIC is never inferred from `pv`.
  The `_meowdisp-q._udp` Bonjour record is only a hint that may justify a
  local QUIC attempt; it never marks a peer capable or trusted.
- New Mac + old receiver → TCP. Old Mac + new receiver → TCP (the receiver
  keeps its TCP listener and simply sees no QUIC dial). New + new → Auto may
  use QUIC. For Remote Access, Auto uses TCP until one authenticated
  session has shown QUIC support, then may use QUIC on later sessions.
- An unknown `qv` disables QUIC for that peer rather than guessing.
- A peer whose authenticated `hello` reports `pv` below 22 (downgraded to a
  pre-QUIC build) loses any remembered QUIC capability and is TCP-only again;
  the decision uses that hello's `pv`, never the Bonjour TXT record.
- The one pv-sensitive check that compared against the build's *current*
  version (`streamingProfileRequest`) is now pinned to pv 21
  (`WireProtocol.streamingProfileRequestWireVersion`), so the bump does not
  stop honoring pv 21 receivers.
- The pairing protocol version is unchanged (13); QUIC reuses the same pins.

## 3. Compatibility matrix

Let `iosPV` / `macPV` be the two protocol versions, and `macMinPeer` /
`iosMinPeer` the minimum-supported-peer each side declares.

| Condition | Meaning | Outcome |
|---|---|---|
| `iosPV ≥ macMinPeer` **and** `macPV ≥ iosMinPeer` | fully compatible | **Stream normally.** New-but-optional features are gated on the peer's `pv` and simply stay off for older peers. |
| `iosPV < macMinPeer` | iPhone too old for this Mac | **Update the iPhone.** Mac detects it (it sees `iosPV`), drives the UI. |
| `macPV < iosMinPeer` | Mac too old for this iPhone | **Update the Mac.** iPhone detects it (it sees `macPV`), drives the UI. |
| both of the above | both behind their floors | Both need updating; each device shows the action that fixes _it_. |

Because `minPeer` stays at `1` by default, the "too old" rows are **empty in
normal operation** — they only light up after we deliberately raise a floor for
a breaking change. Day-to-day, everything is the top row: compatible, with
newer features gated off for older peers.

## 4. Who checks what — and why it can't live on one side alone

**Instinct:** "put the compatibility check solely in the Mac app." Mostly right,
with one hard exception. The Mac _is_ the natural primary owner:

- It updates first and continuously, so the Mac in the field is always the
  freshest app and can carry the newest, smartest compatibility table.
- It already receives the iPhone's `pv` in `hello`, so it can evaluate the pair
  and **tell the iPhone what to show** (`updateRequired`). The iPhone stays dumb.

**The exception — the side that needs updating may be too old to know it.** If a
Mac is old enough to be incompatible with a _newer_ iPhone, it may predate the
handshake entirely and cannot diagnose its own obsolescence. Only the **new
iPhone** can see that the Mac is behind. So the "update your Mac" nudge has to be
able to originate on **iOS**.

Ownership therefore splits:

| Detection | Owner | Mechanism |
|---|---|---|
| iPhone too old for the Mac (common case) | **Mac** (primary) | reads `hello.pv`; sends `updateRequired` → iPhone renders "Update iPhone"; shows a local menu-bar hint too |
| Mac too old for the iPhone | **iOS** | reads `welcome.pv` (or notices no `welcome` arrives at all → old Mac); renders "Update your Mac" |
| Install that never meets a capable Mac (e.g. the old-version tail) | **iOS** | remote-config force lever (§5) — the _only_ thing that reaches it |

**Rule of thumb:** each app enforces its own `minPeer` against the peer's
advertised `pv`; whichever app is new enough to _detect_ the mismatch is the one
that surfaces the nudge — for the peer's device if that's what needs updating.

So: Mac is the primary owner and single source of truth for policy, but it
**cannot be the sole owner.** iOS keeps a minimal check for the "old Mac"
direction and owns the offline/never-connect case.

## 5. The remote-config force lever (iOS) — issue #135

Connection-independent. On launch the iPhone fetches a small static file we host
next to the Sparkle appcast.

> **MeowDisplay status: disabled.** `VersionGate.manifestURL` is `nil`, so no
> request is made: MeowDisplay hosts no policy file yet and must not follow
> the OpenDisplay reference project's. The design below is that project's,
> kept for when a MeowDisplay-owned file exists.

- **URL:** OpenDisplay used `https://opendisplay.app/ios-version.json` (source of
  truth: `public/ios-version.json`; Vite copies it into `docs/` and Pages
  serves it). This repository has no `public/ios-version.json`.
- **Shape:**
  ```json
  {
    "ios": {
      "hardMinimumVersion": "0.0.0",
      "recommendedVersion": "1.12.0",
      "storeURL": "https://github.com/raiseCatError/MeowDisplay",
      "message": "…"
    }
  }
  ```
- `storeURL` is optional. The app opens it only if it is an `https` link or
  MeowDisplay's own App Store listing (`AppStore.iOSAppID`); anything else,
  including another app's listing, is replaced by `AppStore.receiverUpdateURL`
  — the listing once it exists, the project page until then. The Mac's
  `updateRequired.store` goes through the same check.
- `version < hardMinimumVersion` → **blocking** update screen (update link as
  above, non-dismissible). This is the force.
- `hardMinimumVersion ≤ version < recommendedVersion` → **soft, dismissible** nag.
- **`hardMinimumVersion` is the force floor: hand-edited via PR, deliberately and
  rarely.** It must _not_ auto-track "latest" or every release would force an
  update (the opposite of what we want). `recommendedVersion` may be
  CI-auto-stamped, like the appcast.
- **Fails open:** any network/parse error, or a dormant `0.0.0` floor, shows no
  gate — a Pages outage can never brick the app. Dev builds (`0.0.0`) skip the
  check entirely.

Why this is the lever that matters: **you cannot force-update an install that
doesn't already contain the force-check.** The current old-version tail has no
check at all — the app can only ever force builds that shipped _with_ it. So we
ship the check now (dormant floor) to start the saturation clock, and only raise
the floor once a force-capable build has spread.

## 6. What we support — and what we don't

**Supported:**

- **Additive changes are free and default.** New optional `hello`/`welcome`
  fields and new message types, gated on the peer's `pv`. Both apps already
  log-and-ignore unknown message types and tolerate missing optional fields, so
  additive changes never break an older peer.
- **Example: `pv` 4 keyboard input (M4).** The `keyboard` message family
  (PROTOCOL.md §6.1) is additive in the same sense as `pencil`/`proximity`
  at `pv` 3 — an old Mac simply ignores the unknown `keyboard` type, so
  nothing breaks. The `pv` bump exists so iOS can gate the *UI*: the
  floating keyboard button only appears while `welcome.pv ≥ 4`, because
  unlike stylus input there is no legacy fallback for typed text — showing
  the button against an old Mac would silently type into nothing. `minPeer`
  stays at `1` on both sides; a `pv 3` Mac keeps streaming and receiving
  touch/scroll/pencil exactly as before, just without the keyboard button.
- **Example: `pv` 5 pointer/click gestures (M7).** The `pointer` message
  family (PROTOCOL.md §6.1) is additive the same way — an old Mac ignores
  the unknown `pointer` type, so nothing breaks. Unlike keyboard, there
  *is* a legacy fallback here: iOS gates on `macSupportsPointerWire`
  (`welcome.pv ≥ 5`) and, when it's false, drives the pre-M7 `touch`
  click-drag behavior instead of hiding a feature outright. `minPeer`
  stays at `1`; a `pv 4` Mac keeps receiving `touch`/`scroll` exactly as
  before, just without absolute-pointer/precision/right-click/right-drag.
- **Example: `pv` 6 receiver controls.** The receiver advertises its local
  tray/keyboard-button state in optional `hello` fields. A pv 6 Mac can update
  those fields with `receiverUI`, reset receiver-side latch state with
  `inputReset`, and accept explicit modifier transitions. Older peers ignore
  the new fields/messages; iOS gates modifier/chord transmission on
  `welcome.pv >= 6` while the existing native keyboard remains available to
  pv 4 and pv 5 Macs.
- **Example: `pv` 7 display-mode synchronization.** A pv 7 receiver may send
  `displayModeRequest`; the Mac applies it through its existing mode-switch
  path and replies with authoritative `displayModeState` only after setup.
  Older peers ignore the messages, and the receiver does not offer switching
  unless `welcome.pv >= 7`.
- **Example: `pv` 9 Video On/Off.** A pv 9 receiver may request video
  production independently of the logical/input session. The Mac confirms the
  actual state and retained mapping geometry with `videoState`. Against an
  older receiver the Mac keeps video on, and an older Mac leaves the receiver's
  Video control unavailable, avoiding an unexplained frozen frame.
- **Example: `pv` 10 continuous app gestures.** A pv 10 receiver may send
  overlapping magnify and rotate lifecycles. The wire is additive and older
  peers ignore it. The official Mac currently validates the lifecycle but
  cannot inject it across applications: public `CGEvent` types cover mouse,
  keyboard, scroll, tablet, and related events, while AppKit's received
  `NSEvent.magnification`/`rotation` values are read-only and its public event
  constructors expose no gesture payload/phase. No private event fields or
  keyboard-shortcut emulation are used.
- **Example: `pv` 12 Mac system audio.** Audio frames use a reserved typed
  marker byte (PROTOCOL.md section 5A) rather than extending the section-4
  heuristic — the first genuine use of the "typed frame header" the
  heuristic's own deprecation note anticipated. It is additive in the same
  no-legacy-fallback sense as `keyboard`: a `pv < 12` peer never sends
  `audioRequest` and a `pv < 12` sender never emits an audio media frame, so
  older peers see nothing new at all, not even a message they ignore.
  `minPeer` stays at `1` on both sides; a `pv 11` Mac keeps streaming video
  and accepting input exactly as before, with Audio simply unavailable in
  the receiver's UI.
- Mac supports iOS receivers **≥ N releases back** — _N is TBD (see open
  questions); until decided, "all protocol-1 receivers."_
- iOS supports Macs back to protocol 1 (no floor raised yet).

**Breaking changes are two-phase (never one-shot):**

1. **Release 1** ships support for _both_ old and new behavior on _both_ apps,
   the new path gated on `pv`. Nothing breaks; the new path only activates when
   both peers are new enough.
2. **Release 2**, only after the iOS build has had an App Store adoption window,
   raises the relevant `minPeer` and deletes the old path. Now old peers get a
   clean "please update" instead of a silent break.

**Not supported / hazards:**

- **Silent breaking changes.** Never change framing or field semantics without
  the two-phase dance — the failure mode is an invisible reconnect loop, not a
  message.
- **Control frames ≥ 32 KB or containing a NUL byte on the video channel.** The
  phone disambiguates JSON control vs. H.264 frames heuristically (`< 32 KB,
  starts with '{', no NUL`). A large or binary control message would be fed to
  the video decoder. A typed frame header is a future protocol item, unlocked
  only because this handshake exists.
- **Forcing the pre-handshake tail via the app.** Installs older than the first
  force-capable build have no lever — they are reachable only by the Mac's
  in-session `updateRequired` (if they connect to a new-enough Mac) or they
  simply stop working. Graceful degradation for them is mandatory _during the
  transition_, not a standing commitment.

## 7. Message flow _(planned)_

```mermaid
sequenceDiagram
    participant P as iPhone (receiver)
    participant M as Mac (sender)
    Note over P: On launch, independent of any Mac
    P->>P: fetch ios-version.json, decide force or nag or ok (#135)
    P-->>M: Bonjour TXT advertises id and pv
    M->>P: connect
    P->>M: hello (panel, id, pv)
    M->>M: iosPV = hello.pv or 1 if absent
    M->>P: welcome (pv = macPV, min = macMinPeer)
    alt iosPV below macMinPeer
        M->>P: updateRequired (target ios, store, message)
        Note over P: blocking Update iPhone screen
    else macPV below iosMinPeer
        Note over P: welcome.pv below iOS floor, show Update your Mac
    else compatible
        Note over P,M: stream, new features gated on peer pv
    end
    Note over P: no welcome ever arrives means old Mac, soft update Mac hint
```

## 8. Transition plan

1. **Now:** ship, in the _same_ iOS build — `pv` on the wire, `welcome`
   handling, `updateRequired` handling, and the remote-config check. Mac ships
   `pv` + `welcome` + `updateRequired` sender. **All floors stay at `1` /
   `hardMinimumVersion` stays `0.0.0` (dormant).** Nobody is forced yet; the goal
   is only to get the machinery into the field.
2. **Saturate:** watch per-version adoption. The levers do nothing until a
   capable build is widespread.
3. **Flip, when justified:** raise `ios-version.json`'s `hardMinimumVersion` to
   retire an ancient iOS base, and/or run a two-phase `minPeer` raise for a
   specific breaking change. Every transition/graceful shim lands with a removal
   ticket.

## 9. Open questions (need a decision)

- **`N`** — how many iOS releases back must the Mac support before we're allowed
  to drop a path? ("All v1" is the placeholder.)
- **Incompatible pair: refuse or degrade?** Recommendation: keep the link and
  degrade during the transition; only refuse-to-connect after a floor is
  deliberately raised.
- **"Update your Mac" severity on iOS** — blocking or soft? Recommendation: soft
  hint unless `macPV < iosMinPeer` (a real hard floor), then blocking.
