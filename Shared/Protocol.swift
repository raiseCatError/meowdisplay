// Compiled into BOTH the Mac and iOS targets (see project.yml `sources`).
// Keep the wire definitions independent of AppKit and UIKit.

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct TrackpadDisplayGeometry: Equatable, Identifiable, Sendable {
    let id: UInt32
    let bounds: CGRect
    let name: String?

    init(id: UInt32, bounds: CGRect, name: String? = nil) {
        self.id = id
        self.bounds = bounds
        self.name = name.flatMap { $0.isEmpty ? nil : String($0.prefix(128)) }
    }
}

/// Optional, leased geometry and cursor telemetry for Video Off.
enum TrackpadLayoutWire {
    static let welcomeFeature = "trackpadLayout"
    static let watch = "trackpadLayoutWatch"
    static let state = "trackpadLayoutState"
    static let displayLimit = 16
    static let sampleInterval: TimeInterval = 1.0 / 30

    struct Sample: Equatable, Sendable {
        let displays: [TrackpadDisplayGeometry]
        let cursor: CGPoint?
        var inWindow = false

        var message: [String: Any] {
            var message: [String: Any] = [
                "type": TrackpadLayoutWire.state,
                "displays": displays.map {
                    var display: [String: Any] = [
                        "id": Int($0.id), "x": Double($0.bounds.minX), "y": Double($0.bounds.minY),
                        "w": Double($0.bounds.width), "h": Double($0.bounds.height),
                    ]
                    if let name = $0.name { display["name"] = name }
                    return display
                },
            ]
            if inWindow { message[WorkspaceTrackpadWire.inputKey] = true }
            if let cursor { message["cursor"] = ["x": Double(cursor.x), "y": Double(cursor.y)] }
            return message
        }

        static func parse(_ message: [String: Any]) -> Self? {
            guard let records = message["displays"] as? [[String: Any]],
                  records.count <= TrackpadLayoutWire.displayLimit else { return nil }
            var displays: [TrackpadDisplayGeometry] = []
            var seen: Set<UInt32> = []
            for record in records {
                guard let raw = record["id"] as? Int, let id = UInt32(exactly: raw), id != 0,
                      seen.insert(id).inserted,
                      let origin = Self.point(record),
                      let width = record["w"] as? Double, width > 0, width <= 100_000,
                      let height = record["h"] as? Double, height > 0, height <= 100_000 else { return nil }
                displays.append(.init(id: id, bounds: CGRect(origin: origin, size: CGSize(width: width, height: height)),
                                      name: record["name"] as? String))
            }
            let cursor = (message["cursor"] as? [String: Any]).flatMap(Self.point)
                .flatMap { point in displays.contains(where: { $0.bounds.contains(point) }) ? point : nil }
            return Self(displays: displays, cursor: cursor, inWindow: message[WorkspaceTrackpadWire.inputKey] as? Bool == true)
        }

        private static func point(_ record: [String: Any]) -> CGPoint? {
            guard let x = record["x"] as? Double, let y = record["y"] as? Double,
                  abs(x) <= 1_000_000, abs(y) <= 1_000_000 else { return nil }
            return CGPoint(x: x, y: y)
        }
    }
}

/// A negotiated input and telemetry context for the receiver's local Window-mode Trackpad.
enum WorkspaceTrackpadWire {
    static let feature = "workspaceTrackpad"
    static let inputKey = "workspaceTrackpad"
    static let resumeWindowKey = "resumeWindow"
}

/// A distinct request ID keeps catalog replies out of the saved Window workspace.
enum TrackpadStagePeekWire {
    static let welcomeFeature = "trackpadStagePeek"
    // A receiver needs this capability before asking for Video Off metadata.
    static let textOnlyFeature = "trackpadPeekText"
    static let tokenKey = "trackpadStagePeek"

    static func token(in message: [String: Any]) -> UUID? {
        (message[tokenKey] as? String).flatMap(UUID.init(uuidString:))
    }
}

/// The wire-protocol contract between the two apps, decoupled from the app's
/// marketing version. See COMPATIBILITY.md.
///
/// Bumped only when the wire changes, not every release, so UI-only releases
/// never trigger a compatibility event. A peer that advertises no version is
/// protocol 1 — that's every install in the field that predates the handshake.
enum WireProtocol {
    /// The protocol version this build speaks.
    static let version = 23
    /// Apple Trackpad motion in Quartz points, with optional desktop-wide routing.
    static let trackpadPointsWireVersion = 23

    /// The pairing protocol's own version, decoupled from `version` (the
    /// media/streaming wire protocol above). Pairing and media evolve on
    /// independent schedules — never compare `pairingVersion`/
    /// `minPairingVersion` against `version`/`assumedWhenAbsent`, and never
    /// compare `version` against a pairing constant. Bumping this requires a
    /// new domain-separated ceremony in `Pairing.swift`, not just a number.
    ///
    /// v13: commit-then-reveal hello ceremony (`helloCommit` / `hello` /
    /// `helloReveal`) closes a SAS-grinding vulnerability in v12, where a
    /// malicious responder could see the initiator's real hello before
    /// choosing its own and bias the derived SAS. v12 peers are refused at
    /// the hello with "update required" — there is no v12 fallback.
    static let pairingVersion = 13

    /// Oldest pairing-protocol version this build will complete a ceremony
    /// with. Equal to `pairingVersion`: pairing fails closed on any mismatch,
    /// by design (see `pairingVersion`'s doc comment).
    static let minPairingVersion = 13

    /// Protocol version that introduced Apple Pencil / proximity wire messages.
    /// Peers below this get pencil input as legacy `touch` events.
    static let pencilWireVersion = 3

    /// Protocol version that introduced the `keyboard` message family (M4).
    /// A receiver MUST NOT surface keyboard input UI, and a sender MUST NOT
    /// expect keyboard messages, when the peer is below this version.
    static let keyboardWireVersion = 4

    /// Protocol version that introduced the `pointer` message family (M7):
    /// absolute/relative cursor movement decoupled from button state, click
    /// counts, and the right mouse button. A receiver MUST NOT send
    /// `pointer` messages, and MUST fall back to legacy `touch`
    /// click-drag semantics, when the peer is below this version.
    static let pointerWireVersion = 5

    /// Protocol version that introduced receiver control-tray preferences and
    /// explicit synthetic modifier transitions.
    static let receiverControlsWireVersion = 6

    /// Protocol version that introduced explicit, Mac-authoritative display
    /// mode state and receiver-originated mode-change requests.
    static let displayModeWireVersion = 7

    /// Protocol version that introduced Mac-authoritative, receiver-visible
    /// Allow Input state: the Mac pushes its current allow/deny gate on
    /// connect and whenever it changes, and a receiver can request a
    /// change. A receiver MUST NOT send `allowInputRequest`, and MUST NOT
    /// expect `allowInputState`, when the peer is below this version — the
    /// Mac's pre-existing local-only Allow Input toggle still enforces
    /// itself regardless, it just isn't mirrored to an old receiver.
    static let allowInputWireVersion = 8

    /// Protocol version that introduced a Mac-authoritative video-production
    /// toggle. Video state carries the retained stream geometry so a receiver
    /// can keep mapping input while capture and encoding are stopped.
    static let videoControlWireVersion = 9

    /// Protocol version that introduced continuous app-gesture lifecycle
    /// messages. The current Mac advertises the wire but reports native
    /// injection unavailable because public CGEvent/AppKit constructors do
    /// not expose cross-process magnify/rotate event payloads.
    static let nativeAppGestureWireVersion = 10

    /// Protocol version that introduced Mac system-audio capture: the
    /// `audioRequest`/`audioState` control messages and the binary audio
    /// media frame (section 5A). A receiver MUST NOT send `audioRequest`,
    /// and a sender MUST NOT emit audio media frames, when the peer is
    /// below this version — there is no legacy audio fallback, the feature
    /// simply stays off, exactly like `keyboard` below pv 4.
    static let audioWireVersion = 12

    /// Protocol version that introduced Mac-authoritative Mirror capture-source
    /// selection: `mirrorDisplayState` (Mac -> receiver: current Auto/Manual
    /// selection + display inventory) and `mirrorDisplayRequest` (receiver ->
    /// Mac: select Auto or a specific stable display UUID). A receiver MUST
    /// NOT send `mirrorDisplayRequest`, and MUST NOT expect
    /// `mirrorDisplayState`, when the peer is below this version — the Mac's
    /// own Settings picker still works regardless, it just isn't mirrored to
    /// an old receiver.
    static let mirrorDisplayWireVersion = 13

    /// Protocol version that introduced Mac-authoritative Extend display
    /// shape: `extendShapeState` (Mac -> receiver: confirmed active
    /// shape/Full-Display) and `extendShapeRequest` (receiver -> Mac: request
    /// a shape change). A receiver MUST NOT send `extendShapeRequest`, and
    /// MUST NOT expect `extendShapeState`, when the peer is below this
    /// version — the Mac keeps extending at its existing (pre-shape-picker)
    /// size regardless, exactly the same fallback shape as
    /// `mirrorDisplayWireVersion`.
    static let extendShapeWireVersion = 14

    /// Protocol version that introduced receiver-enforced maximum FPS:
    /// `maxFPSState` (Mac -> receiver: confirmed enforcement + limit, plus
    /// the encoder-safe ceiling for the current encode size) and
    /// `maxFPSRequest` (receiver -> Mac: request enforcement on/off + a
    /// limit). A receiver MUST NOT send `maxFPSRequest`, and MUST NOT
    /// expect `maxFPSState`, when the peer is below this version — the Mac
    /// still applies `EncoderCapability`'s encoder-safe ceiling regardless,
    /// exactly the same fallback shape as `extendShapeWireVersion`.
    static let maxFPSWireVersion = 15

    /// Protocol version that introduced Mac-authoritative Streaming Priority:
    /// `streamingPriorityState` (Mac -> receiver: confirmed auto/preferFPS/
    /// preferLatency selection, shown as Balanced/Smoothness/Latency) and `streamingPriorityRequest` (receiver ->
    /// Mac: request a different priority). A receiver MUST NOT send
    /// `streamingPriorityRequest`, and MUST NOT expect
    /// `streamingPriorityState`, when the peer is below this version — the
    /// Mac keeps using its own stored/default priority regardless, exactly
    /// the same fallback shape as `maxFPSWireVersion`.
    static let streamingPriorityWireVersion = 16

    /// Protocol version that introduced `mirrorUnavailable` (Mac ->
    /// receiver): sent when Mirror has no usable physical display (a
    /// headless/clamshell Mac) instead of failing the session immediately —
    /// the receiver may offer to switch to Extend via the EXISTING
    /// `displayModeRequest` message; there is no separate "accepted" reply,
    /// the confirmed mode still arrives back the normal way via
    /// `displayModeState`. A receiver MUST NOT expect `mirrorUnavailable`
    /// when the peer is below this version — the Mac falls back to its
    /// pre-existing clean, immediate Mirror failure instead of waiting on a
    /// prompt an older receiver cannot show.
    static let mirrorUnavailableWireVersion = 17

    /// Protocol version that introduced per-DEVICE-SESSION input consent:
    /// `allowInputState` gained an additive `state` field (`off`/
    /// `requesting`/`allowed`/`notAllowed`/`requestsDisabled` — see
    /// `SessionInputWireState`) alongside its pre-existing `allowed` bool,
    /// which keeps meaning exactly the same thing (effective input on/off)
    /// for every peer regardless of version. `allowInputRequest` itself is
    /// unchanged on the wire (`{type, allowed: Bool}`); only the MAC's
    /// behavior on receiving `allowed: true` changed, from an immediate
    /// Mac-wide grant to a per-session request that may show an owner
    /// prompt — this is strictly a NARROWING of what a request achieves, so
    /// it is safe to apply to every peer unconditionally, not gated on this
    /// version at all. A pre-18 receiver simply sees `allowInputState.
    /// allowed` flip to true later (once/if granted) instead of instantly,
    /// exactly like a slow reply; a pv 18+ receiver can additionally render
    /// "Requesting Control…"/"Control Declined"/"Control Not Available" from `state`.
    static let sessionScopedInputConsentWireVersion = 18

    /// Protocol version this build shipped HEVC/H.265 (Main, 8-bit) in, as
    /// an OPTIONAL second video codec alongside the universal H.264
    /// baseline. Historical/documentation marker ONLY — unlike most of the
    /// version constants above, codec capability is deliberately NOT gated
    /// by comparing a peer's overall `pv` against this constant. It follows
    /// the additive-FIELD pattern of `maxEncodeWide`/`maxFPS` instead: a
    /// peer's `hello.codecs` field, if present at all, IS the capability
    /// signal (understands codec negotiation and `streamCodecState`);
    /// absence of the field means H.264-only, regardless of `pv`. This
    /// matters because a peer can advertise a LOWER overall `pv` than its
    /// build's latest for reasons unrelated to codec support; gating HEVC on
    /// overall `pv` would make it unreachable for such a peer.
    /// `minPeer` stays at `1`
    /// on both sides; a peer that never sends `hello.codecs` keeps receiving
    /// H.264 exactly as before this feature existed.
    static let hevcCodecWireVersion = 19

    /// Protocol version that introduced Smart Touch (Experimental):
    /// `smartTouchProbe` (receiver -> Mac: classify the Accessibility
    /// element under a normalized point) and `smartTouchProbeResult`
    /// (Mac -> receiver: `scrollable` for that probe `id`). A receiver MUST
    /// NOT send `smartTouchProbe` when the peer is below this version —
    /// Smart Touch then simply stays off and Direct Touch behaves exactly
    /// as before.
    static let smartTouchWireVersion = 20

    /// Protocol version that introduced trusted-device session invitations:
    /// `sessionInvite` / `sessionInviteCancel` (Mac -> receiver) and
    /// `sessionInviteResponse` (receiver -> Mac). A Mac MUST NOT start capture
    /// for a pv 21+ receiver until it answers `accepted`; below this version
    /// no invitation is sent and the receiver applies its policy to the
    /// legacy sender itself (see `ReceiverSessionAdmission`).
    static let sessionInvitationWireVersion = 21

    /// Protocol version that introduced the optional QUIC transport (reliable
    /// Control/Video/Audio streams over pinned mutual-TLS QUIC, PROTOCOL.md
    /// §2.4). Additive: QUIC use is gated ONLY on the explicit authenticated
    /// `transports`/`qv` capability in hello/welcome, never on `pv` — a
    /// peer without it (every pv <= 21 peer) simply stays on TCP.
    static let quicTransportWireVersion = 22

    /// Oldest receiver `pv` whose `streamingProfileRequest` the Mac honors.
    /// Pinned at 21 — the value the check effectively required before pv 22
    /// — rather than tracking `version`, so the additive QUIC bump does not
    /// silently stop honoring pv 21 receivers' requests.
    static let streamingProfileRequestWireVersion = 21

    /// Oldest peer protocol version this build still supports. Stays at 1
    /// (support everything) until a deliberate two-phase breaking change
    /// raises it — raising this is what turns "peer too old" into a hard gate.
    static let minSupportedPeer = 1

    /// A peer that advertises no `pv` is defined as protocol 1.
    static let assumedWhenAbsent = 1
}

/// Control-message `type` strings introduced with the handshake. The pre-
/// existing types (`hello`, `ping`, `pong`, `touch`, …) stay inline for now to
/// keep this change additive and low-risk; unify later if we do a wider pass.
/// Window workspaces (PROTOCOL.md 6.10): the receiver's hello field `ws`
/// (its workspace version) and the Mac's welcome feature that turn them on.
enum WindowWorkspaceWire {
    /// The lowest `ws` that turns Window mode on (every receiver since 1.x sends at least this).
    static let version = 1
    /// `ws` 2: the receiver understands floating panes. Sent by Apple receivers since the
    /// floating-pane release; the Mac still accepts 1 exactly as before (Android 2.0 sends 1).
    static let floatVersion = 2
    static let helloField = "ws"
    static let welcomeFeature = "window"
    /// The Mac draws floating panes (`layer: "float"` tiles that may overlap, ordered by `z`).
    static let floatFeature = "windowFloat"
    /// The Mac leaves out a floating pane sent with `lift: true` (not drawn, not hit, its capture
    /// kept running) while the receiver draws it under the finger during a move or resize, so
    /// the float is never on screen twice. Without it the receiver never sends `lift`.
    static let floatLiftFeature = "floatLift"
    /// The Mac shows an Overview pane: a tile sent with `"overview": true` (no `window` or
    /// `display`) shows every Mac display in its arrangement, live, and moves the real cursor
    /// across them. Without it the receiver never sends one (an older Mac refuses it as `unavailable`).
    static let overviewPaneFeature = "overviewPane"
    static let restoreOffscreenFeature = "restoreOffscreenWindow"
    static let welcomeFeatureLimit = 20
    /// `displayModeRequest` / `displayModeState` value for Window mode.
    static let mode = "window"
}

/// Optional sharper still for one display in the full-screen Overview.
struct OverviewDisplayDetailRequest: Equatable, Sendable {
    static let sizes = [960, 1280, 1600]
    static let maxBase64 = 700_000
    struct Region: Equatable, Sendable {
        // Bucket a view's edges so small finger motions don't keep invalidating in-flight stills.
        static let units = 64
        let edges: [Int]  // left, top, right, bottom, from the display's own top-left

        init?(_ edges: [Int]) {
            guard edges.count == 4, edges.allSatisfy({ (0...Self.units).contains($0) }),
                  edges[0] < edges[2], edges[1] < edges[3] else { return nil }
            self.edges = edges
        }

        var unitRect: CGRect {
            let scale = CGFloat(Self.units)
            return CGRect(x: CGFloat(edges[0]) / scale, y: CGFloat(edges[1]) / scale,
                          width: CGFloat(edges[2] - edges[0]) / scale, height: CGFloat(edges[3] - edges[1]) / scale)
        }

        func rect(in display: CGRect) -> CGRect {
            let r = unitRect
            return CGRect(x: display.minX + r.minX * display.width, y: display.minY + r.minY * display.height,
                          width: r.width * display.width, height: r.height * display.height)
        }
    }

    let id: UInt32
    let maxSide: Int
    var region: Region? = nil

    var wire: [String: Any] {
        var message: [String: Any] = ["id": Int(id), "maxSide": maxSide]
        if let region { message["region"] = region.edges }
        return message
    }

    static func parse(_ value: Any?) -> Self? {
        guard let fields = value as? [String: Any], let rawID = fields["id"] as? Int,
              let id = UInt32(exactly: rawID), id != 0, let side = fields["maxSide"] as? Int,
              sizes.contains(side) else { return nil }
        let region = (fields["region"] as? [Int]).flatMap(Region.init)
        guard fields["region"] == nil || region != nil else { return nil }
        return Self(id: id, maxSide: side, region: region)
    }
}

/// Remote Finder (PROTOCOL.md 6.12): folders the Mac's owner approved for this device.
/// Offered only when the Mac lists `welcomeFeature`; every request also needs the owner's
/// grant on the Mac, and each write, upload or transfer needs that grant's capability.
enum RemoteFilesWire {
    static let welcomeFeature = "files"
    static let version = 1
}

/// Pane menu bar (PROTOCOL.md 6.13): the menus of the app a Window-mode pane shows, read and
/// pressed through Accessibility. Only for a session with control; never the Apple menu.
enum AppMenuWire {
    static let welcomeFeature = "menus"
}

/// Lock This Mac (PROTOCOL.md 6.16), in any display mode: the Mac shows macOS's own lock screen,
/// so its login password is needed to go on. Needs control. The Mac answers with what happened;
/// the device never assumes it worked.
enum LockMacWire {
    static let welcomeFeature = "lockMac"
    static let request = "lockMac"          // receiver -> Mac: {req}
    static let result = "lockMacResult"     // Mac -> receiver: {req, result}
}

/// What the Mac reports after `lockMac`.
enum LockMacResult: String, Sendable, CaseIterable {
    /// macOS shows the lock screen.
    case locked
    /// This device doesn't have control of the Mac.
    case control
    /// MeowDisplay isn't allowed to post keys (Accessibility).
    case accessibility
    /// The shortcut was posted but macOS didn't lock (the shortcut may be changed or off).
    case failed
}

/// Close Window from Stage Peek (PROTOCOL.md 6.10), in any display mode: presses one listed
/// window's own close button through Accessibility. Needs control; never quits the app.
enum WindowCloseWire {
    static let welcomeFeature = "windowClose"
}

/// The overview's display actions (PROTOCOL.md 6.10): Identify Displays shows a label on each
/// Mac screen; Move Cursor Here puts the Mac cursor in the middle of a listed display (needs
/// control). Sent only to a Mac that lists `DisplayArrangeWire.welcomeFeature` (one feature
/// entry for every display edit and action: a receiver reads at most 16 entries).
enum DisplayActionsWire {
    /// receiver -> Mac: `{}`.
    static let identify = "displayIdentify"
    /// receiver -> Mac: `{id}` (a display from the latest `windowCatalog`).
    static let moveCursor = "cursorToDisplay"
    /// receiver -> Mac: `{on}`. While the overview is open: send `overviewCursor`. Renewed by
    /// the receiver every `overviewCursorRenewSeconds`; the Mac stops after
    /// `overviewCursorWatchSeconds` without a renewal.
    static let overviewCursorWatch = "overviewCursorWatch"
    /// Mac -> receiver: `{x, y, d?}` the Mac cursor in global points (0.1 precision) and the
    /// listed display it is on (left out when on none).
    static let overviewCursor = "overviewCursor"
    static let overviewCursorWatchSeconds: Double = 120
    static let overviewCursorRenewSeconds: Double = 60
}

/// Exact key modifiers (PROTOCOL.md `keyboard`): a `press`, `down` or `up` marked
/// `exactModifiers: true` posts with exactly its own `modifiers`, never adding the ones this
/// device holds down with `modifierDown`. The arrow keypad's own ⇧ ⌥ ⌘ use it, so they never
/// mix with the tray's. Sent only to a Mac that lists `welcomeFeature`; without the field (an
/// older receiver, the Mac Receiver, Android) a key still carries every held modifier.
enum ExactKeyModifiersWire {
    static let welcomeFeature = "exactKeyModifiers"
    /// The additive `keyboard` field.
    static let field = "exactModifiers"

    /// A `keyboard` `press`/`down`/`up` message. `exactModifiers` adds the field; callers pass
    /// true only for a Mac that advertised `welcomeFeature`.
    static func keyMessage(action: String, usage: Int, modifiers: [String], isRepeat: Bool = false,
                           exactModifiers: Bool) -> [String: Any] {
        var message: [String: Any] = ["type": "keyboard", "action": action, "usage": usage, "modifiers": modifiers]
        if isRepeat { message["repeat"] = true }
        if exactModifiers { message[field] = true }
        return message
    }

    /// Whether a received `keyboard` message asks for exact modifiers. Anything but `true`
    /// (absent, malformed) keeps the default: held modifiers are added.
    static func isExact(_ message: [String: Any]) -> Bool {
        message[field] as? Bool == true
    }
}

/// What the Mac reports after `windowClose`.
enum WindowCloseResult: String, Sendable, CaseIterable {
    /// The window is gone.
    case closed
    /// The app asked first (unsaved changes): answer it on the Mac.
    case saveDialog
    /// The app kept the window open.
    case stillOpen
    /// Not the listed window any more (closed already, or the id was reused).
    case stale
    /// This session has no control (View Only).
    case control
    /// MeowDisplay needs Accessibility permission on the Mac.
    case accessibility
    /// The window has no close button.
    case noButton
    /// More than one window matched: nothing was pressed.
    case ambiguous

    /// The card can go: the window is closed (or was already gone).
    var removesCard: Bool { self == .closed || self == .stale }
}

/// Fill Window on Mac / Restore Previous Size on Mac (PROTOCOL.md 6.10): the only messages that
/// change the size of a real Mac window. Window mode only, needs control (re-checked on the Mac
/// right before it acts), and only ever sent from the pane's own explicit menu item: never from a
/// gesture, a resize, a float or Fullscreen on This Device. Not macOS full screen (no new Space).
enum WindowFrameWire {
    static let welcomeFeature = "windowFrame"
    static let request = "windowFrame"            // receiver -> Mac: {op, window, gen, req}
    static let result = "windowFrameResult"       // Mac -> receiver: {op, window, req, result, restorable}
    /// `workspaceState` tile key: true while the Mac can put that window back (Restore Previous Size).
    static let tileRestorable = "restore"

    static func requestMessage(_ op: WindowFrameOp, window: UInt32, generation: UInt64, req: Int) -> [String: Any] {
        ["type": request, "op": op.rawValue, "window": Int(window), "gen": Int(generation), "req": req]
    }

    static func resultMessage(_ op: WindowFrameOp, window: UInt32, req: Int?, result: WindowFrameResult, restorable: Bool) -> [String: Any] {
        var m: [String: Any] = ["type": Self.result, "op": op.rawValue, "window": Int(window), "result": result.rawValue,
                                "restorable": restorable]
        if let req { m["req"] = req }
        return m
    }
}

/// Display arrangement editing (PROTOCOL.md 6.10, Display arrangement): a receiver proposes new
/// origins for the Mac's displays; the Mac checks them against its current displays, asks its
/// owner on the Mac, applies them for this login session only, and makes them permanent only when
/// the receiver says Keep within `revertSeconds`. Anything else puts the old arrangement back.
/// Offered only when the Mac lists `welcomeFeature`; every request needs control.
enum DisplayArrangeWire {
    static let welcomeFeature = "displayArrange"
    /// How long the Mac's owner has to answer the Mac's prompt before it counts as Don't Allow.
    static let confirmSeconds = 60
    /// How long an applied arrangement waits for `displayArrangeKeep` before it is reverted.
    static let revertSeconds = 15
    /// Most entries in `origins` or `base` (as many displays as the overview keeps).
    static let maxDisplays = 16
}

/// `displayArrangeState` `state` values.
enum DisplayArrangeState: String, Sendable, CaseIterable {
    /// The Mac's owner is being asked on the Mac.
    case awaitingMacConfirm
    /// Applied for this login session; reverted after `revertIn` seconds without Keep.
    case applied
    /// Made permanent after Keep.
    case kept
    /// The previous arrangement is back (Revert, the timer, control ending or the session ending).
    case reverted
    /// Nothing was changed (`reason`: control, busy, stale, invalid request, the owner said no...).
    case denied
    /// macOS didn't take the arrangement exactly (or reported an error); nothing stays changed.
    case failed

    /// True once the request is over: nothing more comes for its `req`.
    var isFinal: Bool { self != .awaitingMacConfirm && self != .applied }
}

/// `reason` values of `displayArrangeState` (besides `DisplayArrangementProblem.wireReason`).
enum DisplayArrangeReason {
    static let control = "control"
    static let busy = "busy"
    static let stale = "stale"
    static let malformed = "malformed"
    static let declined = "declined"
    static let timeout = "timeout"
    static let unavailable = "unavailable"
    static let requested = "requested"
    static let sessionEnded = "sessionEnded"
    static let displaysChanged = "displaysChanged"
    static let notApplied = "notApplied"
    static let configurationError = "configurationError"
}

enum WindowFrameOp: String, Sendable, CaseIterable {
    /// Fill the usable area of the window's current display (below the menu bar, clear of the Dock).
    case fill
    /// Put back the frame the window had before the last Fill.
    case restore
}

/// One `windowFrame` request as the Mac reads it (bounded, defensive).
struct WindowFrameRequest: Equatable, Sendable {
    var op: WindowFrameOp
    var windowID: UInt32
    var generation: UInt64
    var req: Int?

    static func parse(_ obj: [String: Any]) -> WindowFrameRequest? {
        guard let op = (obj["op"] as? String).flatMap(WindowFrameOp.init(rawValue:)),
              let window = (obj["window"] as? Int).flatMap({ UInt32(exactly: $0) }),
              let gen = (obj["gen"] as? Int).flatMap({ UInt64(exactly: $0) }) else { return nil }
        return WindowFrameRequest(op: op, windowID: window, generation: gen, req: obj["req"] as? Int)
    }
}

/// What the Mac reports after `windowFrame`. Only the first four changed (or confirmed) the window.
enum WindowFrameResult: String, Sendable, CaseIterable {
    /// The window now fills its display's usable area (verified).
    case filled
    /// The window was resized, but the app kept it within its own minimum/maximum size (verified;
    /// Restore puts it back).
    case limited
    /// It already filled that area: nothing was moved.
    case alreadyFilled
    /// The window is back at the frame it had before Fill (verified).
    case restored
    /// The Mac has no earlier size for this window (never filled from here, or already restored).
    case nothingToRestore
    /// The window was moved or resized on the Mac since Fill: nothing was moved, and the old size
    /// is forgotten.
    case changed
    /// The display the window was on before Fill isn't connected now: nothing was moved.
    case displayChanged
    /// Not the listed window any more (closed, reopened, or the id was reused).
    case stale
    /// More than one window matched: nothing was moved.
    case ambiguous
    /// The app doesn't let this window be resized.
    case notResizable
    /// The window is in macOS full screen: leave full screen on the Mac first.
    case fullScreen
    /// Minimized, hidden or on another Space.
    case offscreen
    /// In Stage Manager's side strip.
    case stageStrip
    /// Mission Control is open on the Mac.
    case missionControl
    /// The Mac is asking for its password to remove the Privacy Shield.
    case privacyShield
    /// This device doesn't have control of the Mac.
    case control
    /// MeowDisplay needs Accessibility permission on the Mac.
    case accessibility
    /// The Mac tried, but the window didn't end up where it should.
    case failed

    var succeeded: Bool { self == .filled || self == .limited || self == .alreadyFilled || self == .restored }
}

/// One `windowFrameResult` as a receiver reads it.
struct WindowFrameReply: Equatable, Sendable {
    var op: WindowFrameOp
    var windowID: UInt32
    var req: Int?
    var result: WindowFrameResult
    var restorable: Bool

    static func parse(_ obj: [String: Any]) -> WindowFrameReply? {
        guard let op = (obj["op"] as? String).flatMap(WindowFrameOp.init(rawValue:)),
              let window = (obj["window"] as? Int).flatMap({ UInt32(exactly: $0) }),
              let result = (obj["result"] as? String).map({ String($0.prefix(32)) }).flatMap(WindowFrameResult.init(rawValue:))
        else { return nil }
        return WindowFrameReply(op: op, windowID: window, req: obj["req"] as? Int, result: result,
                                restorable: obj["restorable"] as? Bool ?? false)
    }
}

enum WireMessage {
    static let welcome = "welcome"                  // Mac -> phone: Mac's pv + min supported
    static let updateRequired = "updateRequired"    // Mac -> phone: peer is below the Mac's floor
    static let sleeping = "sleeping"                // phone -> Mac: device locked, reconnect on wake
    static let closing = "closing"                  // phone -> Mac: app quit, end the session for good
    static let receiverUI = "receiverUI"             // Mac -> receiver: receiver-local UI preferences
    static let inputReset = "inputReset"             // Mac -> receiver: clear local modifier state
    static let displayModeRequest = "displayModeRequest" // receiver -> Mac: request Mirror/Extend
    static let displayModeState = "displayModeState" // Mac -> receiver: confirmed actual mode
    // Window workspaces (PROTOCOL.md 6.10). Additive: only exchanged when the
    // receiver's hello carries `ws` and the Mac's welcome lists "window".
    static let windowCatalogRequest = "windowCatalogRequest"   // receiver -> Mac: list shareable windows
    static let windowCatalog = "windowCatalog"                 // Mac -> receiver: windows + running apps
    static let windowThumbnailRequest = "windowThumbnailRequest" // receiver -> Mac: stills while the picker is open
    static let windowThumbnail = "windowThumbnail"             // Mac -> receiver: one window's JPEG still
    static let appIcon = "appIcon"                             // Mac -> receiver: one app's PNG icon
    static let workspaceRequest = "workspaceRequest"           // receiver -> Mac: tiles (rect, window, rotation, fit)
    static let workspaceFocus = "workspaceFocus"               // receiver -> Mac: the tile keyboard input goes to
    static let workspaceState = "workspaceState"               // Mac -> receiver: accepted tiles, states, focus
    static let workspaceView = "workspaceView"                 // Mac -> receiver: {tiles: {id: view epoch}} once a frame with that view went out
    static let workspaceRetry = "workspaceRetry"               // receiver -> Mac: {tile}: start that pane's capture again now
    static let workspaceBackdropRequest = "workspaceBackdropRequest" // receiver -> Mac: {tile, max, req}: the pane's whole source as a still
    static let workspaceBackdrop = "workspaceBackdrop"         // Mac -> receiver: {tile, window, gen, jpeg, req, stale}
    static let windowAction = "windowAction"                   // receiver -> Mac: activate / launch / close (needs control)
    static let appCatalogRequest = "appCatalogRequest"         // receiver -> Mac: every launchable app (any display mode)
    static let appCatalog = "appCatalog"                       // Mac -> receiver: {rev, apps|same}
    static let appLaunch = "appLaunch"                         // receiver -> Mac: open an app without activating it (needs control)
    static let appLaunchResult = "appLaunchResult"             // Mac -> receiver: {bundle, ok}
    static let windowClose = "windowClose"                     // receiver -> Mac: {window, gen, req}: close one listed window (control)
    static let windowCloseResult = "windowCloseResult"         // Mac -> receiver: {window, req, result}
    // Fill Window on Mac / Restore Previous Size on Mac: `WindowFrameWire.request` / `.result` (control, Window mode).
    static let displayThumbnail = "displayThumbnail"           // Mac -> receiver: one display's still
    // Display arrangement editing (PROTOCOL.md 6.10): only with the Mac's `displayArrange` feature.
    static let displayArrangeRequest = "displayArrangeRequest" // receiver -> Mac: {req, origins, base} (control)
    static let displayArrangeState = "displayArrangeState"     // Mac -> receiver: {req, state, reason?, revertIn?}
    static let displayArrangeKeep = "displayArrangeKeep"       // receiver -> Mac: {req}: keep the applied arrangement
    static let displayArrangeRevert = "displayArrangeRevert"   // receiver -> Mac: {req}: put the old one back now
    static let filesRequest = "filesRequest"                   // receiver -> Mac: Remote Finder (state/list/search/preview/open)
    static let files = "files"                                 // Mac -> receiver: its answer (or a pushed state)
    static let menuRequest = "menuRequest"                     // receiver -> Mac: a pane's app menus, one level (control)
    static let menu = "menu"                                   // Mac -> receiver: that level's items
    static let menuPress = "menuPress"                         // receiver -> Mac: press one menu item (control)
    static let menuResult = "menuResult"                       // Mac -> receiver: whether it was pressed
    static let allowInputRequest = "allowInputRequest" // receiver -> Mac: request Allow Input on/off
    static let allowInputState = "allowInputState"   // Mac -> receiver: confirmed Allow Input state
    static let videoRequest = "videoRequest"         // receiver -> Mac: request video production on/off
    static let preserveCaptureMode = "preserveCaptureMode" // welcome feature and optional videoRequest field
    static let scrollAtCursor = "scrollAtCursor"     // welcome feature and optional scroll field
    static let videoState = "videoState"             // Mac -> receiver: confirmed state + retained geometry
    static let nativeAppGesture = "nativeAppGesture" // receiver -> Mac: continuous magnify/rotate lifecycle
    static let audioRequest = "audioRequest"         // receiver -> Mac: request system-audio capture on/off
    static let audioState = "audioState"             // Mac -> receiver: confirmed audio production state
    static let unpair = "unpair"
    // Mac -> receiver: LAN wake-on-LAN hint (MAC/interface/broadcast) for
    // this Mac, opportunistically re-sent on every hello like `welcome`.
    // Purely informational — a receiver on an older build ignores it, and
    // it never grants or implies trust (see `WakeMetadata`).
    static let wakeInfo = "wakeInfo"
    // receiver -> Mac (DEBUG-only manual diagnostic): ask the Mac to call
    // IOPMAssertionDeclareUserActivity. Only ever handled if it arrives on
    // the existing authenticated/pinned session — there is no separate
    // unauthenticated channel for it.
    static let promoteInteractiveWake = "promoteInteractiveWake"
    // Mac -> receiver: result of the above.
    static let promoteInteractiveWakeResult = "promoteInteractiveWakeResult"
    // Mac -> receiver: current Mirror capture-source selection (Auto/Manual +
    // stable UUID) plus the Mac's current display inventory. Re-sent on every
    // hello (same pattern as `wakeInfo`/`displayModeState`) and whenever the
    // selection or display topology changes.
    static let mirrorDisplayState = "mirrorDisplayState"
    // receiver -> Mac: select Auto (absent/null `selectedUUID`) or a specific
    // stable display UUID as the Mirror capture source. Only ever honored
    // over the existing authenticated session — see `mirrorDisplayWireVersion`.
    static let mirrorDisplayRequest = "mirrorDisplayRequest"
    static let streamingProfileRequest = "streamingProfileRequest"
    static let streamingProfileState = "streamingProfileState"
    // receiver -> Mac: request an Extend display shape change (`shape`,
    // `useFullDisplay`) — see `ExtendDisplayShapePreference`.
    static let extendShapeRequest = "extendShapeRequest"
    // Mac -> receiver: confirmed active Extend shape. Re-sent on every
    // successful capture start (same pattern as `displayModeState`) so the
    // receiver never infers shape from stream dimensions.
    static let extendShapeState = "extendShapeState"
    // receiver -> Mac: request receiver-enforced max-FPS enforcement on/off
    // + a limit (`enabled`, `maxFPS`) — see `ReceiverMaxFPSPreference`. Only
    // ever honored over the existing authenticated session — see
    // `maxFPSWireVersion`.
    static let maxFPSRequest = "maxFPSRequest"
    // Mac -> receiver: confirmed max-FPS enforcement state, plus diagnostic
    // ceilings (`encoderSafeFPS`, `effectiveFPS`) so a receiver can show
    // PART 5's limitation text without recomputing `EncoderCapability`
    // itself. Re-sent on every successful capture start (same pattern as
    // `extendShapeState`) so the receiver never infers it from stream
    // dimensions alone.
    static let maxFPSState = "maxFPSState"
    // receiver -> Mac: request a Streaming Priority change (`priority`) —
    // see `StreamingPriority`. Only ever honored over the existing
    // authenticated session — see `streamingPriorityWireVersion`.
    static let streamingPriorityRequest = "streamingPriorityRequest"
    // Mac -> receiver: confirmed active Streaming Priority. Re-sent on every
    // hello (same pattern as `streamingProfileState`) so the receiver never
    // infers it from stream behavior alone.
    static let streamingPriorityState = "streamingPriorityState"
    // Mac -> receiver: Mirror has no usable physical display (headless) —
    // offer the receiver a chance to switch to Extend via the EXISTING
    // `displayModeRequest` message rather than failing the session
    // immediately. `reason` is diagnostic only (currently always
    // "noUsablePhysicalDisplay"). See `mirrorUnavailableWireVersion`.
    static let mirrorUnavailable = "mirrorUnavailable"
    // Mac -> receiver: the confirmed codec ("h264" or "hevc") the in-flight
    // (or about-to-start) video stream actually uses — see
    // `WireProtocol.hevcCodecWireVersion`. Re-sent on every successful
    // capture start and on every codec change (same pattern as
    // `extendShapeState`/`maxFPSState`) so a receiver never infers codec
    // from stream bytes. Sent to any receiver whose `hello` included a
    // `codecs` field at all (that field's presence, not overall `pv`, is
    // the capability signal — see `hevcCodecWireVersion`'s doc comment); a
    // receiver that never sent `codecs` never receives this and correctly
    // assumes H.264, the only codec it can ever be sent.
    static let streamCodecState = "streamCodecState"
    // receiver -> Mac: Smart Touch (Experimental) probe — `id`, normalized
    // `x`/`y`. See `smartTouchWireVersion`.
    static let smartTouchProbe = "smartTouchProbe"
    // Mac -> receiver: `id` echoed back plus `scrollable` and (additive)
    // `windowDrag` — a title bar / empty toolbar hit. Any failure (no
    // Accessibility permission, no element, timeout) answers false.
    static let smartTouchProbeResult = "smartTouchProbeResult"
    // Mac -> receiver: session invitation (`id`, `initiator`, `intent`,
    // `mode`, `awaitingSender`) — see `SessionInvitation`.
    static let sessionInvite = "sessionInvite"
    // receiver -> Mac: `id` + `result` — see `SessionInvitationResponse`.
    static let sessionInviteResponse = "sessionInviteResponse"
    // Mac -> receiver: `id` — the Mac withdrew or declined this invitation.
    static let sessionInviteCancel = "sessionInviteCancel"
    // receiver -> Mac: `open` — the on-screen keyboard opened or closed. Only
    // sent to a Mac whose welcome `features` list `TextCaretWire.welcomeFeature`.
    static let keyboardState = "keyboardState"
    // Mac -> receiver: the focused text caret's rectangle, normalized to the
    // streamed display (`v` 0 = none) — see `TextCaretWire`. Additive; an
    // older receiver ignores the unknown type.
    static let textCaret = "textCaret"
}

enum WireCrypto {
    static let tlsPort: UInt16 = 9001
    static let pairingPort: UInt16 = 9002
    /// Mac-side pairing listener that exists only while the user has
    /// explicitly opened "Pair over Remote" (see `RemotePairingWindow`).
    /// Same pairing protocol as `pairingPort`; reachability only, never trust.
    static let remotePairingPort: UInt16 = 9004
    /// Mac-side pinned-mutual-TLS listener a paired peer "knocks" on to
    /// request that the Mac dial it back — see `RemoteConnectRequestPolicy`
    /// and `SenderController.handleRemoteConnectRequest`. Establishing this
    /// connection as an already-pinned peer is the request; its one frame
    /// only says whether a user asked (`RemoteConnectRequestIntent`), and
    /// its absence means automatic.
    static let remoteRequestPort: UInt16 = 9003
    /// Only the embedded Mac node offers this port. Older nodes have no availability service.
    static let availabilityPort: UInt16 = 9005
    static let maxPairingFrameBytes = 64 * 1024
    static let identityKeychainLabel = "com.opendisplay.identity.v1"
    static let pinKeychainService = "com.opendisplay.trust.v1"
    static let installIDAccount = "installID"
    static let fingerprintHKDFSalt = Data("OpenDisplay-TLS-Pairing-v1".utf8)
    static let fingerprintHKDFInfo = Data("fingerprint".utf8)
}

enum NativeAppGestureKind: String, Codable, CaseIterable, Hashable {
    case magnify
    case rotate
}

enum NativeAppGesturePhase: String, Codable, CaseIterable {
    case began
    case changed
    case ended
    case cancelled
}

struct NativeAppGestureUpdate: Equatable {
    let kind: NativeAppGestureKind
    let phase: NativeAppGesturePhase
    let delta: Double

    init?(message: [String: Any]) {
        guard message["type"] as? String == WireMessage.nativeAppGesture,
              let rawKind = message["kind"] as? String,
              let kind = NativeAppGestureKind(rawValue: rawKind),
              let rawPhase = message["phase"] as? String,
              let phase = NativeAppGesturePhase(rawValue: rawPhase),
              let number = message["delta"] as? NSNumber,
              number.doubleValue.isFinite else { return nil }
        self.kind = kind
        self.phase = phase
        delta = number.doubleValue
    }
}

/// Pure lifecycle validation shared by the Mac handler and hostless tests.
/// Changed/end packets without a matching begin are safely ignored.
struct NativeAppGestureSessionState: Equatable {
    private(set) var active: Set<NativeAppGestureKind> = []

    mutating func accept(_ update: NativeAppGestureUpdate) -> Bool {
        switch update.phase {
        case .began:
            return active.insert(update.kind).inserted
        case .changed:
            return active.contains(update.kind)
        case .ended, .cancelled:
            return active.remove(update.kind) != nil
        }
    }

    mutating func cancelAll() { active.removeAll() }
}

/// Wire values for `allowInputState`'s additive `state` field (pv 18+) — see
/// `WireProtocol.sessionScopedInputConsentWireVersion`. A pre-18 receiver
/// never reads this field and only ever sees the unchanged `allowed` bool,
/// which stays a correct summary of every one of these: only `.allowed` is
/// ever sent with `allowed: true`, every other case sends `allowed: false`.
enum SessionInputWireState: String, Equatable, Sendable {
    /// No session grant, no pending request.
    case off
    /// A control-request prompt is up on the Mac, awaiting the owner.
    case requesting
    /// This session currently has effective input.
    case allowed
    /// The Mac owner said Not Now, or the prompt timed out.
    case notAllowed
    /// This peer's persisted policy is Never Allow Requests — the receiver
    /// should stop offering to retry immediately.
    case requestsDisabled

    var receiverDisplayText: String {
        switch self {
        case .off: return String(localized: "Off")
        case .requesting: return String(localized: "Requesting Control…")
        case .allowed: return String(localized: "Control Allowed")
        case .notAllowed: return String(localized: "Control Declined")
        case .requestsDisabled: return String(localized: "Control Not Available")
        }
    }
}

enum ReceiverDisplayMode: String, Codable, CaseIterable, Identifiable {
    case mirror
    case extend

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mirror: return String(localized: "Mirror", comment: "Display mode: duplicate the Mac's screen onto the device.")
        case .extend: return String(localized: "Extend", comment: "Display mode: add the device as a second, separate screen (not the verb \"to extend\").")
        }
    }
}

/// Receiver-side request bookkeeping. The Mac's state message always wins;
/// the boolean return from `confirm` identifies the single successful reply
/// that should produce user feedback.
struct DisplayModeRequestState: Equatable {
    private(set) var confirmedMode: ReceiverDisplayMode?
    private(set) var pendingMode: ReceiverDisplayMode?
    /// Bumped for every accepted request so a late expiry can only retire the
    /// request it was armed for, never a newer one.
    private(set) var pendingGeneration = 0

    /// `leavingWindow`: this device shows Window view now. The Mac's "window" state never
    /// replaces `confirmedMode` (it isn't a `ReceiverDisplayMode`), so the Mirror or Extend
    /// confirmed before Window view is still recorded; asking for that mode again is then a real
    /// change on the Mac (it switches out of Window view) and must be sent, not refused.
    mutating func request(_ mode: ReceiverDisplayMode, leavingWindow: Bool = false) -> Bool {
        guard pendingMode == nil, leavingWindow || mode != confirmedMode else { return false }
        pendingMode = mode
        pendingGeneration &+= 1
        return true
    }

    mutating func confirm(_ mode: ReceiverDisplayMode) -> Bool {
        let confirmsReceiverRequest = pendingMode == mode
        confirmedMode = mode
        pendingMode = nil
        return confirmsReceiverRequest
    }

    /// Retires a request the Mac never answered (its transition failed, or the
    /// reply was lost). The last confirmed mode — the real one — is kept.
    mutating func expirePending(generation: Int) -> Bool {
        guard pendingMode != nil, pendingGeneration == generation else { return false }
        pendingMode = nil
        return true
    }

    /// Session teardown. Nothing about the Mac's mode is known across a
    /// deliberate session reset, and no stale request may outlive it.
    mutating func reset() {
        confirmedMode = nil
        pendingMode = nil
    }
}

struct VideoStateUpdate: Equatable {
    let enabled: Bool
    let width: Int?
    let height: Int?

    init(enabled: Bool, width: Int?, height: Int?) {
        self.enabled = enabled
        self.width = width
        self.height = height
    }

    init?(message: [String: Any]) {
        guard message["type"] as? String == WireMessage.videoState,
              let enabled = message["enabled"] as? Bool else { return nil }
        self.enabled = enabled
        if let width = message["width"] as? Int,
           let height = message["height"] as? Int,
           width > 0, height > 0 {
            self.width = width
            self.height = height
        } else {
            width = nil
            height = nil
        }
    }
}


struct AudioStateUpdate: Equatable {
    let enabled: Bool

    init(enabled: Bool) {
        self.enabled = enabled
    }

    init?(message: [String: Any]) {
        guard message["type"] as? String == WireMessage.audioState,
              let enabled = message["enabled"] as? Bool else { return nil }
        self.enabled = enabled
    }
}

/// One entry in the Mac's Mirror display inventory, wire shape only — never
/// a `CGDirectDisplayID` (see `MirrorDisplayIdentity`). `uuid` is the same
/// stable identity the Mac's own Settings picker persists, so a receiver
/// selection and the Mac's canonical `mirrorDisplayUUID` always speak the
/// same identity.
struct MirrorDisplayEntry: Equatable {
    let uuid: String
    let name: String
    let isMain: Bool
    let logicalWidth: Int
    let logicalHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let likelyVirtual: Bool
    /// Live ID shared with the Window catalog. The UUID is still the persisted choice.
    let displayID: UInt32?

    init(uuid: String, name: String, isMain: Bool, logicalWidth: Int, logicalHeight: Int,
        pixelWidth: Int, pixelHeight: Int, likelyVirtual: Bool, displayID: UInt32? = nil) {
        self.uuid = uuid
        self.name = name
        self.isMain = isMain
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.likelyVirtual = likelyVirtual
        self.displayID = displayID
    }

    init?(entry: [String: Any]) {
        guard let uuid = entry["uuid"] as? String, !uuid.isEmpty,
              let name = entry["name"] as? String else { return nil }
        self.uuid = uuid
        self.name = name
        isMain = entry["isMain"] as? Bool ?? false
        logicalWidth = entry["logicalWidth"] as? Int ?? 0
        logicalHeight = entry["logicalHeight"] as? Int ?? 0
        pixelWidth = entry["pixelWidth"] as? Int ?? 0
        pixelHeight = entry["pixelHeight"] as? Int ?? 0
        likelyVirtual = entry["likelyVirtual"] as? Bool ?? false
        displayID = (entry["displayID"] as? Int).flatMap(UInt32.init(exactly:))
    }
}

/// Mac -> receiver Mirror capture-source report. `selectedUUID == nil` means
/// Auto — the same nil-means-automatic semantic the Mac's own
/// `mirrorDisplayUUID` already uses, never a separate boolean (see
/// `MirrorDisplaySelection.swift`).
struct MirrorDisplayStateUpdate: Equatable {
    let selectedUUID: String?
    let displays: [MirrorDisplayEntry]

    init(selectedUUID: String?, displays: [MirrorDisplayEntry]) {
        self.selectedUUID = selectedUUID
        self.displays = displays
    }

    init?(message: [String: Any]) {
        guard message["type"] as? String == WireMessage.mirrorDisplayState else { return nil }
        selectedUUID = message["selectedUUID"] as? String
        // Element-wise, not `as? [[String: Any]]` on the whole array: a
        // single malformed entry from a newer/buggy peer must only drop
        // that entry, never silently empty the whole inventory.
        let rawDisplays = message["displays"] as? [Any] ?? []
        displays = rawDisplays.compactMap { ($0 as? [String: Any]).flatMap(MirrorDisplayEntry.init) }
    }
}

/// Mac -> receiver `maxFPSState` (PART 4/5/9): the confirmed enforcement
/// preference plus enough of `StreamingFPSPolicy`'s last calculation for the
/// receiver to render PART 5's limitation text without re-deriving
/// `EncoderCapability` itself (which would need the encode dimensions the
/// receiver never sees). `reason` is `StreamingFPSPolicy.LimitReason.rawValue`.
struct MaxFPSStateUpdate: Equatable {
    let preference: ReceiverMaxFPSPreference
    let availableTiers: [Int]
    let encoderSafeFPS: Int
    let requestedFPS: Int
    let effectiveFPS: Int
    let reason: String

    init(preference: ReceiverMaxFPSPreference, availableTiers: [Int], encoderSafeFPS: Int,
         requestedFPS: Int, effectiveFPS: Int, reason: String) {
        self.preference = preference
        self.availableTiers = availableTiers
        self.encoderSafeFPS = encoderSafeFPS
        self.requestedFPS = requestedFPS
        self.effectiveFPS = effectiveFPS
        self.reason = reason
    }

    init?(message: [String: Any]) {
        guard message["type"] as? String == WireMessage.maxFPSState,
              let enabled = message["enabled"] as? Bool,
              let maxFPS = message["maxFPS"] as? Int, maxFPS > 0,
              let encoderSafeFPS = message["encoderSafeFPS"] as? Int,
              let requestedFPS = message["requestedFPS"] as? Int,
              let effectiveFPS = message["effectiveFPS"] as? Int,
              let reason = message["reason"] as? String else { return nil }
        preference = ReceiverMaxFPSPreference(enabled: enabled, maxFPS: maxFPS)
        availableTiers = (message["availableTiers"] as? [Int]) ?? EncoderCapability.supportedFPSTiers
        self.encoderSafeFPS = encoderSafeFPS
        self.requestedFPS = requestedFPS
        self.effectiveFPS = effectiveFPS
        self.reason = reason
    }

    var wireFields: [String: Any] {
        var fields = preference.wireFields
        fields["availableTiers"] = availableTiers
        fields["encoderSafeFPS"] = encoderSafeFPS
        fields["requestedFPS"] = requestedFPS
        fields["effectiveFPS"] = effectiveFPS
        fields["reason"] = reason
        return fields
    }
}

/// Mac -> receiver `streamCodecState` (HEVC milestone): the confirmed codec
/// of the in-flight/about-to-start video stream, plus a diagnostic `reason`
/// (a `CodecSelectionPolicy.Reason.rawValue`) so a receiver's diagnostics can
/// show WHY without re-deriving the policy itself. See
/// `WireProtocol.hevcCodecWireVersion`.
struct StreamCodecStateUpdate: Equatable {
    let codec: StreamCodec
    let reason: String

    init(codec: StreamCodec, reason: String) {
        self.codec = codec
        self.reason = reason
    }

    init?(message: [String: Any]) {
        guard message["type"] as? String == WireMessage.streamCodecState,
              let rawCodec = message["codec"] as? String,
              let codec = StreamCodec(rawValue: rawCodec) else { return nil }
        self.codec = codec
        reason = message["reason"] as? String ?? ""
    }

    var wireFields: [String: Any] {
        ["type": WireMessage.streamCodecState, "codec": codec.wireValue, "reason": reason]
    }
}
