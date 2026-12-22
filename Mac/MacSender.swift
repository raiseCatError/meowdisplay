// MacSender — captures a display, H.264-encodes it, streams it to the phone.
//
// Milestone 1 (mirror):  capture the main display.
// Milestone 2 (extend):  create a CGVirtualDisplay sized to the phone panel
//                        (announced by the phone in a "hello" message) and
//                        capture that — macOS gains a true second monitor.
//
// Pipeline:  ScreenCaptureKit -> VideoToolbox (H.264) -> framed TCP
// Roles: the PHONE listens, the MAC connects (required for usbmux/USB).
//
// Wire protocol, Mac -> phone:   [4-byte big-endian length][Annex B payload]
//   (keyframes prefixed with SPS+PPS, NALUs delimited by 00 00 00 01)
// Wire protocol, phone -> Mac:   [4-byte big-endian length][JSON message]
//   e.g. {"type":"hello","pixelsWide":2556,"pixelsHigh":1179,"scale":3}

@preconcurrency import ScreenCaptureKit
import os
import VideoToolbox
import Network
import CryptoKit
import Security
import CoreMedia
import AppKit

/// Capture-resolution / bitrate trade-off. The virtual display always runs at
/// native size — only the captured/encoded stream is scaled, so lower presets
/// cut encode, transmit, and decode time at the cost of sharpness.
enum StreamQuality: String, CaseIterable {
    case best, balanced, fast

    var scale: Double {
        switch self {
        case .best: return 1.0
        case .balanced: return 0.75
        case .fast: return 0.5
        }
    }

    var bitrate: Int {
        switch self {
        case .best: return 18_000_000
        case .balanced: return 10_000_000
        case .fast: return 6_000_000
        }
    }

    var label: String {
        switch self {
        case .best: return String(localized: "Best (native)")
        case .balanced: return String(localized: "Balanced (75%)")
        case .fast: return String(localized: "Fast (50%)")
        }
    }

    var explanation: String {
        switch self {
        case .best: return String(localized: "Pixel-perfect at the device's native resolution. Highest bandwidth and latency.")
        case .balanced: return String(localized: "75% capture resolution — noticeably lower latency, slight softness.")
        case .fast: return String(localized: "Half resolution — lowest latency and bandwidth, visibly softer. Good for Wi-Fi.")
        }
    }

    /// Automatic/Custom streaming settings milestone: `StreamQuality` is
    /// Mac-app-only (see `StreamingModePolicy`'s doc comment for why its
    /// Shared siblings' equivalent lives there instead), so its own
    /// Automatic default — matching today's pre-milestone default — lives
    /// here rather than in `StreamingModePolicy`.
    static let automatic = StreamQuality.best

    static func effective(mode: StreamingMode, stored: StreamQuality) -> StreamQuality {
        mode == .custom ? stored : automatic
    }
}

struct PhoneInfo: Decodable {
    let pixelsWide: Int   // landscape-oriented (long edge)
    let pixelsHigh: Int
    let scale: Double
    let device: String?   // "iPad" / "iPhone" (older receivers omit it)
    let id: String?       // per-install identity (older receivers omit it) —
                          // lets the controller match the same physical device
                          // across USB and WiFi
    let pv: Int?          // receiver protocol version (issue #132); absent on
                          // every pre-handshake install → treat as protocol 1
    let pp: Int?          // pairing-protocol-version hint (unauthenticated,
                          // separate from `pv`/media version — see
                          // `WireProtocol.pairingVersion`'s doc comment).
                          // Early UX only; the in-band v13 ceremony is the
                          // real pairing-compatibility decision and fails
                          // closed regardless of this field.
    /// pv 21: the display mode a receiver asked for with its own Connect
    /// request. Authenticated (inside the pinned session) but only a
    /// preference — the Mac decides.
    let requestedMode: String?
    /// Window workspaces version (PROTOCOL.md 6.10); absent = not supported.
    let ws: Int?
    var supportsWindowWorkspace: Bool { (ws ?? 0) >= WindowWorkspaceWire.version }
    /// Floating panes (PROTOCOL.md 6.10): `ws` 2 or later, and only while this Mac offers
    /// `windowFloat`. A `ws` 1 receiver (Android 2.0, older Apple receivers) is unchanged.
    var supportsWindowFloats: Bool { (ws ?? 0) >= WindowWorkspaceWire.floatVersion && WindowStreamingPolicy.isAllowed() }
    /// Reassembles control messages sent in parts (PROTOCOL.md 6.14); absent = not supported.
    let chunks: Int?
    var supportsControlChunks: Bool { (chunks ?? 0) >= ControlChunkWire.version }
    /// Takes `remoteEndpoints` reports (PROTOCOL.md 6.17); absent = not supported.
    let remoteEndpoints: Int?
    let addrs: [String]?  // every address the receiver is reachable on
                          // (PROTOCOL.md 6.4); probed for a cable upgrade
    let maxEncodeWide: Int?  // receiver's LEGACY decode ceiling in pixels
    let maxEncodeHigh: Int?  // (PROTOCOL.md 6.5): cap the stream, keep the
                             // desktop size. Historically H.264-specific
                             // (see `iOSDecodeCeiling`/`MacReceiver.start()`'s
                             // doc comments) but applied today as a shared
                             // conservative bound for whichever codec is
                             // chosen — see `CodecDecodeCeiling`'s doc
                             // comment for why this is deliberate, not a bug.
    // Receiver's real maximum display refresh rate in Hz (high-refresh
    // milestone): the screen's actual capability, not a request. Absent on
    // any receiver that predates this field — StreamingFPSPolicy treats nil
    // as `defaultReceiverMaxFPS` (60), never as "unlimited".
    let maxFPS: Int?
    // Receiver's hardware-decode-capable codec list (HEVC milestone,
    // PROTOCOL.md section 6.9): e.g. ["h264"] or ["h264","hevc"]. Absent on
    // any receiver that predates codec advertisement entirely — always
    // treated as H.264-only, never as "unknown means everything", exactly
    // like `maxFPS` treats absence as the safe default rather than
    // "unlimited". This field's presence (not the receiver's overall `pv`)
    // is what gates codec negotiation — see `WireProtocol.
    // hevcCodecWireVersion`'s doc comment for why: a receiver can cap its
    // advertised `pv` below the wire's latest for reasons unrelated to
    // codec support (MacReceiver does, for the unrelated Mirror-unavailable
    // UI), while still fully implementing this milestone's codec messages.
    let codecs: [String]?
    let trayEnabled: Bool?   // receiver-local control UI state (protocol 6)
    let keyboardButtonEnabled: Bool?
    // Per-device receiver settings the connected receiver reports on every
    // hello — see `StreamReceiver.announceReceiverPreferences`/`sendHello`.
    // Read-only visibility for Mac's device detail; Mac may push most of
    // these back via `MacSender.setReceiverUIPreferences` (see
    // `ReceiverUIPreferenceUpdate`), except `avSyncOffsetMs`, which only the
    // receiver ever sets.
    let functionTrayEnabled: Bool?
    let inputMode: String?
    let trackpadSensitivity: Double?
    let hapticsEnabled: Bool?
    let avoidNotch: Bool?
    let pinchTarget: String?
    let rotateTarget: String?
    let snapRotation: Bool?
    let avSyncOffsetMs: Int?
    // App-mode command chords (see `AppGestureCommands`) — reported/pushed
    // alongside pinch/rotateTarget, never a separate storage.
    let appGestureCommands: AppGestureCommands?

    var kind: String { device ?? "device" }
    var protocolVersion: Int { pv ?? WireProtocol.assumedWhenAbsent }
    /// True only when the receiver explicitly listed `"hevc"` in `codecs`.
    /// Deliberately NOT gated on `protocolVersion` — see `codecs`' and
    /// `WireProtocol.hevcCodecWireVersion`'s doc comments: a receiver can
    /// advertise a lower overall `pv` for reasons unrelated to codec
    /// support (MacReceiver does), so overall `pv` is never a valid proxy
    /// for "does this peer understand codec negotiation". A peer that omits
    /// `codecs` entirely, or sends it without `"hevc"`, is always H.264-only.
    /// Delegates to `CodecCapabilityProbe.receiverSupportsHEVC` (`Shared/`)
    /// so this exact decision is directly unit-testable without `PhoneInfo`.
    var receiverSupportsHEVC: Bool {
        CodecCapabilityProbe.receiverSupportsHEVC(codecs: codecs)
    }
}

// `TLSSessionConfig`/`SenderTransport` now live in SenderTransport.swift
// (Phase 1 of the MT-C1 transport-isolation design) so the transport
// controller and its unit tests can see them without depending on the rest
// of this file.

/// Lock-protected box holding a weak `MacSender` reference — the sender-side
/// analogue of `StreamReceiverSelfBox` (see Shared/StreamReceiver.swift). A
/// `queue.asyncAfter` telemetry-flush closure needs to reach back into a
/// queue-confined `MacSender` instance method at fire time without capturing
/// the non-Sendable `MacSender` itself. `install(_:)` runs once `self` is
/// fully initialized (see `init`).
///
/// The lock protects only the weak-reference slot itself — it does NOT make
/// `MacSender` thread-safe. `currentOnQueue()` must only be called from code
/// already executing on the sender's `queue` (`sender.video`); every call
/// site resolves it from inside a `queue`-confined closure before touching
/// any `queue`-confined state, exactly like the `weak self` capture it
/// replaces. Avoid this bridge in encode/capture per-frame hot paths where
/// avoidable — the encode completion path is an accepted exception: its
/// `@Sendable` VT callback cannot capture `self` at all, and `currentOnQueue()`
/// is only ever resolved after re-entering `queue` via the existing
/// `queue.async` hops, so the added cost is one `NSLock` lock/unlock per
/// frame alongside the locks `MacSenderPipelineState` already takes there.
final class MacSenderSelfBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var value: MacSender?

    func install(_ sender: MacSender) {
        lock.lock(); defer { lock.unlock() }
        value = sender
    }

    /// Must only be called from code already running on `sender.video` —
    /// see this type's doc comment.
    func currentOnQueue() -> MacSender? {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    /// Safe to call from any thread — resolves the weak reference under
    /// `lock`, same as `currentOnQueue()`. Kept as a separate name so call
    /// sites stay honest about whether they're already queue-confined;
    /// used by `MacSender.beginStart()`'s startup `Task`, which runs on
    /// the global executor rather than `sender.video`.
    func resolve() -> MacSender? {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}


/// Sendable handle for the async remainder of startup, returned by
/// `MacSender.beginStart()`. Never holds a raw `MacSender` — the
/// underlying `Task` resolves `self` from a `MacSenderSelfBox` only
/// after it has already hopped onto the global executor, so no
/// non-Sendable value ever crosses a suspension point on its way here.
struct MacSenderStartupHandle: Sendable {
    fileprivate let task: Task<Void, Error>

    func wait() async throws {
        try await task.value
    }
}

/// Strong analog of `MacSenderSelfBox`, for the one place (currently only
/// `transitionToMirrorAndDisableVideo`) where dropping `self` mid-async-chain
/// would silently drop the caller's completion. `MacSenderSelfBox` resolves
/// weakly and is fine when the operation is best-effort; here the transition
/// must run to completion even if every other owner releases the sender
/// first, so this holds `self` strongly for exactly the lifetime of one
/// transition. Like `selfBox`, it's only ever read to produce a fresh local
/// `self` inside the domain that's about to use it — never sent across a
/// suspension point itself.
struct MacSenderTransitionOwner: @unchecked Sendable {
    let sender: MacSender
}

/// Runs `disconnect(completion:)`'s completion at most once, regardless of
/// which of its two possible triggers — the transport send acknowledgment,
/// or the 1s "the link may be dying" fallback — fires first, and always on
/// the main actor (callers, like `SenderController.end`, are themselves
/// `@MainActor` and call synchronously into `completion`). Both triggers now
/// hop through this gate's `fire()` instead of each separately capturing a
/// shared `var completed` (that shared mutable local, captured into two
/// independently-crossing closures, is exactly what Swift 6 region isolation
/// cannot prove race-free). `fire()` must be callable synchronously from any
/// queue — including `queue` itself — so the at-most-once check is a plain
/// `NSLock`, the same pattern `MacSenderSelfBox` already uses; only the
/// actual `completion()` call hops to the main actor, via `Task`.
private final class MacSenderDisconnectCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let completion: @MainActor @Sendable () -> Void

    init(completion: @escaping @MainActor @Sendable () -> Void) {
        self.completion = completion
    }

    func fire() {
        lock.lock()
        let shouldRun = !completed
        completed = true
        lock.unlock()
        guard shouldRun else { return }
        let completion = completion
        Task { @MainActor in completion() }
    }
}

@available(macOS 14.0, *)
final class MacSender: NSObject, SCStreamOutput, SCStreamDelegate {

    // Status/lifecycle callbacks live on `statusSink` (see
    // MacSenderStatusSink.swift) — a small @MainActor Sendable type that
    // owns them so publishing a status hop doesn't need to capture
    // non-Sendable `MacSender` into a `@Sendable` closure. These computed
    // properties preserve the previous `sender.onStatus = { ... }`-shaped
    // API for callers.
    let statusSink = MacSenderStatusSink()

    /// This session reached the Mac over a remote route (Tailscale): the Privacy Shield's remote
    /// setting applies. Set before the session starts.
    var isRemoteSession = false
    /// The welcome went out (the device is connected). Runs on the main actor.
    var onWelcomed: (@MainActor @Sendable () -> Void)?

    @MainActor var onStatus: ((String) -> Void)? {
        get { statusSink.onStatus }
        set { statusSink.onStatus = newValue }
    }
    @MainActor var onStats: ((Int, Double) -> Void)? {   // framesSent, mbps
        get { statusSink.onStats }
        set { statusSink.onStats = newValue }
    }
    // Refreshed on the same ~1s cadence as onStats: this session's current
    // video/audio activity and capture geometry, for the canonical runtime
    // projection (Overview / Active Display / menu bar all read from the
    // one place this feeds — DeviceSession — rather than re-deriving it).
    @MainActor var onMediaState: ((_ videoActive: Bool, _ audioActive: Bool,
                                   _ width: Int, _ height: Int, _ fps: Int) -> Void)? {
        get { statusSink.onMediaState }
        set { statusSink.onMediaState = newValue }
    }
    @MainActor var onCaptureLifecycleChanged: ((CaptureLifecyclePhase) -> Void)? {
        get { statusSink.onCaptureLifecycleChanged }
        set { statusSink.onCaptureLifecycleChanged = newValue }
    }
    // Fired when a previously connected device stays gone past the grace
    // period — the controller ends the session (capture, virtual display,
    // recording indicator all torn down) instead of dialing forever or
    // silently coming back over a different transport.
    @MainActor var onDisconnected: (() -> Void)? {
        get { statusSink.onDisconnected }
        set { statusSink.onDisconnected = newValue }
    }
    // Fired when the receiver announces its device locked. The controller
    // ends this session — an invisible display strands the cursor — and
    // starts a fresh one that waits for the wake.
    @MainActor var onPeerSleeping: (() -> Void)? {
        get { statusSink.onPeerSleeping }
        set { statusSink.onPeerSleeping = newValue }
    }
    // Fired when the receiver announces the app is quitting: deliberate,
    // so the controller ends the session without arming a reconnect.
    @MainActor var onPeerClosed: (() -> Void)? {
        get { statusSink.onPeerClosed }
        set { statusSink.onPeerClosed = newValue }
    }
    // Fired when an established connection's actual Network.framework path
    // changes. Nil while disconnected; the UI never infers a route from the
    // requested target.
    @MainActor var onTransportPath: ((ConnectionRoute?) -> Void)? {
        get { statusSink.onTransportPath }
        set { statusSink.onTransportPath = newValue }
    }
    // The user-facing wording of that path ("Thunderbolt" for a
    // Mac-to-Mac Thunderbolt IP link, else the route); fired right after
    // `onTransportPath`, also when the route itself did not change.
    @MainActor var onTransportPathDescription: ((ConnectionPathDescription?) -> Void)? {
        get { statusSink.onTransportPathDescription }
        set { statusSink.onTransportPathDescription = newValue }
    }
    // The secure network protocol (TCP/QUIC) the established connection
    // rides; nil while disconnected and on USB (a route, not a protocol).
    @MainActor var onNetworkProtocol: ((NetworkTransportProtocol?) -> Void)? {
        get { statusSink.onNetworkProtocol }
        set { statusSink.onNetworkProtocol = newValue }
    }
    // Fired on every hello — carries the receiver's install id so the
    // controller can deduplicate USB/WiFi sessions to the same device.
    @MainActor var onHello: ((PhoneInfo) -> Void)?
    /// The frame rate is nil when the receiver sent none.
    @MainActor var onStreamingProfileRequest: ((StreamingProfile, CustomFrameRateSelection?) -> Void)?
    /// A receiver asked to change Streaming Priority. Handed to
    /// `SenderController`, which owns the canonical `streamingPriority`
    /// setting (same one its own Settings picker writes) and rebuilds the
    /// session the same way a Streaming Profile change does.
    @MainActor var onStreamingPriorityRequest: ((StreamingPriority) -> Void)?
    // Fired when the user stopped the capture from the system UI (menu-bar
    // recording indicator / "Stop Extending"). The controller disconnects
    // the session — teardown plus auto-connect opt-out — so the app honors
    // the stop instead of fighting it.
    @MainActor var onCaptureStoppedByUser: (() -> Void)? {
        get { statusSink.onCaptureStoppedByUser }
        set { statusSink.onCaptureStoppedByUser = newValue }
    }
    // Fired when the device's display identity had to be abandoned (macOS
    // saved hostile state for it — see setupExtend) and a bumped identity
    // came online instead: carries the validated TOTAL offset from the
    // device's base identity, for the controller to store as-is. Absolute,
    // not a delta — repeated bumps in one session must not accumulate into
    // an offset nothing ever validated.
    @MainActor var onDisplayIdentityBumped: ((UInt32) -> Void)? {
        get { statusSink.onDisplayIdentityBumped }
        set { statusSink.onDisplayIdentityBumped = newValue }
    }
    /// Receiver requests are handed to SenderController, which owns the
    /// existing authoritative session-rebuild mode-switch path.
    @MainActor var onDisplayModeRequest: ((ReceiverDisplayMode) -> Void)?
    /// A receiver asked for Window mode (it supports workspaces and this Mac allows them).
    @MainActor var onWindowModeRequest: (() -> Void)?
    /// The receiver requested control on the connection with this
    /// transport generation. Handed to `SenderController.
    /// handleInputControlRequested`, which owns the per-peer policy lookup,
    /// the Mac owner prompt, and the session-grant decision — this instance
    /// never grants itself, and `grantSessionInput(generation:)` ignores a
    /// decision for any connection but the live admitted one. A release is
    /// applied immediately in the wire handler. The request revision lets
    /// the owner’s decision fail closed if the receiver withdraws it.
    @MainActor var onAllowInputRequest: ((_ generation: UInt64, _ revision: UInt64) -> Void)?
    @MainActor var onAllowInputCancelled: (() -> Void)?
    /// Remote Finder: this connection asks to browse the approved folders; answer with
    /// `resolveFilesConsent(_:generation:)` after the owner decides.
    @MainActor var onFilesConsentRequest: ((_ generation: UInt64, _ capabilities: Set<FilesCapability>?) -> Void)?
    /// Unified Clipboard (PROTOCOL.md 6.15): a `clip` message from this admitted connection.
    /// The hub checks the Mac's switch and the device's grant.
    @MainActor var onClipboardMessage: ((_ generation: UInt64, _ message: [String: Any]) -> Void)?
    /// Display arrangement (PROTOCOL.md 6.10): shows the Mac owner's prompt for a request that
    /// passed every check; `decide` is called once. Nil: nothing can ask, so it is never applied.
    @MainActor var onDisplayArrangeConfirm: ((DisplayArrangementConfirmationRequest,
                                              @escaping @Sendable (DisplayArrangementDecision) -> Void) -> Void)?
    /// Display arrangement: the prompt with this token goes unanswered (timeout, withdrawn, session end).
    @MainActor var onDisplayArrangeDismiss: ((UInt64) -> Void)?
    /// Fires when the connection changes, so a pending control-request
    /// prompt for the old connection is dismissed — see `connectionAuthorityEnded`.
    @MainActor var onInputAuthorityReset: (() -> Void)? {
        get { statusSink.onInputAuthorityReset }
        set { statusSink.onInputAuthorityReset = newValue }
    }
    /// Fires whenever this session's own ephemeral input grant changes —
    /// purely so `DeviceSession` can mirror it for display
    /// (`ReceiverDeviceDetailView`'s "Current session" row). The
    /// authoritative bit lives in `sessionInputGrant`, not here.
    @MainActor var onInvitationProgress: ((SessionInvitationProgress) -> Void)? {
        get { statusSink.onInvitationProgress }
        set { statusSink.onInvitationProgress = newValue }
    }
    @MainActor var onSessionInputGrantChanged: ((Bool) -> Void)? {
        get { statusSink.onSessionInputGrantChanged }
        set { statusSink.onSessionInputGrantChanged = newValue }
    }
    /// Receiver video requests are handed to the controller, which persists
    /// the Mac-authoritative setting and broadcasts it to every session.
    @MainActor var onVideoEnabledRequest: ((Bool, Bool, Bool) -> Void)?
    /// A receiver asked to change the Mirror capture source. Handed to
    /// `SenderController`, which remembers it as THIS device's own source
    /// (issue #20) and rebuilds this session only. `nil` requests Auto.
    @MainActor var onMirrorDisplayRequest: ((String?) -> Void)?
    /// Fires whenever this peer's Extend shape preference changes — from a
    /// receiver's `extendShapeRequest` or from `requestExtendShape` (the
    /// Mac's own per-device Settings control). Unlike Mirror/mode/streaming
    /// profile, Extend shape is genuinely per-peer, so this instance applies
    /// and persists it directly rather than bubbling up to
    /// `SenderController`; the callback only lets the UI mirror the current
    /// value onto `DeviceSession` for display.
    @MainActor var onExtendShapeChanged: ((ExtendDisplayShapePreference) -> Void)? {
        get { statusSink.onExtendShapeChanged }
        set { statusSink.onExtendShapeChanged = newValue }
    }
    @MainActor var onMaxFPSChanged: ((ReceiverMaxFPSPreference) -> Void)? {
        get { statusSink.onMaxFPSChanged }
        set { statusSink.onMaxFPSChanged = newValue }
    }
    /// Pinned TLS failures are terminal trust failures, never packet-loss retries.
    @MainActor var onTrustFailure: ((String) -> Void)?

    /// The capture stream and the capture start/stop lifecycle, owned by
    /// `queue` and touched nowhere else — see CaptureOwnership.swift. A
    /// capture start suspends across ScreenCaptureKit and audio-encoder
    /// calls; it holds a ticket from this owner across them and commits only
    /// if no `stop()` or rebuild replaced it meanwhile.
    private var captureOwnership = CaptureOwnership<SCStream>()
    /// The live (or starting) capture stream. `queue` only.
    private var stream: SCStream? {
        dispatchPrecondition(condition: .onQueue(queue))
        return captureOwnership.stream
    }
    /// Sole owner of the `VTCompressionSession` — creation, configuration,
    /// submission, invalidation and session identity. See
    /// MacSenderVideoEncoder.swift for the confinement invariant that makes
    /// it safe to reach from `queue`, from this class's nonisolated `async`
    /// methods, from `stop()` on the main thread, and from VideoToolbox's own
    /// output thread. `needsKeyframe` deliberately stays here (streaming/
    /// recovery policy, not encoder mechanism) and is passed in per
    /// submission as an immutable force-keyframe decision.
    private let videoEncoder = MacSenderVideoEncoder()
    /// Gates actual encode admission to the authoritative effective FPS —
    /// `minimumFrameInterval`/`ExpectedFrameRate` alone are requests/hints,
    /// not proof VideoToolbox receives no more than that rate (see
    /// `FrameRateLimiter`). Reconfigured from `setupEncoder`, the one choke
    /// point every FPS change already goes through. Also holds the frame the
    /// limit turned away, so the last change on screen still goes out (see
    /// `FrameAdmission`). Mutated only from `queue` (both `setupEncoder` and
    /// the capture callback run there), so this needs no lock of its own.
    private var frameAdmission = FrameAdmission(fps: StreamingFPSPolicy.defaultReceiverMaxFPS)
    /// `queue` only: the frame `frameAdmission` holds, and its retry.
    private var heldFrame: HeldFrame?
    private var heldFrameTimer: DispatchSourceTimer?
    /// Set by Extend setup and reconfiguration (this class's nonisolated `async` methods), cleared by
    /// `stop()` on the main thread, read on `queue` and by `SenderController`: locked (audit C8). The
    /// display a write replaces is released after the lock, since releasing it removes the display.
    private let virtualDisplayState = OSAllocatedUnfairLock<VirtualDisplay?>(uncheckedState: nil)
    private var virtualDisplay: VirtualDisplay? {
        get { virtualDisplayState.withLockUnchecked { $0 } }
        set {
            let replaced = virtualDisplayState.withLockUnchecked { state -> VirtualDisplay? in
                let old = state
                state = newValue
                return old
            }
            withExtendedLifetime(replaced) {}
        }
    }
    /// The MEOW virtual display's CoreGraphics ID, if Extend currently has
    /// one — exposed only so `SenderController` can exclude it when
    /// deciding whether a genuinely usable PHYSICAL display exists
    /// (Mirror's authoritative availability gate in `requestMode`).
    var virtualDisplayID: CGDirectDisplayID? { virtualDisplay?.displayID }
    /// The saved-arrangement key of the current virtual display (`DisplayArrangement`), set with
    /// it. Read on `queue` when an edited arrangement is put back.
    private let ownArrangementKeyState = OSAllocatedUnfairLock<String?>(uncheckedState: nil)
    private let queue = DispatchQueue(label: "sender.video")
    /// See `MacSenderSelfBox`'s doc comment. Installed once `self` is fully
    /// constructed (end of `init`).
    private let selfBox = MacSenderSelfBox()
    /// Owns the live `NWConnection` and its Network.framework callback
    /// plumbing on `queue` — see MacSenderTransportController.swift for the
    /// `@unchecked Sendable` invariant this relies on. Created before
    /// `super.init()` (it only needs `queue`/`endpointName`/`statusSink`,
    /// all of which have their own default initializers); `delegate` is
    /// wired to `self` right after `super.init()`.
    private let transportController: MacSenderTransportController

    // The dial target. Written on `queue` only (after init): the controller
    // can migrate a live session between transports via switchTransport.
    private var transport: SenderTransport
    private let endpointName: String
    private var mode: CaptureMode
    private let quality: StreamQuality
    // Streaming Profile (high-refresh milestone): Efficiency/Performance/
    // Custom, plus Custom's manual FPS pick (nil = Auto). Like `quality`,
    // these apply per-pipeline at construction — a change rebuilds the
    // session (see SenderController.restartAll).
    private let streamingProfile: StreamingProfile
    private let customFPS: Int?
    /// Reported to the receiver with the profile (issue #142): the Mac's
    /// Streaming Mode, and in Custom the stored frame-rate pick, so the
    /// receiver can tell when its profile controls can't take effect. nil
    /// keeps them out of the message.
    private let reportedStreamingMode: StreamingMode?
    private let reportedCustomFrameRate: CustomFrameRateSelection?
    /// Adaptive Automatic (#123, phase 2) and "Use less data" for this
    /// receiver only. Its plan is nil (today's fixed policy) unless the Beta
    /// switch is on or the receiver asks to save data, and never in Custom.
    let adaptive: AdaptiveStreamingCoordinator
    /// `queue` only: start of the adaptive sender window (ping cadence).
    private var adaptiveWindowStart = ProcessInfo.processInfo.systemUptime
    /// Fixed at construction: the encode path times VideoToolbox outputs for
    /// the controller only while it runs (#123 A1); off, it costs nothing.
    private let adaptiveMeasuresEncodeLatency: Bool
    /// `queue` only: adaptive changes held while the lock screen view is
    /// shown, applied when it ends (#123 A7).
    private var adaptiveLockScreenDeferral = AdaptiveApplyDeferral()
    /// Streaming Priority (bounded encoder-pipelining depth, see
    /// `StreamingPriorityPolicy`): like `streamingProfile`, applies per-
    /// pipeline at construction — a change rebuilds the session (see
    /// SenderController.restartAll).
    private let streamingPriority: StreamingPriority
    /// HEVC milestone: user codec preference (Auto/H.264/HEVC), like
    /// `streamingProfile`/`streamingPriority` applies per-pipeline at
    /// construction — a change rebuilds the session (see
    /// `SenderController.restartAll`).
    private let codecPreference: CodecPreference
    /// The codec `setupEncoder` last actually configured the compression
    /// session for — `queue`-confined REPORTING state, read by
    /// `sendStreamCodecState` to report the confirmed codec and by the
    /// "encoder ready" log line.
    ///
    /// Parameter-set extraction deliberately does NOT read this: `annexB`
    /// runs on VideoToolbox's output thread and is handed the codec of the
    /// session that actually produced its sample (still never re-derived
    /// from NAL bytes, per the milestone's "no ambiguous heuristics" rule).
    /// Reading `activeCodec` there was both an unsynchronized cross-thread
    /// read and wrong for output from a session that has since been replaced.
    private var activeCodec: StreamCodec = .h264
    private var activeCodecReason: String = CodecSelectionPolicy.Reason.explicitPreference.rawValue
    /// An HEVC session was created and then produced no frames (the encode
    /// failure safety net). Every later codec decision on this sender
    /// recovers to H.264 (`CodecSelectionPolicy.Reason.runtimeFallback`).
    /// On `queue`.
    private var hevcFailedAtRuntime = false
    /// Cached once per process: whether this Mac has a real, usable
    /// hardware HEVC encoder (VideoToolbox's actual encoder list, never an
    /// OS-version guess). `VTCopyVideoEncoderList` enumerates every
    /// encoder VideoToolbox can create right now, so this reflects actual
    /// hardware, not a static capability table.
    private static let senderSupportsHEVC: Bool = {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr,
              let encoders = list as? [[CFString: Any]] else { return false }
        return encoders.contains { entry in
            guard let codec = entry[kVTVideoEncoderList_CodecType] as? UInt32,
                  codec == kCMVideoCodecType_HEVC else { return false }
            // Not every entry carries the hardware-acceleration key on
            // every macOS version; a missing key on an entry that DID
            // enumerate as a real HEVC encoder is treated as capable
            // rather than excluded, since VideoToolbox only lists
            // encoders it can actually instantiate. When present, it must
            // not be explicitly `false`.
            let isHardware = entry[kVTVideoEncoderList_IsHardwareAccelerated] as? Bool
            return isHardware != false
        }
    }()
    /// Capability-aware effective encode/capture FPS for this session right
    /// now (`StreamingFPSPolicy`), at a given final encode size. Recomputed
    /// on demand from `lastHello?.maxFPS` and `receiverMaxFPSPreference` —
    /// the receiver capability is authoritative and can only ever be known
    /// once hello has arrived, which every capture-start call site already
    /// waits for (see `start()`'s `waitForHello()`). `width`/`height` MUST
    /// be the actual final encode pixel dimensions (post `DecodeCeiling`),
    /// never the desktop/virtual-display size — see `EncoderCapability`.
    ///
    /// HEVC milestone: this is now CODEC-AWARE, via `selectCodec` +
    /// `StreamingFPSPolicy.codecEffectiveFPS`, rather than unconditionally
    /// folding H.264's `encoderSafeFPS` into the result the way the old
    /// single-call `StreamingFPSPolicy.effectiveFPS` did. That old shape
    /// silently pre-clamped the FPS value every caller of THIS function
    /// (capture-frame-interval configuration, `setupEncoder`'s own internal
    /// `selectCodec` re-derivation) ever saw to H.264's throughput ceiling —
    /// so by the time Auto's `CodecSelectionPolicy` ran, its `requestedFPS`
    /// input was already H.264-safe by construction, and the entire
    /// "HEVC rescues a throughput-constrained request" path could never
    /// fire in the live pipeline, even though `CodecSelectionPolicyTests`
    /// verified the pure policy function correctly in isolation (fed raw,
    /// un-pre-clamped numbers directly). Computing the COMMON target first,
    /// deciding the codec against IT, then applying only the CHOSEN codec's
    /// own ceiling closes that gap.
    private func effectiveFPS(width: Int, height: Int) -> StreamingFPSPolicy.Result {
        Self.effectiveFPS(today: todayEffectiveFPS(width: width, height: height), adaptive: adaptive)
    }

    /// The production resolver behind `effectiveFPS` (a test seam, #123 A6):
    /// today's result, lowered only by this receiver's adaptive plan and,
    /// with the Beta switch on, the source cadence.
    static func effectiveFPS(today: StreamingFPSPolicy.Result,
                             adaptive: AdaptiveStreamingCoordinator) -> StreamingFPSPolicy.Result {
        adaptive.resolveFPS(today)
    }

    /// Today's FPS for an already chosen codec: what `todayEffectiveFPS`
    /// returns once `selectCodec` has run (a test seam, #123 A6).
    static func todayEffectiveFPS(commonTarget: StreamingFPSPolicy.Result, codec: StreamCodec,
                                  width: Int, height: Int) -> StreamingFPSPolicy.Result {
        StreamingFPSPolicy.codecEffectiveFPS(commonTarget: commonTarget, codec: codec,
                                             encoderSafeFPS: EncoderCapability.codecSafeFPS(width: width, height: height))
    }

    /// Today's capability-aware FPS without the adaptive plan: what the
    /// SOURCE runs at (the Extend virtual display's refresh, the Window view
    /// composition budget), so the controller can later step back up.
    private func todayEffectiveFPS(width: Int, height: Int) -> StreamingFPSPolicy.Result {
        let commonTarget = StreamingFPSPolicy.commonTargetFPS(
            profile: streamingProfile, requestedFPS: customFPS,
            receiverMaxFPS: lastHello?.maxFPS, userMaxFPS: receiverMaxFPSPreference.userCeilingFPS)
        let codec = selectCodec(width: width, height: height, fps: commonTarget.fps).codec
        return Self.todayEffectiveFPS(commonTarget: commonTarget, codec: codec, width: width, height: height)
    }
    /// The FPS actually applied to the live capture/encoder pipeline, latched
    /// at the last `startCapture`/`setupEncoder` call — for status/telemetry
    /// (`onMediaState`) so the UI reports what's really running, not a
    /// recomputation that could have since drifted from a later hello.
    private var captureTargetFPS = StreamingFPSPolicy.defaultReceiverMaxFPS
    // The user's persisted Mirror-mode display choice (a stable UUID, never
    // a raw CGDirectDisplayID — see MirrorDisplaySelection.swift). Resolved
    // against the live display list at capture start; unresolvable or nil
    // falls back to Automatic (today: SCShareableContent's first display).
    private let mirrorDisplayUUID: String?
    // Stable per-device serial for the virtual display, so macOS can tell
    // multiple MeowDisplay monitors apart and persist their arrangement.
    private let displaySerial: UInt32
    // How far this device's identity has already moved off its base serial
    // and productID (identities macOS saved hostile state for are abandoned
    // permanently — see setupExtend). Advanced in-session when a fallback
    // identity is validated, so a rotation rebuild doesn't re-probe the
    // poisoned one.
    private var baseIdentityOffset: UInt32

    // ── Encoder parallelism limiter (maxPendingEncodes = 2) ─────────────────
    //
    // VTCompressionSessionEncodeFrame returns immediately; the hardware H.264
    // encoder runs asynchronously, and one encode round trip (submit →
    // callback) routinely takes longer than a single frame interval at
    // 60fps+. A cap of 1 turns that per-frame latency into a hard admission
    // ceiling — a *second* frame can never even be submitted until the first
    // one's callback fires, so real throughput is capped at 1/(encode
    // latency), not by the requested FPS or by hardware capacity. That
    // ceiling was the confirmed cause of VideoToolbox topping out at
    // ~25-45fps on BOTH USB and LAN regardless of target (LAN diagnostics
    // pass, dev/opendisplay-next): purely a same-machine, same-transport
    // pipelining limit, not a network problem.
    //
    // Raising the cap to 2 lets one frame encode while the previous one is
    // still finishing — real pipelining instead of the FrameRateLimiter's
    // cadence being gated by encode latency — while still bounding
    // in-flight work to a small, fixed number (never unbounded), and still
    // dropping (never queuing) once even that small pipeline is full. Two
    // was chosen over three-plus because `kVTCompressionPropertyKey_
    // MaxFrameDelayCount = 0` already asks the session to minimize its own
    // internal buffering/lookahead, and `AllowFrameReordering = false`
    // means VideoToolbox emits completions in submission order — so a
    // deeper app-level queue would only add latency the encoder itself
    // isn't using, not more real parallelism. Re-measure with the
    // senderPipeline DEBUG log (`vtSub`/`vtOK`/`peakPending`) before going
    // higher.
    //
    // "Latest frame wins" no longer applies at the encoder stage the way it
    // did at cap 1 (both in-flight frames now genuinely get encoded and
    // sent, not just the most recent); it still applies at the admission
    // gate one level up — `FrameRateLimiter` — which decides which SCK
    // samples are even eligible to reach here.
    //
    // ── Outstanding send backpressure (maxPendingSends = 3) ──────────────────
    //
    // pendingSends counts video frames whose NWConnection.send completion has
    // not fired yet — i.e. bytes still in flight / waiting on TCP ACKs. Allow a
    // small pipeline (3) so the link is not idle between ACKs; unlike the encoder,
    // a few outstanding sends helps throughput without piling up seconds of lag.
    //
    // When pendingSends hits the cap we skip the capture before encode (net
    // drops). Same drop point as enc drops, but means “TCP send queue full”, not
    // “encoder busy” — split counters (enc↓ vs net↓) so the HUD shows which
    // bottleneck fired. Never encode-then-discard: dropping here avoids wasting
    // VT work on frames that would only add latency.
    //
    // `pendingEncodes`/`maxPendingEncodes`, `pendingSends`/`maxPendingSends`,
    // the enc/net drop counters (this-window, total, and ping-window), and the
    // DEBUG VT submitted/completed counters below are all written from the
    // ScreenCaptureKit sample-buffer callback and/or the VideoToolbox encode
    // -completion callback — never `queue` — and read back on `queue`. That
    // shared cross-thread invariant is exactly `MacSenderPipelineState`'s
    // single responsibility; see its header comment.
    private let pipelineState: MacSenderPipelineState
    /// Opt-in streaming diagnostics for this receiver's session (#123,
    /// `StreamDiagnosticsRecorder`). Measurement only: nothing reads it back
    /// to make a pipeline decision. Thread-safe; every hook checks
    /// `isEnabled` first and does nothing else when diagnostics are off.
    let diagnostics = StreamDiagnosticsRecorder(side: .sender)
    /// `queue` only, written only while diagnostics are on: the capture PTS
    /// (seconds, host clock) of `lastPixelBuffer`, so a replay of those
    /// pixels can be told apart from a new frame.
    private var diagnosticsLastCapturePTS: Double?
    // HUD-only per-ping-interval drop counters (~2s, reset in `schedulePing`)
    // — separate from the this-window counters, which are reset on the
    // phone's own independent "stats" cadence for the PHONE-STATS debug log.
    // The `enc↓`/`net↓` HUD metric (`PerfOverlay`) previously showed the
    // lifetime totals, which only ever grow for the life of the session —
    // misleading on a long-running stream. This makes the HUD counter answer
    // "how many drops in roughly the last couple seconds", the same
    // per-window shape `capFps` already uses.
    /// Set from `queue` and from this class's nonisolated `async` methods (reconfigure, resume),
    /// taken on `queue` by `encode`: locked, and taken with one exchange (audit C8).
    private let needsKeyframeState = OSAllocatedUnfairLock(initialState: true)
    private var needsKeyframe: Bool {
        get { needsKeyframeState.withLock { $0 } }
        set { needsKeyframeState.withLock { $0 = newValue } }
    }
    #if DEBUG
    // Rolling ~1s sender-pipeline instrumentation (LAN FPS-collapse
    // diagnosis). All `queue`-confined except the VT submitted/completed
    // counters, which live on `pipelineState` (see above).
    private var debugSCKWindow = 0
    private var debugAdmittedWindow = 0
    private var debugSendsStartedWindow = 0
    private var debugSendsCompletedWindow = 0
    private var debugPeakPendingSends = 0
    private var debugSendTimingsMs: [Double] = []
    private var debugAudioSendTimingsMs: [Double] = []
    #endif
    /// The persisted preference and the state actually applied to this peer
    /// differ until its hello proves support for protocol v9. Older peers are
    /// always kept video-on so they never get a frozen, unexplained surface.
    private var desiredVideoEnabled: Bool
    private var trackpadLayoutLease: (generation: UInt64, expires: TimeInterval, inWindow: Bool)?
    private var trackpadDisplayNames: [UInt32: String] = [:]
    private var trackpadLayoutPolling = false
    private var lastTrackpadLayout: TrackpadLayoutWire.Sample?
    private var videoEnabled = true
    // Mac system audio (M-audio). Per-receiver, not Mac-wide like
    // `videoEnabled`: only this session's receiver can turn its own audio
    // on, via `audioRequest` (PROTOCOL.md `pv` 12). Default off — capturing
    // system audio is opt-in, never ambient. `audioEnabled` tracks what
    // ScreenCaptureKit is actually configured to capture right now;
    // `desiredAudioEnabled` is what the receiver last asked for, reapplied
    // whenever capture (re)starts.
    private var desiredAudioEnabled = false
    private var audioEnabled = false
    private let audioCaptureEncoder = AudioCaptureEncoder()
    private var audioPacketSeq: UInt32 = 0
    private var audioConfigSent = false
    // Bumped at every point that resets `audioConfigSent`/`audioPacketSeq`
    // (i.e. every fresh audio generation: capture start, Audio Off→On,
    // pause, reconnect). Lives on `pipelineState` like `captureGeneration`
    // because it's read from the SCStream audio callback (not `queue`) and
    // compared again once that callback's async encode work completes back
    // on `queue` — the same stale-completion guard `captureGenerationNow`
    // already provides for video, extended to cover an audio-only generation
    // change too (Audio Off→On doesn't necessarily bump `captureGeneration`).
    private var audioGenerationNow: UInt64 { pipelineState.audioGenerationNow }
    #if DEBUG
    // DEBUG-only telemetry, piggybacked on the existing throttled `ping`
    // (PROTOCOL.md 6.2 — free-form, no version bump). Never raw audio.
    private var audioPacketsThisWindow = 0
    private var audioBytesThisWindow = 0
    // Transport head-of-line-blocking audit (see `sendFramed`): the most
    // recent video frame's on-wire byte count, for correlating with a slow
    // audio write completing right after it.
    private var lastVideoFrameByteCount = 0
    // DEBUG-only PCM bypass A/B mode (GOAL: isolate remaining intermittent
    // audio garble to AAC vs. everything upstream of it). Switch with:
    //   defaults write <bundle id from the `audioTrace: generation=` self-report line> audioDebugMode -string pcm
    //   defaults write <bundle id> audioDebugMode -string aac   (or delete the key)
    // FORENSIC NOTE: an earlier version of this read `audioDebugMode` fresh
    // on every ScreenCaptureKit audio callback, so a live defaults change
    // mid-session could interleave an in-flight AAC encode Task with a
    // freshly-started PCM one on the SAME generation — the receiver then
    // saw AAC config, PCM config, and both codecs' packets arrive
    // out of their own sequence spaces, which is exactly what produced the
    // "expected=4856 got=1" discontinuity / -12735 renderer error / non-
    // monotonic-playout-target evidence from that test. `activeAudioIsPCM`
    // is now latched ONCE per audio generation, at every site that already
    // resets `audioConfigSent`/`audioPacketSeq` (`beginAudioGeneration`) —
    // a live defaults change only takes effect the next time one of those
    // sites runs (Audio Off→On rebuild, pause/resume, or reconnect), never
    // mid-generation. Diagnostic only — never affects a Release build, and
    // production AAC behavior is byte-for-byte unchanged when this is false.
    private var activeAudioIsPCM = false
    private var pcmConfigSent = false
    private var pcmPacketSeq: UInt32 = 0
    #endif

    /// Call at every point that starts a fresh audio generation (capture
    /// start, Audio Off→On, pause, stop, reconnect) — resets
    /// `audioConfigSent`/`audioPacketSeq` (and the PCM counterparts) as one
    /// atomic unit with bumping `audioGeneration`, and, in DEBUG, latches
    /// this generation's codec choice from `audioDebugMode` (see
    /// `activeAudioIsPCM`'s doc comment — never read live per-packet).
    /// Must run on `queue` (all its call sites already do).
    private func beginAudioGeneration() {
        audioConfigSent = false
        audioPacketSeq = 0
        let generation = pipelineState.beginAudioGeneration()
        #if DEBUG
        pcmConfigSent = false
        pcmPacketSeq = 0
        activeAudioIsPCM = UserDefaults.standard.string(forKey: "audioDebugMode") == "pcm"
        // FORENSIC NOTE: a previous pass's instructions told the user to
        // `defaults write com.raisecaterror.meowdisplay.mac.debug ...` — the
        // upstream/tracked bundle ID (`project.yml`). This checkout's local
        // signing override (`project.local.yml`, see repo CLAUDE.md) rebuilds
        // the Debug target as `com.raisecaterror.meowdisplay.mac.debug`, so
        // every one of those `defaults write` calls silently missed the
        // running process's actual domain — `UserDefaults.standard` itself
        // was never the bug, only the hardcoded domain in prior instructions
        // was. Self-report the REAL running identifier every generation so
        // this can never go stale again, independent of which project file
        // built the running binary.
        Log.info("audioTrace: generation=\(generation) codec=\(activeAudioIsPCM ? "PCM" : "AAC") starting bundleID=\(Bundle.main.bundleIdentifier ?? "?")")
        let encoder = audioCaptureEncoder
        Task {
            let status = await encoder.debugDiagnosticStatus()
            Log.info("audioTrace: diagnostics audioPCMCompareDump=\(status.pcmCompareDumpEnabled) audioLocalRoundTrip=\(status.localRoundTripEnabled) audioDebugDump=\(status.debugDumpEnabled) dumpDirectory=\(status.dumpDirectory)")
        }
        #endif
    }

    private var capturePixelsWide = 0
    private var capturePixelsHigh = 0
    /// What the live display stream is configured with (`queue` only), kept
    /// with the stream it belongs to. A live change edits a copy and applies
    /// every field (see `DisplayCaptureSettings`).
    private struct LiveCaptureConfiguration {
        /// Weak, so a stopped stream isn't kept alive by its settings.
        weak var stream: SCStream?
        var settings: DisplayCaptureSettings
    }
    private var liveCapture: LiveCaptureConfiguration?
    /// The last configuration update sent to ScreenCaptureKit. The next one
    /// waits for it, so updates land in the order they were asked for and the
    /// newest settings are the ones that stick.
    private var pendingCaptureUpdate: Task<Void, Error>?
    private let authenticatedSession = AuthenticatedSessionState()
    private var activeConnectionGeneration: UInt64 = 0
    /// `remoteEndpoints` (PROTOCOL.md 6.17), `queue` only.
    private var remoteEndpointsOutbox = RemoteEndpointsOutbox()
    private var remoteEndpointsInbound = RemoteEndpointsRateGate()
    /// Written only on `queue`, together with `captureOwnership` (see
    /// `haltCaptureLifecycle`/`beginStart`); this lock-guarded mirror is how
    /// capture-start tasks and main-thread display checks observe a stop
    /// without touching queue-owned state.
    private let stoppedMirror = QueueOwnedFlag()
    private var stopped: Bool { stoppedMirror.get() }
    /// Lets `onQueueSync` run inline when already on `queue`.
    private let queueKey = DispatchSpecificKey<Void>()
    // The liveness monitors are self-rescheduling chains guarded only by
    // `stopped`; arm them at most once per instance so a double start() can't
    // stack parallel loops (the failure mode behind #75). Mirrors the
    // `monitorsStarted` guard the iOS PhoneReceiver already uses.
    private var monitorsStarted = false

    // Disconnect detection: before the first connection we dial patiently
    // (the user may start the Mac side first); once connected, a device that
    // stays gone past the grace ends the session via onDisconnected.
    private var everConnected = false
    /// Redials since the transport was last up (`ReconnectPolicy.retryDelay`).
    private var redialAttempts = 0
    private var disconnectedSince: Date?
    private let disconnectGraceSeconds: TimeInterval = 10
    /// Auto-Reconnect preference (Mac Sender's own local Settings toggle).
    /// `queue`-confined like the rest of this class's connection state; set
    /// by `SenderController` at session creation and live-updated by
    /// `applyAutoReconnectPreferenceChange` when the user flips the toggle.
    /// Gates only `scheduleReconnect`'s automatic in-place retry — see
    /// `ReconnectPolicy`.
    var autoReconnectEnabled = true
    /// This Mac dials a discovered service on its own (Auto-Connect or a pipeline rebuild),
    /// not for an explicit Connect. Set by `SenderController` before `beginStart()`; decides
    /// whether a never-connected session ends when that service is withdrawn
    /// (`ReconnectPolicy.endsWhenServiceWithdrawn`).
    var startedAutomatically = false
    /// This logical session's invitation (pv 21). Set by `SenderController`
    /// before `beginStart()`, then `queue`-confined like the rest of the
    /// connection state. Its `id` is reused on every re-hello/in-place
    /// reconnect so the receiver recognizes a session it already accepted.
    var sessionInvitation = SessionInvitation(initiator: .sender, intent: .automatic, mode: .extend)
    /// A receiver-initiated request this Mac's own user has not yet approved.
    var needsSenderApproval = false
    /// Which connection is verified and admitted, and which one holds the
    /// input grant (see SenderSessionAuthorization.swift). Capture waits on
    /// its admission (`awaitSessionAdmission`); media, cursor, capture
    /// starts, input and Mac-wide receiver requests all check it for the
    /// LIVE connection, never for an earlier one.
    private let sessionAuthorization = SenderSessionAuthorization()
    private var admissionContinuation: CheckedContinuation<UInt64, Error>?
    private var lastPublishedInvitationProgress: SessionInvitationProgress?
    /// A `promoteInteractiveWake` that arrived before its connection was
    /// admitted; performed on admission of that same connection.
    private var pendingPromoteGeneration: UInt64?
    /// A clipboard `join` that arrived before its connection was admitted, or while this Mac was
    /// locked. A device asks once per connection, right after the welcome, so its request can
    /// overtake its own acceptance. Handed over once both allow it, on that same connection only.
    private var heldClipboardJoin: (generation: UInt64, message: [String: Any])?
    /// The invitation intent of the most recently admitted connection,
    /// recorded at its admission. `StartWakePolicy` reads it for exactly that
    /// generation, so an earlier connection's manual intent never reaches a
    /// later one. `queue` only.
    private var admittedSessionIntent: AdmittedSessionIntent?
    /// A rotation re-hello that arrived while its connection was not yet
    /// admitted: the rebuild runs once that connection is admitted.
    private var deferredRotationRebuild = false

    private var lastHello: PhoneInfo?
    /// The display stays awake while a device watches (see `StreamingDisplayAwake`). `queue` only.
    private let streamingDisplayAwake = StreamingDisplayAwake()
    /// TCP/QUIC choice inside the network route (`TransportProtocolSelection.swift`).
    /// `queue`-confined. Sticky per logical session (this sender's lifetime).
    private var protocolSelector = TransportProtocolSelector()
    /// The per-device Network Transport setting, read at session creation and
    /// live-updated by `applyNetworkTransportPreference`.
    private var networkPreference: NetworkTransportPreference
    /// The protocol of the dial in flight / the connection in use.
    private var dialingProtocol: NetworkTransportProtocol?
    private struct ApplicationReadySession {
        let info: PhoneInfo
        let generation: UInt64
    }
    private var helloContinuation: CheckedContinuation<ApplicationReadySession, Error>?
    /// A replaced injector first releases whatever it holds: the new one would ignore the
    /// matching ups, leaving a button or key down on the Mac.
    private var inputInjector: InputInjector? {
        willSet { if newValue !== inputInjector { inputInjector?.cancelActiveInput() } }
    }
    /// Where every injector this sender creates posts its events: the HID
    /// event tap, except in the DEBUG input test harness.
    private var inputEventSink: SyntheticEventSink = HIDEventTapSink()
    #if DEBUG
    /// Input test harness: every control message this sender writes.
    private var sentControlObserverForTesting: (@Sendable (String) -> Void)?
    /// Replaces the live display sleep reading in the admission snapshot.
    private var displaysAsleepForTesting: Bool?
    #endif
    /// Window mode only: this receiver's window workspace (queue-confined reference).
    private var workspaceEngine: WindowWorkspaceEngine?
    /// Window/app/display browsing for this receiver in every display mode (Stage Peek over Mirror/Extend).
    private var windowBrowser: WindowBrowserService?
    private var trackpadPeekBrowser: WindowBrowserService?
    private var trackpadPeekToken: UUID?
    private let trackpadPeekAuthority = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private var workspaceExtendedDisplay: VirtualDisplay?
    private var workspaceExtendedDisplayOperationInFlight = false
    /// Remote Finder for this session (created on its first request; `queue` only).
    private var fileBrowser: RemoteFileBrowser?
    /// Display arrangement editing for this session (created on its first request; `queue` only).
    private var displayArrangement: DisplayArrangementService?
    /// Window mode: whose sound the audio stream carries (`queue` only).
    private var windowAudioSources: WindowAudioSources?
    private var windowAudioGeneration: UInt64 = 0
    // Lock-guarded mirror of `sessionAuthorization`'s input grant for
    // `InputInjector`, which re-checks it under its own lock at injection
    // time; `DeviceSession` only ever mirrors it for display via
    // `onSessionInputGrantChanged`. Never persisted, and never carried from
    // one connection to the next: it is cleared whenever the transport
    // generation changes (reconnect, `switchTransport`, the transport
    // controller's own migration), so the receiver must ask again on the
    // new connection.
    private let sessionInputGrant = SessionInputGrantBox()
    private let inputRequestRevision = OSAllocatedUnfairLock(initialState: UInt64(0))
    private var nativeAppGestureState = NativeAppGestureSessionState()
    private var loggedNativeGestureLimitation = false

    // Liveness: both sides ping every 2s; if nothing arrives for 5s the link
    // is half-open (e.g. usbmuxd accepted but the device is gone) — reconnect.
    private var lastReceived = Date()

    // Session created after the receiver went to sleep: it refuses
    // connections until its screen is back, so dial failures mean "asleep",
    // not "app closed" — surface that instead of the usual hints. Cleared by
    // the first successful connection.
    private var awaitingWake: Bool

    // A capture that keeps dying is not coming back on its own (capture
    // authorization revoked, or saved display state blocks the identity) —
    // retrying forever spams WindowServer with create/destroy cycles and,
    // after a user-initiated stop, amounts to defying the user. Counted per
    // failed recovery round, reset by a capture that comes back up. On
    // `queue`.
    private var captureRecoveryBudget = CaptureRecoveryBudget()
    private var captureRecoveryScheduled = false
    #if DEBUG
    private var suppressCaptureRecoveryTimerForTesting = false
    /// Every capture start fails, as on a Mac without Screen Recording permission (CI's runners).
    private var refuseCaptureForTesting = false
    /// Remote Finder's folders and home folder, in place of the owner's (`useRemoteFileRootsForTesting`).
    private var remoteFileRootsForTesting: (roots: [RemoteFileRoot], home: URL)?
    #endif
    // Display sleep and screen lock make every recovery attempt fail until
    // the user is back, so rounds are deferred instead of spent on them —
    // otherwise any sleep longer than the budget ends the session. Set while
    // deferring so the wait logs once. On `queue`.
    private var waitingForConsole = false

    // Consecutive actively-refused dials on a previously connected session.
    // Refusal is unambiguous: the device is reachable but nothing listens,
    // so the app was quit (a suspended app's kernel still accepts, and a
    // network blip times out instead of refusing). Three in a row (~3s)
    // ends the session early; the full 10s grace stays reserved for the
    // ambiguous failure kinds.
    private var consecutiveRefusals = 0
    private let refusalsBeforeGivingUp = 3
    private var dropsTotal: Int { pipelineState.dropsEncTotal + pipelineState.dropsNetTotal }

    // Local cursor echo: a cursor baked into the video carries the full
    // capture→encode→stream→display latency (~30ms perceived). Instead we
    // hide it from capture and stream its position on the control channel —
    // the phone draws it locally on the ~2ms path the touches use.
    // Escape hatch: `defaults write com.raisecaterror.meowdisplay.mac localCursor -bool false`.
    private let localCursor = UserDefaults.standard.object(forKey: "localCursor") == nil
        || UserDefaults.standard.bool(forKey: "localCursor")
    private var cursorTimer: DispatchSourceTimer?
    private var cursorImageTimer: DispatchSourceTimer?
    // Cable upgrade (PROTOCOL.md 6.4): while a WiFi session runs, probe the
    // receiver's advertised addresses over non-WiFi paths and migrate the
    // session the moment one answers — the Mac-to-Mac analogue of the
    // iPhone's WiFi→USB transport switch. Mechanism (timer/monitor/probe
    // connections/generation) lives on `transportController`; only the
    // dialing INPUTS (peer addresses, current transport) stay here.
    private var peerAddrs: [String] = []
    // route/direct-link classification, upgrade-probe timer/monitor state,
    // and dial generation all live on `transportController` now — see
    // MacSenderTransportController.swift.
    private var lastCursorSent: (x: Double, y: Double, visible: Bool) = (-1, -1, false)
    /// After a reset: nothing counts as sent, and the receiver may still show a cursor from
    /// before (a rebuild keeps its connection), so the next poll sends either a position or
    /// one hidden report.
    private static let cursorEchoUnsent: (x: Double, y: Double, visible: Bool) = (-1, -1, true)
    /// Mirror/Extend: hidden reports with the cursor's position on another display.
    private var offDisplayCursor = OffDisplayCursorReports()
    /// Window mode: the last hidden report carried an off-pane position (a plain hidden report
    /// must follow when it no longer applies, so the receiver drops its locator).
    private var offPaneReported = false
    /// Main-thread sprite polling races sender-queue resets on reconnect and lock transitions.
    private let cursorSpriteCache = OSAllocatedUnfairLock(initialState: CursorSpriteCache())
    private var cursorSeq: UInt64 = 0
    // Caret-following Zoom While Typing (PROTOCOL.md 6.11): while this
    // receiver has control and reports its keyboard open, the focused text
    // caret's rectangle is read through Accessibility and sent to it. Used
    // on `queue` only; the reads themselves run on the shared reader queue.
    private static let textCaretReadQueue = DispatchQueue(label: "textCaret.reader", qos: .userInitiated)
    private var textCaretSeq: UInt64 = 0
    private lazy var textCaretFollower = TextCaretFollower(
        provider: AXFocusedCaretProvider(), readQueue: Self.textCaretReadQueue, ownerQueue: queue,
        isPermitted: { [weak self] in self?.textCaretFollowingPermitted() ?? false },
        normalize: { [weak self] in self?.normalizedTextCaret($0) },
        send: { [weak self] in self?.sendTextCaret($0) })
    private var captureDisplayID: CGDirectDisplayID = 0
    private let captureLifecycleLock = NSLock()
    private var captureLifecycle = CaptureLifecycleState()
    // ScreenCaptureKit and VideoToolbox finish work asynchronously. During a
    // rotation, an old capture callback or a late encoder completion must not
    // put a frame from the retired display onto this device's new socket.
    // Bumped on `queue` but read from the SCK sample queue and the VideoToolbox
    // callback queue, so it lives on `pipelineState` like the other counters
    // those callbacks touch — read it via `captureGenerationNow`.
    // Bounded encoder-failure safety net (PART 8): the theoretical
    // `EncoderCapability` ceiling should prevent a size x fps combination
    // the hardware can't sustain, but real hardware may still be stricter.
    // If a freshly (re)started encoder generation produces ZERO successful
    // frames within `encodeFailureStreakLimit` attempts, that is treated as
    // proof of the same class of failure, not a transient glitch — recover
    // once by dropping to the next lower supported FPS tier rather than
    // leaving the receiver black forever. Guarded on `pipelineState` like
    // the other per-generation counters the encode callback touches;
    // `encoderRecoveryDowngradedGeneration` ensures at most one downgrade
    // per generation, so a persistently broken encoder degrades once and
    // then surfaces as an ordinary capture-recovery/failed-session instead
    // of bouncing between FPS levels forever.
    private var encodeFailureStreakLimit: Int { pipelineState.encodeFailureStreakLimit }
    private var captureGenerationNow: UInt64 { pipelineState.captureGenerationNow }
    #if DEBUG
    // BLACK-VIDEO forensics (SCK stage) — `didOutputSampleBuffer`'s `queue`-
    // confined per-generation frame counter; see its call site.
    private var debugSCKFrameLogGeneration: UInt64?
    private var debugSCKFrameLogCount = 0
    #endif

    // Mirror display inventory (P1): a connected/external display appearing
    // or disappearing must refresh what a receiver's Manual picker can
    // choose from — main-thread only, `sendMirrorDisplayState` itself hops
    // onto `queue`.
    private var mirrorDisplayTopologyObserver: NSObjectProtocol?

    // Post-wake SCK reconstruction (Mirror mode only) — see
    // `runWakeCaptureRecovery`. `wakeCaptureObserver`/scheduling flags are
    // `queue`-confined like the rest of the capture-recovery state; the two
    // "awaiting" generations are read from the SCK sample-buffer callback
    // and the VideoToolbox encode-completion callback (different queues),
    // so — like `captureGeneration`/`audioGeneration` — they live on
    // `pipelineState`.
    private var wakeCaptureObserver: NSObjectProtocol?
    private var displaySleepObserver: NSObjectProtocol?
    // Not itself part of the wake-capture-recovery machinery above — this is
    // the fixed 60s post-authentication display/system-sleep stabilization
    // hold (see WakeStabilizationAssertion), armed for every route.
    private var wakeStabilizationAssertion: WakeStabilizationAssertion?
    // The connection generation `wakeStabilizationAssertion` was last armed
    // for (see `SessionStabilizationPolicy`) — distinct from the explicit
    // `promoteInteractiveWake` wire handler, which still begins the same
    // assertion on its own. `queue`-confined, like `reportRoute`.
    private var sessionStabilizationArmedGeneration: UInt64?
    // Set only while `offerExtendOrFailMirror` is actively waiting on a
    // headless-Mirror "Use Extend?" offer, scoped to the connection
    // generation it was sent for — exactly one pending offer per
    // generation. Cleared on timeout, on `stop()`, or found stale (a
    // different generation) by the poll itself.
    private var mirrorUnavailableOfferGeneration: UInt64?
    private var wakeCaptureRecoveryScheduled = false
    /// `queue` only. A Window-mode start is waiting for a sleeping display
    /// (`awaitWindowCarrierReadiness`) and will start the carrier stream
    /// itself: the wake it asked for must not start one too (#255).
    private var windowStartAwaitingDisplay = false
    /// `queue` only. A re-admission's capture reconcile was left to a Window start holding the
    /// carrier; it runs when the hold ends, in case that start ended without building one.
    private var readmissionReconcileDeferred = false
    private var wakeCaptureRecoveryRunning = false
    // Display-topology generation (distinct from `captureGeneration`/session
    // generation): bumped on every topology-changing notification so an
    // async post-event health re-check that finishes after a NEWER topology
    // event started can recognize itself as stale and no-op instead of
    // acting on outdated readings. `queue`-confined.
    private var topologyGenerationNow: UInt64 = 0
    private var wakeCaptureAwaitingFirstFrameGeneration: UInt64? {
        get { pipelineState.wakeCaptureAwaitingFirstFrameGeneration }
        set { pipelineState.wakeCaptureAwaitingFirstFrameGeneration = newValue }
    }
    private var wakeCaptureAwaitingEncodedFrameGeneration: UInt64? {
        get { pipelineState.wakeCaptureAwaitingEncodedFrameGeneration }
        set { pipelineState.wakeCaptureAwaitingEncodedFrameGeneration = newValue }
    }

    // Input latency: touches arrive stamped in our clock (the phone applies
    // its sync offset); delta to now = network + deframe + dispatch.
    private var inputLatencies: [Double] = []
    // These policies bound noisy paths while retaining an explicit record when
    // details were suppressed. Unknown types and unparseable messages live on
    // `queue` with the rest of the control-connection state; encoder failures
    // (submit and output-callback, kept as separate policies so "submit
    // failed" and "output rejected" stay distinguishable) live on
    // `pipelineState` with the other pipeline counters.
    private var unknownTypeLogPolicy = UnknownControlTypeLogPolicy()
    // A framing desync feeds this garbage at the peer's message rate until the
    // watchdog redials, so it needs the same treatment. Detail is the byte
    // count of the last message that would not parse.
    private var unparseableControlLogPolicy = ThrottledLogPolicy<Int>()
    // Capture cadence: SCK only emits on content change, so the phone can't
    // tell "Mac rendered 45fps" from "frames got lost" — count deliveries here.
    private var capFrames = 0
    private var capWindowStart = Date()

    private var framesSent = 0
    private var bytesSent = 0
    private var statsWindowStart = Date()

    // Outbound-writer liveness (MEDIA DEATH forensics — see `sendFramed`'s
    // completion handler and `scheduleWatchdog`). The connection's own
    // read-direction health says nothing about the write direction: a stuck
    // socket-send buffer (e.g. the peer's own read loop wedged) leaves
    // `connectionReady` true and inbound control traffic flowing fine —
    // exactly "connected, input works, but media silently stopped" — with
    // no NWConnection state transition to notice it by. This tracks the
    // last time ANY queued write actually completed so the watchdog can
    // tell "no video right now because the screen is static" apart from
    // "nothing is draining the socket at all".
    private var lastSendCompletionAt = Date()
    private var sendStallReported = false

    // ScreenCaptureKit emits frames only when content changes. After a
    // reconnect on a static screen there is nothing to hang the forced
    // keyframe on — so keep the last frame around and re-encode it.
    /// Written by the capture callback on `queue` and cleared by `invalidateCapturePipeline`, which
    /// also runs from this class's nonisolated `async` methods: locked (audit C8).
    private struct LastFrame {
        var pixelBuffer: CVPixelBuffer?
        var capturedAt = Date.distantPast
    }
    private let lastFrameState = OSAllocatedUnfairLock(uncheckedState: LastFrame())
    private var lastPixelBuffer: CVPixelBuffer? {
        get { lastFrameState.withLockUnchecked { $0.pixelBuffer } }
        set { lastFrameState.withLockUnchecked { $0.pixelBuffer = newValue } }
    }
    private var lastCaptureAt: Date {
        get { lastFrameState.withLockUnchecked { $0.capturedAt } }
        set { lastFrameState.withLockUnchecked { $0.capturedAt = newValue } }
    }
    /// Debounced replay after encoder/send backpressure drops a frame.
    /// At most one timer is active; each new drop resets the 30ms deadline.
    private var dropReplayTimer: DispatchSourceTimer?
    /// Settings ▸ Streaming ▸ Experimental, as last applied. `queue` only.
    private var experimental: ExperimentalStreamingSettings
    /// Sharpen Still Screens (`StillScreenRefinement`). `queue` only.
    private var stillRefinement = StillScreenRefinement()
    private var stillRefinementTimer: DispatchSourceTimer?
    /// The capture generation the pending refinement belongs to: a pause or
    /// capture restart bumps it, and that refinement is dropped.
    private var stillRefinementGeneration: UInt64 = 0
    /// The encoder's frame rate, which paces the re-encodes. Set wherever the
    /// encoder is created, read on `queue`.
    private let stillRefinementFPS = OSAllocatedUnfairLock(initialState: 60)
    /// Encoder timestamps around re-encodes (`StillRefinementTimestampFloor`). `queue` only.
    private var stillRefinementTimestamps = StillRefinementTimestampFloor()
    /// Keep Remote Connections Ready (`RemoteKeepWarm`). `queue` only.
    private var keepWarm = RemoteKeepWarm()
    private var keepWarmTimer: DispatchSourceTimer?
    /// When `keepWarmTimer` fires next. `queue` only.
    private var keepWarmDueAt: TimeInterval?
    /// The current dial goes through the integrated Tailscale node, whose own
    /// TCP stack shrinks its window after idle. `queue` only.
    private var dialThroughTailnetNode = false
    /// Uptime of the last write to the connection other than a keep-warm
    /// message. Written from any context.
    private let lastWriteUptime = OSAllocatedUnfairLock(initialState: TimeInterval(0))

    /// Extend virtual-display shape (PROTOCOL.md 6.7). Seeded from the Mac's
    /// global default at construction; once a peer's own stored preference
    /// (or a live `extendShapeRequest`) is known, it takes over for this
    /// peer specifically — see `applyExtendShape`.
    private var extendShapePreference: ExtendDisplayShapePreference
    /// Desktop Size the live Extend display actually reached (set once a
    /// mode's capture is running; unchanged by a rolled-back attempt).
    private var reachedDesktopSize: ExtendDesktopSize?
    /// Points plan of the most recent Extend setup/resize attempt, so the
    /// reconfigure loop can tell whether the stored preference moved while
    /// that attempt was running.
    private var lastAttemptedExtendPlan: ExtendDisplayPlan?
    /// Receiver-enforced max-FPS preference (PART 2/3). Same seeding
    /// convention as `extendShapePreference`: the Mac-wide/constructor
    /// default until a peer's own stored preference (or a live
    /// `maxFPSRequest`) is known, at which point it takes over for this
    /// peer specifically — see `applyMaxFPS`.
    private var receiverMaxFPSPreference: ReceiverMaxFPSPreference

    init(transport: SenderTransport, name: String, mode: CaptureMode,
         quality: StreamQuality = .best, displaySerial: UInt32 = 0x0001,
         identityOffset: UInt32 = 0, awaitingWake: Bool = false,
         videoEnabled: Bool = true, mirrorDisplayUUID: String? = nil,
         streamingProfile: StreamingProfile = .performance, customFPS: Int? = nil,
         extendShapePreference: ExtendDisplayShapePreference = .standard,
         receiverMaxFPSPreference: ReceiverMaxFPSPreference = .standard,
         streamingPriority: StreamingPriority = .auto,
         codecPreference: CodecPreference = .auto,
         streamingMode: StreamingMode? = nil,
         customFrameRateSelection: CustomFrameRateSelection? = nil,
         adaptiveAutomatic: Bool = false,
         experimental: ExperimentalStreamingSettings = .standard) {
        self.transport = transport
        self.endpointName = name
        self.mode = mode
        self.quality = quality
        self.mirrorDisplayUUID = mirrorDisplayUUID
        self.displaySerial = displaySerial
        self.baseIdentityOffset = identityOffset
        self.awaitingWake = awaitingWake
        self.desiredVideoEnabled = videoEnabled
        self.streamingProfile = streamingProfile
        self.customFPS = customFPS
        self.reportedStreamingMode = streamingMode
        self.reportedCustomFrameRate = customFrameRateSelection
        self.adaptive = AdaptiveStreamingCoordinator(
            enabled: adaptiveAutomatic, streamingMode: streamingMode, displayMode: MacSender.adaptiveMode(mode),
            log: { Log.info($0) })
        self.adaptiveMeasuresEncodeLatency = adaptive.announcesAdaptive
        self.experimental = experimental
        self.extendShapePreference = extendShapePreference
        self.receiverMaxFPSPreference = receiverMaxFPSPreference
        self.streamingPriority = streamingPriority
        self.pipelineState = MacSenderPipelineState(
            maxPendingEncodes: StreamingPriorityPolicy.maxPendingEncodes(for: streamingPriority),
            deliveryPolicy: VideoDeliveryWindow.policy(for: streamingPriority))
        self.codecPreference = codecPreference
        self.networkPreference = NetworkTransportPreferenceStore.load(peerID: transport.tls.peerID)
        self.transportController = MacSenderTransportController(
            queue: queue, endpointName: name, statusSink: statusSink)
        super.init()
        queue.setSpecific(key: queueKey, value: ())
        transportController.delegate = self
        selfBox.install(self)
        adaptive.applier = self
        adaptive.recorder = diagnostics
    }

    // MARK: - Queue ownership

    /// Runs `body` on `queue` — the owner of the capture stream, `stopped`
    /// and the capture lifecycle — and hands its result back to an async
    /// caller. Throws `CancellationError` once the sender is gone.
    private func onQueue<T: Sendable>(_ body: @escaping @Sendable (MacSender) throws -> T) async throws -> T {
        let selfBox = self.selfBox
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let sender = selfBox.currentOnQueue() else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                continuation.resume(with: Result { try body(sender) })
            }
        }
    }

    /// Runs `body` on `queue` synchronously, inline when already there — for
    /// callers whose effect must be complete when they return (`stop()`,
    /// `beginStart()`). Safe from the main thread: nothing on `queue` ever
    /// waits on the main thread.
    private func onQueueSync(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            queue.sync(execute: body)
        }
    }

    /// `queue` only: ends the capture lifecycle — no capture start may begin
    /// or commit after this — and returns the stream the caller must stop.
    private func haltCaptureLifecycle() -> SCStream? {
        dispatchPrecondition(condition: .onQueue(queue))
        let released = captureOwnership.stop()
        stoppedMirror.set(true)
        return released
    }

    /// `queue` only: releases the stream for a rebuild (Video Off,
    /// reconfigure, resume, wake recovery, a stale Extend display), which
    /// also invalidates a capture start still in flight. Returns the stream
    /// the caller must stop.
    private func releaseCaptureStream() -> SCStream? {
        dispatchPrecondition(condition: .onQueue(queue))
        return captureOwnership.releaseStream()
    }

    // MARK: - Lifecycle

    private func captureStateSnapshot() -> CaptureLifecycleState {
        captureLifecycleLock.lock()
        defer { captureLifecycleLock.unlock() }
        return captureLifecycle
    }

    @discardableResult
    private func updateCaptureState(
        _ update: (inout CaptureLifecycleState) -> Bool
    ) -> Bool {
        captureLifecycleLock.lock()
        let previous = captureLifecycle.phase
        let accepted = update(&captureLifecycle)
        let current = captureLifecycle.phase
        captureLifecycleLock.unlock()
        guard previous != current else { return accepted }
        let sink = statusSink
        Task { @MainActor in sink.publishCaptureLifecycleChanged(current) }
        return accepted
    }

    /// Called on the sender queue while framing control messages.
    private func sendDisplayState(_ state: DisplayState) {
        sendJSONFrame("{\"type\":\"displayState\",\"state\":\"\(state.rawValue)\"}")
    }

    private func sendDisplayModeState() {
        sendJSONObject(["type": WireMessage.displayModeState,
                        "mode": mode.wireValue(receiverSupportsWindow: lastHello?.supportsWindowWorkspace == true)])
    }

    func pushDisplayModeState() {
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.sendDisplayModeState() }
    }

    /// Broadcasts `mirrorUnavailable` outside the headless-Mirror-STARTUP
    /// offer flow (`offerExtendOrFailMirror`) — used when an already-
    /// connected receiver requests Mirror via `displayModeRequest` while
    /// this Mac has no usable physical display (see
    /// `SenderController.requestMode`'s authoritative rejection). Reuses
    /// the exact same wire message; the receiver tells the two contexts
    /// apart by its own already-confirmed mode (see
    /// `StreamReceiver`'s handling) — no new field, no new message type.
    func pushMirrorUnavailable() {
        let selfBox = self.selfBox
        queue.async {
            selfBox.currentOnQueue()?.sendJSONObject(["type": WireMessage.mirrorUnavailable, "reason": "noUsablePhysicalDisplay"])
        }
    }

    /// PROTOCOL.md 6.7. Meaningful only in Extend, but harmless to send
    /// regardless of mode (same pattern as `sendVideoState`/`sendAudioState`
    /// — an old/mirror-mode receiver simply ignores it), so every
    /// capture-start call site can send it unconditionally.
    private func sendExtendShapeState() {
        guard let info = lastHello,
              info.protocolVersion >= WireProtocol.extendShapeWireVersion else { return }
        // Always carries `desktopSize` (PROTOCOL.md 6.7: its presence tells
        // the receiver this Mac supports it).
        var dict = reportedExtendShape.wireFields
        dict["type"] = WireMessage.extendShapeState
        sendJSONObject(dict)
    }

    /// The shape/Desktop Size actually in effect, which can differ from the
    /// stored request when an in-place resize rolled back to the last usable
    /// mode — pickers then snap back to what was really reached.
    private var reportedExtendShape: ExtendDisplayShapePreference {
        var reported = extendShapePreference
        if mode == .extend, virtualDisplay != nil, let reached = reachedDesktopSize {
            reported.desktopSize = reached
        }
        return reported
    }

    /// The Mac's own per-device Extend Display control (`ReceiverDeviceDetailView`)
    /// drives this directly — the exact same authoritative path a receiver's
    /// own `extendShapeRequest` takes, so both directions of PROTOCOL.md 6.7
    /// stay one source of truth.
    func requestExtendShape(_ preference: ExtendDisplayShapePreference) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), let info = self.lastHello else { return }
            self.applyExtendShape(preference, info: info)
        }
    }

    /// Applies an Extend shape change (from either direction), persists it
    /// per-peer, reports it back, and — while Extend is actually active —
    /// safely reconfigures the virtual display through the same
    /// generation-guarded `reconfigure` path a rotation already uses.
    /// Called on `queue`.
    private func applyExtendShape(_ preference: ExtendDisplayShapePreference, info: PhoneInfo) {
        guard preference != extendShapePreference else {
            sendExtendShapeState()
            return
        }
        extendShapePreference = preference
        if let peerID = info.id { ExtendDisplayShapeStore.save(preference, peerID: peerID) }
        let sink = self.statusSink
        Task { @MainActor in sink.publishExtendShapeChanged(preference) }
        guard mode == .extend, virtualDisplay != nil else {
            sendExtendShapeState()
            return
        }
        let selfBox = self.selfBox
        Task {
            guard let self = selfBox.resolve() else { return }
            await self.reconfigure(info)
            self.queue.async {
                guard let self = selfBox.currentOnQueue() else { return }
                // Report what was actually reached (a rolled-back resize
                // keeps the old mode) so the Mac's and the receiver's
                // pickers both snap back instead of showing a size that
                // never took effect.
                let reported = self.reportedExtendShape
                let sink = self.statusSink
                Task { @MainActor in sink.publishExtendShapeChanged(reported) }
                self.sendExtendShapeState()
            }
        }
    }

    /// The Extend points plan for `info` from the CURRENT stored preference
    /// (the per-peer store wins over the in-memory copy, exactly as in
    /// `setupExtend`/`resizeExistingDisplay`).
    private func currentExtendPlan(for info: PhoneInfo) -> ExtendDisplayPlan {
        if let peerID = info.id, let stored = ExtendDisplayShapeStore.load(peerID: peerID) {
            extendShapePreference = stored
        }
        let physicalAspect = Double(info.pixelsWide) / Double(info.pixelsHigh)
        let resolvedAspect = extendShapePreference.resolvedAspect(receiverPhysicalAspect: physicalAspect)
        return ExtendDisplayPlan.resolve(
            receiverPixelsWide: info.pixelsWide, receiverPixelsHigh: info.pixelsHigh,
            aspect: resolvedAspect, desktopSize: extendShapePreference.desktopSize)
    }

    /// PART 4/9: unlike `sendExtendShapeState`, max-FPS state is meaningful
    /// in both Mirror and Extend, so every hello/capture-start call site can
    /// send it unconditionally — an old receiver simply ignores it.
    /// `capturePixelsWide/High` being 0 (no capture has started yet) still
    /// reports a real `encoderSafeFPS`/`effectiveFPS`/`availableTiers` off
    /// the receiver's advertised capability alone, so a receiver sees a
    /// sane picker before the first frame.
    private func sendMaxFPSState() {
        guard let info = lastHello,
              info.protocolVersion >= WireProtocol.maxFPSWireVersion else { return }
        let width = capturePixelsWide
        let height = capturePixelsHigh
        let encoderSafeFPS = (width > 0 && height > 0)
            ? EncoderCapability.codecSafeFPS(width: width, height: height)
            : (EncoderCapability.supportedFPSTiers.last ?? StreamingFPSPolicy.hardCapFPS)
        let result = StreamingFPSPolicy.effectiveFPS(
            profile: streamingProfile, requestedFPS: customFPS, receiverMaxFPS: info.maxFPS,
            userMaxFPS: receiverMaxFPSPreference.userCeilingFPS, encoderSafeFPS: encoderSafeFPS)
        let requestedFPS = StreamingFPSPolicy.profileRequestedFPS(profile: streamingProfile, requestedFPS: customFPS)
        let availableTiers = StreamingFPSPolicy.availableUserCeilingTiers(
            receiverMaxFPS: info.maxFPS, encoderSafeFPS: encoderSafeFPS)
        var dict = MaxFPSStateUpdate(preference: receiverMaxFPSPreference, availableTiers: availableTiers,
                                      encoderSafeFPS: encoderSafeFPS, requestedFPS: requestedFPS,
                                      effectiveFPS: result.fps, reason: result.reason.rawValue).wireFields
        dict["type"] = WireMessage.maxFPSState
        sendJSONObject(dict)
    }

    /// The Mac's own per-device max-FPS control (`ReceiverDeviceDetailView`)
    /// drives this directly — same authoritative path a receiver's own
    /// `maxFPSRequest` takes, so both directions stay one source of truth.
    func requestMaxFPS(_ preference: ReceiverMaxFPSPreference) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), let info = self.lastHello else { return }
            self.applyMaxFPS(preference, info: info)
        }
    }

    /// Applies a max-FPS change (from either direction), persists it
    /// per-peer, reports it back, and — while capture is actually live —
    /// reconfigures the running pipeline in place rather than tearing
    /// anything down (same pattern as `applyAudioEnabled`'s live
    /// `stream.updateConfiguration`). Called on `queue`.
    private func applyMaxFPS(_ preference: ReceiverMaxFPSPreference, info: PhoneInfo) {
        guard preference != receiverMaxFPSPreference else {
            sendMaxFPSState()
            return
        }
        receiverMaxFPSPreference = preference
        if let peerID = info.id { ReceiverMaxFPSStore.save(preference, peerID: peerID) }
        let sink = self.statusSink
        Task { @MainActor in sink.publishMaxFPSChanged(preference) }
        applyEffectiveFPSChange()
        sendMaxFPSState()
    }

    /// `queue` only. Changes the live display stream's settings and sends all
    /// of them to ScreenCaptureKit, after any update already in flight (see
    /// `DisplayCaptureSettings`: a configuration with one field set would
    /// reset the rest). Nil when `stream` isn't the stream they belong to.
    private func updateLiveCapture(_ stream: SCStream,
                                   _ change: (inout DisplayCaptureSettings) -> Void) -> Task<Void, Error>? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard var live = liveCapture, live.stream === stream else {
            Log.info("capture: no settings for the live stream, update skipped")
            return nil
        }
        change(&live.settings)
        liveCapture = live
        let config = live.settings.configuration
        let previous = pendingCaptureUpdate
        let update = Task {
            _ = await previous?.result
            try await stream.updateConfiguration(config)
        }
        pendingCaptureUpdate = update
        return update
    }

    /// Re-derives the effective FPS for the live pipeline's current encode
    /// size (a profile/user-ceiling/receiver-capability change, never a
    /// resolution change — resolution changes already go through
    /// `reconfigure`/`startCapture`) and applies it without a capture
    /// restart: `SCStreamConfiguration.minimumFrameInterval` via
    /// `updateConfiguration`, then a fresh `setupEncoder` at the new rate.
    /// No-op while there is no live stream — the next `startCapture` picks
    /// up the new preference on its own, and one already starting applies
    /// it when it commits.
    ///
    /// `rebuildEncoder` also rebuilds when the rate is unchanged — for a
    /// codec decision that changed underneath the live encoder (a runtime
    /// HEVC failure, or a hello that no longer offers HEVC).
    private func applyEffectiveFPSChange(rebuildEncoder: Bool = false) {
        guard let stream = captureOwnership.liveStream, capturePixelsWide > 0, capturePixelsHigh > 0 else { return }
        let fpsResult = effectiveFPS(width: capturePixelsWide, height: capturePixelsHigh)
        guard rebuildEncoder || fpsResult.fps != captureTargetFPS else { return }
        logEncodeCapability(width: capturePixelsWide, height: capturePixelsHigh, result: fpsResult)
        needsKeyframe = true
        let update = updateLiveCapture(stream) { $0.targetFPS = fpsResult.fps }
        let selfBox = self.selfBox
        Task {
            do {
                try await update?.value
            } catch {
                Log.info("FPS reconfigure failed: \(error)")
            }
            selfBox.resolve()?.queue.async {
                guard let self = selfBox.currentOnQueue(), self.stream === stream else { return }
                self.captureTargetFPS = fpsResult.fps
                if self.videoEnabled {
                    do {
                        try self.setupEncoder(width: self.capturePixelsWide, height: self.capturePixelsHigh,
                                              fps: fpsResult.fps)
                        if rebuildEncoder {
                            self.pipelineState.rearmEncodeFailureRecovery(generation: self.captureGenerationNow)
                        }
                    } catch {
                        Log.info("FPS-change encoder setup failed: \(error) — entering capture recovery")
                        guard self.updateCaptureState({ $0.unexpectedStop() }) else { return }
                        self.scheduleCaptureRecovery()
                    }
                }
            }
        }
    }

    /// PART 9 diagnostic line. DEBUG-only: this fires on every capture
    /// (re)start, and the throttled encode-failure logs already cover the
    /// production-worthy signal.
    private func logEncodeCapability(width: Int, height: Int, result: StreamingFPSPolicy.Result) {
        #if DEBUG
        let requestedFPS = StreamingFPSPolicy.profileRequestedFPS(profile: streamingProfile, requestedFPS: customFPS)
        Log.info("encodeCapability: size=\(width)x\(height) requestedFPS=\(requestedFPS) "
            + "receiverMaxFPS=\(lastHello?.maxFPS.map(String.init) ?? "none") "
            + "userMaxFPS=\(receiverMaxFPSPreference.userCeilingFPS.map(String.init) ?? "none") "
            + "encoderSafeFPS=\(EncoderCapability.codecSafeFPS(width: width, height: height)) "
            + "effectiveFPS=\(result.fps) reason=\(result.reason.rawValue)")
        #endif
    }

    /// Called on the sender queue. `InputPolicy.allowsInput()` reads
    /// straight from UserDefaults (the same static check every input-
    /// injection call site already gates on) and `sessionInputGrant` is this
    /// session's own live grant, so this always reports the exact
    /// `receiverInputIsAllowed()` result — never a stale cached copy, and
    /// never another session's state. `state` is additive (pv 18+, see
    /// `WireProtocol.sessionScopedInputConsentWireVersion`); `allowed`
    /// alone remains a correct summary for every older peer.
    private func sendAllowInputState(state: SessionInputWireState? = nil) {
        if !trackpadPeekAllowed(generation: activeConnectionGeneration) { stopTrackpadPeek() }
        displayArrangement?.authorizationChanged()
        let allowed = sessionAuthorization.inputAllowed(masterEnabled: InputPolicy.allowsInput())
        let resolvedState = state ?? (allowed ? .allowed : .off)
        sendJSONObject(["type": WireMessage.allowInputState,
                        "allowed": allowed,
                        "state": resolvedState.rawValue])
    }

    /// A control-request prompt is now up on the Mac for this session — lets
    /// a pv 18+ receiver show "Requesting…" instead of a silent wait.
    func notifyInputRequestPending() {
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.sendAllowInputState(state: .requesting) }
    }

    /// The owner's answer to a Remote Finder prompt (or the device's stored policy), for the
    /// connection that asked: the grant, or nil for no.
    func resolveFilesConsent(_ grant: FilesGrant?, generation: UInt64) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), generation == self.activeConnectionGeneration else { return }
            self.fileBrowser?.consentDecided(grant)
        }
    }

    /// The owner's answer to a request for more Files capabilities: those granted, or nil for no.
    func resolveFilesAccess(_ granted: Set<FilesCapability>?, generation: UInt64) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), generation == self.activeConnectionGeneration else { return }
            self.fileBrowser?.accessDecided(granted)
        }
    }

    /// A clipboard message for the connection `generation`: dropped once that connection is
    /// gone or no longer admitted.
    func sendClipboard(_ message: [String: Any], generation: UInt64) {
        let box = WorkspaceMessageBox(value: message)
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), generation == self.activeConnectionGeneration,
                  self.sessionAuthorization.isAdmitted else { return }
            self.sendJSONObject(box.value)
        }
    }

    /// The owner revoked this device's Files access in Settings: running transfers end now.
    func revokeFiles() {
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.fileBrowser?.revoke() }
    }

    /// A Mac-owner (or auto-policy) decision granted control to the
    /// connection that asked (`generation`, from `onAllowInputRequest`).
    /// Only ever called from the main-actor consent flow
    /// (`SenderController.handleInputControlRequested`/
    /// `resolveInputControlRequest`), never directly from a wire handler.
    /// Inert when that connection is no longer the live admitted one — a
    /// decision made for connection A never grants connection B.
    func grantSessionInput(generation: UInt64, requestRevision: UInt64? = nil) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            if let requestRevision, !self.inputRequestIsCurrent(generation: generation, revision: requestRevision) { return }
            // A decision that raced a Fast User Switch out of this login
            // session grants nothing (`InputControlRequestRoute`).
            guard LoginSessionConsole.shared.isOnConsole else {
                Log.info("inputConsent: ignored grant while this login session is switched out")
                self.sendAllowInputState(state: .notAllowed)
                return
            }
            guard self.sessionAuthorization.grantInput(generation: generation) else {
                Log.info("inputConsent: ignored grant for superseded connection generation=\(generation)")
                return
            }
            self.sessionInputGrant.set(true)
            self.sendAllowInputState(state: .allowed)
            self.reviewLockScreen()
            let sink = self.statusSink
            Task { @MainActor in sink.publishSessionInputGrantChanged(true) }
        }
    }

    func inputRequestIsCurrent(generation: UInt64, revision: UInt64) -> Bool {
        sessionAuthorization.isAdmitted(generation: generation)
            && inputRequestRevision.withLock { $0 == revision }
    }

    /// Which lock state this sender reads (tests set their own; the app keeps `.shared` current).
    var privacyGate: MacPrivacyGate = .shared { didSet { inputInjector?.privacyGate = privacyGate } }

    // MARK: Lock screen control (SECURITY.md "Lock screen control", PROTOCOL.md 6.19)

    /// The app's answer for this device: its input policy and Allow Lock Screen Control, pushed
    /// once its pinned identity is proven (`onHello`) and on every change (`setLockScreenPermit`).
    /// Until then: not offered, and refused.
    private var lockScreenPermit: (policy: PeerInputRequestPolicy, allowed: Bool, handoff: Bool)?
    /// This receiver shows macOS's lock screen and puts its restricted input in (`queue`).
    private var lockScreenActive = false
    /// The connection the view was started on: it never carries over to another one (F2).
    private var lockScreenGeneration: UInt64?
    /// This view's number (`LockScreenViewNumbers`): its input carries it back, and nothing
    /// tagged for another view (an earlier one, another connection's, another device's) goes.
    private var lockScreenView: Int?
    /// `show:true` at most once per `LockScreenSessionPolicy.showInterval` on this connection (F7).
    private var lockScreenShowLimit = LockScreenShowRateLimit()
    /// Wake promotions for the view (one per view at most), for tests.
    private var lockScreenWakeCount = 0
    private var lockScreenFrames = LockScreenFrameGate()
    private var lockScreenLastInput: TimeInterval = 0
    /// A refusal was logged since the view last started or ended (at most one line each).
    private var lockScreenRefusalLogged = false
    /// Refusal lines logged, for tests.
    private var lockScreenRefusalLogCount = 0
    private var lockScreenIdleTimer: DispatchSourceTimer?
    /// Read by the injector for every event while the Mac is locked.
    let lockScreenInputGate = LockScreenInputGate()

    /// Every injector waits on this sender's lock state (desktop, extend and window mode alike).
    private func makeInputInjector(displayID: CGDirectDisplayID) -> InputInjector {
        let injector = InputInjector(displayID: displayID, sessionInputGrant: sessionInputGrant, eventSink: inputEventSink)
        injector.privacyGate = privacyGate
        injector.lockScreenGate = lockScreenInputGate
        return injector
    }

    /// Main actor (the app): this device's input policy and Allow Lock Screen Control changed or
    /// are first known. Narrowing ends a lock screen view at once. `handoff`: a valid
    /// `LockScreenGrantHandoffs` ticket waits for this device (its pre-lock control, carried across
    /// the switch to Mirror), so asking for control will be granted once without a prompt.
    func setLockScreenPermit(policy: PeerInputRequestPolicy, allowed: Bool, handoff: Bool = false) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            self.lockScreenPermit = (policy, allowed, handoff)
            self.reviewLockScreen()
        }
    }

    /// `queue`.
    private func lockScreenInputs() -> LockScreenEligibility.Inputs {
        LockScreenEligibility.Inputs(admitted: sessionAuthorization.isAdmitted, masterInput: InputPolicy.allowsInput(),
                                     onConsole: LoginSessionConsole.shared.isOnConsole, privacy: privacyGate.state,
                                     policy: lockScreenPermit?.policy ?? .neverAllow,
                                     lockScreenControlAllowed: lockScreenPermit?.allowed ?? false,
                                     sessionGranted: sessionInputGrant.get(), windowView: mode == .window,
                                     extend: mode == .extend, handoffPending: lockScreenPermit?.handoff ?? false)
    }

    /// `queue`: the lock screen view is live for this connection: started on it, its grant still
    /// held, macOS still showing its lock screen. Everything the view lets out or in reads this.
    private var lockScreenLive: Bool {
        lockScreenActive && lockScreenGeneration == activeConnectionGeneration
            && sessionInputGrant.get() && privacyGate.state == .locked
    }

    /// `queue`: the view tagged input may name now (nil: none live on this connection).
    private var liveLockScreenView: Int? { lockScreenLive ? lockScreenView : nil }

    /// `queue`: the pointer's position and sprite are screen content. Unlocked: as always. Locked:
    /// only while this connection shows the lock screen, on the condition `sendFramed` admits that
    /// view's frames on (`LockScreenCursorPolicy`).
    private var cursorEchoAllowed: Bool {
        LockScreenCursorPolicy.allows(privacy: privacyGate.state, lockScreenActive: lockScreenLive)
    }

    /// `queue`: send the pointer's position and sprite again on the next poll (a drop while they
    /// weren't allowed must not count as sent).
    private func resetCursorEcho() {
        cursorSpriteCache.withLock { $0.reset() }
        lastCursorSent = Self.cursorEchoUnsent
        lastCursorPane = nil
    }

    /// `queue`: the lock state and what this device may do about it.
    private func sendLockState() {
        guard sessionAuthorization.isAdmitted, lastHello != nil else { return }
        let privacy = privacyGate.state
        let offer: LockScreenOffer = privacy == .unlocked || lockScreenPermit == nil ? .unavailable(nil)
            : LockScreenEligibility.offer(lockScreenInputs(), active: lockScreenLive)
        sendJSONObject(MacLockWire.message(privacy, lockScreen: offer, view: liveLockScreenView))
    }

    /// `queue`: something the lock screen view depends on changed. No longer allowed: it ends.
    /// `announce`: say the new offer while the Mac is locked.
    private func reviewLockScreen(announce: Bool = true) {
        if lockScreenActive, let why = LockScreenEligibility.denial(lockScreenInputs()) {
            Log.info("lockScreen: ended (\(why.rawValue))")
            endLockScreen()
        }
        if announce, !privacyGate.allowsContent { sendLockState() }
    }

    /// `queue`: the receiver asked to show the lock screen. Only when allowed right now; the picture
    /// starts fresh (no frame held from before, a keyframe first) and the display is woken.
    private func beginLockScreen() {
        guard !lockScreenActive else { return sendLockState() }
        if let why = LockScreenEligibility.denial(lockScreenInputs()) {
            Log.info("lockScreen: not shown (\(why.rawValue))")
            return sendLockState()
        }
        // Repeated show:true (a stuck or hostile receiver) can't keep waking the display.
        guard lockScreenShowLimit.admits(now: ProcessInfo.processInfo.systemUptime) else {
            Log.info("lockScreen: not shown (too soon)")
            return sendLockState()
        }
        // Nothing held from before (a key, a modifier, a drag) is carried into the view.
        inputInjector?.cancelActiveInput()
        nativeAppGestureState.cancelAll()
        let view = LockScreenViewNumbers.next()
        lockScreenActive = true
        lockScreenGeneration = activeConnectionGeneration
        lockScreenView = view
        lockScreenInputGate.set(view: view)
        lockScreenRefusalLogged = false
        lastPixelBuffer = nil
        diagnosticsLastCapturePTS = nil
        needsKeyframe = true
        lockScreenFrames.start(nowMs: Int64(Date().timeIntervalSince1970 * 1000))
        lockScreenLastInput = ProcessInfo.processInfo.systemUptime
        resetCursorEcho()   // the login window's pointer goes out from the first poll
        // One wake per view; views start at most once per `showInterval` (checked above).
        lockScreenWakeCount += 1
        _ = InteractiveWakePromotion.promote(reason: "MEOW Lock Screen")
        startLockScreenIdleTimer()
        Log.info("lockScreen: shown on \(endpointName)")
        sendLockState()
        sendVideoState()
        ensureLockScreenCapture(view: view)
    }

    /// `queue` (#255): the view needs a picture of the login window made after it began. Capture
    /// on Automatic moves to the main display, where macOS draws the login window; a stream that
    /// sends nothing new (a still login window) is rebuilt; a capture that is down recovers now
    /// rather than after an unlock. Every frame still passes `LockScreenFrameGate`.
    private func ensureLockScreenCapture(view: Int) {
        let main = CGMainDisplayID()
        let meowIDs = VirtualDisplayRegistry.shared.displayIDs
        if mode == .mirror, LockScreenCapturePolicy.shouldMoveToMain(
            selectedUUID: mirrorDisplayUUID, captureDisplayID: captureDisplayID, main: main,
            mainUsable: DisplayHealth.isUsable(main), meowDisplayIDs: meowIDs) {
            Log.info("lockScreen: capturing display \(captureDisplayID), login window is on main \(main) — moving")
            scheduleWakeCaptureRecovery(reason: "lockScreenMainDisplay")
        }
        if captureOwnership.liveStream == nil, captureDisplayID != 0 {
            scheduleCaptureRecovery()
        }
        let selfBox = self.selfBox
        for (index, delay) in LockScreenCapturePolicy.freshFrameChecks.enumerated() {
            queue.asyncAfter(deadline: .now() + delay) {
                guard let self = selfBox.currentOnQueue() else { return }
                let action = LockScreenCapturePolicy.freshFrameAction(
                    viewStillLive: self.lockScreenLive && self.lockScreenView == view,
                    keyframeSent: self.lockScreenFrames.keyframeSent,
                    captureLive: self.captureOwnership.liveStream != nil,
                    captureEstablished: self.captureDisplayID != 0, mirror: self.mode == .mirror)
                switch action {
                case .none:
                    return
                case .recoverCapture:
                    Log.info("lockScreen: no picture after \(delay)s, capture is down — recovering (check \(index + 1))")
                    self.scheduleCaptureRecovery()
                case .rebuildCapture:
                    Log.info("lockScreen: no new picture after \(delay)s — rebuilding capture (check \(index + 1)) "
                        + "display=\(self.captureDisplayID) main=\(CGMainDisplayID()) "
                        + "mainAsleep=\(CGDisplayIsAsleep(CGMainDisplayID()) != 0)")
                    self.scheduleWakeCaptureRecovery(reason: "lockScreenNoFreshFrame")
                }
            }
        }
    }

    /// `queue`. Held keys and buttons are released; the picture stops again while locked. The
    /// receiver is told to reset its input (also when the view ends because the Mac unlocked, so
    /// nothing it still holds or sends lands in the app in front).
    private func endLockScreen() {
        guard stopLockScreenView() else { return }
        if sessionAuthorization.isAdmitted, lastHello != nil {
            sendJSONObject(["type": WireMessage.inputReset])
        }
        sendVideoState()
    }

    /// `queue`: the view's own state, with nothing sent. Returns whether a view was on.
    @discardableResult
    private func stopLockScreenView() -> Bool {
        guard lockScreenActive else { return false }
        lockScreenActive = false
        lockScreenGeneration = nil
        lockScreenView = nil
        lockScreenInputGate.set(view: nil)
        lockScreenRefusalLogged = false
        lockScreenFrames.stop()
        resetCursorEcho()
        lockScreenIdleTimer?.cancel()
        lockScreenIdleTimer = nil
        inputInjector?.cancelActiveInput()
        nativeAppGestureState.cancelAll()
        applyAdaptiveChangesDeferredByLockScreen()
        return true
    }

    /// `queue`: tells the receiver how many keystrokes weren't delivered, and why (never what).
    private func reportRefusedLockScreenInput(action: String, text: String?, _ refusal: LockScreenTaggedInput.Refusal) {
        reportRefusedLockScreenInput(keystrokes: LockScreenTaggedInput.keystrokes(action: action, text: text), clicks: 0, refusal)
    }

    private func reportRefusedLockScreenInput(keystrokes: Int, clicks: Int, _ refusal: LockScreenTaggedInput.Refusal) {
        // The log says only why, once per view (and once between views): never how many keys or
        // clicks, or when each one was refused. The counts go to the device alone.
        if !lockScreenRefusalLogged {
            lockScreenRefusalLogged = true
            lockScreenRefusalLogCount += 1
            Log.info("lockScreen: refused input (\(refusal.rawValue))")
        }
        guard keystrokes > 0 || clicks > 0, sessionAuthorization.isAdmitted, lastHello != nil else { return }
        sendJSONObject(LockScreenWire.inputRefused(count: keystrokes, clicks: clicks, reason: refusal.rawValue))
    }

    /// `queue`: a `touch` or `pointer` message against the tag rule. False: not delivered (a
    /// refused press is reported as a click; a move is dropped quietly).
    private func lockScreenPointerAdmits(type: String, _ obj: [String: Any]) -> Bool {
        let kind = LockScreenTaggedInput.pointerKind(type: type, phaseOrAction: obj[type == "touch" ? "phase" : "action"] as? String)
        switch LockScreenTaggedInput.pointerDecision(kind, tag: LockScreenInputTag(message: obj),
                                                     liveView: liveLockScreenView, unlocked: privacyGate.allowsInput) {
        case .deliver: return true
        case .drop: return false
        case .refuse(let refusal):
            reportRefusedLockScreenInput(keystrokes: 0, clicks: 1, refusal)
            return false
        }
    }

    private func startLockScreenIdleTimer() {
        lockScreenIdleTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        let selfBox = self.selfBox
        timer.setEventHandler {
            guard let self = selfBox.currentOnQueue(), self.lockScreenActive else { return }
            if ProcessInfo.processInfo.systemUptime - self.lockScreenLastInput >= LockScreenSessionPolicy.idleTimeout {
                Log.info("lockScreen: ended (idle)")
                self.endLockScreen()
                self.sendLockState()
            }
        }
        timer.resume()
        lockScreenIdleTimer = timer
    }

    /// `queue`: touch, pointer or keyboard input while the Mac is locked. Only from the receiver
    /// showing the lock screen, with this connection's own authorization as always, and only
    /// what the login window needs (`LockScreenInputFilter`). Unlocked: `receiverInputIsAllowed()`.
    private func receiverInputIsAllowed(_ event: LockScreenInputEvent) -> Bool {
        guard !privacyGate.allowsInput else { return receiverInputIsAllowed() }
        guard lockScreenLive,
              sessionAuthorization.inputAllowed(masterEnabled: InputPolicy.allowsInput()),
              captureStateSnapshot().allowsInput else {
            inputInjector?.cancelActiveInput()
            return false
        }
        // Every event re-checks who may operate the lock screen, not only when something
        // announces a change (F5): no longer allowed, the view ends here.
        if let why = LockScreenEligibility.denial(lockScreenInputs()) {
            Log.info("lockScreen: ended (\(why.rawValue), on input)")
            endLockScreen()
            sendLockState()
            return false
        }
        guard LockScreenInputFilter.allows(event) else { return false }
        lockScreenLastInput = ProcessInfo.processInfo.systemUptime
        return true
    }

    /// The Mac locked, unlocked, switched users or can't say (`MacLockMonitor`, main actor). Not
    /// unlocked: held keys and buttons are released, window captures and listings stop, and the
    /// receiver is told (the lock state, then video off, so it drops its last picture) before
    /// anything else could go. Unlocked again: the next frame is a keyframe and all of it resumes.
    /// The receiver's control grant (if any) stays with this connection; input waits for the unlock.
    func macPrivacyChanged(_ state: MacScreenPrivacy) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            // The lock screen view lasts only while the Mac shows its lock screen: unlocked, the
            // normal picture and input resume; another user or unknown, it ends.
            // Keys typed for it and still in flight are refused by their tag
            // (`LockScreenTaggedInput`), never typed into the app in front.
            if self.lockScreenActive, state != .locked { self.endLockScreen() }
            if state.allowsContent {
                self.needsKeyframe = true
                self.resetCursorEcho()   // nothing of the pointer went out while locked
            } else {
                self.inputInjector?.cancelActiveInput()
                self.nativeAppGestureState.cancelAll()
                // Nothing from before the lock is kept to be shown again (a replay or keyframe).
                self.lastPixelBuffer = nil
                self.diagnosticsLastCapturePTS = nil
            }
            self.syncWorkspaceSuspension()
            guard self.sessionAuthorization.isAdmitted, self.lastHello != nil else { return }
            self.sendLockState()
            if !state.allowsContent { self.sendJSONObject(["type": WireMessage.inputReset]) }
            self.sendVideoState()
            self.deliverHeldClipboardJoin()
        }
    }

    /// A request was denied (Not Now / timeout / Never-Allow policy / Mac
    /// master off) or this session's own grant was released/revoked. Always
    /// safe to call even if the grant was already off — narrowing input is
    /// never blocked, unlike granting it.
    func denySessionInput(state: SessionInputWireState) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            let wasGranted = self.sessionInputGrant.get()
            self.sessionAuthorization.revokeInput()
            self.sessionInputGrant.set(false)
            if wasGranted {
                // Held-input cleanup: an ON -> OFF transition must never
                // leave a stuck key/button/touch behind, nor a magnify/rotate
                // still "began" that would swallow the next grant's gesture.
                self.inputInjector?.cancelActiveInput()
                self.nativeAppGestureState.cancelAll()
                self.sendJSONObject(["type": WireMessage.inputReset])
            }
            self.sendAllowInputState(state: state)
            self.reviewLockScreen()
            if wasGranted {
                let sink = self.statusSink
                Task { @MainActor in sink.publishSessionInputGrantChanged(false) }
            }
        }
    }

    private func sendVideoState() {
        guard let info = lastHello,
              info.protocolVersion >= WireProtocol.videoControlWireVersion else { return }
        // Video channel: over QUIC this keeps the state ordered with the
        // frames it describes; over TCP it is the same byte stream as ever.
        // While the Mac is locked every receiver is told video is off: it drops its last picture
        // (an older one too, which doesn't know `macLockState`).
        sendJSONObject(["type": WireMessage.videoState,
                        "enabled": videoEnabled && (privacyGate.allowsContent || lockScreenLive),
                        "width": capturePixelsWide,
                        "height": capturePixelsHigh], channel: .video)
    }

    private func sendAudioState() {
        guard let info = lastHello,
              info.protocolVersion >= WireProtocol.audioWireVersion else { return }
        sendJSONObject(["type": WireMessage.audioState, "enabled": audioEnabled])
    }

    /// Toggles Mac system-audio capture for this receiver. Per-receiver,
    /// unlike `applyVideoEnabled` (Mac-wide) — only ever driven by this
    /// session's own `audioRequest`. Prefers reconfiguring the live
    /// `SCStream` at runtime (PROTOCOL.md 5A / milestone note) over tearing
    /// down anything video-related.
    private func applyAudioEnabled(_ enabled: Bool) {
        desiredAudioEnabled = enabled
        guard enabled != audioEnabled else {
            sendAudioState()
            return
        }
        guard let stream = captureOwnership.liveStream else {
            // No live capture (e.g. video and audio both off, or between
            // sessions) — the next startCapture() picks up
            // `desiredAudioEnabled`, and one already starting applies it
            // when it commits. Nothing to reconfigure yet.
            audioEnabled = enabled
            sendAudioState()
            if enabled, !videoEnabled, sessionAuthorization.isAdmitted,
               !captureOwnership.isStartInFlight, !captureRebuild.isBusy,
               captureStateSnapshot().phase == .running,
               updateCaptureState({ $0.unexpectedStop() }) {
                scheduleCaptureRecovery()
            } else if !enabled, !videoEnabled, sessionAuthorization.isAdmitted,
                      captureRecoveryScheduled, !captureOwnership.isStartInFlight,
                      !captureRebuild.isBusy, captureStateSnapshot().phase == .recovering {
                // With no requested media the controls-only session is idle,
                // not waiting for capture. Pause/terminal states stay closed.
                _ = updateCaptureState { $0.captureStarted() }
            }
            return
        }
        let update = updateLiveCapture(stream) { $0.capturesAudio = enabled }
        let selfBox = self.selfBox
        let queue = self.queue
        let audioCaptureEncoder = self.audioCaptureEncoder
        Task {
            do {
                try await update?.value
            } catch {
                Log.info("audio reconfigure failed: \(error)")
            }
            queue.async {
                guard let sender = selfBox.currentOnQueue(), sender.stream === stream else { return }
                sender.audioEnabled = enabled
                if !enabled {
                    Task { await audioCaptureEncoder.reset() }
                }
                sender.beginAudioGeneration()
                sender.sendAudioState()
                if !enabled, sender.videoEnabled == false, sender.desiredAudioEnabled == false {
                    // Nothing wants this stream anymore — release it the
                    // same way Video Off does on its own.
                    sender.captureOwnership.release(stream)
                    stream.stopCapture { _ in }
                    _ = sender.updateCaptureState { $0.stop(); return true }
                }
            }
        }
    }

    private func sendAudioConfigIfNeeded() {
        let selfBox = self.selfBox
        Task {
            guard let self = selfBox.resolve(),
                  let config = await self.audioCaptureEncoder.formatConfig else { return }
            self.queue.async {
                guard let self = selfBox.currentOnQueue(), !self.audioConfigSent else { return }
                self.audioConfigSent = true
                self.sendFramed(AudioMediaFrame.config(AudioConfigFrame(
                    sampleRate: config.sampleRate,
                    channelCount: config.channelCount,
                    cookie: config.cookie)).encode(), kind: "audio")
            }
        }
    }

    private func sendAudioPacket(_ packet: EncodedAudioPacket) {
        audioPacketSeq &+= 1
        #if DEBUG
        audioPacketsThisWindow += 1
        audioBytesThisWindow += packet.payload.count
        // GOAL (receiver-side AAC investigation): a periodic checksum over
        // the EXACT bytes handed to `sendFramed` — not a re-derivation —
        // tagged with generation/sequence, so it can be matched against
        // `StreamReceiver`'s identical periodic log for the same
        // generation/sequence. A mismatch means transport/framing
        // corrupted the bytes; a match rules that out entirely, narrowing
        // any remaining glitch to reconstruction/decode/render on-device.
        if audioPacketSeq % 100 == 1 {
            Log.info("audioTrace: AAC integrity side=sender generation=\(audioGenerationNow) seq=\(audioPacketSeq) capturedAtMs=\(packet.capturedAtMs) durationMs=\(packet.durationMs) payloadBytes=\(packet.payload.count) checksum=\(PCMChecksum.fnv1a(packet.payload))")
        }
        #endif
        sendFramed(AudioMediaFrame.packet(AudioPacketFrame(
            sequence: audioPacketSeq,
            capturedAtMs: packet.capturedAtMs,
            durationMs: packet.durationMs,
            payload: packet.payload)).encode(), kind: "audio")
    }

    #if DEBUG
    /// DEBUG-only PCM bypass A/B mode counterparts of
    /// `sendAudioConfigIfNeeded`/`sendAudioPacket` — see `audioDebugPCMMode`.
    private func sendPCMConfigIfNeeded() {
        let selfBox = self.selfBox
        Task {
            guard let self = selfBox.resolve(),
                  let config = await self.audioCaptureEncoder.pcmFormatConfig else { return }
            self.queue.async {
                guard let self = selfBox.currentOnQueue(), !self.pcmConfigSent else { return }
                self.pcmConfigSent = true
                self.sendFramed(AudioMediaFrame.pcmConfig(PCMConfigFrame(
                    sampleRate: config.sampleRate,
                    channelCount: config.channelCount)).encode(), kind: "audio")
            }
        }
    }

    private func sendPCMPacket(_ packet: EncodedPCMPacket) {
        pcmPacketSeq &+= 1
        sendFramed(AudioMediaFrame.pcmPacket(PCMPacketFrame(
            sequence: pcmPacketSeq,
            capturedAtMs: packet.capturedAtMs,
            frameCount: UInt32(packet.frameCount),
            payload: packet.payload)).encode(), kind: "audio")
    }
    #endif

    /// Public entry point for `AppController.allowInput`'s `didSet` to
    /// broadcast the Mac's new state to this receiver.
    func pushAllowInputState() {
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.sendAllowInputState() }
    }

    /// Thread-safe read of this session's own live grant — used by
    /// `SenderController.anySessionHasEffectiveInput` and UI display. Safe
    /// to call from the main actor: `SessionInputGrantBox` is lock-guarded.
    var hasSessionInputGrant: Bool { sessionInputGrant.get() }

    /// Mac owner manually revoked this session's control from Settings/
    /// device detail. Same held-input cleanup and wire notification as any
    /// other ON -> OFF transition.
    func revokeSessionInput() {
        denySessionInput(state: .off)
    }

    /// Lets go of anything this session's device holds down (keys, buttons, a drag), without
    /// changing its grant: the Privacy Shield calls it before the Mac asks for its password.
    func releaseHeldInput() {
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.inputInjector?.cancelActiveInput() }
    }

    func setVideoEnabled(_ enabled: Bool) {
        let selfBox = self.selfBox
        queue.async {
            guard let sender = selfBox.currentOnQueue() else { return }
            sender.desiredVideoEnabled = enabled
            guard let info = sender.lastHello,
                  info.protocolVersion >= WireProtocol.videoControlWireVersion else { return }
            sender.applyVideoEnabled(enabled)
        }
    }

    /// Performs the Extend -> Mirror -> Video Off sequence without replacing
    /// the transport/session. Input is retargeted to the physical display,
    /// the virtual display is released only after Extend capture has stopped,
    /// and video production is disabled only after Mirror setup completes.
    func transitionToMirrorAndDisableVideo(completion: @escaping @MainActor () -> Void) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            self.desiredVideoEnabled = false
            self.inputInjector?.cancelActiveInput()
            let oldStream = self.releaseCaptureStream()
            self.invalidateCapturePipeline(discardingLastFrame: true)
            self.videoEncoder.invalidate()
            let owner = MacSenderTransitionOwner(sender: self)
            let continueTransition: @Sendable () -> Void = {
                let sender = owner.sender
                sender.queue.async {
                    let sender = owner.sender
                    sender.mode = .mirror
                    sender.virtualDisplay = nil
                    Task {
                        let sender = owner.sender
                        do {
                            try await sender.startMirrorCaptureUsingPreference()
                        } catch {
                            Log.info("Extend to Mirror transition failed before Video Off: \(error)")
                        }
                        sender.queue.async {
                            let sender = owner.sender
                            if !sender.stopped { sender.applyVideoEnabled(sender.desiredVideoEnabled) }
                            Task { @MainActor in completion() }
                        }
                    }
                }
            }
            if let oldStream {
                oldStream.stopCapture { _ in continueTransition() }
            } else {
                continueTransition()
            }
        }
    }

    /// Headless counterpart to `transitionToMirrorAndDisableVideo`: this Mac
    /// has no usable physical display, so becoming Mirror to reclaim the
    /// virtual display's resources is exactly as impossible as requesting
    /// Mirror directly (see `SenderController.requestMode`'s guard).
    /// Stays in Extend and stops capture the same way `applyVideoEnabled(false)`
    /// already does for the "stream survives for audio" case — the virtual
    /// display and its identity are left alone, so re-enabling video later
    /// (`restartVideoCapture`'s `.extend` branch) resumes Extend on the
    /// SAME display normally, headless or not.
    func disableVideoKeepingExtend(completion: @escaping @MainActor () -> Void) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            self.desiredVideoEnabled = false
            self.applyVideoEnabled(false)
            Task { @MainActor in completion() }
        }
    }

    /// Synchronous initiation half of startup. Safe to call directly from
    /// `@MainActor` (e.g. `SenderController`): `DeviceSession` already owns
    /// this `MacSender` before startup begins, and a plain synchronous call
    /// never suspends, so no isolation boundary is actually crossed here —
    /// nothing needs to be `Sendable` yet.
    ///
    /// Does only the queue-owned/fire-and-forget setup (dial kickoff,
    /// monitor startup) and returns a `Sendable` handle whose `wait()`
    /// performs the rest of startup (permission gates, hello wait, mirror/
    /// extend setup) off-actor. That Task captures only `selfBox`
    /// (`@unchecked Sendable`) and resolves `self` locally once it's
    /// already running there — `self` is never sent across the suspension,
    /// it's produced fresh inside the domain that uses it.
    nonisolated func beginStart() -> MacSenderStartupHandle {
        // Re-arming the capture lifecycle is `queue`'s, like every other
        // write to it (see `captureOwnership`).
        onQueueSync {
            captureOwnership.resume()
            stoppedMirror.set(false)
        }
        let selfBoxForConnect = self.selfBox
        queue.async { selfBoxForConnect.currentOnQueue()?.connect() }   // dial state lives on `queue`
        if !monitorsStarted {
            monitorsStarted = true
            schedulePing()
            scheduleWatchdog()
            startWakeCaptureObserver()
            startMirrorDisplayTopologyObserver()
        }

        let selfBox = self.selfBox
        let task = Task {
            guard let sender = selfBox.resolve() else { throw CancellationError() }
            try await sender.awaitStartup()
        }
        return MacSenderStartupHandle(task: task)
    }

    /// Async wait half of startup — see `beginStart()`. Only ever invoked
    /// from the Task `beginStart()` creates, on a `self` resolved fresh in
    /// that Task's own isolation domain.
    /// One startup step's duration (privacy-safe: names and milliseconds only), so a slow
    /// connection says where its time went.
    /// This session's capture start, for `StartTrace` marks from any queue.
    private let startTraceLock = OSAllocatedUnfairLock<StartTrace?>(initialState: nil)
    private var startTrace: StartTrace? { startTraceLock.withLock { $0 } }

    nonisolated static func logStartupStep(_ step: String, since start: ContinuousClock.Instant) {
        let d = ContinuousClock.now - start
        let ms = Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
        Log.info("startupStep: \(step) ms=\(ms)")
    }

    private func awaitStartup() async throws {
        // Screen Recording permission: poll until granted. No auto-prompt at
        // launch — the permission panel's Grant button triggers the system
        // dialog, so the request always has visible context.
        if !CGPreflightScreenCaptureAccess() {
            await status("Screen Recording permission needed — see Permissions below")
            Log.info("Screen Recording permission missing — waiting for grant via the permission panel")
            while !CGPreflightScreenCaptureAccess() {
                try await Task.sleep(for: .seconds(2))
                if stopped { return }
            }
            Log.info("Screen Recording permission granted")
            let selfBox = self.selfBox
            queue.async { selfBox.currentOnQueue()?.syncWorkspaceSuspension() }
        }

        let (admitted, admittedGeneration) = try await awaitAdmittedConnection()
        Log.info("startupStep: admitted generation=\(admittedGeneration) mode=\(mode.rawValue)")
        let trace = StartTrace(mode: mode.rawValue, generation: admittedGeneration)
        startTraceLock.withLock { $0 = trace }

        switch mode {
        case .mirror:
            if DisplayHealth.hasUsablePhysicalDisplay(excluding: nil) {
                try await startMirrorCaptureUsingPreference(sessionGeneration: admittedGeneration)
            } else if try await awaitMirrorDisplayReadiness(sessionGeneration: admittedGeneration) {
                try await startMirrorOnceDisplayReturned(sessionGeneration: admittedGeneration)
            } else {
                try await offerExtendOrFailMirror(info: admitted.info, sessionGeneration: admittedGeneration)
            }

        case .extend:
            // awaitingWake is queue-confined — read it there before surfacing.
            let selfBox = self.selfBox
            queue.async {
                guard let self = selfBox.currentOnQueue() else { return }
                let text = self.awaitingWake
                    ? "\(self.endpointName) is asleep — reconnects when it wakes…"
                    : "Waiting for the device to connect…"
                let sink = self.statusSink
                Task { @MainActor in sink.publishStatus(text) }
            }
            try await setupExtend(admitted.info, sessionGeneration: admittedGeneration)
            try await awaitAccessibilityForInput()

        case .window where !admitted.info.supportsWindowWorkspace:
            // A device that can't pick windows (older app) gets Mirror instead
            // of an empty canvas.
            Log.info("workspace: receiver has no window workspaces — streaming Mirror")
            try await onQueue { sender in sender.mode = .mirror }
            try await startMirrorCaptureUsingPreference(sessionGeneration: admittedGeneration)
        case .window:
            try await startWindowWorkspace(info: admitted.info, sessionGeneration: admittedGeneration)
            try await awaitAccessibilityForInput()
        }
    }

    /// Touch back-channel (Milestone 3). Needs Accessibility trust;
    /// streaming works without it, so don't interrupt with a prompt —
    /// the permission panel's Grant button asks when the user is ready.
    private func awaitAccessibilityForInput() async throws {
        do {

            // Touch back-channel (Milestone 3). Needs Accessibility trust;
            // streaming works without it, so don't interrupt with a prompt —
            // the permission panel's Grant button asks when the user is ready.
            if !AXIsProcessTrusted() {
                await status("Grant Accessibility to control this Mac from the device")
                // Event posting is trust-checked per-post, so it starts working
                // the moment the user grants — poll just to log/report it.
                while !AXIsProcessTrusted() {
                    try await Task.sleep(for: .seconds(2))
                    if stopped { return }
                }
                Log.info("Accessibility permission granted — touch input live")
            }
        }
    }

    private func startMirrorCapture(preferredDisplayID: CGDirectDisplayID?,
                                    sessionGeneration: UInt64? = nil) async throws {
        let content = try await ShareableContent.content()
        // A display that went away (unplugged mid-session) falls back to
        // Automatic, which never lands on another device's extended desktop.
        let chosenID = MirrorSourceResolver.recoveryDisplay(
            preferred: preferredDisplayID, in: Self.mirrorSourceCandidates(content.displays),
            excluding: VirtualDisplayRegistry.shared.displayIDs)
        if let preferredDisplayID, chosenID != preferredDisplayID {
            Log.info("displayDebug: mirrored display \(preferredDisplayID) is gone — "
                + "recovering onto \(chosenID.map(String.init) ?? "none")")
        }
        let display = chosenID.flatMap { id in content.displays.first(where: { $0.displayID == id }) }
        guard let display else {
            throw NSError(domain: "MacSender", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                              "No display available to mirror — connect a display, or use Extend instead."])
        }
        try await startMirrorCapture(display: display, sessionGeneration: sessionGeneration)
    }

    /// Entry point for the user's persisted Mirror-display choice (as
    /// opposed to `preferredDisplayID`, used by the recovery path to
    /// reattach to whatever was already active). Resolves the stable UUID
    /// against the current display list — an unresolvable or absent
    /// preference logs the decision and falls back to Automatic.
    private func startMirrorCaptureUsingPreference(sessionGeneration: UInt64? = nil) async throws {
        let content = try await ShareableContent.content()
        let resolution = MirrorSourceResolver.resolve(
            selectedUUID: mirrorDisplayUUID, in: Self.mirrorSourceCandidates(content.displays),
            excluding: VirtualDisplayRegistry.shared.displayIDs)
        if case .selectedUnavailable(let uuid, _) = resolution {
            Log.info("displayDebug: mirrorSelection unavailable persistentID=\(uuid) — falling back to Automatic")
        }
        let display = resolution.displayID.flatMap { id in content.displays.first(where: { $0.displayID == id }) }
        guard let display else {
            throw NSError(domain: "MacSender", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                              "No display available to mirror — connect a display, or use Extend instead."])
        }
        try await startMirrorCapture(display: display, sessionGeneration: sessionGeneration)
    }

    /// ScreenCaptureKit's display list in the order it reported, reduced to
    /// what `MirrorSourceResolver` decides on.
    private static func mirrorSourceCandidates(_ displays: [SCDisplay]) -> [MirrorSourceCandidate] {
        displays.map {
            MirrorSourceCandidate(displayID: $0.displayID,
                                  persistentID: MirrorDisplayIdentity.uuidString(for: $0.displayID))
        }
    }

    /// Mirror has no usable physical source (headless): instead of failing
    /// immediately, give the receiver a bounded chance to switch to Extend
    /// over the EXISTING `displayModeRequest` path — never a parallel
    /// mode-switch mechanism, and the Mac's `mode` remains the sole
    /// authoritative source of truth throughout (see
    /// `SenderController.requestMode`). Only offered when the receiver's
    /// protocol version advertises understanding it; an older receiver gets
    /// today's clean, immediate Mirror failure instead of sitting on a
    /// prompt it cannot show. `sessionGeneration` scopes the offer to
    /// exactly this authenticated connection — a route migration,
    /// Disconnect, Forget, or a newer session all invalidate
    /// `authenticatedSession`'s generation, which this function's own poll
    /// notices and aborts on, so a stale offer can never resurface or force
    /// anything. If a physical display returns while this is waiting, that
    /// alone changes nothing here — the receiver's own "Use Extend" tap (if
    /// it still arrives) remains a perfectly valid request regardless of
    /// what the physical topology looks like by then.
    /// Mirror found no usable physical display at admission (#255). Right
    /// after a sleep or a network wake that is usually a display still
    /// asleep or still coming up, not one that is gone: ask macOS once to
    /// wake its displays (the same public user-activity call Wake & Connect
    /// makes, for this admitted session) and give the topology a bounded
    /// `MirrorUnavailableOfferPolicy.readinessGrace` to settle. True once a
    /// physical display is stably usable; false sends the Extend offer. Not
    /// reached when a display is already usable, so it adds no wait then.
    /// Only a session the user asked for may wake the Mac (`StartWakePolicy`):
    /// any other waits the same way without waking it, and while the displays
    /// sleep it keeps waiting past the grace, so a Mac that wakes by itself or
    /// by Wake Mac is mirrored with no tap and no Extend offer.
    private func awaitMirrorDisplayReadiness(sessionGeneration: UInt64) async throws -> Bool {
        guard authenticatedSession.isLive(generation: sessionGeneration) else { throw CancellationError() }
        let grace = MirrorUnavailableOfferPolicy.readinessGrace
        let mayWake = try await startMayWake(sessionGeneration: sessionGeneration)
        if mayWake {
            let promotion = InteractiveWakePromotion.promote(reason: "MEOW Mirror Display")
            Log.info("displayDebug: mirrorReadiness no usable display yet — waiting up to \(Int(grace))s "
                + "promoteResult=\(promotion.result)")
        } else {
            Log.info("displayDebug: mirrorReadiness no usable display yet and this session was not "
                + "requested by the user — waiting up to \(Int(grace))s without waking the Mac")
        }
        let start = ContinuousClock.now
        var stability = DisplayStabilityTracker()
        var graceEnd = start + .seconds(grace)
        while true {
            while ContinuousClock.now < graceEnd {
                try await Task.sleep(for: .milliseconds(500))
                guard !stopped, authenticatedSession.isLive(generation: sessionGeneration) else { throw CancellationError() }
                if stability.recordSample(usable: DisplayHealth.hasUsablePhysicalDisplay(excluding: nil)) {
                    Log.info("displayDebug: mirrorReadiness display ready after \(ContinuousClock.now - start)")
                    return true
                }
            }
            // A session that may not wake the Mac stays pending while its displays sleep: the
            // user's Wake Mac, or macOS waking by itself (`screensDidWake`), completes it.
            let asleep = try await onQueue { sender in sender.currentDisplaysAsleep() }
            guard StartWakePolicy.keepsWaitingAfterGrace(mayWake: mayWake, displaysAsleep: asleep) else { break }
            graceEnd = ContinuousClock.now + .seconds(grace)
        }
        Log.info("displayDebug: mirrorReadiness no usable display after \(Int(grace))s — offering Extend")
        return false
    }

    /// Whether this admitted session was explicitly requested, so its start may wake the Mac
    /// (`StartWakePolicy`). Decided from the intent recorded at this generation's admission.
    private func startMayWake(sessionGeneration: UInt64) async throws -> Bool {
        try await onQueue { sender in
            StartWakePolicy.mayWake(
                admittedGeneration: sessionGeneration,
                sessionIsAdmitted: sender.sessionAuthorization.isAdmitted(generation: sessionGeneration),
                recorded: sender.admittedSessionIntent)
        }
    }

    /// Starts Mirror once a waiting display is back (the readiness wait, or
    /// the offer's poll). The wake that brought it back usually also fires
    /// `screensDidWake`, whose wake recovery starts Mirror for this session on
    /// its own: a second start would fail ("capture stream is already active")
    /// or supersede that one. Waits, bounded, for a wake recovery in progress,
    /// then starts only if nothing is capturing yet.
    private func startMirrorOnceDisplayReturned(sessionGeneration: UInt64) async throws {
        let pollsLeft = Int(MirrorUnavailableOfferPolicy.wakeRecoverySettle / 0.25)
        for poll in 0...pollsLeft {
            let (recovering, capturing) = try await onQueue { sender in
                (sender.wakeCaptureRecoveryScheduled || sender.wakeCaptureRecoveryRunning,
                 sender.captureOwnership.liveStream != nil)
            }
            if capturing {
                Log.info("displayDebug: mirrorReadiness wake recovery already started Mirror")
                return
            }
            if !recovering || poll == pollsLeft { break }
            try await Task.sleep(for: .milliseconds(250))
            guard !stopped, authenticatedSession.isLive(generation: sessionGeneration) else { throw CancellationError() }
        }
        try await startMirrorCaptureUsingPreference(sessionGeneration: sessionGeneration)
    }

    private func offerExtendOrFailMirror(info: PhoneInfo, sessionGeneration: UInt64) async throws {
        guard MirrorUnavailableOfferPolicy.shouldOffer(
            hasUsablePhysicalDisplay: false, receiverProtocolVersion: info.protocolVersion
        ) else {
            throw NSError(domain: "MacSender", code: 1, userInfo: [
                NSLocalizedDescriptionKey:
                    "No display available to mirror — connect a display, or use Extend instead."])
        }
        guard authenticatedSession.isLive(generation: sessionGeneration) else { throw CancellationError() }
        mirrorUnavailableOfferGeneration = sessionGeneration
        Log.info("displayDebug: mirrorUnavailable offered generation=\(sessionGeneration)")
        sendJSONObject(["type": WireMessage.mirrorUnavailable, "reason": "noUsablePhysicalDisplay"])
        let deadline = Date().addingTimeInterval(Self.mirrorUnavailableOfferTimeout)
        // Wake/lid/topology churn can report a display usable for a single
        // transient sample before it actually settles — require it stably
        // usable (consecutive samples covering ~1s) before ever cancelling
        // the offer and resuming Mirror. This is scoped to exactly this
        // wait; ordinary Mirror startup with a display already present
        // never goes through this function at all, so no delay is added there.
        var stability = DisplayStabilityTracker()
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            guard MirrorUnavailableOfferPolicy.isOfferStillPending(
                offerGeneration: mirrorUnavailableOfferGeneration, sessionGeneration: sessionGeneration,
                sessionIsLive: authenticatedSession.isLive(generation: sessionGeneration)
            ) else {
                // Superseded already — an Extend request won (handled
                // entirely by the existing `onDisplayModeRequest` ->
                // `requestMode` -> mode-restart path), or the session ended/
                // migrated/was superseded. Nothing left for this attempt to do.
                throw CancellationError()
            }
            guard !stability.recordSample(usable: DisplayHealth.hasUsablePhysicalDisplay(excluding: nil)) else {
                // Mirror became STABLY viable again while the offer was
                // pending — the MAC decides this, never a stale "Use
                // Extend" tap that might still be in flight: dismiss the
                // offer and go straight back to Mirror. `startCapture`'s
                // existing unconditional post-success `sendDisplayModeState()`
                // is what tells the receiver to dismiss the now-moot alert
                // (see `applyConfirmedDisplayMode`) — no new wire message.
                mirrorUnavailableOfferGeneration = nil
                Log.info("displayDebug: mirrorUnavailable offer cleared generation=\(sessionGeneration) "
                    + "— a physical display returned and stayed stable, resuming Mirror")
                try await startMirrorOnceDisplayReturned(sessionGeneration: sessionGeneration)
                return
            }
        }
        mirrorUnavailableOfferGeneration = nil
        Log.info("displayDebug: mirrorUnavailable offer timed out generation=\(sessionGeneration)")
        // Distinct error code (vs. the plain "no display" throw above) so
        // `SenderController`'s start-failure handler can tell "the receiver
        // never answered" apart from "declined immediately" and suppress
        // auto-connect for this peer accordingly — see
        // `mirrorUnavailableTimeoutErrorCode`.
        throw NSError(domain: "MacSender", code: Self.mirrorUnavailableTimeoutErrorCode, userInfo: [
            NSLocalizedDescriptionKey:
                "No display available to mirror — connect a display, or use Extend instead."])
    }

    /// `NSError.code` used only for the `offerExtendOrFailMirror` timeout
    /// throw — lets `SenderController` distinguish "the receiver never
    /// responded to the headless-Mirror offer" from every other Mirror
    /// failure, so ONLY that specific case suppresses auto-connect for this
    /// peer (see `SenderController`'s `sender.start()` catch block). Not
    /// `private` because that controller check needs it.
    static let mirrorUnavailableTimeoutErrorCode = 13

    /// How long the Mac waits for the receiver to answer a headless-Mirror
    /// "Use Extend?" offer before failing Mirror cleanly — bounded so a
    /// silent/unresponsive receiver can never hold the Mac's stabilization
    /// assertions (or the session) open indefinitely.
    private static let mirrorUnavailableOfferTimeout: TimeInterval = 30

    /// Whether an in-flight `setupExtend` probe/attempt should abort rather
    /// than create, adopt, or keep waiting on a virtual display: `stopped`,
    /// or the connection this setup belongs to is no longer the live,
    /// admitted one (disconnect, reconnect, a newer session mid-setup, or a
    /// connection that was never admitted — no virtual display exists for a
    /// session the receiver hasn't accepted on that connection). Reuses the
    /// `AuthenticatedSessionState` generations every other stale-callback
    /// check in this file already relies on — not a new counter.
    private func isExtendSetupStale(ownerGeneration: UInt64?) -> Bool {
        guard !stopped, let ownerGeneration else { return true }
        return !authenticatedSession.isLive(generation: ownerGeneration)
            || sessionAuthorization.captureOwner(requested: ownerGeneration) == nil
    }

    /// Bounded topology diagnostics — called only at headless creation/
    /// recovery boundaries, never per-frame. Answers, from real hardware
    /// logs alone, which displays exist, which is CoreGraphics' main
    /// display, whether MEOW's own virtual display is main, and what a
    /// FRESH ScreenCaptureKit enumeration currently sees — so a "shows only
    /// wallpaper" hardware report can be diagnosed without attaching a
    /// debugger to the sender.
    private func logDisplayTopologyDiagnostics(reason: String, vdID: CGDirectDisplayID?) async {
        let mainID = CGMainDisplayID()
        Log.info("displayDebug: topologyDiag reason=\(reason) mainDisplayID=\(mainID) "
            + "vdID=\(vdID.map(String.init) ?? "none") vdIsMain=\(vdID == mainID)")
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        if count > 0 { CGGetActiveDisplayList(count, &ids, &count) }
        for id in ids {
            let reading = DisplayHealth.reading(for: id)
            let bounds = CGDisplayBounds(id)
            let builtin = CGDisplayIsBuiltin(id) != 0
            Log.info("displayDebug: topologyDiag display id=\(id) builtin=\(builtin) "
                + "online=\(reading.isOnline) active=\(reading.isActive) "
                + "bounds=(\(Int(bounds.origin.x)),\(Int(bounds.origin.y)),\(Int(bounds.width)),\(Int(bounds.height))) "
                + "mirror=\(reading.mirrorState) isMain=\(id == mainID)")
        }
        if let content = try? await ShareableContent.content() {
            Log.info("displayDebug: topologyDiag scShareableDisplayIDs=\(content.displays.map(\.displayID))")
        }
    }

    /// `VirtualDisplay.init` is `@MainActor`; this wraps it as a single
    /// cross-actor call rather than `setupExtend` capturing `self`/an outer
    /// result var into a `MainActor.run` closure — that closure form is what
    /// sends the non-Sendable `MacSender`/`VirtualDisplay` across the
    /// boundary. The freshly created `VirtualDisplay` itself never leaves
    /// the main actor: on success it's stored directly into
    /// `self.virtualDisplay` here, and only its Sendable `displayID` is
    /// returned to the nonisolated caller. Re-checks staleness once more
    /// right after creation, immediately before that assignment — the
    /// hop/construction can itself take a while, and a disconnect or a newer
    /// session racing it must not resurrect a display for a session that no
    /// longer exists.
    @MainActor
    private func makeVirtualDisplayIfNotStale(
        ownerGeneration: UInt64?, name: String, pointsWide: Int, pointsHigh: Int,
        sizeInMillimeters: CGSize, serialNum: UInt32, productID: UInt32, refreshRate: Int,
        arrangementKey: String, sizeInPoints: CGSize, reservedPointsPerAxis: Int
    ) throws -> CGDirectDisplayID? {
        guard !isExtendSetupStale(ownerGeneration: ownerGeneration) else { throw CancellationError() }
        // Headless (no usable physical display exists): place the VD at
        // (0,0) — CoreGraphics defines "main display" as whichever display
        // sits at that origin — instead of the per-device saved arrangement,
        // so the login/lock UI has an actual main display to render onto.
        // This never touches the saved arrangement itself (no `save` call
        // fires unless something later actually moves it), so a physical
        // display returning still restores normally.
        let restoreOrigin: CGPoint? = DisplayHealth.hasUsablePhysicalDisplay(excluding: nil)
            ? DisplayArrangement.origin(for: sizeInPoints, device: arrangementKey)
            : CGPoint.zero
        guard let vd = VirtualDisplay(name: name,
                              pointsWide: pointsWide, pointsHigh: pointsHigh,
                              sizeInMillimeters: sizeInMillimeters,
                              serialNum: serialNum,
                              productID: productID,
                              refreshRate: refreshRate,
                              restoreOrigin: restoreOrigin,
                              reservedPointsPerAxis: reservedPointsPerAxis,
                              owner: ObjectIdentifier(self),
                              onOriginChange: { origin, currentSize in
                                  DisplayArrangement.save(origin: origin, size: currentSize,
                                                           device: arrangementKey)
                              }) else { return nil }
        guard !isExtendSetupStale(ownerGeneration: ownerGeneration) else { throw CancellationError() }
        virtualDisplay = vd
        ownArrangementKeyState.withLockUnchecked { $0 = arrangementKey }
        return vd.displayID
    }

    /// Build (or rebuild) the virtual display + capture for the announced
    /// phone dimensions. Called at startup and again whenever the phone
    /// rotates (it re-sends hello with swapped dimensions).
    private func setupExtend(_ info: PhoneInfo, sessionGeneration: UInt64? = nil) async throws {
        Log.info("phone hello: \(info.pixelsWide)x\(info.pixelsHigh) @\(info.scale)x")

        // Extend display shape (PROTOCOL.md 6.7): a peer's own remembered
        // choice — set by an earlier `extendShapeRequest`, or by the Mac's
        // own per-device Extend Display picker — wins over the Mac-wide
        // default this instance was constructed with, so each physical
        // device keeps its own shape.
        if let peerID = info.id, let stored = ExtendDisplayShapeStore.load(peerID: peerID) {
            extendShapePreference = stored
        }
        let sink = self.statusSink
        let extendShapePreference = self.extendShapePreference
        Task { @MainActor in sink.publishExtendShapeChanged(extendShapePreference) }
        let physicalAspect = Double(info.pixelsWide) / Double(info.pixelsHigh)
        let resolvedAspect = extendShapePreference.resolvedAspect(receiverPhysicalAspect: physicalAspect)
        // Phone panel is @3x; the virtual display runs @2x HiDPI, so points
        // = native pixels / 2 (rounded down to even for the encoder) when
        // the shape matches the phone's own aspect; otherwise the shape's
        // own ratio governs — see `ExtendDisplaySizing`.
        // Desktop Size scales the published points (smaller desktop = bigger
        // text); the declared physical size and the descriptor's resize
        // reservation below stay based on the UNSCALED points.
        let plan = ExtendDisplayPlan.resolve(
            receiverPixelsWide: info.pixelsWide, receiverPixelsHigh: info.pixelsHigh,
            aspect: resolvedAspect, desktopSize: extendShapePreference.desktopSize)
        lastAttemptedExtendPlan = plan
        let pointsWide = plan.wide
        let pointsHigh = plan.high
        #if DEBUG
        Log.info("extendDebug: setupExtend shape=\(extendShapePreference.shape.rawValue) "
            + "useFullDisplay=\(extendShapePreference.useFullDisplay) "
            + "desktopSize=\(extendShapePreference.desktopSize.rawValue) physicalAspect=\(physicalAspect) "
            + "resolvedAspect=\(resolvedAspect) virtualDisplayPoints=\(pointsWide)x\(pointsHigh)")
        #endif
        // Desktop Size changes logical points, not the declared physical
        // display. Preserve the physical-sizing policy on UNSCALED points.
        let mm = ExtendPhysicalSize.millimetres(pointsWide: plan.unscaledWide, pointsHigh: plan.unscaledHigh)
        // Encoder-safe FPS (PART 1/7) depends on the actual encode pixel
        // size, not the shape/points alone — compute it from the same
        // `clampedCaptureSize` the capture start path below uses, so the
        // virtual display's own refresh rate never claims a rate the
        // encoder can't actually sustain at this size.
        let (virtualDisplayCaptureW, virtualDisplayCaptureH) = clampedCaptureSize(
            pointsWide: pointsWide, pointsHigh: pointsHigh, info: info)
        let virtualDisplayFPS = todayEffectiveFPS(width: virtualDisplayCaptureW, height: virtualDisplayCaptureH).fps
        adaptive.setSourceRefresh(virtualDisplayFPS)

        // USB sessions can start before lockdown resolves the device name —
        // fall back to the kind from the hello rather than the generic label.
        let displayName = endpointName.hasPrefix("iPhone / iPad")
            ? "MeowDisplay — \(info.kind)"
            : "MeowDisplay — \(endpointName)"
        // Keep one stable identity across rotations. Reconfiguration below
        // applies a new mode to the existing virtual monitor, so macOS keeps
        // its windows and arrangement attached to this physical device.
        let serial = displaySerial
        // Arrangement memory (#116): keyed on the device's install id so the
        // display returns to its spot across transports and orientations —
        // the serial-keyed memory macOS keeps starts from scratch whenever
        // the serial changes. Old receivers without an id fall back to the
        // session serial, which is at least orientation-stable.
        let arrangementKey = info.id ?? String(format: "serial-%08x", displaySerial)
        let sizeInPoints = CGSize(width: pointsWide, height: pointsHigh)
        // Reserve the UNSCALED long edge so a later Desktop Size change (or
        // rotation) always fits through an in-place resize.
        let reservedPointsPerAxis = plan.reservedPointsPerAxis
        // Creating a display whose serial is still registered fails — e.g. a
        // just-quit instance's display lingers in WindowServer for a moment
        // after the process dies. Retry through that window instead of
        // parking the session on "Failed" until a manual reconnect.
        //
        // macOS also keys SAVED display state on this identity, and that
        // state can be hostile: the system UI's "Stop Extending" records a
        // config under which the identity never comes online again —
        // creation "succeeds" but the display joins neither the active
        // display list nor shareable content (#206, #221). Unlike the saved
        // mirror-set (#100) and 1x-mode variants, no post-creation
        // enforcement can undo that, so an identity that never surfaces is
        // abandoned for a fresh serial. The controller persists the working
        // offset, so the device skips its poisoned identities from then on.
        // Only `displayID` (Sendable) is tracked here — the `VirtualDisplay`
        // itself is never held by this nonisolated function; it is created
        // and stored into `self.virtualDisplay` entirely on the main actor
        // by `makeVirtualDisplayIfNotStale`, so the non-Sendable object
        // never has to cross back out to this scope.
        var vdID: CGDirectDisplayID?
        var display: SCDisplay?
        var identityError = NSError(domain: "MacSender", code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay creation failed"])
        // Every checkpoint below re-validates against this SAME captured
        // generation (see `isExtendSetupStale`) — a disconnect or a newer
        // authenticated session mid-probe must abort the whole setup rather
        // than resurrect a display for a session that no longer exists.
        let ownerGeneration = sessionGeneration ?? sessionAuthorization.admittedGeneration
        // Only a created-but-never-surfaced display proves the identity is
        // poisoned. Creation refusing outright usually means a twin still
        // holds the serial (just-quit instance, parallel debug build) —
        // moving to a fallback identity is fine for THIS session, but the
        // move must not be persisted over a merely-transient condition.
        var sawPoisonedIdentity = false
        // Resolved fresh inside the `MainActor.run` hop below instead of
        // calling `self.makeVirtualDisplayIfNotStale` directly — a direct
        // cross-actor call sends `self` to the main actor, and `self` here
        // is not a disconnected region (this function keeps using it after
        // the call returns), so the compiler rejects the send outright.
        let selfBox = self.selfBox
        // Another connected device's live display may already hold one of
        // this device's identities (a serial hash collision, or a fallback
        // identity landing on another device's): skip it up front rather
        // than retrying into macOS's refusal (issue #20).
        let owner = ObjectIdentifier(self)
        let plannedOffsets = VirtualDisplayIdentityPlanner.offsets(serial: serial, baseOffset: baseIdentityOffset) {
            VirtualDisplayRegistry.shared.isClaimed($0, byOtherThan: owner)
        }
        if plannedOffsets.first != baseIdentityOffset {
            Log.info("extendDebug: display identity +\(baseIdentityOffset) is held by another live session — "
                + "probing \(plannedOffsets)")
        }
        identities: for (probeIndex, totalOffset) in plannedOffsets.enumerated() {
            let probe = UInt32(probeIndex)
            // A lingering serial belongs to a just-quit twin of the CURRENT
            // identity; fresh fallback identities get a shorter window.
            var createdID: CGDirectDisplayID?
            for attempt in 0..<(probe == 0 ? 8 : 3) {
                if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
                // A Disconnect (or a newer session) during the retry window
                // tore this setup down. Bail before creating/assigning the
                // display: the serial the old display held is likely free
                // now, so a late attempt would *succeed* and resurrect the
                // very zombie this retry exists to avoid. Checked again
                // INSIDE the MainActor hop below — the race can land during
                // the hop itself, not just before it, and once more right
                // after creation succeeds, before it is ever adopted as the
                // live display.
                guard !isExtendSetupStale(ownerGeneration: ownerGeneration) else { throw CancellationError() }
                // A dedicated @MainActor method, not `MainActor.run` with a
                // closure mutating an outer `var`: that closure form
                // captures `self` (and the var) into a `@Sendable` closure,
                // which is what actually sends the non-Sendable
                // `MacSender`/`VirtualDisplay` across the boundary, and a
                // non-Sendable return value can't cross back either. Instead
                // the callee stores the freshly created `VirtualDisplay`
                // into `self.virtualDisplay` itself, entirely on the main
                // actor, and only a Sendable `displayID` comes back here.
                createdID = try await MainActor.run {
                    guard let live = selfBox.resolve() else { return nil }
                    return try live.makeVirtualDisplayIfNotStale(
                        ownerGeneration: ownerGeneration,
                        name: displayName,
                        pointsWide: pointsWide, pointsHigh: pointsHigh,
                        sizeInMillimeters: mm,
                        serialNum: VirtualDisplayIdentityPlanner.identity(serial: serial, offset: totalOffset).serial,
                        productID: VirtualDisplayIdentityPlanner.identity(serial: serial, offset: totalOffset).productID,
                        refreshRate: virtualDisplayFPS,
                        arrangementKey: arrangementKey,
                        sizeInPoints: sizeInPoints,
                        reservedPointsPerAxis: reservedPointsPerAxis)
                }
                if createdID != nil { break }
                Log.info("virtual display creation failed (identity +\(totalOffset), attempt \(attempt + 1)) — retrying")
                await status("Preparing virtual display…")
            }
            guard let candidateID = createdID else { continue }
            startTrace?.mark("displayCreated", "id=\(candidateID)")
            // Answers from before the display existed can't list it.
            ShareableContent.invalidate()
            do {
                display = try await findSCDisplay(id: candidateID, isCancelled: { [weak self] in
                    self?.isExtendSetupStale(ownerGeneration: ownerGeneration) ?? true
                })
                // Transactional creation (#288's lesson: a successful
                // CGVirtualDisplay apply does not mean WindowServer/SCK
                // actually expose it) — `findSCDisplay` proves SCK sees it;
                // this also proves CoreGraphics agrees it's actually usable.
                guard DisplayUsability.evaluate(DisplayHealth.reading(for: candidateID)) == .usable else {
                    throw NSError(domain: "MacSender", code: 12, userInfo: [
                        NSLocalizedDescriptionKey: "virtual display appeared but is not usable"])
                }
                guard !isExtendSetupStale(ownerGeneration: ownerGeneration) else { throw CancellationError() }
                vdID = candidateID
                if probe > 0, sawPoisonedIdentity {
                    Log.info("display identity +\(totalOffset) came online — the previous one is "
                        + "poisoned by saved system state; persisting the offset")
                    baseIdentityOffset = totalOffset   // rebuilds skip the dead probe
                    let sink = self.statusSink
                    Task { @MainActor in sink.publishDisplayIdentityBumped(totalOffset) }
                }
                break identities
            } catch is CancellationError {
                // Stale, not a display failure — no fallback identity was
                // burned proving anything, so this must surface as
                // cancellation, not a misleading "display failed".
                virtualDisplay = nil
                throw CancellationError()
            } catch {
                virtualDisplay = nil   // release the dead display and its serial
                // No shareable displays at all is a permission-side failure —
                // a different identity cannot help there.
                if (error as NSError).domain == "MacSender", [4, 13].contains((error as NSError).code) { throw error }
                identityError = error as NSError
                sawPoisonedIdentity = true
                guard !isExtendSetupStale(ownerGeneration: ownerGeneration) else { throw CancellationError() }
                Log.info("virtual display (identity +\(totalOffset)) never came online — trying a fresh identity")
                await status("Display blocked by saved macOS state — trying a fresh identity…")
            }
        }
        guard let vdID, let display else {
            if sawPoisonedIdentity {
                throw NSError(domain: "MacSender", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "saved display state in macOS is blocking "
                        + "MeowDisplay's displays — log out and back in (or restart the Mac), then reconnect"])
            }
            throw identityError
        }
        if let targetID = InputTargetResolver.displayID(
            mode: .extend, mirrorDisplayID: 0, virtualDisplayID: vdID) {
            inputInjector = makeInputInjector(displayID: targetID)
        }
        // Quality scaling: capture/encode below native when requested — the
        // display itself stays native so window layout is unaffected.
        let (captureW, captureH) = clampedCaptureSize(
            pointsWide: pointsWide, pointsHigh: pointsHigh, info: info)
        #if DEBUG
        Log.info("extendDebug: selectedSCDisplay id=\(display.displayID) "
            + "reportedSize=\(display.width)x\(display.height) "
            + "encodeOutput=\(captureW)x\(captureH) captureGeneration=\(captureGenerationNow)")
        #endif
        try await startCapture(display: display, pixelsWide: captureW, pixelsHigh: captureH,
                               sessionGeneration: sessionGeneration)
        reachedDesktopSize = extendShapePreference.desktopSize   // the plan's value (local copy)
        await logDisplayTopologyDiagnostics(reason: "setupExtend", vdID: vdID)

        // Debug aid (`defaults write com.raisecaterror.meowdisplay.mac testPattern -bool true`):
        // an animated window on the virtual display generates a constant frame
        // stream so steady-state latency can be measured without user activity.
        if UserDefaults.standard.bool(forKey: "testPattern") {
            let id = vdID
            Task { @MainActor in TestPattern.show(on: id) }
        }
    }

    /// Tear down and rebuild when the phone announces new dimensions. Loops
    /// until the built display matches the latest hello, so rotations that
    /// arrive mid-rebuild aren't lost (and rapid flip-flops settle once).
    /// `queue` only, like the capture lifecycle it guards: one rebuild at a
    /// time. A request that arrives while an adaptive raster restart holds
    /// the pipeline is queued and runs right after it (#123 F3): user-driven
    /// geometry always wins over adaptive tuning.
    private var captureRebuild = CaptureRebuildArbiter()
    private func reconfigure(_ info: PhoneInfo) async {
        let began = (try? await onQueue { sender -> Bool in
            guard !sender.stopped else { return false }
            return sender.captureRebuild.requestGeometry()
        }) ?? false
        guard began else { return }
        let selfBox = self.selfBox
        defer { queue.async { selfBox.currentOnQueue()?.finishCaptureRebuild() } }
        var target = info
        while !stopped {
            Log.info("reconfiguring for \(target.pixelsWide)x\(target.pixelsHigh)")
            // A cached frame is valid for a network reconnect to the same
            // display, but never for a rotation: it belongs to the retired
            // desktop and can otherwise be replayed onto the new one.
            invalidateCapturePipeline(discardingLastFrame: true)
            // Released on `queue` before it is stopped, which also
            // invalidates a capture start still in flight.
            if let retired = try? await onQueue({ sender in sender.releaseCaptureStream() }) {
                try? await retired.stopCapture()
            }
            videoEncoder.invalidate()
            needsKeyframe = true
            do {
                var resized = false
                do {
                    resized = try await resizeExistingDisplay(for: target)
                } catch is CancellationError {
                    // Stale (stop()/new session/a newer VD replaced this one
                    // mid-resize) — propagate as cancellation, never as
                    // "resize failed, fall back to a full rebuild": building
                    // a fresh VD for a session/identity that no longer owns
                    // this reconfigure would resurrect exactly the kind of
                    // stale-async work #288 flagged.
                    throw CancellationError()
                } catch {
                    // The in-place resize path (mode-switch, or the SCK
                    // re-enumeration that follows it) failed partway
                    // through — e.g. the resized display never reappeared
                    // in SCShareableContent in time. Letting this propagate
                    // as a terminal failure left the session with `stream`
                    // and `encoder` already torn down (see above) and
                    // nothing to rebuild them: capture never restarts, so
                    // the receiver goes black/frozen while the cursor (a
                    // separate channel, unaffected) keeps moving. Treat it
                    // exactly like "no reusable display" below and fall
                    // back to a full rebuild instead.
                    Log.info("resize path failed (\(error)) — falling back to a full rebuild")
                }
                if resized {
                    // The display identity survived, so WindowServer has no
                    // reason to migrate this device's windows to a sibling.
                } else {
                    // Safety fallback for a system that refuses an in-place
                    // mode switch. This keeps the old recovery behaviour.
                    virtualDisplay = nil
                    try await setupExtend(target)
                }
            } catch is CancellationError {
                return
            } catch {
                Log.info("reconfigure failed: \(error)")
                await status("Rotation failed: \(error.localizedDescription)")
                return
            }
            if let latest = lastHello,
               latest.pixelsWide != target.pixelsWide || latest.pixelsHigh != target.pixelsHigh {
                target = latest   // rotated again while we were rebuilding
                continue
            }
            // A shape/Desktop Size saved while this pass was running is
            // dropped by the `reconfiguring` guard above, so re-resolve the
            // points from the CURRENT stored preference and go again if they
            // moved. A rolled-back attempt resolves to the same points as it
            // attempted, so this cannot loop on a mode macOS refuses.
            if let attempted = lastAttemptedExtendPlan,
               ExtendDisplayPlan.needsAnotherPass(applied: attempted, current: currentExtendPlan(for: target)) {
                Log.info("extend preference changed during reconfigure — running again")
                continue
            }
            return
        }
    }

    /// Apply the rotated mode to the existing virtual monitor and restart
    /// only the capture/encoder pieces that depend on pixel dimensions.
    /// Returns false when there is no reusable display or macOS rejected the
    /// mode switch, letting the caller use the legacy rebuild fallback.
    ///
    /// Transactional (#288's lesson: `vd.resize` returning true never
    /// guarantees WindowServer/SCK actually expose the new mode): if the new
    /// mode never becomes shareable/healthy, this rolls the SAME identity
    /// back to the last known-good mode rather than letting the caller fall
    /// straight to a full rebuild that would destroy an otherwise-working
    /// display. A successful rollback still returns `true` — the receiver
    /// keeps streaming at the old size rather than going black, and the next
    /// genuine topology/rotation event gets a fresh attempt at the new one.
    private func resizeExistingDisplay(for info: PhoneInfo) async throws -> Bool {
        guard let vd = virtualDisplay else { return false }
        // Scoped to THIS VirtualDisplay instance — if stop() or a fresh
        // setupExtend() replaces `virtualDisplay` while this function is
        // suspended, nothing below may resize/reattach/start capture again
        // on the old identity. Compares by `displayID` (a Sendable value)
        // via `selfBox` (safe to resolve from any thread) rather than
        // capturing `self`/`vd` directly, so this closure never sends the
        // non-Sendable `MacSender`/`VirtualDisplay` across the isolation
        // boundaries it gets passed through below (e.g. into
        // `findSCDisplay`, or the main-actor resize hops further down).
        let vdID = vd.displayID
        let selfBox = self.selfBox
        func isStale() -> Bool {
            guard let live = selfBox.resolve() else { return true }
            return live.stopped || live.virtualDisplay?.displayID != vdID
        }
        guard !isStale() else { throw CancellationError() }

        let plan = currentExtendPlan(for: info)
        lastAttemptedExtendPlan = plan
        let attemptedDesktopSize = extendShapePreference.desktopSize
        let pointsWide = plan.wide
        let pointsHigh = plan.high
        let arrangementKey = info.id ?? String(format: "serial-%08x", displaySerial)
        let size = CGSize(width: pointsWide, height: pointsHigh)
        let (resizeCaptureW, resizeCaptureH) = clampedCaptureSize(
            pointsWide: pointsWide, pointsHigh: pointsHigh, info: info)
        let targetFPS = todayEffectiveFPS(width: resizeCaptureW, height: resizeCaptureH).fps
        adaptive.setSourceRefresh(targetFPS)
        #if DEBUG
        Log.info("extendDebug: resizeExistingDisplay id=\(vd.displayID) "
            + "shape=\(extendShapePreference.shape.rawValue) desktopSize=\(attemptedDesktopSize.rawValue) "
            + "targetPoints=\(pointsWide)x\(pointsHigh) unscaled=\(plan.unscaledWide)x\(plan.unscaledHigh)")
        #endif

        // Brings the CURRENT vd mode online end-to-end: fresh SCK match +
        // DisplayHealth (does WindowServer/SCK actually agree it's usable,
        // not just "the apply call returned true") + capture start. Shared
        // by the initial resize attempt and the same-identity rollback below.
        func attachCurrentMode(pointsWide: Int, pointsHigh: Int, size: CGSize) async throws {
            let display = try await findSCDisplay(id: vd.displayID, expectedSize: size, isCancelled: isStale)
            guard !isStale() else { throw CancellationError() }
            guard DisplayUsability.evaluate(DisplayHealth.reading(for: vd.displayID)) == .usable else {
                throw NSError(domain: "MacSender", code: 11, userInfo: [
                    NSLocalizedDescriptionKey: "resized virtual display did not become usable"])
            }
            let (captureW, captureH) = clampedCaptureSize(pointsWide: pointsWide, pointsHigh: pointsHigh, info: info)
            #if DEBUG
            Log.info("extendDebug: resizeExistingDisplay selectedSCDisplay id=\(display.displayID) "
                + "reportedSize=\(display.width)x\(display.height) encodeOutput=\(captureW)x\(captureH)")
            #endif
            try await startCapture(display: display, pixelsWide: captureW, pixelsHigh: captureH)
            if let targetID = InputTargetResolver.displayID(
                mode: .extend, mirrorDisplayID: 0, virtualDisplayID: vd.displayID) {
                inputInjector = makeInputInjector(displayID: targetID)
            }
            if UserDefaults.standard.bool(forKey: "testPattern") {
                let id = vd.displayID
                Task { @MainActor in TestPattern.show(on: id) }
            }
        }

        // Remember mode A before attempting B, so a B that never becomes
        // shareable can be reverted on the same identity.
        let previousPointsWide = vd.pointsWide
        let previousPointsHigh = vd.pointsHigh
        let previousRefreshRate = vd.currentRefreshRate
        let previousSize = CGSize(width: previousPointsWide, height: previousPointsHigh)

        // Re-resolves the live `VirtualDisplay` from `selfBox` on the main
        // actor rather than capturing `vd` into this `@Sendable` closure —
        // `vd` is not Sendable, and re-checking identity here (instead of
        // trusting the pre-hop `vd`) also means a replacement racing this
        // exact hop is caught before mutating the wrong display.
        let didResize = try await MainActor.run { () -> Bool in
            guard !isStale(), let live = selfBox.resolve(), live.virtualDisplay?.displayID == vdID else {
                throw CancellationError()
            }
            return live.virtualDisplay!.resize(pointsWide: pointsWide, pointsHigh: pointsHigh, refreshRate: targetFPS,
                              movingTo: DisplayArrangement.origin(for: size, device: arrangementKey))
        }
        guard didResize else { return false }
        guard !isStale() else { throw CancellationError() }

        do {
            try await attachCurrentMode(pointsWide: pointsWide, pointsHigh: pointsHigh, size: size)
            reachedDesktopSize = attemptedDesktopSize
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Log.info("resize to \(pointsWide)x\(pointsHigh) did not become shareable (\(error)) — "
                + "rolling back \(vd.displayID) to \(previousPointsWide)x\(previousPointsHigh)")
            guard !isStale() else { throw CancellationError() }
            let rolledBack = try await MainActor.run { () -> Bool in
                guard !isStale(), let live = selfBox.resolve(), live.virtualDisplay?.displayID == vdID else {
                    throw CancellationError()
                }
                return live.virtualDisplay!.resize(pointsWide: previousPointsWide, pointsHigh: previousPointsHigh,
                                  refreshRate: previousRefreshRate,
                                  movingTo: DisplayArrangement.origin(for: previousSize, device: arrangementKey))
            }
            guard rolledBack else {
                Log.info("rollback mode-apply on \(vd.displayID) itself failed — falling back to a full rebuild")
                return false
            }
            guard !isStale() else { throw CancellationError() }
            do {
                try await attachCurrentMode(pointsWide: previousPointsWide, pointsHigh: previousPointsHigh,
                                            size: previousSize)
                Log.info("rollback to \(previousPointsWide)x\(previousPointsHigh) succeeded — "
                    + "identity \(vd.displayID) preserved")
                return true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.info("rollback to \(previousPointsWide)x\(previousPointsHigh) also failed (\(error)) — "
                    + "falling back to a full rebuild")
                return false
            }
        }
    }

    /// The capture scale: the quality's, times the adaptive plan's raster.
    private var captureScale: Double { adaptive.captureScale(today: quality.scale) }

    /// hello.maxEncodeWide/High (PROTOCOL.md 6.5): a big panel does not imply
    /// a big decoder. Caps the stream at the receiver's advertised decode
    /// ceiling — SCK scales the capture — while the desktop keeps its full
    /// resolved size. Aspect-preserving, never upscales (a stream already
    /// inside the ceiling passes through unchanged). Shared by every capture
    /// (re)start path so the ceiling is never bypassed by taking the resize
    /// fast-path instead of a full rebuild.
    ///
    /// Capture is provisioned once, before a codec is chosen (`setupEncoder`
    /// — and the codec decision inside it — runs strictly AFTER this), so
    /// there is no live codec to consult yet. `.h264` is passed to
    /// `CodecDecodeCeiling.applicable` explicitly rather than the clamp
    /// silently reusing the legacy fields on its own: it documents that this
    /// capture-time bound is (and, per that function's doc comment, for now
    /// always resolves to) H.264's historically-measured ceiling, applied as
    /// today's deliberate conservative choice for whichever codec
    /// `setupEncoder` goes on to pick — never a larger, unverified HEVC
    /// number invented ahead of hardware testing.
    private func clampedCaptureSize(pointsWide: Int, pointsHigh: Int, info: PhoneInfo) -> (Int, Int) {
        let (maxWide, maxHigh) = CodecDecodeCeiling.applicable(
            codec: .h264, legacyMaxEncodeWide: info.maxEncodeWide, legacyMaxEncodeHigh: info.maxEncodeHigh)
        // Total sizing math (`PeerDisplayBounds`): the same sizes as before for
        // every real display, and no trap for any other.
        let size = PeerDisplayBounds.extendCapture(
            pointsWide: pointsWide, pointsHigh: pointsHigh, scale: captureScale, maxWide: maxWide, maxHigh: maxHigh)
        let (captureW, captureH) = size.capture
        if captureW != size.native.width || captureH != size.native.height {
            Log.info("stream capped at \(captureW)x\(captureH) by the receiver's decode ceiling "
                + "\(maxWide ?? 0)x\(maxHigh ?? 0)")
        }
        return (captureW, captureH)
    }

    /// The virtual display takes a moment to show up in shareable content.
    /// `isCancelled` lets a caller supersede this poll with its own
    /// ownership/generation check (a specific VD identity, an authenticated
    /// session generation, …) — without one, only `stopped` bounds it, which
    /// on its own already stops the ~5s poll from outliving a plain
    /// disconnect (#288: a stale operation should not keep polling for dead
    /// work).
    /// The longest a start waits for macOS to list a display before giving up with a clear error.
    static let displayListingBudget: Duration = .seconds(45)

    /// Waits for ScreenCaptureKit to list `id`. Asks through the shared broker (one request in
    /// flight for the whole app), checks for cancellation every second while macOS's capture
    /// service is slow, and stops after `displayListingBudget` instead of waiting without end.
    private func findSCDisplay(id: CGDirectDisplayID, expectedSize: CGSize? = nil,
                               budget: Duration = MacSender.displayListingBudget,
                               isCancelled: () -> Bool = { false }) async throws -> SCDisplay {
        var lastDisplayCount = 0
        var answers = 0
        // Any request started from now on lists a display created before this call, even if
        // macOS's own reconfiguration notices invalidate answers meanwhile (22:50, AltTab on:
        // a request that would have listed it after 5 s was discarded for one that took 20 s).
        var freshness: ShareableContent.Freshness = .startedSince(ShareableContent.broker.epoch)
        let began = ContinuousClock.now
        var reportedSlow = false
        while answers < 20 {
            guard !stopped, !isCancelled() else { throw CancellationError() }
            let waited = ContinuousClock.now - began
            guard waited < budget else {
                Log.info("captureService: display \(id) not listed after \(ShareableContent.milliseconds(waited)) ms "
                    + "(\(answers) answers) — giving up")
                throw NSError(domain: "MacSender", code: 13, userInfo: [NSLocalizedDescriptionKey:
                    "macOS's screen capture service didn't answer in time. Another app may be sending it many "
                    + "requests (for example AltTab's window previews). Try again in a moment."])
            }
            if budget == Self.displayListingBudget, waited >= .seconds(3), !reportedSlow {
                reportedSlow = true
                Log.info("captureService: still waiting for macOS to list display \(id) after "
                    + "\(ShareableContent.milliseconds(waited)) ms")
                await status("Waiting for macOS screen capture to answer…")
            }
            let content: SCShareableContent
            do {
                content = try await ShareableContent.content(freshness, timeout: .seconds(1))
            } catch is ShareableContent.TimedOut {
                continue   // still in flight: check cancellation and the budget, then wait on
            }
            answers += 1
            lastDisplayCount = content.displays.count
            if let display = content.displays.first(where: {
                $0.displayID == id
                    && (expectedSize == nil
                        || ($0.width == Int(expectedSize!.width)
                            && $0.height == Int(expectedSize!.height)))
            }) {
                startTrace?.mark("displayListed", "id=\(id) answers=\(answers)")
                return display
            }
            freshness = .startedAfterNow
            try await Task.sleep(for: .milliseconds(250))
        }
        // An empty display list is a different disease from "ours is
        // missing": capture authorization is broken app-wide, and callers
        // must not burn fallback identities on it.
        if lastDisplayCount == 0 {
            throw NSError(domain: "MacSender", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "macOS returned no capturable displays — "
                              + "the screen may be locked; if this persists unlocked, re-grant "
                              + "Screen Recording in System Settings and relaunch"])
        }
        let state = DisplayHealth.reading(for: id).diagnosticSummary
        Log.info("virtual display never appeared in SCShareableContent — CG state: \(state)")
        throw NSError(domain: "MacSender", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "virtual display never appeared in SCShareableContent (\(state))"])
    }

    /// What `prepareCaptureStart` decided, on `queue`.
    private enum CaptureStartPreparation: Sendable {
        /// Nothing wants ScreenCaptureKit: the session stays a no-op logical
        /// session, and the caller publishes this status.
        case idle(status: String)
        case stream(CaptureStreamPlan)
    }

    /// A capture start that holds the capture slot (`ticket`), with the
    /// settings `prepareCaptureStart` chose for it on `queue`.
    private struct CaptureStreamPlan: Sendable {
        let ticket: CaptureStartTicket
        let sessionGeneration: UInt64
        let captureGeneration: UInt64
        let capture: DisplayCaptureSettings
    }

    private enum CaptureCommitOutcome: Sendable {
        /// A stop, rebuild, newer start, pause or session change won: the
        /// caller stops the stream it started.
        case refused
        case committed(status: String?)
    }

    /// Every step that reads or changes the capture stream, `stopped` or the
    /// capture bookkeeping runs on `queue` (`prepareCaptureStart`,
    /// `installCaptureStream`, `commitCaptureStart`, `abandonCaptureStart`);
    /// only the audio-encoder and ScreenCaptureKit awaits run here, between
    /// them. The ticket taken on `queue` first is what lets a `stop()`,
    /// rebuild or newer start during any of those awaits win: this start
    /// then discards its stream instead of installing or keeping it.
    private func startCapture(display: SCDisplay, pixelsWide: Int, pixelsHigh: Int,
                              sessionGeneration requestedGeneration: UInt64? = nil) async throws {
        #if DEBUG
        if try await onQueue({ $0.refuseCaptureForTesting }) { throw CaptureRefusedForTesting() }
        #endif
        let displayID = display.displayID
        let displayWidth = display.width
        let displayHeight = display.height
        let preparation = try await onQueue { sender in
            try sender.prepareCaptureStart(displayID: displayID, displayWidth: displayWidth,
                                           displayHeight: displayHeight, pixelsWide: pixelsWide,
                                           pixelsHigh: pixelsHigh, requestedGeneration: requestedGeneration)
        }
        let plan: CaptureStreamPlan
        switch preparation {
        case .idle(let text):
            await status(text)
            return
        case .stream(let streamPlan):
            plan = streamPlan
        }
        let ticket = plan.ticket
        let stream: SCStream
        do {
            // The Privacy Shield covers the Mac's own screens, never the device's picture.
            // Off-screen ones too: the cover and its notice are registered before they appear.
            let shieldIDs = Set(PrivacyShieldWindows.current)
            var shield: [SCWindow] = []
            let shieldClock = ContinuousClock.now
            if !shieldIDs.isEmpty {
                // Usually the answer that just listed the display. A password prompt must be seen
                // as it is now, so that case asks again.
                let content = try await ShareableContent.content(
                    PrivacyShieldWindows.isUnlocking ? .startedAfterNow : .cachedWithin(.seconds(5)),
                    timeout: Self.displayListingBudget)
                shield = Self.privacyHidden(content, ids: shieldIDs)
                Self.logStartupStep("shieldContent", since: shieldClock)
            }
            startTrace?.mark("filterReady", "excluded=\(shield.count)")
            let filter = SCContentFilter(display: display, excludingWindows: shield)
            // Window view: this display stream only carries Mac audio and keeps
            // the capture lifecycle; video comes from the window compositor.
            let config = plan.capture.configuration

            let audioClock = ContinuousClock.now
            await audioCaptureEncoder.reset()
            Self.logStartupStep("audioReset", since: audioClock)
            stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        } catch {
            _ = try? await onQueue { sender in sender.abandonCaptureStart(ticket, startAttempted: false) }
            throw error
        }
        guard try await onQueue({ sender in sender.installCaptureStream(stream, for: ticket) }) else {
            Log.info("sessionDebug: ignored stale capture start generation=\(plan.sessionGeneration)")
            throw CancellationError()
        }
        do {
            let startClock = ContinuousClock.now
            try await stream.startCapture()
            Self.logStartupStep("streamStart", since: startClock)
            startTrace?.mark("streamStarted")
        } catch {
            _ = try? await onQueue { sender in sender.abandonCaptureStart(ticket, startAttempted: true) }
            throw error
        }
        let outcome = (try? await onQueue { sender in
            sender.commitCaptureStart(plan, stream: stream, displayID: displayID)
        }) ?? .refused
        guard case .committed(let text) = outcome else {
            do {
                try await stream.stopCapture()
            } catch {
                let nsError = error as NSError
                Log.info("capture discarded after pause/disconnect failed to stop domain=\(nsError.domain) code=\(nsError.code)")
            }
            Log.info("sessionDebug: ignored stale capture start generation=\(plan.sessionGeneration)")
            throw CancellationError()
        }
        startTrace?.mark("captureCommitted")
        if let text { await status(text) }
        // Window mode: the new stream starts with the whole display's sound; narrow it again.
        _ = try? await onQueue { sender in sender.applyWindowAudio(nil) }
    }

    /// What devices never see: the Privacy Shield's own windows (listed even before they appear)
    /// and, while it asks for the login password, macOS's prompt.
    private static func privacyHidden(_ content: SCShareableContent, ids: Set<CGWindowID>) -> [SCWindow] {
        let unlocking = PrivacyShieldWindows.isUnlocking
        return content.windows.filter {
            ids.contains($0.windowID) || (unlocking && PrivacyShieldPolicy.unlockPromptBundleIDs.contains($0.owningApplication?.bundleIdentifier ?? ""))
        }
    }

    /// The Privacy Shield's windows changed: the Mac's screen capture leaves them out again.
    /// `done` runs once the capture no longer includes them (the cover waits for it before it shows).
    func privacyShieldChanged(done: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            guard mode != .window, let stream = captureOwnership.liveStream else { done?(); return }
            let displayID = captureDisplayID
            let box = WindowAudioStreamBox(stream: stream)
            Task {
                defer { done?() }
                guard let content = try? await ShareableContent.content(.startedAfterNow),
                      let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let filter = SCContentFilter(display: display, excludingWindows: Self.privacyHidden(content, ids: Set(PrivacyShieldWindows.current)))
                do { try await box.stream.updateContentFilter(filter) } catch { Log.info("privacy shield: capture filter update failed \((error as NSError).code)") }
            }
        }
    }

    /// `queue` only. Window mode: this receiver hears only the apps its panes show (nothing
    /// when no pane shows a window); if macOS can't narrow it, normal sound (A1–A3).
    private func applyWindowAudio(_ new: WindowAudioSources?) {
        if let new { windowAudioSources = new }
        guard mode == .window, let sources = windowAudioSources, let stream = captureOwnership.liveStream else { return }
        windowAudioGeneration &+= 1
        let generation = windowAudioGeneration
        let displayID = captureDisplayID
        let box = WindowAudioStreamBox(stream: stream)
        let selfBox = self.selfBox
        let queue = self.queue
        Task { await Self.updateWindowAudio(sources, stream: box, displayID: displayID, generation: generation, selfBox: selfBox, queue: queue) }
    }

    private static func updateWindowAudio(_ sources: WindowAudioSources, stream box: WindowAudioStreamBox, displayID: CGDirectDisplayID,
                                          generation: UInt64, selfBox: MacSenderSelfBox, queue: DispatchQueue) async {
        guard let content = try? await ShareableContent.content(),
              let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
        let everything = SCContentFilter(display: display, excludingWindows: [])
        var filter = everything
        var summary = "everything"
        if case .apps(let pids) = sources {
            let apps = content.applications.filter { pids.contains($0.processID) }
            if pids.isEmpty || !apps.isEmpty {
                filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
                summary = "\(apps.count) app(s)"
            } else {
                summary = "everything (apps not found)"
            }
        }
        let current = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            queue.async {
                let sender = selfBox.currentOnQueue()
                continuation.resume(returning: sender?.windowAudioGeneration == generation && sender?.captureOwnership.liveStream === box.stream)
            }
        }
        guard current else { return }
        let stream = box.stream
        do {
            try await stream.updateContentFilter(filter)
            Log.info("workspace audio: \(summary)")
        } catch {
            // Never mute unexpectedly: back to the whole Mac's sound.
            Log.info("workspace audio: narrowing failed (\(error.localizedDescription)); normal audio")
            try? await stream.updateContentFilter(everything)
        }
    }

    /// `queue` only: the checks and bookkeeping that open a capture start,
    /// and the capture slot for it.
    private func prepareCaptureStart(displayID: CGDirectDisplayID, displayWidth: Int, displayHeight: Int,
                                     pixelsWide: Int, pixelsHigh: Int,
                                     requestedGeneration: UInt64?) throws -> CaptureStartPreparation {
        dispatchPrecondition(condition: .onQueue(queue))
        // Capture is owned by one ADMITTED connection: the one that asked
        // for it, or — for Video On, resume and recovery, which act for the
        // session — the connection admitted right now. Never a connection
        // that is merely authenticated (a pending session, or a reconnect
        // the receiver hasn't accepted again yet), and never a later
        // connection it wasn't started for.
        guard let sessionGeneration = sessionAuthorization.captureOwner(requested: requestedGeneration),
              authenticatedSession.isLive(generation: sessionGeneration) else {
            Log.info("sessionDebug: ignored stale capture start generation=\(requestedGeneration.map(String.init) ?? "none")")
            throw CancellationError()
        }
        let initialPhase = captureStateSnapshot().phase
        guard initialPhase != .pausing, initialPhase != .paused, initialPhase != .stopped,
              !captureOwnership.stopped else {
            throw CancellationError()
        }
        guard captureOwnership.liveStream == nil else {
            throw NSError(domain: "MacSender", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "capture stream is already active"])
        }
        captureDisplayID = displayID
        capturePixelsWide = pixelsWide
        capturePixelsHigh = pixelsHigh
        noteAdaptiveCaptureStart(displayID: displayID, displayWidth: displayWidth, displayHeight: displayHeight,
                                 pixelsWide: pixelsWide, pixelsHigh: pixelsHigh)
        guard videoEnabled || desiredAudioEnabled else {
            // Nothing wants ScreenCaptureKit right now — stay a no-op
            // logical session exactly as before audio existed, rather than
            // paying for a capture stream nobody will read from. A start
            // still in flight is superseded by this decision.
            releaseCaptureStream()?.stopCapture { _ in }
            invalidateCapturePipeline(discardingLastFrame: true)
            _ = updateCaptureState { $0.captureStarted() }
            resetCursorEcho()
            startCursorEcho()
            sendDisplayState(captureStateSnapshot().receiverDisplayState)
            sendDisplayModeState()
            sendAllowInputState()
            sendVideoState()
            sendAudioState()
            sendExtendShapeState()
            return .idle(status: "Video off — controls remain connected")
        }
        let reservation: CaptureOwnership<SCStream>.Reservation
        switch captureOwnership.reserveStart() {
        case .success(let granted):
            reservation = granted
        case .failure:
            // Both refusals were ruled out above; nothing has changed since.
            throw CancellationError()
        }
        // A start still suspended mid-`startCapture` loses to this newer one.
        reservation.superseded?.stopCapture { _ in }
        #if DEBUG
        Log.info("extendDebug: startCapture mode=\(mode.rawValue) targetDisplay=\(displayID) "
            + "SCDisplaySize=\(displayWidth)x\(displayHeight) requestedEncode=\(pixelsWide)x\(pixelsHigh) "
            + "captureGeneration=\(captureGenerationNow)")
        #endif

        // Capability-aware effective FPS (high-refresh milestone):
        // Efficiency/Performance/Custom clamped to the receiver's advertised
        // max refresh rate, an optional receiver-enforced ceiling, and the
        // 120 FPS product ceiling — and now also to the encoder-safe ceiling
        // for THESE final encode dimensions (PART 1/7), so a resolution that
        // can't sustain the requested rate never reaches VideoToolbox at it.
        // Mirror mode's physical source still governs how many *unique*
        // frames actually exist — this only ever asks SCK for up to this
        // rate, it never fabricates duplicates, so a 60Hz physical display
        // streaming under Performance simply keeps delivering real frames at
        // its own cadence.
        let fpsResult = effectiveFPS(width: pixelsWide, height: pixelsHigh)
        let targetFPS = fpsResult.fps
        captureTargetFPS = targetFPS
        logEncodeCapability(width: pixelsWide, height: pixelsHigh, result: fpsResult)

        invalidateCapturePipeline(discardingLastFrame: true)
        let generation = captureGenerationNow
        videoEncoder.invalidate()
        if videoEnabled {
            do {
                try setupEncoder(width: pixelsWide, height: pixelsHigh, fps: targetFPS)
                startTrace?.mark("encoderReady")
            } catch {
                abandonCaptureStart(reservation.ticket, startAttempted: false)
                throw error
            }
        }
        return .stream(CaptureStreamPlan(
            ticket: reservation.ticket, sessionGeneration: sessionGeneration, captureGeneration: generation,
            capture: DisplayCaptureSettings(pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, targetFPS: targetFPS,
                                            capturesAudio: desiredAudioEnabled, showsCursor: !localCursor,
                                            audioCarrierOnly: mode == .window,
                                            pixelFormat: DisplayCaptureSettings.pixelFormat())))
    }

    /// `queue` only: the start's stream exists and is about to start;
    /// frames from it are accepted from now on. `false` once a stop,
    /// rebuild or newer start invalidated `ticket` — the stream was never
    /// started, so there is nothing to stop.
    private func installCaptureStream(_ newStream: SCStream, for ticket: CaptureStartTicket) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard captureOwnership.install(newStream, for: ticket) else { return false }
        beginAudioGeneration()
        return true
    }

    /// `queue` only: a start failed before committing and gives up the
    /// capture slot. A failed `SCStream.startCapture()` also clears
    /// `captureDisplayID`, but only while this start still owned it —
    /// otherwise the stop, rebuild or newer start that took over owns it now.
    private func abandonCaptureStart(_ ticket: CaptureStartTicket, startAttempted: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        if captureOwnership.abandon(ticket).wasCurrent, startAttempted {
            captureDisplayID = 0   // this attempt never actually started capturing
        }
    }

    /// `queue` only: the stream started. It becomes the live capture only if
    /// this start still holds the slot and the session, owner and media
    /// wants it was started for are still current.
    private func commitCaptureStart(_ plan: CaptureStreamPlan, stream: SCStream,
                                    displayID: CGDirectDisplayID) -> CaptureCommitOutcome {
        dispatchPrecondition(condition: .onQueue(queue))
        guard authenticatedSession.isLive(generation: plan.sessionGeneration),
              sessionAuthorization.captureOwner(requested: plan.sessionGeneration) != nil,
              captureOwnership.isCurrent(plan.ticket), captureOwnership.stream === stream,
              videoEnabled || desiredAudioEnabled,
              updateCaptureState({ state in state.captureStarted() }) else {
            // Only while this start still owned the capture: a stop,
            // rebuild or newer start that took over owns it now.
            if captureOwnership.abandon(plan.ticket).wasCurrent {
                captureDisplayID = 0   // discarded — not the active capture
                invalidateCapturePipeline()
            }
            return .refused
        }
        _ = captureOwnership.commit(plan.ticket)
        // What the stream was built with. An audio toggle while it was
        // starting only recorded `desiredAudioEnabled`; apply it now.
        audioEnabled = plan.capture.capturesAudio
        liveCapture = LiveCaptureConfiguration(stream: stream, settings: plan.capture)
        resetCursorEcho()
        startCursorEcho()
        // A capture that came back through any path (recovery, rotation,
        // identity fallback) earns the full recovery budget again — without
        // this, a pending recovery timer that finds the stream alive exits
        // without ever resetting the counter, and the next unrelated death
        // starts with as little as one round left.
        captureRecoveryBudget.reset()
        waitingForConsole = false
        // Every successful capture start is authoritative. This also
        // clears a paused state retained by the receiver when changing
        // modes replaces the old session with a new sender.
        sendDisplayState(captureStateSnapshot().receiverDisplayState)
        sendDisplayModeState()
        sendAllowInputState()
        sendVideoState()
        if desiredAudioEnabled != audioEnabled {
            applyAudioEnabled(desiredAudioEnabled)   // also reports the audio state
        } else {
            sendAudioState()
        }
        sendExtendShapeState()
        applyEffectiveFPSChange()   // a max-FPS change while it was starting
        // An adaptive raster change that arrived while this capture was being
        // set up (or a restart skipped because no stream was live) runs now.
        recheckAdaptiveRasterAfterCaptureStart()
        Log.info("capture started: \(plan.capture.pixelsWide)x\(plan.capture.pixelsHigh) display \(displayID) "
            + "generation \(plan.captureGeneration) mode \(mode.rawValue) localCursor=\(localCursor) "
            + "video=\(videoEnabled) audio=\(audioEnabled)")
        let kind = lastHello?.kind ?? "device"
        return .committed(status: "\(mode == .extend ? "Extending to" : mode == .window ? "Showing windows on" : "Mirroring to") \(kind) "
            + "(\(plan.capture.pixelsWide)×\(plan.capture.pixelsHigh))")
    }

    // PHASE-1 NOTE: this used to read `connection`/`connectionReady`
    // directly, synchronously, from whatever thread the caller (the
    // MainActor `SenderController.disconnect`) ran on — an unguarded
    // cross-thread read predating this controller. Now that
    // `connectionReady`/`connection` are confined to `transportController`
    // with a DEBUG `dispatchPrecondition(.onQueue(queue))`, that same call
    // would trip the precondition; hop onto `queue` here instead, same as
    // every other connection-touching entry point already does. Completion
    // now always fires asynchronously (previously synchronous only on the
    // "not connected" path).
    func disconnect(completion: @escaping @MainActor @Sendable () -> Void) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), self.transportController.isReady,
                  self.transportController.currentConnection != nil else {
                Task { @MainActor in completion() }
                return
            }
            let gate = MacSenderDisconnectCompletionGate(completion: completion)
            let json = "{\"type\":\"\(WireMessage.closing)\"}"
            let payload = Data(json.utf8)
            var header = UInt32(payload.count).bigEndian
            var frame = Data(bytes: &header, count: 4)
            frame.append(payload)
            self.transportController.send(content: frame) { _ in
                gate.fire()
            }
            // The send completion may never fire on a dying link.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                gate.fire()
            }
        }
    }

    func stop() {
        // Everything `queue` owns — the capture stream, `stopped`, the
        // capture lifecycle and its bookkeeping — is torn down there,
        // synchronously, so it is complete when `stop()` returns and a
        // capture start suspended mid-`startCapture` can no longer install
        // or keep its stream (`captureOwnership`).
        onQueueSync { stopOnQueue() }
        if let wakeCaptureObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeCaptureObserver)
        }
        wakeCaptureObserver = nil
        if let displaySleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(displaySleepObserver)
        }
        displaySleepObserver = nil
        if let mirrorDisplayTopologyObserver {
            NotificationCenter.default.removeObserver(mirrorDisplayTopologyObserver)
        }
        mirrorDisplayTopologyObserver = nil
        virtualDisplay = nil   // releasing it removes the display
        workspaceExtendedDisplay = nil
    }

    private func stopOnQueue() {
        // Adaptive changes held for the lock screen view die with the
        // session: ending the view below must not apply them (#123 F7).
        _ = adaptiveLockScreenDeferral.take()
        endLockScreen()
        stopWorkspaceEngine()
        windowBrowser?.stop()
        windowBrowser = nil
        stopTrackpadPeek()
        fileBrowser?.stop()
        fileBrowser = nil
        // Display arrangement: a pending prompt goes, an unkept arrangement is put back.
        displayArrangement?.sessionEnded()
        displayArrangement = nil
        textCaretFollower.stop()
        let released = haltCaptureLifecycle()
        authenticatedSession.invalidate()
        // A stopped pipeline holds no admission and no grant: a late
        // decision (e.g. for a session `restartAll()` just replaced) can
        // never land on it.
        sessionAuthorization.transportEnded()
        sessionInputGrant.set(false)
        mirrorUnavailableOfferGeneration = nil
        wakeStabilizationAssertion?.release()
        streamingDisplayAwake.set(watching: false)
        inputInjector?.cancelActiveInput()
        _ = updateCaptureState { state in
            state.stop()
            return true
        }
        invalidateCapturePipeline(discardingLastFrame: true)
        captureDisplayID = 0   // definitive teardown — nothing is being captured anymore
        waitingForConsole = false
        cursorTimer?.cancel()
        cursorTimer = nil
        cursorImageTimer?.cancel()
        cursorImageTimer = nil
        released?.stopCapture { _ in }
        audioEnabled = false
        beginAudioGeneration()
        let audioCaptureEncoder = self.audioCaptureEncoder
        Task { await audioCaptureEncoder.reset() }
        // STOP-B: synchronous relative to `stop()` returning, exactly like
        // the direct `connection?.cancel(); connection = nil` this replaces
        // — see `stopCurrentConnectionSynchronously()`'s doc comment. Also
        // tears down the upgrade-probe timer/monitor/probes (previously
        // done a moment later via `queue.async { stopUpgradeProbing() }`);
        // folding it into the same synchronous call is safe (no delegate/
        // MainActor work in it) and leaves less of a window where a stray
        // probe callback could fire after `stop()` returned.
        transportController.stopCurrentConnectionSynchronously()
        activeUSBBridge?.cancel()
        activeUSBBridge = nil
        activeUSBBridgeTLS = nil
        videoEncoder.invalidate()
        cancelDropReplayTimer()
        cancelStillScreenRefinement()
        parkKeepWarm()
        cancelHeldFrame()
        // Unblock a start() that is still waiting for the hello or admission.
        helloContinuation?.resume(throwing: CancellationError())
        helloContinuation = nil
        admissionContinuation?.resume(throwing: CancellationError())
        admissionContinuation = nil
    }

    /// Called when the preference changes so a gesture already in progress
    /// cannot leave a synthetic mouse or tablet button held down.
    func cancelActiveInput() {
        inputInjector?.cancelActiveInput()
    }

    func setReceiverUIPreferences(trayEnabled: Bool, keyboardButtonEnabled: Bool) {
        let selfBox = self.selfBox
        queue.async {
            selfBox.currentOnQueue()?.sendJSONObject([
                "type": WireMessage.receiverUI,
                "trayEnabled": trayEnabled,
                "keyboardButtonEnabled": keyboardButtonEnabled,
            ])
        }
    }

    /// Per-device receiver-controls push — the same `WireMessage.receiverUI`
    /// path `setReceiverUIPreferences` uses, extended to the rest of the
    /// fields `ReceiverUIPreferenceUpdate` understands. Every parameter is
    /// optional and omitted-if-nil, so a caller only ever sends the field(s)
    /// actually being edited rather than re-broadcasting every value.
    /// `[String: Any]` is non-Sendable by type even when every value it can
    /// hold is concurrency-safe, so the fields are carried across `queue`
    /// as this fully-typed `Sendable` snapshot and only turned back into the
    /// wire dictionary once running on `queue` (see `sendReceiverControlOverrides`).
    private struct ReceiverControlOverridesSnapshot: Sendable {
        var functionTrayEnabled: Bool?
        var inputMode: String?
        var trackpadSensitivity: Double?
        var hapticsEnabled: Bool?
        var avoidNotch: Bool?
        var pinchTarget: String?
        var rotateTarget: String?
        var snapRotation: Bool?
        var appGestureCommands: AppGestureCommands?
    }

    func setReceiverControlOverrides(
        functionTrayEnabled: Bool? = nil,
        inputMode: String? = nil,
        trackpadSensitivity: Double? = nil,
        hapticsEnabled: Bool? = nil,
        avoidNotch: Bool? = nil,
        pinchTarget: String? = nil,
        rotateTarget: String? = nil,
        snapRotation: Bool? = nil,
        appGestureCommands: AppGestureCommands? = nil
    ) {
        guard functionTrayEnabled != nil || inputMode != nil || trackpadSensitivity != nil
            || hapticsEnabled != nil || avoidNotch != nil || pinchTarget != nil
            || rotateTarget != nil || snapRotation != nil || appGestureCommands != nil
        else { return }
        let snapshot = ReceiverControlOverridesSnapshot(
            functionTrayEnabled: functionTrayEnabled,
            inputMode: inputMode,
            trackpadSensitivity: trackpadSensitivity,
            hapticsEnabled: hapticsEnabled,
            avoidNotch: avoidNotch,
            pinchTarget: pinchTarget,
            rotateTarget: rotateTarget,
            snapRotation: snapRotation,
            appGestureCommands: appGestureCommands
        )
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            self.sendReceiverControlOverrides(snapshot)
        }
    }

    private func sendReceiverControlOverrides(_ snapshot: ReceiverControlOverridesSnapshot) {
        var message: [String: Any] = ["type": WireMessage.receiverUI]
        if let functionTrayEnabled = snapshot.functionTrayEnabled { message["functionTrayEnabled"] = functionTrayEnabled }
        if let inputMode = snapshot.inputMode { message["inputMode"] = inputMode }
        if let trackpadSensitivity = snapshot.trackpadSensitivity { message["trackpadSensitivity"] = trackpadSensitivity }
        if let hapticsEnabled = snapshot.hapticsEnabled { message["hapticsEnabled"] = hapticsEnabled }
        if let avoidNotch = snapshot.avoidNotch { message["avoidNotch"] = avoidNotch }
        if let pinchTarget = snapshot.pinchTarget { message["pinchTarget"] = pinchTarget }
        if let rotateTarget = snapshot.rotateTarget { message["rotateTarget"] = rotateTarget }
        if let snapRotation = snapshot.snapRotation { message["snapRotation"] = snapRotation }
        // Reuses `AppGestureCommands`'s own `Codable` conformance — see
        // `ReceiverUIPreferenceUpdate`.
        if let appGestureCommands = snapshot.appGestureCommands,
           let data = try? JSONEncoder().encode(appGestureCommands),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            message["appGestureCommands"] = obj
        }
        sendJSONObject(message)
    }

    func resetReceiverInputState() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            self.inputInjector?.cancelActiveInput()
            self.sendJSONObject(["type": WireMessage.inputReset])
            self.reviewLockScreen()
        }
    }

    /// The one authoritative control-message-level gate: effectiveInput =
    /// Mac master ON AND the live connection admitted AND that same
    /// connection's own grant ON (see `EffectiveInputAuthorization` and
    /// `SenderSessionAuthorization`) — never the master alone, and never a
    /// grant an earlier connection held. A receiver that never requested/was
    /// never granted control stays gated out here even while the Mac master
    /// is fully on.
    /// The same gates as `receiverInputIsAllowed()`, without its side effect (it cancels held
    /// input when a gate is closed). For presentation decisions polled at the cursor rate.
    private func receiverMayMovePointer() -> Bool {
        sessionAuthorization.inputAllowed(masterEnabled: InputPolicy.allowsInput())
            && captureStateSnapshot().allowsInput && privacyGate.allowsInput
    }

    private func receiverInputIsAllowed() -> Bool {
        guard sessionAuthorization.inputAllowed(masterEnabled: InputPolicy.allowsInput()),
              captureStateSnapshot().allowsInput else {
            inputInjector?.cancelActiveInput()
            return false
        }
        // Never into the lock screen or a window behind it. A receiver showing the lock screen
        // keeps what it holds (its own input goes by `receiverInputIsAllowed(_:)`).
        guard privacyGate.allowsInput else {
            if !lockScreenActive { inputInjector?.cancelActiveInput() }
            return false
        }
        return true
    }

    private func usesTrackpadPoints(_ message: [String: Any]) -> Bool {
        (lastHello?.protocolVersion ?? 0) >= WireProtocol.trackpadPointsWireVersion
            && (message["trackpadPoints"] as? Bool) == true
    }

    private func allowsDesktopTrackpad(_ message: [String: Any]) -> Bool {
        guard privacyGate.allowsInput else { return false }
        if message[WorkspaceTrackpadWire.inputKey] as? Bool == true {
            guard usesTrackpadPoints(message) || message[WireMessage.scrollAtCursor] as? Bool == true else { return false }
            return mode == .window && videoEnabled && lastHello?.supportsWindowWorkspace == true
                && controlStillAllowed(generation: activeConnectionGeneration)
        }
        return usesTrackpadPoints(message) && (!videoEnabled || (mode != .window && (message["confined"] as? Bool) != true))
    }

    /// Side-effect-free recheck immediately before a deferred Window or Overview action.
    /// These controls require the original connection's grant, an unlocked desktop and the
    /// Mac's Window streaming permission even if all three were present at request time.
    func controlStillAllowed(generation: UInt64) -> Bool {
        sessionAuthorization.isAdmitted(generation: generation)
            && receiverMayMovePointer()
            && WindowStreamingPolicy.isAllowed()
            && LoginSessionConsole.shared.isOnConsole
            && !PrivacyShieldWindows.isUnlocking
    }

    /// Answers a `windowFrame` the Mac won't act on (`queue` only).
    private func replyWindowFrame(_ obj: [String: Any], _ result: WindowFrameResult) {
        guard let r = WindowFrameRequest.parse(obj) else { return }
        sendJSONObject(WindowFrameWire.resultMessage(r.op, window: r.windowID, req: r.req, result: result, restorable: false))
    }

    /// M4: the keyboard's own, stricter input gate. Touch/Pencil/scroll keep
    /// using `receiverInputIsAllowed()` (tolerates `.recovering`) — this
    /// exists only so keyboard input additionally requires the capture
    /// lifecycle to be fully `.running` (see `CaptureLifecycleState.
    /// allowsKeyboardInput`), without touching that shared policy.
    private func receiverKeyboardInputIsAllowed() -> Bool {
        guard sessionAuthorization.inputAllowed(masterEnabled: InputPolicy.allowsInput()),
              captureStateSnapshot().allowsKeyboardInput else {
            inputInjector?.cancelActiveInput()
            return false
        }
        return true
    }

    func pauseDisplay() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(),
                  self.updateCaptureState({ $0.requestPause() }) else { return }
            self.sendDisplayState(.paused)
            self.inputInjector?.cancelActiveInput()
            self.syncWorkspaceSuspension()
            self.invalidateCapturePipeline()
            self.captureDisplayID = 0   // paused — no active capture until resumeDisplay()
            let activeStream = self.stream
            let queue = self.queue
            let audioCaptureEncoder = self.audioCaptureEncoder
            Task {
                var stopSucceeded = true
                if let activeStream {
                    do {
                        try await activeStream.stopCapture()
                    } catch {
                        stopSucceeded = false
                        let nsError = error as NSError
                        Log.info("intentional pause stop failed domain=\(nsError.domain) code=\(nsError.code): \(error)")
                    }
                }
                let stoppedCapture = stopSucceeded
                queue.async {
                    guard let self = selfBox.currentOnQueue(), self.captureStateSnapshot().phase == .pausing else { return }
                    if stoppedCapture {
                        if let activeStream { self.captureOwnership.release(activeStream) }
                        self.videoEncoder.invalidate()
                        // Pause stops both media (SESSION BEHAVIOR): the
                        // stream is gone either way, so audio is not
                        // capturing — resumeDisplay's resumeCapture() always
                        // rebuilds the stream and re-applies
                        // `desiredAudioEnabled`, giving resume a clean,
                        // freshly-anchored audio timeline.
                        self.audioEnabled = false
                        self.beginAudioGeneration()
                        Task { await audioCaptureEncoder.reset() }
                    }
                    _ = self.updateCaptureState { $0.pauseCompleted() }
                    let sink = self.statusSink
                    Task { @MainActor in sink.publishStatus("Display paused") }
                }
            }
        }
    }

    func resumeDisplay() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(),
                  self.updateCaptureState({ $0.requestResume() }) else { return }
            self.captureRecoveryBudget.reset()
            self.syncWorkspaceSuspension()
            Task { await self.resumeCapture() }
        }
    }

    private func applyVideoEnabled(_ enabled: Bool) {
        guard enabled != videoEnabled else {
            sendVideoState()
            return
        }
        videoEnabled = enabled
        syncWorkspaceSuspension()
        sendVideoState()
        if !enabled {
            let phase = captureStateSnapshot().phase
            // Before admission there is no capture to call running; the
            // admitted start (`awaitStartup`/`startCapture`) settles it.
            if sessionAuthorization.isAdmitted, phase != .pausing, phase != .paused, phase != .stopped {
                _ = updateCaptureState { $0.captureStarted() }
            }
            invalidateCapturePipeline(discardingLastFrame: true)
            videoEncoder.invalidate()
            needsKeyframe = true
            // Video Off does not mean Audio Off (SESSION BEHAVIOR): if audio
            // still wants this SCStream, keep it running — the didOutput
            // callback's `videoEnabled` guard is what actually stops
            // encoding/sending, not stream teardown.
            // A start still bringing the stream up is kept for audio too;
            // otherwise Video Off supersedes it.
            if desiredAudioEnabled, stream != nil || captureOwnership.isStartInFlight {
                let sink = statusSink
                Task { @MainActor in sink.publishStatus("Video off — controls remain connected") }
                return
            }
            let activeStream = releaseCaptureStream()
            activeStream?.stopCapture { error in
                if let error {
                    let nsError = error as NSError
                    Log.info("video off capture stop failed domain=\(nsError.domain) code=\(nsError.code)")
                }
            }
            let sink = statusSink
            Task { @MainActor in sink.publishStatus("Video off — controls remain connected") }
            return
        }

        needsKeyframe = true
        guard captureStateSnapshot().phase != .paused,
              captureStateSnapshot().phase != .pausing,
              captureStateSnapshot().phase != .stopped else { return }
        if captureOwnership.liveStream != nil, capturePixelsWide > 0, capturePixelsHigh > 0 {
            // The stream survived Video Off for audio's sake — resume
            // encoding on it directly instead of restarting capture (which
            // would find `stream != nil` and throw "already active").
            do {
                captureTargetFPS = effectiveFPS(width: capturePixelsWide, height: capturePixelsHigh).fps
                try setupEncoder(width: capturePixelsWide, height: capturePixelsHigh, fps: captureTargetFPS)
            } catch {
                Log.info("video resume encoder setup failed: \(error) — entering capture recovery")
                guard updateCaptureState({ $0.unexpectedStop() }) else { return }
                scheduleCaptureRecovery()
            }
            return
        }
        // Video On for a connection that is not admitted (the session is
        // still pending, or a reconnect waits for the receiver to accept
        // again) is recorded above and nothing more: capture starts when
        // that connection is admitted (`awaitStartup`, or
        // `reconcileCaptureAfterReadmission`), never before.
        guard sessionAuthorization.isAdmitted else { return }
        let selfBox = self.selfBox
        Task {
            guard let self = selfBox.resolve() else { return }
            await self.restartVideoCapture()
        }
    }

    private func restartVideoCapture() async {
        do {
            switch mode {
            case .window:
                try await reattachWindowCarrier()
            case .mirror:
                try await startMirrorCapture(preferredDisplayID: captureDisplayID == 0 ? nil : captureDisplayID)
            case .extend:
                guard let vd = virtualDisplay else {
                    throw NSError(domain: "MacSender", code: 10,
                                  userInfo: [NSLocalizedDescriptionKey: "virtual display is unavailable while enabling video"])
                }
                let display = try await findSCDisplay(
                    id: vd.displayID,
                    expectedSize: CGSize(width: vd.pointsWide, height: vd.pointsHigh))
                var width = capturePixelsWide
                var height = capturePixelsHigh
                if width <= 0 || height <= 0 {
                    (width, height) = lastHello.map {
                        clampedCaptureSize(pointsWide: vd.pointsWide, pointsHigh: vd.pointsHigh, info: $0)
                    } ?? ((Int(Double(vd.pointsWide * 2) * captureScale)) & ~1,
                          (Int(Double(vd.pointsHigh * 2) * captureScale)) & ~1)
                }
                try await startCapture(display: display, pixelsWide: width, pixelsHigh: height)
            }
        } catch is CancellationError {
            return
        } catch {
            guard videoEnabled,
                  updateCaptureState({ $0.unexpectedStop() }) else { return }
            Log.info("video restart failed: \(error) — entering capture recovery")
            scheduleCaptureRecovery()
        }
    }

    private func resumeCapture() async {
        // The live stream, read on `queue`. A start still in flight is not
        // stopped here: the start below supersedes it.
        let retained: SCStream?
        do {
            retained = try await onQueue { sender in sender.captureOwnership.liveStream }
        } catch {
            return
        }
        if let existing = retained {
            do {
                try await existing.stopCapture()
            } catch {
                let nsError = error as NSError
                Log.info("resume could not stop retained stream domain=\(nsError.domain) code=\(nsError.code): \(error)")
                let selfBox = self.selfBox
                queue.async {
                    guard let self = selfBox.currentOnQueue() else { return }
                    _ = self.updateCaptureState { $0.resumeStopFailed() }
                }
                return
            }
            _ = try? await onQueue { sender in sender.captureOwnership.release(existing) }
        }
        videoEncoder.invalidate()
        needsKeyframe = true
        do {
            switch mode {
            case .window:
                try await reattachWindowCarrier()
            case .mirror:
                try await startMirrorCapture(preferredDisplayID: captureDisplayID == 0 ? nil : captureDisplayID)
            case .extend:
                guard let vd = virtualDisplay else {
                    throw NSError(domain: "MacSender", code: 7,
                                  userInfo: [NSLocalizedDescriptionKey: "virtual display is unavailable while resuming"])
                }
                let size = CGSize(width: vd.pointsWide, height: vd.pointsHigh)
                let display = try await findSCDisplay(id: vd.displayID, expectedSize: size)
                let (width, height) = lastHello.map {
                    clampedCaptureSize(pointsWide: vd.pointsWide, pointsHigh: vd.pointsHigh, info: $0)
                } ?? ((Int(Double(vd.pointsWide * 2) * captureScale)) & ~1,
                      (Int(Double(vd.pointsHigh * 2) * captureScale)) & ~1)
                try await startCapture(display: display, pixelsWide: width, pixelsHigh: height)
            }
        } catch is CancellationError {
            return
        } catch {
            guard captureStateSnapshot().phase == .resuming else { return }
            let nsError = error as NSError
            Log.info("capture resume failed domain=\(nsError.domain) code=\(nsError.code): \(error) — retrying")
            let selfBox = self.selfBox
            queue.async { selfBox.currentOnQueue()?.recoveryRoundEnded() }
        }
    }

    /// Migrate the live session to another transport: swap the socket under
    /// the pipeline — virtual display, capture and encoder stay up (no
    /// display destroy/create, so no screen flash and no window reshuffle)
    /// while the connection redials over the new transport. The receiver
    /// treats it like any reconnect: the fresh connection replaces the old
    /// one and the video resyncs with a keyframe. Which transport to be on
    /// is the controller's call (cable-in upgrade, unplug failover).
    func switchTransport(to newTransport: SenderTransport) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            let label = if case .usb = newTransport { "USB" } else { "WiFi" }
            Log.info("switching \(self.endpointName) to \(label)")
            // A held hardware key (or drag/pen contact) must not survive the
            // old connection into the migrated one.
            self.inputInjector?.cancelActiveInput()
            if Self.networkRouteKind(of: self.transport) != Self.networkRouteKind(of: newTransport) {
                // A material route change (LAN/AWDL <-> Remote, USB <-> network)
                // may re-run TCP/QUIC selection for the new route.
                self.protocolSelector.routeChanged()
            }
            self.transport = newTransport
            // Fresh grace window: if the new link can't come up either, the
            // session ends like any other disconnect instead of dialing
            // a dead transport forever.
            self.disconnectedSince = Date()
            self.invalidateApplicationSession(reason: "transportSwitch")
            let sink = self.statusSink
            Task { @MainActor in
                sink.publishTransportPath(nil)
                sink.publishNetworkProtocol(nil)
            }
            self.activeUSBBridge?.cancel()
            self.activeUSBBridge = nil
            self.activeUSBBridgeTLS = nil
            // Clears the direct-link flag (the new transport re-classifies),
            // bumps the dial generation (a dial still in flight must not
            // adopt), cancels/clears the connection, and stops upgrade
            // probing — see MacSenderTransportController.resetForTransportSwitch.
            self.transportController.resetForTransportSwitch()
            self.pipelineState.resetPendingSendsForNewTransport()
            self.pipelineState.resetPendingEncodes()
            self.connect()
        }
    }

    // The controller's end() is idempotent, but several detectors (grace,
    // refusals, service withdrawal) can conclude "gone" repeatedly while the
    // stop is in flight — report once so the log tells the story once.
    private var goneReported = false

    /// Declare the device gone and end the session (must be called on `queue`).
    private func reportGone(_ reason: String) {
        guard !goneReported, !stopped else { return }
        goneReported = true
        Log.info(reason)
        let sink = statusSink
        Task { @MainActor in sink.publishDisconnected() }
    }

    /// A live connection just died (must be called on `queue`). On the
    /// direct cable link the death is almost always someone pulling the
    /// plug, and unplugging is how people intentionally end a session —
    /// falling back to WiFi would resurrect what they just killed. Every
    /// other path (WiFi, routed Ethernet, the dev loopback) keeps the
    /// redial loop: a drop there is never intent.
    private func linkDied(_ detail: String) {
        if transportController.isDirectLink, case .tcp = transport {
            reportGone("cable link lost (\(detail)) — unplugging means disconnect, ending session")
        } else {
            scheduleReconnect()
        }
    }

    // refreshDirectLinkClassification/reportRoute now live on
    // `transportController` — see MacSenderTransportController.swift. This
    // class still owns `transport`/`lastHello`, which the controller reads
    // back through `MacSenderTransportDelegate`.

    /// Arms/extends the bounded 60s post-wake stabilization for ANY
    /// authenticated route (USB/LAN/AWDL/Remote alike) — called once the
    /// MEOW application handshake completes (`markApplicationReady`), which
    /// already implies pinned mutual-TLS (checked earlier in the same hello
    /// path). Every route's graphical/video pipeline needs the same runway
    /// to come alive, not just Remote's dark-wake gap. A same-peer transport
    /// migration (`switchTransport`) redials and reaches this again with a
    /// new generation — `SessionStabilizationPolicy`/`WakeStabilizationAssertion.begin()`
    /// both treat that as "extend," not "release+reopen a gap," since
    /// `invalidateApplicationSession` deliberately does not release the
    /// assertion for a `"transportSwitch"` reason.
    private func armSessionStabilizationIfNeeded(generation: UInt64) {
        guard SessionStabilizationPolicy.shouldArm(
            previouslyArmedGeneration: sessionStabilizationArmedGeneration,
            currentGeneration: generation
        ) else { return }
        sessionStabilizationArmedGeneration = generation
        if wakeStabilizationAssertion == nil { wakeStabilizationAssertion = WakeStabilizationAssertion() }
        wakeStabilizationAssertion?.begin(generation: generation, route: transportController.route?.rawValue)
    }

    /// A dial was actively refused (must be called on `queue`). On a session
    /// that has streamed before, enough refusals in a row prove the receiver
    /// app is gone — end now instead of waiting out the grace.
    private func dialRefused() {
        guard everConnected, !stopped else { return }
        consecutiveRefusals += 1
        if consecutiveRefusals >= refusalsBeforeGivingUp {
            reportGone("dial refused \(consecutiveRefusals)x — receiver app is gone, ending session")
        }
    }

    /// The receiver's Bonjour advertisement disappeared (the system
    /// deregisters a dead app's service within ~1s, while a suspended app
    /// keeps it). Only meaningful once the connection is already down —
    /// a live connection outranks a flapping mDNS cache. Together they
    /// prove a WiFi receiver quit, where dials just stall instead of
    /// being refused. An automatic attempt that never connected ends too
    /// (`ReconnectPolicy.endsWhenServiceWithdrawn`).
    func peerServiceWithdrawn() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped,
                  ReconnectPolicy.endsWhenServiceWithdrawn(
                    connected: self.transportController.isReady, everConnected: self.everConnected,
                    startedAutomatically: self.startedAutomatically, awaitingWake: self.awaitingWake) else { return }
            self.reportGone(self.everConnected
                ? "service withdrawn and connection down — receiver app is gone, ending session"
                : "service withdrawn before the first connection — ending automatic attempt")
        }
    }

    /// Drop the current connection and dial again — fresh TCP through the
    /// tunnel, fresh accept on the phone. Bound to the UI Reconnect button.
    func forceReconnect() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            Log.info("manual reconnect requested")
            Log.info("reconnectPolicy: manualAttempt allowed autoReconnect=\(self.autoReconnectEnabled)")
            self.disconnectedSince = Date()   // fresh grace window
            self.scheduleReconnect(automatic: false)
        }
    }

    /// The user flipped the Auto-Reconnect toggle. A currently connected
    /// session is left running untouched either way. A session in this
    /// sender's own in-place retry window (already connected once, now
    /// mid-grace after a loss) is ended immediately when the preference goes
    /// off, so an already-scheduled automatic redial cannot reconnect behind
    /// the user's back — `SenderController` leaves it out of `sessions`
    /// afterward, so the device stays reachable for a manual Connect.
    func applyAutoReconnectPreferenceChange(enabled: Bool) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            self.autoReconnectEnabled = enabled
            guard !enabled, self.everConnected, !self.transportController.isReady,
                  self.disconnectedSince != nil else { return }
            // `reportGone` only flips `stopped` asynchronously (it hops
            // through SenderController on the main actor), so a redial timer
            // already queued by `scheduleReconnect` could otherwise still
            // fire and connect in that window. Bumping the generation here,
            // synchronously on this same queue, invalidates it immediately.
            self.transportController.bumpDialGeneration()
            self.activeUSBBridge?.cancel()
            self.activeUSBBridge = nil
            self.activeUSBBridgeTLS = nil
            Log.info("reconnectPolicy: automaticRetry cancelled reason=disabled peer=\(self.endpointName)")
            self.reportGone("auto-reconnect disabled — ending session")
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let selfBox = self.selfBox
        queue.async {
            selfBox.currentOnQueue()?.handleCaptureStopped(stream, error: error)
        }
    }

    private func handleCaptureStopped(_ stoppedStream: SCStream, error: Error) {
        let lifecycle = captureStateSnapshot()
        let nsError = error as NSError
        // FORENSIC FIX: `!videoEnabled` alone used to mean "this stop is
        // intentional, ignore it" — true before Video Off could keep the
        // stream alive for audio (see `startCapture`'s
        // `videoEnabled || desiredAudioEnabled` guard). Since that changed,
        // an unexpected stop of a Video-Off-but-Audio-On stream hit this
        // guard, returned early, and left `stream` pointing at a dead
        // SCStream forever — audio (and video, whenever it was turned back
        // on) stayed silent/black with no recovery ever scheduled. Only
        // treat the stop as intentional when NOTHING currently wants this
        // stream.
        let intentional = lifecycle.ownsCaptureStop || (!videoEnabled && !desiredAudioEnabled)
        let isCurrentStream = stoppedStream === stream
        // Pause/Resume owns its stream stops. In particular, .userStopped from
        // our Pause button must not be mistaken for the system's Stop Extending.
        guard !intentional else { return }
        // A retired stream commonly reports its stop after its replacement is
        // already live. It must not tear down that replacement (#203).
        guard isCurrentStream else { return }
        // The system UI's Stop Extending is a user disconnect, not a fault.
        if let scError = error as? SCStreamError, scError.code == .userStopped,
           consoleIsInteractive {
            let sink = statusSink
            Task { @MainActor in sink.publishCaptureStoppedByUser() }
            return
        }
        guard !stopped,
              updateCaptureState({ $0.unexpectedStop() }) else { return }
        Log.info("unexpected SCStream stop mode=\(mode.rawValue) domain=\(nsError.domain) "
            + "code=\(nsError.code): \(error.localizedDescription)")
        let stopSink = statusSink
        let stopText = "Capture stopped: \(error.localizedDescription)"
        Task { @MainActor in stopSink.publishStatus(stopText) }
        // An unplanned stop is exactly the kind of drop a held keyboard key
        // (or mouse/Pencil contact) must not survive — the recovery window
        // that follows has no live session for it to belong to.
        inputInjector?.cancelActiveInput()
        invalidateCapturePipeline()
        captureOwnership.release(stoppedStream)
        // Screen Recording turned off under a live session: stop keeping the display awake until
        // it is allowed again (startup re-syncs after the permission comes back).
        if (error as? SCStreamError)?.code == .userDeclined || !CGPreflightScreenCaptureAccess() {
            Log.info("wakeDebug: Screen Recording not allowed after the stop; display may sleep")
            streamingDisplayAwake.set(watching: false)
        }
        scheduleCaptureRecovery()
    }

    /// PART 8 recovery: called at most once per capture generation (guarded
    /// by `encoderRecoveryDowngradedGeneration` at the call site) after
    /// `encodeFailureStreakLimit` consecutive encode-output failures with
    /// zero successful frames. Reconfigures the LIVE stream/encoder at the
    /// next lower supported FPS tier — same in-place mechanism as
    /// `applyEffectiveFPSChange` — rather than tearing down and rebuilding
    /// the whole capture pipeline, so a genuinely-transient stall isn't
    /// compounded by a full restart. Already at the lowest tier (1 FPS)
    /// means the size itself is the problem, not the rate — falls through
    /// to the ordinary capture-recovery/reconnect path instead of an
    /// infinite downgrade loop.
    ///
    /// An HEVC encoder in that state is recovered by codec first: once per
    /// sender, the stream switches to H.264 (whose encoder then gets its own
    /// safety net) before any rate is given up.
    private func recoverFromEncoderFailureStreak(generation: UInt64) {
        guard generation == captureGenerationNow, let stream,
              capturePixelsWide > 0, capturePixelsHigh > 0 else { return }
        if activeCodec == .hevc, !hevcFailedAtRuntime {
            Log.info("encoder failure safety net: HEVC produced no frames after \(encodeFailureStreakLimit) "
                + "attempts at \(capturePixelsWide)x\(capturePixelsHigh) — falling back to H.264 for this session")
            hevcFailedAtRuntime = true
            applyEffectiveFPSChange(rebuildEncoder: true)
            return
        }
        let tiers = EncoderCapability.supportedFPSTiers
        guard let currentIndex = tiers.firstIndex(where: { $0 >= captureTargetFPS }),
              currentIndex > 0 else {
            Log.info("encoder failure safety net: no successful frames after "
                + "\(encodeFailureStreakLimit) attempts at \(capturePixelsWide)x\(capturePixelsHigh)"
                + "@\(captureTargetFPS), already at the lowest FPS tier — entering capture recovery")
            guard updateCaptureState({ $0.unexpectedStop() }) else { return }
            scheduleCaptureRecovery()
            return
        }
        let downgraded = tiers[currentIndex - 1]
        Log.info("encoder failure safety net: no successful frames after \(encodeFailureStreakLimit) "
            + "attempts at \(capturePixelsWide)x\(capturePixelsHigh)@\(captureTargetFPS) — "
            + "recovering once at \(downgraded) FPS")
        needsKeyframe = true
        let update = updateLiveCapture(stream) { $0.targetFPS = downgraded }
        let selfBox = self.selfBox
        let queue = self.queue
        Task {
            do {
                try await update?.value
            } catch {
                Log.info("failure-streak SCK reconfigure failed: \(error)")
            }
            queue.async {
                guard let self = selfBox.currentOnQueue(),
                      self.stream === stream, generation == self.captureGenerationNow else { return }
                self.captureTargetFPS = downgraded
                do {
                    try self.setupEncoder(width: self.capturePixelsWide, height: self.capturePixelsHigh,
                                          fps: downgraded)
                    self.sendMaxFPSState()
                } catch {
                    Log.info("encoder failure-streak recovery setup failed: \(error) — entering capture recovery")
                    guard self.updateCaptureState({ $0.unexpectedStop() }) else { return }
                    self.scheduleCaptureRecovery()
                }
            }
        }
    }

    /// Retry capture without rebuilding a healthy display. Extend recovery
    /// keeps its existing reattach-first path; Mirror recovery reattaches to
    /// the captured physical display and rebuilds capture alone on fallback.
    private func scheduleCaptureRecovery() {
        // Video-Off + Audio-On keeps this stream alive on nothing but the
        // audio side (see `startCapture`) — recovery must stay reachable
        // then too, or a dead stream in that combination never comes back
        // (see the FORENSIC FIX note in `handleCaptureStopped`).
        guard videoEnabled || desiredAudioEnabled, !captureRecoveryScheduled,
              captureStateSnapshot().shouldRetryCapture else { return }
        captureRecoveryScheduled = true
        #if DEBUG
        if suppressCaptureRecoveryTimerForTesting { return }
        #endif
        let attempt = captureRecoveryBudget.failedAttempts + 1
        if !waitingForConsole {
            Log.info("capture recovery starting mode=\(mode.rawValue) "
                + "attempt=\(attempt)/\(captureRecoveryBudget.maximumAttempts) delay=3s")
        }
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + 3.0) {
            guard let self = selfBox.currentOnQueue() else { return }
            self.captureRecoveryScheduled = false
            guard self.videoEnabled || self.desiredAudioEnabled, !self.stopped,
                  self.captureOwnership.liveStream == nil,
                  self.captureStateSnapshot().shouldRetryCapture,
                  DisplayReadinessWait.wakeMayRebuildCarrier(startAwaitingDisplay: self.windowStartAwaitingDisplay)
            else { return }
            // A doomed attempt must not count against the budget: re-arm
            // without running a round until the console can capture again.
            guard self.consoleCanCapture else {
                if !self.waitingForConsole {
                    self.waitingForConsole = true
                    Log.info("capture down while the display sleeps or the screen is locked — "
                        + "waiting for the user before retrying")
                }
                self.scheduleCaptureRecovery()
                return
            }
            if self.waitingForConsole {
                self.waitingForConsole = false
                Log.info("console is back — resuming capture recovery")
            }
            Task { await self.runCaptureRecovery(attempt: attempt) }
        }
    }

    private func runCaptureRecovery(attempt: Int) async {
        let targetAvailable: Bool
        switch mode {
        case .window:
            targetAvailable = true   // any display can carry Window mode
        case .mirror:
            targetAvailable = captureDisplayID != 0 && DisplayHealth.isUsable(captureDisplayID)
        case .extend:
            if let virtualDisplay {
                targetAvailable = DisplayHealth.isUsable(virtualDisplay.displayID)
            } else {
                targetAvailable = false
            }
        }
        let path = CaptureRecoveryPath.resolve(mode: mode, targetDisplayAvailable: targetAvailable)
        Log.info("capture recovery attempt \(attempt)/\(captureRecoveryBudget.maximumAttempts) "
            + "mode=\(mode.rawValue) path=\(String(describing: path)) targetAvailable=\(targetAvailable)")

        do {
            switch path {
            case .reattachMirrorCapture:
                try await reattachMirrorCapture()
            case .rebuildMirrorPipeline:
                try await rebuildMirrorCapturePipeline()
            case .reattachExtendCapture:
                try await reattachExtendCapture()
            case .rebuildExtendPipeline:
                if let hello = lastHello { await reconfigure(hello) }
                else { throw CancellationError() }
            case .reattachWindowCarrier:
                try await reattachWindowCarrier()
            }
            guard captureStateSnapshot().phase == .running else { return }
            Log.info("capture recovery attempt \(attempt) succeeded mode=\(mode.rawValue)")
        } catch is CancellationError {
            return
        } catch {
            guard captureStateSnapshot().shouldRetryCapture else { return }
            let nsError = error as NSError
            Log.info("capture reattach/rebuild attempt \(attempt) failed domain=\(nsError.domain) code=\(nsError.code): \(error)")
            do {
                switch mode {
                case .mirror:
                    Log.info("capture recovery attempt \(attempt) falling back to Mirror capture-pipeline rebuild")
                    try await rebuildMirrorCapturePipeline()
                case .extend:
                    Log.info("capture recovery attempt \(attempt) falling back to Extend display-pipeline rebuild")
                    if let hello = lastHello { await reconfigure(hello) }
                case .window:
                    try await reattachWindowCarrier()
                }
                if captureStateSnapshot().phase == .running {
                    Log.info("capture recovery fallback succeeded attempt=\(attempt) mode=\(mode.rawValue)")
                }
            } catch is CancellationError {
                return
            } catch {
                let rebuildError = error as NSError
                Log.info("capture rebuild fallback failed domain=\(rebuildError.domain) code=\(rebuildError.code): \(error)")
            }
        }
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.recoveryRoundEnded() }
    }

    private func reattachMirrorCapture() async throws {
        guard captureDisplayID != 0,
              !CGDisplayBounds(captureDisplayID).isEmpty else {
            throw NSError(domain: "MacSender", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "captured physical display is unavailable"])
        }
        let display = try await findSCDisplay(id: captureDisplayID)
        try await startMirrorCapture(display: display)
    }

    private func startMirrorCapture(display: SCDisplay,
                                    sessionGeneration: UInt64? = nil) async throws {
        if let targetID = InputTargetResolver.displayID(
            mode: .mirror,
            mirrorDisplayID: display.displayID,
            virtualDisplayID: nil
        ) {
            inputInjector = makeInputInjector(displayID: targetID)
        }

        let displayMode = CGDisplayCopyDisplayMode(display.displayID)
        adaptive.setSourceRefresh(Self.physicalRefreshHz(display.displayID, mode: displayMode))
        let pixelsW = displayMode?.pixelWidth ?? display.width
        let pixelsH = displayMode?.pixelHeight ?? display.height
        let nativeCaptureW = (Int(Double(pixelsW) * captureScale)) & ~1
        let nativeCaptureH = (Int(Double(pixelsH) * captureScale)) & ~1
        // Clamp to the receiver's advertised decode ceiling (PROTOCOL.md
        // 6.5) exactly like Extend does via `clampedCaptureSize` — Mirror
        // used to skip this because capture started before any hello was
        // available, but `start()` now awaits `waitForHello()` before
        // either mode begins, and every recovery path here runs only after
        // the current session's hello is already in `lastHello`, so the
        // ceiling is always known by this point.
        let (maxWide, maxHigh) = lastHello.map {
            CodecDecodeCeiling.applicable(
                codec: .h264, legacyMaxEncodeWide: $0.maxEncodeWide, legacyMaxEncodeHigh: $0.maxEncodeHigh)
        } ?? (nil, nil)
        let (captureW, captureH) = DecodeCeiling.clamp(
            width: nativeCaptureW, height: nativeCaptureH, maxWide: maxWide, maxHigh: maxHigh)
        if captureW != nativeCaptureW || captureH != nativeCaptureH {
            Log.info("mirror stream capped at \(captureW)x\(captureH) by the receiver's decode ceiling "
                + "\(maxWide ?? 0)x\(maxHigh ?? 0)")
        }

        // Logical (point) size vs. native backing-pixel size are frequently
        // different (HiDPI @2x, or a virtual display like BetterDisplay
        // configured with a large backing framebuffer) — log both plus the
        // actual capture/encode target distinctly so a huge backing store
        // is visible as exactly that, not confused with the encoded size.
        let displayName = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
        }?.localizedName ?? "Display \(display.displayID)"
        Log.info("displayDebug: mirrorSelection name=\(displayName)")
        Log.info("displayDebug: persistentID=\(MirrorDisplayIdentity.uuidString(for: display.displayID) ?? "unknown")")
        Log.info("displayDebug: resolvedCGDisplayID=\(display.displayID)")
        Log.info("displayDebug: logicalSize=\(display.width)x\(display.height)")
        Log.info("displayDebug: pixelSize=\(pixelsW)x\(pixelsH)")
        Log.info("displayDebug: main=\(display.displayID == CGMainDisplayID())")
        Log.info("displayDebug: captureSize=\(captureW)x\(captureH)")

        try await startCapture(display: display, pixelsWide: captureW, pixelsHigh: captureH,
                               sessionGeneration: sessionGeneration)
    }

    private func rebuildMirrorCapturePipeline() async throws {
        let preferred = captureDisplayID != 0 && !CGDisplayBounds(captureDisplayID).isEmpty
            ? captureDisplayID : nil
        try await startMirrorCapture(preferredDisplayID: preferred)
    }

    private func reattachExtendCapture() async throws {
        guard let vd = virtualDisplay else {
            throw NSError(domain: "MacSender", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "virtual display is unavailable"])
        }
        // Scoped to THIS identity — if stop() or a fresh setupExtend()
        // replaces `virtualDisplay` while this function is suspended (e.g.
        // during the findSCDisplay poll below), nothing here may reattach or
        // start capture against the old one.
        func isStale() -> Bool { stopped || virtualDisplay !== vd }
        // Cheap CoreGraphics-only check before paying `findSCDisplay`'s SCK
        // poll: a torn-down/offline identity (upstream #219 — non-empty
        // bounds but CGDisplayIsOnline/IsActive false) never appears in
        // shareable content, so failing fast here skips straight to the
        // caller's rebuild fallback instead of waiting out the ~5s poll.
        let usability = DisplayUsability.evaluate(DisplayHealth.reading(for: vd.displayID))
        guard usability == .usable else {
            Log.info("displayDebug: virtual display \(vd.displayID) stale (\(usability)) — rebuilding")
            throw NSError(domain: "MacSender", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "virtual display is stale/offline"])
        }
        let display = try await findSCDisplay(id: vd.displayID, isCancelled: isStale)
        guard !isStale() else { throw CancellationError() }
        let (captureW, captureH) = lastHello.map {
            clampedCaptureSize(pointsWide: vd.pointsWide, pointsHigh: vd.pointsHigh, info: $0)
        } ?? ((Int(Double(vd.pointsWide * 2) * captureScale)) & ~1,
              (Int(Double(vd.pointsHigh * 2) * captureScale)) & ~1)
        try await startCapture(display: display, pixelsWide: captureW, pixelsHigh: captureH)
    }

    /// SCK can report `.userStopped` for stops the user did not initiate
    /// when the console goes non-interactive (screen lock, fast user
    /// switch). Only a stop from an interactive console can be a deliberate
    /// menu-bar "stop sharing"; everything else stays on the recovery path,
    /// which was already how those transitions healed before this check
    /// existed.
    private var consoleIsInteractive: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        let onConsole = info[kCGSessionOnConsoleKey as String] as? Bool ?? true
        let locked = info["CGSSessionScreenIsLocked"] as? Bool ?? false
        return onConsole && !locked
    }

    /// Whether a recovery attempt can succeed right now. SCK finds no
    /// capturable displays while the main display sleeps or the screen is
    /// locked (display sleep drops capture seconds before the lock engages),
    /// so attempts then are doomed and must not count against the budget.
    /// The exception is a receiver showing the lock screen (#255): the view
    /// is the one case the lock screen may leave this Mac, and recovery used
    /// to wait for the unlock the view itself was needed for. `queue`.
    /// `queue`: capture may be recovered for the lock screen view: the view is
    /// live on this connection, and capture was established for this session
    /// (`captureDisplayID`). Before the first capture start (Mirror waiting for
    /// a display, or its Extend offer), startup owns that start and the view
    /// never races it. False the moment the view ends (hidden, idle, unlock,
    /// revocation, another user, a new connection).
    private var lockScreenViewNeedsCapture: Bool { lockScreenLive && captureDisplayID != 0 }

    private var consoleCanCapture: Bool {
        LockScreenCapturePolicy.consoleCanCapture(
            interactive: consoleIsInteractive, lockScreenViewLive: lockScreenViewNeedsCapture,
            mainDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            captureDisplayAwake: captureDisplayID != 0 && CGDisplayIsAsleep(captureDisplayID) == 0)
    }

    /// On `queue`: after a recovery round, re-arm the loop while capture is
    /// still down — up to the cap, then declare the session gone. A capture
    /// dead this many rounds is not coming back by itself, and ending the
    /// session (display torn down, reconnect is the user's call) beats
    /// hammering WindowServer with create/destroy cycles forever.
    private func recoveryRoundEnded(interactive: Bool? = nil) {
        // The audio-only carrier needs the same bounded retries as video.
        guard videoEnabled || desiredAudioEnabled,
              captureStateSnapshot().shouldRetryCapture else { return }
        guard stream == nil else {
            captureRecoveryBudget.reset()
            return
        }
        // A round run only for the lock screen view (#255) doesn't count: if
        // ScreenCaptureKit can't capture this locked console, the session must
        // not end for it. The view itself is bounded (idle timeout, unlock).
        if !LockScreenCapturePolicy.failedRoundCounts(interactive: interactive ?? consoleIsInteractive) {
            scheduleCaptureRecovery()
            return
        }
        let shouldRetry = captureRecoveryBudget.recordFailure()
        guard shouldRetry else {
            let recoverySink = statusSink
            if captureStateSnapshot().phase == .resuming {
                _ = updateCaptureState { $0.resumeFailed() }
                Task { @MainActor in recoverySink.publishStatus("Resume failed — try again") }
                return
            }
            _ = updateCaptureState { $0.recoveryFailed() }
            Task { @MainActor in recoverySink.publishStatus("Capture could not be restarted") }
            reportGone("capture recovery failed \(captureRecoveryBudget.failedAttempts)x — ending session")
            return
        }
        scheduleCaptureRecovery()
    }

    // MARK: - Wake capture recovery (fresh post-wake SCK reconstruction)
    //
    // After sleep → WoL → Promote Interactive Wake → external monitor
    // power-on, the pre-sleep SCStream/SCContentFilter/SCDisplay must not be
    // trusted or reused — this reconstructs capture from scratch so the
    // existing Aqua process can stream the post-wake lock screen (`wakeCapture:`
    // logs trace each step). Mirror mode only;
    // does not touch Extend, WoL, Promote, or the reconnect/dial machinery.

    /// `screensDidWakeNotification` is the earliest point the interactive
    /// display graph is expected to exist — unlike `didWakeNotification`
    /// (fires on DarkWake/network wake, before displays are necessarily
    /// live). Debounced below so a multi-display topology settling into
    /// place cannot launch overlapping reconstructions.
    private func startWakeCaptureObserver() {
        guard wakeCaptureObserver == nil else { return }
        let queue = self.queue
        let selfBox = self.selfBox
        wakeCaptureObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { _ in
            queue.async {
                guard let self = selfBox.currentOnQueue() else { return }
                self.topologyChanged(reason: "screensDidWake")
                self.sendDisplaySleepState(asleep: false)
            }
        }
        displaySleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { _ in
            queue.async { selfBox.currentOnQueue()?.sendDisplaySleepState(asleep: true) }
        }
    }

    /// `queue` (#255): tells the admitted receiver that this Mac's displays went to sleep or woke
    /// (`MacDisplaySleepWire`). The session can stay up through display sleep with nothing to
    /// capture; the receiver shows that, and offers its own explicit wake request. Nothing here
    /// wakes the Mac.
    private func sendDisplaySleepState(asleep: Bool) {
        guard !stopped, sessionAuthorization.isAdmitted, lastHello != nil else { return }
        Log.info("macPower: receiver told displayAsleep=\(asleep)")
        sendJSONObject(MacDisplaySleepWire.message(asleep: asleep))
    }

    /// `queue`: where the displays stand now, for a connection that has just been admitted. Only
    /// a report: nothing here wakes the Mac.
    private func sendDisplaySleepSnapshot() {
        sendDisplaySleepState(asleep: currentDisplaysAsleep())
    }

    private func currentDisplaysAsleep() -> Bool {
        #if DEBUG
        if let displaysAsleepForTesting { return displaysAsleepForTesting }
        #endif
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        if count > 0 { CGGetOnlineDisplayList(count, &ids, &count) }
        // Public API only: the virtual display is told apart by this sender's own id; another
        // app's virtual display would still count as physical here.
        return MacDisplaySleepWire.snapshotAsleep(
            displays: ids.map { (id: $0, asleep: CGDisplayIsAsleep($0) != 0) },
            excluding: virtualDisplayID, mainAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
    }

    /// Called on `queue` for every topology-changing notification, for both
    /// modes. Bumps `topologyGenerationNow` first so any in-flight async
    /// health check started by an earlier event can recognize itself as
    /// stale, then routes to the mode-appropriate recovery: Mirror keeps its
    /// existing full SCK reconstruction; Extend gets a lighter health-check
    /// pass (see `scheduleExtendTopologyHealthCheck`) since its capture
    /// pipeline normally survives a topology change untouched and only needs
    /// forcing back to life when the virtual display actually went stale.
    private func topologyChanged(reason: String) {
        guard !stopped else { return }
        topologyGenerationNow &+= 1
        Log.info("displayDebug: topologyChanged reason=\(reason) generation=\(topologyGenerationNow)")
        switch mode {
        case .mirror:
            // Unchanged from before this milestone: only `screensDidWake`
            // triggers Mirror's full SCK reconstruction.
            // `didChangeScreenParameters` still only refreshes the picker
            // list (via `sendMirrorDisplayState`, called at the notification
            // site) — a real detach of the mirrored display already surfaces
            // as an SCStream error through `handleCaptureStopped`, so forcing
            // a rebuild here too would churn Mirror on unrelated topology
            // changes (e.g. a second, uninvolved display attaching).
            guard reason == "screensDidWake" else { return }
            scheduleWakeCaptureRecovery(reason: reason)
        case .extend:
            scheduleExtendTopologyHealthCheck(reason: reason)
        case .window:
            // Windows keep their own streams across display changes; only a
            // wake needs the carrier rebuilt (same as Mirror).
            guard reason == "screensDidWake" else { return }
            // A start that is waiting for this very wake starts the carrier
            // itself. Rebuilding it here as well made the two starts collide
            // ("capture stream is already active") and ended the session.
            guard DisplayReadinessWait.wakeMayRebuildCarrier(startAwaitingDisplay: windowStartAwaitingDisplay) else {
                Log.info("displayDebug: windowReadiness wake rebuild left to the waiting start")
                return
            }
            let carrierSelfBox = self.selfBox
            Task { try? await carrierSelfBox.resolve()?.reattachWindowCarrier() }
        }
    }

    /// Extend's analogue of `runWakeCaptureRecovery`: a lid-close/open or
    /// external-display attach/detach cycle can leave the SCStream itself
    /// alive but the virtual display no longer capturable (WindowServer
    /// transiently drops it from the topology without erroring the stream) —
    /// the exact "silent black screen" gap Mirror doesn't have because it
    /// always rebuilds from scratch on `screensDidWake`. This only forces
    /// recovery when the display is actually unhealthy; a healthy display
    /// mid-transition is left alone.
    private func scheduleExtendTopologyHealthCheck(reason: String) {
        guard mode == .extend, !stopped, let vd = virtualDisplay else { return }
        let generation = topologyGenerationNow
        let displayID = vd.displayID
        // Give WindowServer/SCK the same settle window `findSCDisplay` polls
        // at (250ms) before judging the display — an immediate read during
        // the transition itself would false-positive on a display that is
        // about to be fine.
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + 0.25) {
            guard let self = selfBox.currentOnQueue(), !self.stopped, self.mode == .extend,
                  !GenerationGate.isStale(capturedAt: generation, current: self.topologyGenerationNow),
                  self.virtualDisplay?.displayID == displayID else { return }
            // Going headless mid-session: the VD is still healthy, but if
            // it isn't already the main display (origin (0,0)) macOS's
            // login/lock UI has no usable main display to render onto — a
            // separate concern from the "went stale, rebuild" check below,
            // which only fires for an actually-unhealthy display.
            if !DisplayHealth.hasUsablePhysicalDisplay(excluding: displayID),
               CGDisplayBounds(displayID).origin != .zero {
                Log.info("displayDebug: no usable physical display — repositioning VD "
                    + "\(displayID) to become main (origin 0,0)")
                // Re-derives the VD on the main actor via `selfBox` instead
                // of capturing `vd` itself into the Task — `vd` is not
                // Sendable, and `selfBox.resolve()` (safe from any thread,
                // unlike `currentOnQueue()`) re-checks the same identity so
                // a replacement/teardown that raced this hop is a no-op.
                Task { @MainActor in
                    guard let sender = selfBox.resolve(), !sender.stopped,
                          sender.virtualDisplay?.displayID == displayID else { return }
                    sender.virtualDisplay?.repositionForHeadlessMain()
                }
                // Resolved via `selfBox` rather than capturing the
                // queue-confined `self` — that `self` is still in active use
                // for the rest of this closure, so it is not a disconnected
                // region the compiler will let this escaping `Task` send.
                Task {
                    guard let sender = selfBox.resolve() else { return }
                    await sender.logDisplayTopologyDiagnostics(reason: reason, vdID: displayID)
                }
            }
            let usability = DisplayUsability.evaluate(DisplayHealth.reading(for: displayID))
            guard usability != .usable else { return }
            guard self.captureStateSnapshot().phase == .running else { return }
            Log.info("displayDebug: extend virtual display \(displayID) went stale after "
                + "\(reason) (\(usability)) with no SCK error — forcing capture recovery")
            guard self.updateCaptureState({ $0.unexpectedStop() }) else { return }
            self.inputInjector?.cancelActiveInput()
            self.invalidateCapturePipeline()
            // Unlike `handleCaptureStopped`, SCK itself has not reported this
            // stream dead — it must be stopped explicitly rather than just
            // dropped, or the doomed SCStream instance keeps running in the
            // background.
            let staleStream = self.releaseCaptureStream()
            if let staleStream {
                Task {
                    do { try await staleStream.stopCapture() }
                    catch { Log.info("displayDebug: stale extend stream stop failed: \(error)") }
                }
            }
            self.scheduleCaptureRecovery()
        }
    }

    private func scheduleWakeCaptureRecovery(reason: String) {
        guard mode == .mirror, !stopped else { return }
        guard !wakeCaptureRecoveryScheduled, !wakeCaptureRecoveryRunning else {
            Log.info("wakeCapture: coalesced duplicate reason=\(reason)")
            return
        }
        wakeCaptureRecoveryScheduled = true
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + 0.75) {
            guard let self = selfBox.currentOnQueue() else { return }
            self.wakeCaptureRecoveryScheduled = false
            guard self.mode == .mirror, !self.stopped, !self.wakeCaptureRecoveryRunning else { return }
            self.wakeCaptureRecoveryRunning = true
            Task { await self.runWakeCaptureRecovery(reason: reason) }
        }
    }

    /// Stale pre-sleep SCK objects are stopped and discarded; the persisted
    /// stable display UUID is re-resolved against a freshly fetched
    /// `SCShareableContent`; a brand-new `SCStream` is built via the
    /// existing `startMirrorCapture` path. Generation-safe: bumping
    /// `captureGeneration` up front means the old stream's own late async
    /// stop completion, and any of its stale frame/encode callbacks, are
    /// ignored by the checks already in `stream(_:didOutputSampleBuffer:)`
    /// and `encode`, so they cannot affect the new stream once it exists.
    private func runWakeCaptureRecovery(reason: String) async {
        let selfBox = self.selfBox
        defer { queue.async { selfBox.currentOnQueue()?.wakeCaptureRecoveryRunning = false } }
        Log.info("wakeCapture: begin reason=\(reason)")

        invalidateCapturePipeline(discardingLastFrame: true)
        let generation = captureGenerationNow
        Log.info("wakeCapture: generation=\(generation)")

        // Released on `queue`: the new build below must not be torn down by
        // the old stream's late callback, and a capture start still in
        // flight must not install over it.
        let oldStream = try? await onQueue { sender in sender.releaseCaptureStream() }
        Log.info("wakeCapture: oldStreamPresent=\(oldStream != nil)")
        if let oldStream {
            Log.info("wakeCapture: stoppingOldStream")
            do {
                try await oldStream.stopCapture()
            } catch {
                Log.info("wakeCapture: oldStreamStopFailed error=\(error)")
            }
            Log.info("wakeCapture: oldStreamStopped")
        }

        Log.info("wakeCapture: requestingShareableContent")
        let content: SCShareableContent
        do {
            content = try await ShareableContent.content()
        } catch {
            Log.info("wakeCapture: shareableContentFailed error=\(error)")
            scheduleCaptureRecoveryAfterWakeFailure()
            return
        }
        Log.info("wakeCapture: shareableContentResult displayCount=\(content.displays.count)")
        let mainID = CGMainDisplayID()
        for candidate in content.displays {
            let uuid = MirrorDisplayIdentity.uuidString(for: candidate.displayID) ?? "unknown"
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
                    == candidate.displayID
            }
            let name = screen?.localizedName ?? "Display \(candidate.displayID)"
            let displayMode = CGDisplayCopyDisplayMode(candidate.displayID)
            Log.info("wakeCapture: display uuid=\(uuid) id=\(candidate.displayID) name=\(name) "
                + "logical=\(candidate.width)x\(candidate.height) "
                + "pixel=\(displayMode?.pixelWidth ?? candidate.width)x\(displayMode?.pixelHeight ?? candidate.height) "
                + "main=\(candidate.displayID == mainID)")
        }

        var resolvedDisplay: SCDisplay?
        if let uuid = mirrorDisplayUUID {
            Log.info("wakeCapture: selectedUUID=\(uuid)")
            resolvedDisplay = MirrorDisplayIdentity.resolve(persistentID: uuid, in: content.displays)
            guard resolvedDisplay != nil else {
                // Explicit selection: an unresolved UUID must not silently
                // fall back to a random display just to make a test pass.
                Log.info("wakeCapture: displayNotFound uuid=\(uuid)")
                scheduleCaptureRecoveryAfterWakeFailure()
                return
            }
        } else {
            // Auto mode: the first display, skipping other devices'
            // MeowDisplay virtual displays (issue #20).
            // While a receiver shows the lock screen: the main display, where
            // macOS draws the login window (#255).
            let showingLockScreen = (try? await onQueue { sender in sender.lockScreenLive }) ?? false
            Log.info("wakeCapture: selectedUUID=none(Auto) lockScreenView=\(showingLockScreen)")
            let candidates = Self.mirrorSourceCandidates(content.displays)
            let meowIDs = VirtualDisplayRegistry.shared.displayIDs
            let automaticID = showingLockScreen
                ? LockScreenCapturePolicy.automaticDisplay(in: candidates, excluding: meowIDs, main: mainID)
                : MirrorSourceResolver.automatic(in: candidates, excluding: meowIDs)
            resolvedDisplay = automaticID.flatMap { id in content.displays.first(where: { $0.displayID == id }) }
        }
        guard let display = resolvedDisplay else {
            Log.info("wakeCapture: displayNotFound uuid=none")
            scheduleCaptureRecoveryAfterWakeFailure()
            return
        }
        Log.info("wakeCapture: resolvedDisplay id=\(display.displayID)")

        // Wake recovery acts for the admitted connection only; one that is
        // still pending (or not yet re-accepted) resumes capture on its own
        // admission (`reconcileCaptureAfterReadmission`).
        guard let sessionGeneration = sessionAuthorization.admittedGeneration,
              authenticatedSession.isLive(generation: sessionGeneration) else {
            Log.info("wakeCapture: noLiveSession")
            return
        }
        Log.info("wakeCapture: contentFilterCreated")
        wakeCaptureAwaitingFirstFrameGeneration = generation
        wakeCaptureAwaitingEncodedFrameGeneration = generation
        Log.info("wakeCapture: streamCreated generation=\(generation)")
        Log.info("wakeCapture: startCaptureRequested")
        do {
            try await startMirrorCapture(display: display, sessionGeneration: sessionGeneration)
            Log.info("wakeCapture: startCaptureSucceeded")
        } catch is CancellationError {
            // Superseded by a newer start (Mirror startup, another recovery), a
            // stop, a pause or the session ending: whoever won owns capture now.
            // Marking an unexpected stop here would put a healthy new capture
            // back into recovery, where keyboard input is refused.
            Log.info("wakeCapture: startCaptureSuperseded")
            wakeCaptureAwaitingFirstFrameGeneration = nil
            wakeCaptureAwaitingEncodedFrameGeneration = nil
        } catch {
            Log.info("wakeCapture: startCaptureFailed error=\(error)")
            wakeCaptureAwaitingFirstFrameGeneration = nil
            wakeCaptureAwaitingEncodedFrameGeneration = nil
            scheduleCaptureRecoveryAfterWakeFailure()
        }
    }

    /// On failure, fall back to the existing generic recovery loop rather
    /// than leaving the session stuck — the wake path is a best-effort fast
    /// path, not the only route back to a live capture.
    private func scheduleCaptureRecoveryAfterWakeFailure() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            _ = self.updateCaptureState { $0.unexpectedStop() }
            self.scheduleCaptureRecovery()
        }
    }

    /// Logged once, from the SCK sample-buffer callback, for the first
    /// frame of a wake-recovery generation — never per-frame. Reads
    /// `SCStreamFrameInfo.status` (idle/blank/suspended vs. complete) so a
    /// stale/frozen capture is distinguishable from a genuinely fresh one
    /// without adding per-frame pixel analysis.
    private func logWakeCaptureFirstFrame(sampleBuffer: CMSampleBuffer, pixelBuffer: CVPixelBuffer) {
        Log.info("wakeCapture: firstFrame")
        var statusDescription = "unknown"
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: raw) {
            statusDescription = String(describing: status)
        }
        Log.info("wakeCapture: firstFrameStatus=\(statusDescription)")
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        Log.info("wakeCapture: firstFramePTS=\(pts.seconds)")
        Log.info("wakeCapture: frameSize=\(CVPixelBufferGetWidth(pixelBuffer))x\(CVPixelBufferGetHeight(pixelBuffer))")
    }

    // MARK: - Connection (with retry)

    // Guards against a stale async USB dial adopting after a newer one (or a
    // manual reconnect) superseded it. Only touched on `queue`.
    // The USB secure bridge for the in-flight/live USB dial, if any. Owned
    // here so every generation bump/stop/transport-switch can cancel a
    // superseded bridge explicitly instead of relying only on TCP-level
    // teardown propagation. Only touched on `queue`.
    private var activeUSBBridge: USBTLSBridge?
    // Holds the TLS config for the USB bridge dial in flight so the
    // unstructured Task below never captures the non-Sendable
    // `TLSSessionConfig` (it holds a `SecIdentity`) across the isolation
    // boundary; it re-reads this queue-confined property once back on
    // `queue` instead. Only touched on `queue`.
    private var activeUSBBridgeTLS: TLSSessionConfig?
    /// The same, for a dial through the integrated Tailscale node (`connectTailnet`).
    private var activeTailnetDialTLS: TLSSessionConfig?
    /// The current QUIC dial's endpoint came from an unauthenticated `_meowdisp-q._udp`
    /// discovery hint: an identity mismatch there says the hint is wrong, not that the paired
    /// device's identity changed (transportQUICFailed).
    private var quicDialUsedDiscoveryHint = false

    /// The once-a-second log's receipt part: round trips this second and the window's state.
    /// `rcpt(n p50 p95 max)` are milliseconds from send to receipt; `win(on out old holds)` says
    /// whether receipts drive admission, how many frames await receipts and the oldest one's age.
    static func deliveryLogSuffix(_ state: MacSenderPipelineState) -> String {
        let trips = state.takeReceiptRoundTrips().sorted()
        func pct(_ p: Double) -> String {
            guard !trips.isEmpty else { return "-" }
            return String(format: "%.0f", trips[min(trips.count - 1, Int((Double(trips.count) * p).rounded(.up)) - 1)])
        }
        let w = state.deliverySnapshot
        return " rcpt(n=\(trips.count) p50=\(pct(0.5)) p95=\(pct(0.95)) max=\(trips.last.map { String(format: "%.0f", $0) } ?? "-"))"
            + " win(on=\(w.active ? 1 : 0) out=\(w.outstanding) old=\(w.oldestAgeMs.map { String(format: "%.0f", $0) } ?? "-")"
            + " base=\(w.baseRoundTripMs.map { String(format: "%.0f", $0) } ?? "-") holds=\(w.holds))"
    }

    private func connect() {
        guard !stopped else { return }
        Log.info("connectDebug: senderStartRequested peer=\(endpointName)")
        dialThroughTailnetNode = false
        #if DEBUG
        // A test route policy: refused here, before any dial, so no other path is ever tried.
        if case .tcp(let endpoint, _) = transport {
            let policy = RouteTestPolicy.current
            let throughNode = TailnetRoute.routes(endpoint) && !policy.forbidsTailnetNode
            guard policy.allowsDial(host: TailnetRoute.host(of: endpoint), throughTailnetNode: throughNode) else {
                Log.info("routePolicy: REFUSED dial peer=\(endpointName) node=\(throughNode) requested=\(policy.rawValue)")
                dialingProtocol = nil
                let sink = statusSink
                let text = "Route policy \(policy.title) doesn't allow this path."
                Task { @MainActor in sink.publishStatus(text) }
                reportGone("route policy \(policy.rawValue) refused this dial")
                return
            }
        }
        let nodeAllowed = !RouteTestPolicy.current.forbidsTailnetNode
        #else
        let nodeAllowed = true
        #endif
        switch transport {
        case .tcp(let endpoint, let tls) where nodeAllowed && TailnetRoute.routes(endpoint):
            // A tailnet peer of the integrated Tailscale node: the node carries TCP only, so this
            // is secure TCP through it (explicit QUIC is refused, never silently TCP).
            guard networkPreference != .quic, let tailnet = TailnetRoute.current,
                  let host = TailnetRoute.host(of: endpoint), let port = TailnetRoute.port(of: endpoint) else {
                dialingProtocol = nil
                Log.info("connectDebug: explicit QUIC unavailable peer=\(endpointName) reason=integratedTailscale")
                let sink = statusSink
                Task { @MainActor in
                    sink.publishStatus("QUIC doesn't run through integrated Tailscale. Choose Auto or TCP for this device.")
                }
                reportGone("explicit QUIC unavailable (integrated Tailscale) — not using TCP instead")
                return
            }
            dialingProtocol = .tcp
            dialThroughTailnetNode = true
            Log.info("connectDebug: dialStarted peer=\(endpointName) route=tailnet protocol=tcp")
            connectTailnet(host: host, port: port, tls: tls, through: tailnet)
        case .tcp(let endpoint, let tls):
            let quicEndpoint = TransportProtocolInputsResolver.quicEndpoint(for: endpoint, peerID: tls.peerID)
            let routeKind = NetworkRouteKind(endpoint: endpoint)
            let decision = protocolSelector.decide(TransportProtocolSelector.Inputs(
                preference: networkPreference,
                localQUICAvailable: QUICRuntimeAvailability.isAvailable && quicEndpoint != nil,
                peerSupport: TransportProtocolInputsResolver.peerSupport(peerID: tls.peerID, routeKind: routeKind),
                routeKind: routeKind,
                cooldownActive: QUICCooldownStore.shared.isActive(peerID: tls.peerID, routeKind: routeKind)))
            switch decision {
            case .tcp:
                dialingProtocol = .tcp
                Log.info("connectDebug: dialStarted peer=\(endpointName) route=tcp protocol=tcp"
                    + " preference=\(networkPreference.rawValue)")
                connectTCP(endpoint, tls: tls)
            case .quic:
                guard let quicEndpoint else { return }
                quicDialUsedDiscoveryHint = QUICDiscoveryHintStore.shared.entry(peerID: tls.peerID)?.endpoint == quicEndpoint
                dialingProtocol = .quic
                Log.info("connectDebug: dialStarted peer=\(endpointName) route=tcp protocol=quic"
                    + " preference=\(networkPreference.rawValue)")
                connectQUIC(quicEndpoint, tls: tls)
            case .unavailable(let reason):
                // Explicit QUIC never silently becomes TCP.
                dialingProtocol = nil
                Log.info("connectDebug: explicit QUIC unavailable peer=\(endpointName) reason=\(reason)")
                let sink = statusSink
                let text = "QUIC is unavailable: \(reason). Choose Auto or TCP for this device."
                Task { @MainActor in sink.publishStatus(text) }
                reportGone("explicit QUIC unavailable (\(reason)) — not using TCP instead")
            }
        case .usb(let udid, let tls):
            #if DEBUG
            guard RouteTestPolicy.current == .automatic else {
                Log.info("routePolicy: REFUSED dial peer=\(endpointName) route=usb requested=\(RouteTestPolicy.current.rawValue)")
                reportGone("route policy refused USB")
                return
            }
            #endif
            Log.info("connectDebug: dialStarted peer=\(endpointName) route=usb")
            connectUSB(udid: udid, tls: tls)
        }
    }

    private func connectTCP(_ endpoint: NWEndpoint, tls: TLSSessionConfig) {
        let options = NWProtocolTCP.Options()
        options.noDelay = true   // latency matters more than throughput here
        // No interface steering: macOS already ranks a Thunderbolt Bridge or
        // Ethernet link above WiFi, so a plain dial lands on the cable when
        // there is one (field-tested: en10 chosen over en0). A WiFi-prohibited
        // pre-dial was tried and only ever hung until its timeout, adding 2s
        // to every connect. becomeReady reports which path won.
        guard let tlsOptions = TLSConfigurator.mutualTLSOptions(
            identity: tls.identity.value,
            pinnedSPKIs: { [tls.pinnedPeerSPKI] },
            isListener: false, queue: queue) else {
            let sink = statusSink
            Task { @MainActor in sink.publishStatus("Secure connection unavailable") }
            return
        }
        let params = NWParameters(tls: tlsOptions, tcp: options)
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        transportController.installConnection(conn)
        // A dial to a withdrawn Bonjour service (receiver asleep or app
        // closed) sits in .preparing forever — it neither fails nor resolves
        // when the service later returns, observed on macOS 26. Give every
        // dial a deadline and redial fresh: a new NWConnection re-runs
        // Bonjour resolution, so the retry loop reaches the receiver the
        // moment it advertises again.
        let generation = transportController.currentDialGeneration
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + 5.0) {
            guard let self = selfBox.currentOnQueue(), generation == self.transportController.currentDialGeneration, !self.stopped,
                  self.transportController.currentConnection === conn, conn.state != .ready else { return }
            Log.info("dial timed out in \(conn.state) — redialing")
            // A dial that never leaves "preparing" while the device is advertising is most often
            // macOS Local Network privacy blocking this Mac's outgoing connections: say so.
            let sink = self.statusSink
            LocalNetworkAccess.check { state in
                guard state == .denied else { return }
                Task { @MainActor in
                    sink.publishStatus("macOS is blocking MeowDisplay from connecting to devices. Turn on MeowDisplay in System Settings ▸ Privacy & Security ▸ Local Network.")
                }
            }
            self.scheduleReconnect()
        }
        conn.stateUpdateHandler = { state in
            guard let self = selfBox.currentOnQueue(), self.transportController.currentConnection === conn else { return }
            switch state {
            case .ready:
                self.transportController.becomeReady(conn, transport: self.transport)
            case .failed(let error):
                Log.info("connection failed: \(error)")
                self.invalidateApplicationSession(reason: Self.isTLSFailure(error)
                    ? "certificateRejected" : "connectionFailed")
                if Self.isTLSFailure(error) {
                    self.reportTrustFailure()
                    return
                }
                if case .posix(let code) = error, code == .ECONNREFUSED {
                    self.dialRefused()
                }
                // Dial-phase state: this connection never carried the
                // session, so its failure says nothing about a cable —
                // plain reconnect, under the grace/refusal rules.
                self.scheduleReconnect()
            case .waiting(let error):
                // On loopback there is no "path change" to wake us up again
                // (e.g. the receiver is not up yet) — treat
                // waiting as failure and poll by reconnecting.
                Log.info("connection waiting: \(error) — will retry")
                self.invalidateApplicationSession(reason: Self.isTLSFailure(error)
                    ? "certificateRejected" : "connectionWaiting")
                if Self.isTLSFailure(error) {
                    self.reportTrustFailure()
                    return
                }
                // Read the queue-confined flag here (handler runs on queue),
                // not inside the detached status Task.
                let text = self.awaitingWake
                    ? "\(self.endpointName) is asleep — reconnects when it wakes…"
                    : "Waiting for receiver at \(self.endpointName)…"
                let sink = self.statusSink
                Task { @MainActor in sink.publishStatus(text) }
                self.scheduleReconnect()
            case .cancelled:
                self.invalidateApplicationSession(reason: "connectionCancelled")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    /// QUIC twin of `connectTCP`: the transport controller owns the tunnel
    /// and its three streams; the Control stream becomes the session
    /// connection and reaches `becomeReady` exactly like a TCP connection,
    /// so authentication, hello/welcome, admission and input authority run
    /// unchanged. Failures come back through `transportQUICFailed`.
    private func connectQUIC(_ endpoint: NWEndpoint, tls: TLSSessionConfig) {
        guard transportController.connectQUIC(to: endpoint, tls: tls) else {
            // The identity itself is unusable — TCP would fail identically,
            // and explicit QUIC must not become TCP anyway.
            let sink = statusSink
            Task { @MainActor in sink.publishStatus("Secure connection unavailable") }
            return
        }
    }

    private static func networkRouteKind(of transport: SenderTransport) -> NetworkRouteKind? {
        guard case .tcp(let endpoint, _) = transport else { return nil }
        return NetworkRouteKind(endpoint: endpoint)
    }

    /// An authenticated QUIC session (or its handshake) broke the MeowDisplay
    /// stream protocol: like a trust failure, the session stops — no TCP
    /// fallback for a peer that authenticated and then misbehaved.
    private func reportQUICProtocolFailure(detail: String) {
        guard !stopped else { return }
        Log.info("SECURITY: QUIC protocol violation — ending session without fallback (\(detail))")
        invalidateApplicationSession(reason: "quicProtocolViolation")
        haltCaptureLifecycle()?.stopCapture { _ in }
        transportController.cancelConnectionWithoutClearing()
        helloContinuation?.resume(throwing: PairingError.invalidKey)
        helloContinuation = nil
        let selfBox = self.selfBox
        Task { @MainActor in
            guard let self = selfBox.resolve() else { return }
            self.onTrustFailure?("MeowDisplay stopped a QUIC session that broke the protocol. Try again, or choose TCP for this device.")
        }
    }

    /// The user changed this device's Network Transport setting. Explicit
    /// TCP/QUIC migrate a live session through the ordinary hot transport
    /// swap (`switchTransport`: input cancelled, authority invalidated,
    /// fresh authenticated connection, re-admission, keyframe resync) only
    /// when the protocol actually differs; Auto keeps a healthy session on
    /// its current protocol until the next reconnect or route change.
    func applyNetworkTransportPreference(_ preference: NetworkTransportPreference) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped,
                  preference != self.networkPreference else { return }
            self.networkPreference = preference
            guard case .tcp(_, let tls) = self.transport else { return }   // USB: applies to the next network route
            if preference == .quic { QUICCooldownStore.shared.clear(peerID: tls.peerID) }
            let current = self.transportController.activeNetworkProtocol ?? self.dialingProtocol
            guard let target = self.protocolSelector.preferenceChanged(to: preference, current: current) else {
                Log.info("network transport preference=\(preference.rawValue) — keeping current protocol")
                return
            }
            Log.info("network transport preference=\(preference.rawValue) — migrating \(self.endpointName) to \(target.title)")
            self.switchTransport(to: self.transport)
        }
    }

    private static func isTLSFailure(_ error: NWError) -> Bool {
        if case .tls = error { return true }
        return false
    }

    /// `queue` only: whether the hello handler may act on this hello.
    ///
    /// A hello that doesn't decode as `PhoneInfo` (a field of the wrong JSON
    /// type, a fractional or out-of-range integer) changes nothing, exactly as
    /// before; it is only reported like any other unparseable message (a byte
    /// count, never its content). A hello that decodes but describes a display
    /// no device has (`PeerDisplayBounds`) is a malformed peer: the session
    /// ends before identity, readiness or any size is touched.
    private func helloIsUsable(_ info: PhoneInfo?, payloadBytes: Int) -> Bool {
        guard let info else {
            handleUnparseableControlLogAction(
                unparseableControlLogPolicy.record(payloadBytes, at: ProcessInfo.processInfo.systemUptime))
            return false
        }
        if let field = PeerDisplayBounds.violation(
            pixelsWide: info.pixelsWide, pixelsHigh: info.pixelsHigh, scale: info.scale) {
            reportMalformedHello(field)
            return false
        }
        return true
    }

    /// A paired receiver sent a hello whose display no device has: like a
    /// QUIC protocol violation, the session stops (no redial for a peer that
    /// authenticated and then misbehaved). The log names the field only
    /// (this file's constant), never the value.
    private func reportMalformedHello(_ field: PeerDisplayBounds.Field) {
        guard !stopped else { return }
        Log.info("SECURITY: hello refused — \(field.rawValue) out of range; ending session")
        invalidateApplicationSession(reason: "malformedHello")
        haltCaptureLifecycle()?.stopCapture { _ in }
        transportController.cancelConnectionWithoutClearing()
        helloContinuation?.resume(throwing: CancellationError())
        helloContinuation = nil
        let selfBox = self.selfBox
        Task { @MainActor in
            guard let self = selfBox.resolve() else { return }
            self.onTrustFailure?("MeowDisplay stopped the session: the device described a display size it can't have. Update MeowDisplay on the device, then connect again.")
        }
    }

    private func reportTrustFailure() {
        guard !stopped else { return }
        invalidateApplicationSession(reason: "certificateRejected")
        haltCaptureLifecycle()?.stopCapture { _ in }
        transportController.cancelConnectionWithoutClearing()
        helloContinuation?.resume(throwing: PairingError.invalidKey)
        helloContinuation = nil
        let selfBox = self.selfBox
        Task { @MainActor in
            guard let self = selfBox.resolve() else { return }
            // Honest about both causes: the address came from the network, and the device that
            // answered there didn't prove it is the paired one. Nothing is forgotten automatically.
            self.onTrustFailure?("MeowDisplay couldn't verify the device that answered and didn't connect. If this device's identity was reset (for example after reinstalling MeowDisplay), Forget it and pair again; otherwise another device on this network may be answering in its place.")
        }
    }

    private func invalidateApplicationSession(reason: String) {
        let generation = activeConnectionGeneration
        authenticatedSession.invalidate(generation: generation == 0 ? nil : generation)
        // Nothing stays admitted or granted across the gap: the next
        // connection re-proves identity and is admitted on its own.
        connectionAuthorityEnded(dropped: sessionAuthorization.transportEnded())
        transportController.markNotReady()
        // A same-peer transport migration is not a session end — the
        // stabilization window must survive the redial/re-handshake gap,
        // not release-then-reopen a window during exactly the moment it
        // exists to cover (the new connection's `markApplicationReady`
        // re-arms/extends it once the migration completes). Every other
        // reason here is a genuine failure/disconnect and must still
        // release it.
        if reason != "transportSwitch" {
            wakeStabilizationAssertion?.release()
        }
        Log.info("sessionDebug: invalidated reason=\(reason) generation=\(generation)")
    }

    /// Dial through macOS's built-in usbmuxd — no external tunnel needed —
    /// but treat USB as only a ROUTE to the receiver's existing trusted TLS
    /// media listener, never a separate trust model. `USBTLSBridge` turns
    /// the raw usbmux tunnel into a local loopback endpoint, which is then
    /// dialed through the EXACT SAME `connectTCP`/`TLSConfigurator` path
    /// LAN and Remote already use — no USB-specific cryptography, no
    /// plaintext fallback. The handshake is async, so adoption is gated on
    /// `dialGeneration`; a superseded bridge is explicitly cancelled rather
    /// than left to time out on its own.
    private func connectUSB(udid: String?, tls: TLSSessionConfig) {
        let generation = transportController.bumpDialGeneration()
        activeUSBBridge?.cancel()
        let bridge = USBTLSBridge(udid: udid, queue: queue, dialTunnel: Usbmux.dial)
        activeUSBBridge = bridge
        activeUSBBridgeTLS = tls
        let selfBox = self.selfBox
        Task {
            do {
                let bridgePort = try await bridge.start()
                selfBox.resolve()?.queue.async {
                    guard let self = selfBox.currentOnQueue(),
                          generation == self.transportController.currentDialGeneration, !self.stopped,
                          let tls = self.activeUSBBridgeTLS else {
                        bridge.cancel()
                        return
                    }
                    self.activeUSBBridgeTLS = nil
                    // Reuse connectTCP unmodified: same TLSConfigurator call,
                    // same pin verification, same authenticated-session
                    // machinery LAN/Remote already exercise. `self.transport`
                    // stays `.usb(...)` throughout, so route classification
                    // (`reportRoute`) still reports USB even though this
                    // dial's literal endpoint is the loopback bridge.
                    self.connectTCP(.hostPort(host: "127.0.0.1", port: bridgePort), tls: tls)
                }
            } catch {
                bridge.cancel()
                selfBox.resolve()?.queue.async {
                    guard let self = selfBox.currentOnQueue(),
                          generation == self.transportController.currentDialGeneration, !self.stopped else { return }
                    // Distinct guidance per failure: cable missing vs app
                    // closed. Composed on `queue`: awaitingWake lives there.
                    // No plaintext downgrade on any USB failure — a failed
                    // secure USB attempt only ever leads to a redial of the
                    // same secure USB path (or the controller's own choice
                    // of a different, independently-secure route).
                    let hint: String
                    switch error as? Usbmux.Failure {
                    case .noDevice:
                        hint = "Waiting for a USB device — plug in the iPhone or iPad…"
                    case .refused:
                        self.dialRefused()
                        hint = self.awaitingWake
                            ? "\(self.endpointName) is asleep — reconnects when it wakes…"
                            : "Device found — open the MeowDisplay app on it…"
                    default:
                        Log.info("usb dial failed: \(error)")
                        hint = "USB connection failed: \(error.localizedDescription)"
                    }
                    let sink = self.statusSink
                    Task { @MainActor in sink.publishStatus(hint) }
                    self.scheduleReconnect()
                }
            }
        }
    }

    /// Dials a tailnet peer through the integrated Tailscale node (ADR-003). Like USB, the node
    /// is only a route: `TailnetLoopbackBridge` hands back a one-shot loopback port, dialed
    /// through the same `connectTCP`/`TLSConfigurator` path as LAN and Remote, so pinning and
    /// authentication are unchanged. `self.transport` stays `.tcp(<tailnet host>)`, so route
    /// classification reports Remote. A superseded dial's port expires on its own.
    private func connectTailnet(host: String, port: UInt16, tls: TLSSessionConfig, through tailnet: IntegratedTailnet) {
        let generation = transportController.bumpDialGeneration()
        activeTailnetDialTLS = tls
        let selfBox = self.selfBox
        Task {
            do {
                let loopbackPort = try await tailnet.dial(host: host, port: port)
                selfBox.resolve()?.queue.async {
                    guard let self = selfBox.currentOnQueue(),
                          generation == self.transportController.currentDialGeneration, !self.stopped,
                          let tls = self.activeTailnetDialTLS,
                          let bridgePort = NWEndpoint.Port(rawValue: loopbackPort) else { return }
                    self.activeTailnetDialTLS = nil
                    self.connectTCP(.hostPort(host: "127.0.0.1", port: bridgePort), tls: tls)
                }
            } catch {
                selfBox.resolve()?.queue.async {
                    guard let self = selfBox.currentOnQueue(),
                          generation == self.transportController.currentDialGeneration, !self.stopped else { return }
                    self.activeTailnetDialTLS = nil
                    Log.info("tailnet dial failed: \(IntegratedTailnet.describe(error))")
                    let sink = self.statusSink
                    let text = "Integrated Tailscale can't reach \(self.endpointName) right now — retrying…"
                    Task { @MainActor in sink.publishStatus(text) }
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func scheduleReconnect(automatic: Bool = true) {
        guard !stopped else { return }
        // Same reasoning as switchTransport/migrate: the connection this
        // session held input on is gone, so nothing may stay held across
        // the reconnect attempt.
        inputInjector?.cancelActiveInput()
        if automatic, !ReconnectPolicy.automaticRetryAllowed(
            autoReconnectEnabled: autoReconnectEnabled, everConnected: everConnected) {
            Log.info("reconnectPolicy: automaticRetry suppressed reason=disabled peer=\(endpointName)")
            reportGone("auto-reconnect disabled — not retrying")
            return
        }
        if everConnected {
            if let since = disconnectedSince {
                if Date().timeIntervalSince(since) > disconnectGraceSeconds {
                    Log.info("connectDebug: lost peer=\(endpointName) reason=graceExpired")
                    reportGone("device gone for >\(Int(disconnectGraceSeconds))s — ending session")
                    return
                }
            } else {
                disconnectedSince = Date()
                Log.info("connectDebug: lost peer=\(endpointName) reason=transportDropped")
                let sink = statusSink
                let text = "Connection lost — retrying for \(Int(disconnectGraceSeconds))s…"
                Task { @MainActor in sink.publishStatus(text) }
            }
        }
        Log.info("connectDebug: automaticRetry peer=\(endpointName)")
        invalidateApplicationSession(reason: "reconnectScheduled")
        let transportPathSink = statusSink
        Task { @MainActor in
            transportPathSink.publishTransportPath(nil)
            transportPathSink.publishNetworkProtocol(nil)
        }
        activeUSBBridge?.cancel()
        activeUSBBridge = nil
        activeUSBBridgeTLS = nil
        // Whatever this session rode is gone; deciding to redial means it is
        // an ordinary reconnecting session now (a stale direct-link flag
        // would let the first dial hiccup end the session via linkDied),
        // bumps the dial generation (a USB dial still in flight must not
        // adopt) and cancels/clears the connection — see
        // MacSenderTransportController.resetForRedial.
        if transportController.isQUICApplicationReady {
            // A live QUIC session was lost (EOF, watchdog, receive error):
            // the redial below is its single QUIC recovery attempt — unless
            // it died within seconds of its hello, which means this path
            // handshakes QUIC but cannot carry it (Auto: TCP from now on).
            let age = transportController.quicApplicationReadyAge
            let action = protocolSelector.liveQUICLost(age: age, preference: networkPreference)
            if action == .fallbackToTCP, case .tcp(let endpoint, let tls) = transport {
                QUICCooldownStore.shared.start(peerID: tls.peerID, routeKind: NetworkRouteKind(endpoint: endpoint))
                Log.info("quic: live session to \(endpointName) died \(String(format: "%.1f", age ?? -1))s after hello"
                    + " — secure TCP for the rest of this session"
                    + " (QUIC cooldown \(Int(QUICCooldownStore.defaultDuration / 60))min)")
            }
        }
        let generation = transportController.resetForRedial()
        pipelineState.resetPendingSendsForNewTransport()
        pipelineState.resetPendingEncodes()
        // An explicit Connect/Reconnect starts the backoff over.
        redialAttempts = automatic ? redialAttempts + 1 : 1
        let delay = ReconnectPolicy.retryDelay(attempt: redialAttempts, everConnected: everConnected)
        if delay > 1 { Log.info("connectDebug: redial \(redialAttempts) in \(Int(delay))s peer=\(endpointName)") }
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + delay) {
            // Generation-guarded so a switchTransport (or another reconnect)
            // that landed in this window supersedes this dial instead of
            // racing it — otherwise the queued connect() re-dials the new
            // transport, briefly running two live connections. (No bare
            // self-rescheduling asyncAfter — the pattern banned in #76.)
            guard let self = selfBox.currentOnQueue(), generation == self.transportController.currentDialGeneration,
                  !self.stopped else { return }
            self.connect()
        }
    }

    // MARK: - Liveness (ping + watchdog)

    private func schedulePing() {
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + 2.0) {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            if self.transportController.isReady {
                self.sendJSONFrame(self.buildPingJSON())
                // An address that changed mid-session (the built-in node started) reaches the peer.
                if let generation = self.sessionAuthorization.admittedGeneration,
                   generation == self.activeConnectionGeneration {
                    self.sendRemoteEndpointsIfSupported(generation: generation)
                }
            }
            self.schedulePing()
        }
    }

    /// `queue` only, from `schedulePing` once the transport is ready: ends
    /// this ~2 s window (resets its counters, runs the adaptive tick) and
    /// returns the `ping` JSON to send.
    private func buildPingJSON() -> String {
        // Liveness + send-side health for the phone's overlay.
        let elapsed = Date().timeIntervalSince(self.capWindowStart)
        let capFps = elapsed > 0 ? Int(Double(self.capFrames) / elapsed) : 0
        let adaptiveCapturedFrames = self.capFrames
        self.capFrames = 0
        self.capWindowStart = Date()
        let sorted = self.inputLatencies.sorted()
        let inp50 = sorted.isEmpty ? 0 : sorted[sorted.count / 2].rounded()
        let inp95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))].rounded()
        #if DEBUG
        let audioBitrateKbps = self.audioBytesThisWindow * 8 / 1000 / 2   // ~2s window
        let audioSuffix = ",\"audioPkts\":\(self.audioPacketsThisWindow),\"audioKbps\":\(audioBitrateKbps)"
        self.audioPacketsThisWindow = 0
        self.audioBytesThisWindow = 0
        #else
        let audioSuffix = ""
        #endif
        // `encDrops`/`netDrops` are this ~2s window's drops (reset
        // right after being sent), matching the `capFps` shape above
        // — the HUD's `enc↓`/`net↓` want "recent", not a lifetime
        // total that only ever climbs. `drops` (the sum) stays the
        // session-lifetime total for anything relying on that legacy
        // meaning.
        let pingWindowDrops = self.pipelineState.drainPingWindowDrops()
        // Diagnostics (#123): optional `diag` summary, only while on.
        let diagnosticsSuffix = self.diagnosticsPingSuffix()
        // Adaptive Automatic (#123): one controller window per ping.
        self.adaptiveTick(capturedFrames: adaptiveCapturedFrames, drops: pingWindowDrops)
        let adaptiveSuffix = AdaptiveStreamingWire.pingSuffix(announcing: self.adaptive.announcesAdaptive)
        return "{\"type\":\"ping\",\"drops\":\(self.dropsTotal),\"encDrops\":\(pingWindowDrops.enc),\"netDrops\":\(pingWindowDrops.net),\"pending\":\(self.pipelineState.pendingSendsNow),\"inp50\":\(inp50),\"inp95\":\(inp95),\"capFps\":\(capFps),\"\(VideoReceiptWire.requestKey)\":\(VideoReceiptWire.version)\(audioSuffix)\(diagnosticsSuffix)\(adaptiveSuffix)}"
    }

    /// `queue` only. Refreshes the diagnostics context and returns the
    /// optional `,"diag":{...}` ping suffix (PROTOCOL.md 6.2); empty when off.
    private func diagnosticsPingSuffix() -> String {
        guard diagnostics.isEnabled else { return "" }
        let route = transportController.route
        let cost = transportController.pathCostFlags
        let networkProtocol: DiagnosticsNetworkProtocol
        switch transportController.activeNetworkProtocol {
        case .tcp: networkProtocol = .tcp
        case .quic: networkProtocol = .quic
        case nil: networkProtocol = .unknown
        }
        let displayMode: DiagnosticsDisplayMode
        switch mode {
        case .mirror: displayMode = .mirror
        case .extend: displayMode = .extend
        case .window: displayMode = .window
        }
        let codec: DiagnosticsCodec = activeCodec == .hevc ? .hevc : .h264
        let width = capturePixelsWide, height = capturePixelsHigh, fps = captureTargetFPS
        let inFlight = StreamingPriorityPolicy.maxPendingEncodes(for: streamingPriority)
        let sourceHz = adaptive.sourceRefreshHz
        diagnostics.updateContext { context in
            context.sourceRefreshHz = sourceHz.map(Double.init)
            context.displayMode = displayMode
            context.codec = codec
            context.rasterWidth = width
            context.rasterHeight = height
            context.targetFPS = fps
            context.encoderInFlightLimit = inFlight
            context.route = DiagnosticsRouteClass(route)
            context.networkProtocol = networkProtocol
            context.pathExpensive = cost?.expensive
            context.pathConstrained = cost?.constrained
        }
        let summary = StreamDiagnosticsPeerSummary.from(diagnostics.snapshot())
        guard let json = summary.wireJSON else { return "" }
        return ",\"\(StreamDiagnosticsPeerSummary.wireKey)\":\(json)"
    }

    private func scheduleWatchdog() {
        let selfBox = self.selfBox
        queue.asyncAfter(deadline: .now() + 2.0) {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            if self.transportController.isReady, Date().timeIntervalSince(self.lastReceived) > 5 {
                // A suspended receiver app (user switched apps) goes silent
                // like this while its kernel still accepts redials — the
                // session and display are kept on purpose so the user's
                // window arrangement survives until they come back. Genuine
                // network loss fails the redials and ends via the grace.
                if self.transportController.isDirectLink, case .tcp = self.transport {
                    // Backstop for the viability handler: silence on the
                    // direct cable is an unplug (or a dead peer) — never
                    // redial onto WiFi.
                    self.linkDied("silent for >5s")
                } else {
                    Log.info("watchdog: nothing from the phone for >5s — reconnecting")
                    // Can't tell a backgrounded receiver from a brief stall here
                    // (both go silent while redials still succeed) — hedge.
                    let sink = self.statusSink
                    let text = "\(self.endpointName) is silent — keeping the display (app in background or brief stall)"
                    Task { @MainActor in sink.publishStatus(text) }
                    self.scheduleReconnect()
                }
            }
            // MEDIA DEATH forensics: the phone-silence check above says
            // nothing about OUR write direction — a receiver whose own read
            // loop has wedged (see `StreamReceiver.receive`'s fix for
            // exactly that) keeps ACKing at the TCP level and keeps sending
            // its own control/input traffic (so `lastReceived` stays fresh
            // and this branch never fires) while never draining what we
            // write, until the kernel send buffer fills and every further
            // `sendFramed` queues forever with its completion never called.
            // `connectionReady` and the NWConnection state handler see
            // nothing wrong either — the socket is technically still open.
            // `pendingSends > 0` with no completion in >5s is the signature:
            // treat it exactly like inbound silence, since silently sitting
            // on a wedged writer forever is the "connected but frozen"
            // failure this exists to catch.
            if self.transportController.isReady,
               self.pipelineState.pendingSendsNow + self.pipelineState.pendingAudioSendsNow > 0,
               Date().timeIntervalSince(self.lastSendCompletionAt) > 5 {
                if !self.sendStallReported {
                    self.sendStallReported = true
                    Log.info("watchdog: outbound writer stalled — pendingSends=\(self.pipelineState.pendingSendsNow) "
                        + "idle for >5s — reconnecting")
                }
                if self.transportController.isDirectLink, case .tcp = self.transport {
                    self.linkDied("outbound writer stalled")
                } else {
                    self.scheduleReconnect()
                }
            }
            // The disconnect grace is otherwise only evaluated when a dial
            // changes state — a dial stuck in .preparing (withdrawn Bonjour
            // service) would keep a dead session's display up forever.
            // Enforce it from here too, where the clock always ticks.
            if !self.transportController.isReady, self.everConnected,
               let since = self.disconnectedSince,
               Date().timeIntervalSince(since) > self.disconnectGraceSeconds {
                self.reportGone("device gone for >\(Int(self.disconnectGraceSeconds))s — ending session")
            }
            // A reconnect on a static screen produces no capture frames, so
            // the receiver would stay black — replay the last frame as IDR
            // once the connection is admitted (nothing is encoded for it
            // before that anyway).
            if self.transportController.isReady, self.needsKeyframe, self.sessionAuthorization.isAdmitted,
               Date().timeIntervalSince(self.lastCaptureAt) > 1,
                let pixelBuffer = self.lastPixelBuffer {
                Log.info("static screen after reconnect to \(self.endpointName) — replaying last frame as keyframe")
                self.encode(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()),
                            generation: self.captureGenerationNow, connectionGeneration: self.activeConnectionGeneration,
                            origin: .reconnectReplay)
                self.armStillScreenRefinement()
            }
            self.scheduleWatchdog()
        }
    }

    // MARK: - Text caret (Mac -> receiver)

    /// Following the caret needs what keyboard input needs: this
    /// connection's own control grant and a capture that is fully running.
    private func textCaretFollowingPermitted() -> Bool {
        !stopped && sessionAuthorization.inputAllowed(masterEnabled: InputPolicy.allowsInput())
            && captureStateSnapshot().allowsKeyboardInput
    }

    /// A caret rectangle in global points -> the space this receiver is
    /// shown: the streamed display, or in Window mode the workspace canvas
    /// through the tile being typed into. Nil when it is somewhere else.
    private func normalizedTextCaret(_ global: CGRect) -> CGRect? {
        if mode == .window { return workspaceEngine?.caretCanvasRect(forGlobal: global) }
        guard captureDisplayID != 0 else { return nil }
        return TextCaretNormalizer.normalized(global, in: CGDisplayBounds(captureDisplayID))
    }

    private func sendTextCaret(_ rect: CGRect?) {
        textCaretSeq &+= 1
        sendJSONObject(TextCaretWire.message(rect: rect, sequence: textCaretSeq))
    }

    // MARK: - Video Off layout

    private func trackpadLayoutAllowed(generation: UInt64, inWindow: Bool) -> Bool {
        let usableSurface = !videoEnabled || (inWindow && mode == .window && lastHello?.supportsWindowWorkspace == true
                                              && WindowStreamingPolicy.isAllowed())
        return !stopped && usableSurface && transportController.isReady
            && sessionAuthorization.isAdmitted(generation: generation)
            && receiverMayMovePointer() && privacyGate.allowsContent
            && LoginSessionConsole.shared.isOnConsole && !PrivacyShieldWindows.isUnlocking
    }

    private func watchTrackpadLayout(on: Bool, inWindow: Bool) {
        let generation = activeConnectionGeneration
        guard on else {
            trackpadLayoutLease = nil
            lastTrackpadLayout = nil
            trackpadDisplayNames = [:]
            return
        }
        guard trackpadLayoutAllowed(generation: generation, inWindow: inWindow) else { return }
        if trackpadLayoutLease?.generation != generation || trackpadLayoutLease?.inWindow != inWindow { lastTrackpadLayout = nil }
        trackpadLayoutLease = (generation, ProcessInfo.processInfo.systemUptime + 5, inWindow)
        let queue = self.queue
        let selfBox = self.selfBox
        DispatchQueue.main.async {
            var names: [UInt32: String] = [:]
            for screen in NSScreen.screens {
                if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                    names[id] = screen.localizedName
                }
            }
            let namesByID = names
            queue.async {
                guard let sender = selfBox.currentOnQueue(), sender.trackpadLayoutLease?.generation == generation,
                      sender.trackpadLayoutLease?.inWindow == inWindow,
                      sender.trackpadLayoutAllowed(generation: generation, inWindow: inWindow) else { return }
                sender.trackpadDisplayNames = namesByID
            }
        }
        if !trackpadLayoutPolling { pollTrackpadLayout() }
    }

    private func pollTrackpadLayout() {
        guard let lease = trackpadLayoutLease, lease.expires > ProcessInfo.processInfo.systemUptime,
              lease.generation == activeConnectionGeneration,
              trackpadLayoutAllowed(generation: lease.generation, inWindow: lease.inWindow) else {
            trackpadLayoutLease = nil
            trackpadLayoutPolling = false
            lastTrackpadLayout = nil
            trackpadDisplayNames = [:]
            return
        }
        trackpadLayoutPolling = true
        let limit = TrackpadLayoutWire.displayLimit
        var ids = [CGDirectDisplayID](repeating: 0, count: limit)
        var count: UInt32 = 0
        let ok = CGGetActiveDisplayList(UInt32(limit), &ids, &count) == .success
        let displays: [TrackpadDisplayGeometry] = ok ? ids.prefix(Int(count)).sorted().compactMap { id in
            // The relative desktop can also reach a retained Extend display.
            guard id != 0, CGDisplayMirrorsDisplay(id) == 0 else { return nil }
            let bounds = CGDisplayBounds(id)
            return bounds.isEmpty ? nil : .init(id: id, bounds: bounds, name: trackpadDisplayNames[id])
        } : []
        let cursor = (CGEvent(source: nil)?.location).flatMap { location in
            displays.contains(where: { $0.bounds.contains(location) }) ? location : nil
        }
        let sample = TrackpadLayoutWire.Sample(displays: displays, cursor: cursor, inWindow: lease.inWindow)
        if sample != lastTrackpadLayout, trackpadLayoutAllowed(generation: lease.generation, inWindow: lease.inWindow) {
            lastTrackpadLayout = sample
            sendJSONObject(sample.message)
        }
        queue.asyncAfter(deadline: .now() + TrackpadLayoutWire.sampleInterval) { [weak self] in
            self?.pollTrackpadLayout()
        }
    }

    // MARK: - Local cursor echo (Mac -> phone)

    private func startCursorEcho() {
        guard localCursor else { return }
        cursorTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8))   // 120Hz
        timer.setEventHandler { [weak self] in self?.pollCursorPosition() }
        timer.resume()
        cursorTimer = timer
        scheduleCursorImagePoll()
    }

    /// Sprite changes (arrow ↔ I-beam ↔ resize…) must land fast or the wrong
    /// cursor shows over hot areas — poll at 30Hz on the main thread (NSCursor
    /// is AppKit), compare the bitmap and geometry, and only PNG-encode + send on change.
    ///
    /// A dedicated timer (cancelled+replaced here, like cursorTimer above) — not
    /// a self-rescheduling asyncAfter chain. Every rebuild re-enters
    /// startCursorEcho, and sleep/wake rebuilds happen often; a recursive chain
    /// guarded only by `stopped` would stack one extra 30Hz main-thread
    /// TIFF-encode loop per rebuild, creeping CPU to ~50% until a restart (#75).
    private func scheduleCursorImagePoll() {
        cursorImageTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.033, repeating: .milliseconds(33))
        timer.setEventHandler { [weak self] in
            guard let self, !self.stopped, self.localCursor else { return }
            self.pollCursorImage()
        }
        timer.resume()
        cursorImageTimer = timer
    }

    private func pollCursorPosition() {
        // Locked and not showing the lock screen here: nothing, and nothing counts as sent.
        // (The sprite's cache is left alone here: resetting it on every poll would re-encode the
        // sprite 30 times a second while locked. Begin, end and unlock reset it.)
        guard cursorEchoAllowed else {
            lastCursorSent = Self.cursorEchoUnsent
            lastCursorPane = nil
            return
        }
        // Pointer position is screen content: admitted connections only.
        guard transportController.isReady, sessionAuthorization.isAdmitted, captureDisplayID != 0,
              let loc = CGEvent(source: nil)?.location else {
            #if DEBUG
            logCursorTraceIfDue(reason: "gated: connectionReady=\(transportController.isReady) captureDisplayID=\(captureDisplayID)")
            #endif
            return
        }
        if mode == .window {
            // One workspace pointer: the Mac cursor in canvas coordinates
            // while it is over a tile's window, hidden elsewhere.
            if let p = workspaceEngine?.cursorPlacement(forGlobal: loc,
                                                        receiverMayMovePointer: receiverMayMovePointer()) {
                // With the pane's scale and rotation: the canvas isn't the Mac display's shape, so
                // the sprite's display-normalized size would stretch it (PROTOCOL.md 6.10).
                let scaleChanged = lastCursorPane.map { abs($0.kx - p.kx) > $0.kx * 0.01 || $0.rotation != p.rotation } ?? true
                let wire = CursorWirePosition(x: p.x, y: p.y)
                if !lastCursorSent.visible || wire != CursorWirePosition(x: lastCursorSent.x, y: lastCursorSent.y) || scaleChanged {
                    lastCursorSent = (wire.x, wire.y, true)
                    lastCursorPane = (p.kx, p.rotation)
                    sendCursor(wire.fields + String(format: ",\"v\":1,\"kx\":%.6g,\"ky\":%.6g,\"r\":%d",
                                                    p.kx, p.ky, p.rotation))
                }
                offDisplayCursor.reset()
                offPaneReported = false
            } else if let off = workspaceEngine?.offPaneCursor(forGlobal: loc,
                                                                receiverMayMovePointer: receiverMayMovePointer()) {
                // Over no pane: hidden, with where it is relative to the active pane (a locator).
                let wire = CursorWirePosition(x: off.x, y: off.y)
                let leaving = lastCursorSent.visible || !offPaneReported
                if offDisplayCursor.shouldSend(wire, at: ProcessInfo.processInfo.systemUptime, leaving: leaving) {
                    lastCursorSent.visible = false
                    offPaneReported = true
                    sendCursor("\"v\":0," + OffDisplayCursorReports.paneFields(wire, pane: off.pane))
                }
            } else if lastCursorSent.visible || offPaneReported {
                lastCursorSent.visible = false
                offPaneReported = false
                offDisplayCursor.reset()
                sendCursor("\"v\":0")
            }
            return
        }
        let bounds = CGDisplayBounds(captureDisplayID)
        guard bounds.width > 0, bounds.height > 0 else {
            #if DEBUG
            logCursorTraceIfDue(reason: "gated: empty display bounds for \(captureDisplayID)")
            #endif
            return
        }
        if bounds.contains(loc) {
            // Every change the wire can carry is sent (CursorWirePosition), so slow moves
            // aren't held back and the receiver rests exactly where the Mac cursor stopped.
            let wire = CursorWirePosition(x: (loc.x - bounds.minX) / bounds.width,
                                          y: (loc.y - bounds.minY) / bounds.height)
            if !lastCursorSent.visible || wire != CursorWirePosition(x: lastCursorSent.x, y: lastCursorSent.y) {
                lastCursorSent = (wire.x, wire.y, true)
                sendCursor(wire.fields + ",\"v\":1")
                // This session's re-entry point for receiver input (`DisplayReentryPoint`).
                inputInjector?.noteCursor(loc)
            }
            offDisplayCursor.reset()
        } else {
            // On another display (or none): hidden here, with where it is for a locator.
            let wire = CursorWirePosition(x: (loc.x - bounds.minX) / bounds.width,
                                          y: (loc.y - bounds.minY) / bounds.height)
            let leaving = lastCursorSent.visible
            if offDisplayCursor.shouldSend(wire, at: ProcessInfo.processInfo.systemUptime, leaving: leaving) {
                lastCursorSent.visible = false
                // With where the receiver's own input would resume (the marker's place).
                let resume = inputInjector.map { injector -> CursorWirePosition in
                    let p = injector.reentryNormalizedPoint()
                    return CursorWirePosition(x: Double(p.x), y: Double(p.y))
                }
                sendCursor("\"v\":0," + OffDisplayCursorReports.fields(wire, resume: resume))
            }
        }
        #if DEBUG
        logCursorTraceIfDue(reason: "polling: loc=\(loc) bounds=\(bounds) visible=\(lastCursorSent.visible) "
            + "localCursor=\(localCursor) hasSprite=\(cursorSpriteCache.withLock { $0.last != nil })")
        #endif
    }

    #if DEBUG
    private var lastCursorTraceAt = Date.distantPast
    /// Throttled to once every 2s — `pollCursorPosition` runs at 120Hz, and
    /// unthrottled logging at that rate would itself be a performance
    /// regression and would flood the log past usefulness.
    private func logCursorTraceIfDue(reason: String) {
        let now = Date()
        guard now.timeIntervalSince(lastCursorTraceAt) > 2 else { return }
        lastCursorTraceAt = now
        Log.info("cursorTrace: \(reason)")
    }
    #endif

    /// Cursor position over the authenticated main transport. The sequence
    /// lets the receiver drop reordered frames (e.g. around a path switch).
    /// Window mode: the pane scale and rotation last sent with the cursor.
    private var lastCursorPane: (kx: Double, rotation: Int)?

    private func sendCursor(_ fields: String) {
        guard cursorEchoAllowed else { return }
        cursorSeq &+= 1
        sendJSONFrame("{\"type\":\"cursor\",\(fields),\"s\":\(cursorSeq)}")
    }

    private static let maxCursorPNGBytes = 24_000

    private func pollCursorImage() {
        // Display size read LIVE, not snapshotted at capture start: the
        // HiDPI mode settles (and macOS re-flips it) asynchronously, and a
        // sprite normalized against the 1x size renders at half size on the
        // device. Including both dimensions in the cache key re-sends the sprite
        // whenever the mode flips, so the proportion always heals.
        // CR2 fix: this timer fires on `.main` (NSCursor is AppKit — see the
        // doc comment above), never on `queue`, so `transportController.
        // isReady` cannot be read here — it would trip the controller's
        // on-queue `dispatchPrecondition` from the wrong thread, exactly
        // like the `setupEncoder`/`sendStreamCodecState` crash this whole
        // fix addresses. Readiness is instead enforced where the frame is
        // actually sent: `sendCursor`/`sendJSONFrame` already hop onto
        // `queue` via `sendFromAnyContext` and silently no-op there if the
        // connection isn't ready, exactly as this early gate used to.
        // Skipping this check only means an occasional wasted sprite
        // encode while disconnected — `transportSessionBecameReady` resets
        // the sprite cache on every reconnect, so the fresh peer
        // still gets a sprite the moment it's ready. The admission check is
        // lock-guarded and safe here: the sprite is screen content, and a
        // sprite dropped before admission must not count as sent
        // (`connectionAdmitted` resets the dedup state).
        guard captureDisplayID != 0, sessionAuthorization.isAdmitted,
              let cursor = NSCursor.currentSystem else {
            #if DEBUG
            logCursorTraceIfDue(reason: "cursorImg gated: captureDisplayID=\(captureDisplayID) "
                + "currentSystem=\(NSCursor.currentSystem != nil)")
            #endif
            return
        }
        let snapshot = cursorSpriteCache.withLock { $0 }
        let displaySize = CGDisplayBounds(captureDisplayID).size   // points, current mode
        guard displaySize.width > 0, displaySize.height > 0 else { return }
        let image = cursor.image
        guard let tiff = image.tiffRepresentation else {
            #if DEBUG
            Log.info("cursorTrace: cursorImg dropped — no tiffRepresentation for system cursor \(image.size)")
            #endif
            return
        }
        let size = image.size
        let hot = cursor.hotSpot
        let key = CursorSpriteCache.Key(tiff: tiff, displaySize: displaySize, imageSize: size, hotSpot: hot)
        guard key != snapshot.last else { return }
        guard var png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            #if DEBUG
            Log.info("cursorTrace: cursorImg dropped — could not build a PNG representation")
            #endif
            return
        }
        // A larger system cursor (bumped Accessibility pointer size, a
        // custom high-res bitmap) can exceed the size cap — downscale
        // rather than silently dropping the sprite outright. The receiver
        // stretches `contents` to whatever bounds it computes from `nw`/
        // `nh` below, which stay derived from the ORIGINAL `image.size`, so
        // shrinking only the PNG's own pixels here never changes the
        // displayed size or hotspot math.
        if png.count >= Self.maxCursorPNGBytes,
           let downscaled = Self.downscaledCursorPNG(image: image, maxDimension: 96) {
            png = downscaled
        }
        guard png.count < Self.maxCursorPNGBytes else {
            #if DEBUG
            Log.info("cursorTrace: cursorImg dropped — PNG still \(png.count) bytes after downscaling")
            #endif
            return
        }
        let generation = snapshot.generation
        guard cursorSpriteCache.withLock({ $0.record(key, generation: generation) }) else { return }
        // Normalized against the display so the phone can size/anchor the
        // sprite without knowing capture scale or HiDPI factor.
        let msg = String(format:
            "{\"type\":\"cursorImg\",\"nw\":%.5f,\"nh\":%.5f,\"pw\":%.2f,\"ph\":%.2f,\"ax\":%.3f,\"ay\":%.3f,\"png\":\"%@\"}",
            size.width / displaySize.width,
            size.height / displaySize.height,
            size.width, size.height,   // points: Window mode sizes the sprite with the pane's scale
            size.width > 0 ? hot.x / size.width : 0,
            size.height > 0 ? hot.y / size.height : 0,
            png.base64EncodedString())
        let selfBox = self.selfBox
        queue.async {
            guard let sender = selfBox.currentOnQueue(),
                  sender.cursorSpriteCache.withLock({ $0.generation == generation }) else { return }
            sender.sendCursorSprite(msg)
        }
        #if DEBUG
        logCursorTraceIfDue(reason: "cursorImg sent: \(png.count) bytes size=\(size) hot=\(hot)")
        #endif
    }

    /// `queue`: the sprite, under the same rule as the position (`cursorEchoAllowed`). Dropped, it
    /// is sent again once allowed: the lock screen view and the unlock reset the sprite cache.
    private func sendCursorSprite(_ msg: String) {
        guard cursorEchoAllowed else { return }
        sendJSONFrame(msg)
    }

    /// Re-renders `image` into a smaller bitmap, preserving aspect ratio, so
    /// an oversized system cursor bitmap still produces a PNG under the wire
    /// size cap instead of never sending a sprite at all. Returns `nil` if
    /// the image is already within `maxDimension` (nothing to do) or the
    /// re-render fails.
    private static func downscaledCursorPNG(image: NSImage, maxDimension: CGFloat) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = maxDimension / max(image.size.width, image.size.height)
        guard scale < 1 else { return nil }
        let targetSize = NSSize(width: max(1, image.size.width * scale),
                                height: max(1, image.size.height * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(targetSize.width), pixelsHigh: Int(targetSize.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: targetSize),
                  from: .zero, operation: .copy, fraction: 1)
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Control messages (phone -> Mac)

    private func receiveControl(on conn: NWConnection) {
        let selfBox = self.selfBox
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, _, error in
            guard let self = selfBox.currentOnQueue(), self.transportController.currentConnection === conn,
                  error == nil, let data, data.count == 4 else {
                if let error {
                    Log.info("control receive ended: \(error)")
                    // A receive error on the live connection is fatal to it.
                    // Route through linkDied so a cable session ends instead
                    // of silently waiting for the watchdog to redial. Skip
                    // ECANCELED: that is our own cancel (stop, migrate,
                    // redial), not the link dying.
                    var isOwnCancel = false
                    if case .posix(let code) = error, code == .ECANCELED { isOwnCancel = true }
                    if let self = selfBox.currentOnQueue(), self.transportController.currentConnection === conn, !isOwnCancel {
                        self.linkDied("receive failed: \(error)")
                    }
                } else if let self = selfBox.currentOnQueue(), self.transportController.currentConnection === conn {
                    Log.info("control receive ended: EOF")
                    self.invalidateApplicationSession(reason: "controlEOF")
                    self.linkDied("control EOF")
                }
                return
            }
            let len = Int(UInt32(bigEndian: data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            guard len > 0, len < 1 << 20 else { return }
            conn.receive(minimumIncompleteLength: len, maximumLength: len) { payload, _, _, error in
                guard let self = selfBox.currentOnQueue(), self.transportController.currentConnection === conn,
                      error == nil, let payload, payload.count == len else {
                    if let self = selfBox.currentOnQueue(), self.transportController.currentConnection === conn {
                        Log.info("control payload receive ended: \(error.map(String.init(describing:)) ?? "EOF")")
                        self.invalidateApplicationSession(reason: error == nil ? "controlEOF" : "controlReceiveFailed")
                        self.linkDied("control receive ended")
                    }
                    return
                }
                self.handleControl(payload, from: conn)
                self.receiveControl(on: conn)
            }
        }
    }

    private func handleControl(_ payload: Data, from conn: NWConnection) {
        guard transportController.currentConnection === conn else { return }
        handleCurrentConnectionControl(payload)
    }

    /// A control message read off the live connection (`queue` only).
    private func handleCurrentConnectionControl(_ payload: Data) {
        lastReceived = Date()
        guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let type = obj["type"] as? String else {
            handleUnparseableControlLogAction(
                unparseableControlLogPolicy.record(
                    payload.count,
                    at: ProcessInfo.processInfo.systemUptime
                )
            )
            return
        }
        // An authenticated connection is not an admitted session. Until the
        // live connection is admitted, only handshake, liveness and teardown
        // traffic is acted on (`SenderControlAuthority`); input, display
        // mode, video, streaming settings, Mirror source, Extend shape and
        // frame-rate requests from a pending or not-yet-re-accepted
        // connection are dropped. A wake promotion is held for that same
        // connection's admission instead (`connectionAdmitted`).
        if SenderControlAuthority.requirement(for: type) == .admittedSession, !sessionAuthorization.isAdmitted {
            if type == WireMessage.promoteInteractiveWake,
               sessionAuthorization.snapshot.verifiedGeneration == activeConnectionGeneration {
                pendingPromoteGeneration = activeConnectionGeneration
                Log.info("wakeDebug: promoteInteractiveWake held until the session is admitted")
            }
            if type == ClipboardWire.type,
               sessionAuthorization.snapshot.verifiedGeneration == activeConnectionGeneration {
                holdClipboardJoin(obj)
            }
            return
        }
        // While the Privacy Shield asks for the login password, nothing a device sends may change
        // this Mac (PrivacyShieldPolicy.messagesAllowedWhileUnlocking).
        if PrivacyShieldWindows.isUnlocking, !PrivacyShieldPolicy.handlesWhileUnlocking(type) {
            Log.info("privacy shield: \(type) from a device dropped while the Mac asks for its password")
            // Fill/Restore on Mac is answered (nothing is done), so the device can say why.
            if type == WindowFrameWire.request { replyWindowFrame(obj, .privacyShield) }
            return
        }
        // Lock episodes (PROTOCOL.md 6.19): scroll, Pencil, gestures and window or menu actions
        // made while the device saw the Mac locked (tagged), or arriving while a lock screen view
        // is live, never act, whenever they arrive. Touch, pointer and keyboard check their tag
        // below, message by message.
        if LockScreenInputTag.otherTypes.contains(type),
           !LockScreenTaggedInput.otherInputAdmits(tag: LockScreenInputTag(message: obj), liveView: liveLockScreenView) {
            if type == WireMessage.smartTouchProbe, let id = obj["id"] as? Int {
                sendJSONObject(["type": WireMessage.smartTouchProbeResult, "id": id, "scrollable": false, "windowDrag": false])
            }
            return
        }
        switch type {
        case RemoteEndpointsWire.type:
            receiveRemoteEndpoints(payload)
        case VideoReceiptWire.type:
            // The receiver has the frame stamped `s` and everything before it (VideoDeliveryWindow).
            if let stamp = VideoReceiptWire.stamp(in: obj), let roundTripMs = pipelineState.noteVideoReceipt(stamp: stamp) {
                keepWarmLearnedRoundTrip(roundTripMs / 1_000)
            }
        case "ping":
            // Echo with our clock so the phone can estimate the offset
            // (NTP-style) and compute true end-to-end frame latency.
            if let t = obj["t"] as? Double {
                let mt = Date().timeIntervalSince1970 * 1000
                sendJSONFrame("{\"type\":\"pong\",\"t\":\(t),\"mt\":\(mt)}")
            }
        case "stats":
            // Adaptive Automatic (#123): the optional windowed telemetry keys.
            // Parsed only while the controller runs (off: nothing to do).
            adaptive.receiverStats(json: obj)
            // Aggregated pipeline health measured on the phone — logged here
            // so one file holds both ends of the story.
            if let json = try? JSONSerialization.data(withJSONObject: obj),
               let line = String(data: json, encoding: .utf8) {
                let thisWindowDrops = pipelineState.drainThisWindowDrops()
                if let peer = StreamDiagnosticsPeerSummary.fromWire(obj[StreamDiagnosticsPeerSummary.wireKey], side: .receiver) {
                    diagnostics.updatePeer(peer)
                }
                Log.info("PHONE-STATS \(line) | mac enc↓=\(thisWindowDrops.enc) net↓=\(thisWindowDrops.net) pending=\(pipelineState.pendingSendsNow)")
            }
        case "hello":
            // The hello's numbers are checked here, once, before anything below
            // (identity, readiness, sizing) sees them (`helloIsUsable`).
            let decodedHello = try? JSONDecoder().decode(PhoneInfo.self, from: payload)
            guard helloIsUsable(decodedHello, payloadBytes: payload.count) else { return }
            if let info = decodedHello {
                // The pinned peer key this connection authenticated with —
                // TLS metadata over TCP, QUIC metadata over a QUIC Control
                // stream; the same SPKI encoding either way.
                let authenticatedSPKI: Data? = transportController.currentConnection
                    .flatMap(TLSConfigurator.authenticatedPeerSPKI(of:))
                // Identity first, identically for every route: USB is only a
                // route, so a USB hello meets exactly the TCP rule — the
                // claimed install ID must be the peer this pipeline was built
                // for, and the authenticated key must be that peer's CURRENT
                // pin. Nothing below (readiness, stored per-peer preferences,
                // `onHello`'s policy lookups) runs for a hello that fails it.
                let tls = transport.tls
                let generation = activeConnectionGeneration
                let outcome = sessionAuthorization.acceptHello(
                    generation: generation, intendedPeerID: tls.peerID, claimedPeerID: info.id,
                    authenticatedSPKI: authenticatedSPKI,
                    currentPinnedSPKI: TrustStore.shared.pin(peerID: tls.peerID),
                    receiverSupportsInvitations: info.protocolVersion >= WireProtocol.sessionInvitationWireVersion,
                    needsSenderApproval: needsSenderApproval)
                switch outcome {
                case .rejected(let verdict):
                    let reason = verdict == .identityMismatch ? "applicationIdentityMismatch" : "trustRevokedOrChanged"
                    let message = verdict == .identityMismatch
                        ? "Device identity changed. Forget the device and pair again if you intentionally reset it."
                        : "This device is no longer trusted. Pair it again if needed."
                    Log.info("SECURITY: application hello rejected reason=\(reason)")
                    invalidateApplicationSession(reason: reason)
                    haltCaptureLifecycle()?.stopCapture { _ in }
                    transportController.cancelConnectionWithoutClearing()
                    let selfBox = self.selfBox
                    Task { @MainActor in
                        guard let self = selfBox.resolve() else { return }
                        self.onTrustFailure?(message)
                    }
                    return
                case .stale:
                    Log.info("sessionDebug: ignored stale application handshake generation=\(generation)")
                    return
                case .firstConnection, .newConnection, .sameConnection:
                    break
                }
                guard authenticatedSession.markApplicationReady(generation: generation) else {
                    Log.info("sessionDebug: ignored stale application handshake generation=\(generation)")
                    return
                }
                everConnected = true
                awaitingWake = false
                disconnectedSince = nil
                Log.info("sessionDebug: applicationReady generation=\(generation)")
                // Authenticated capability (pinned identity just verified
                // above): remember positive QUIC support for later sessions,
                // judged against this hello's own `pv`.
                PeerQUICCapabilityStore.recordAuthenticatedHello(
                    QUICPeerCapability(message: obj), peerID: tls.peerID,
                    peerProtocolVersion: info.protocolVersion)
                if case .tcp = transport, let established = transportController.activeNetworkProtocol {
                    if established == .quic { transportController.markQUICApplicationReady() }
                    protocolSelector.established(established, preference: networkPreference)
                    if established == .quic, transportController.currentPathReceiverIsGateway {
                        moveOffQUICBecauseReceiverHostsNetwork()
                    }
                }
                // Pinned mutual-TLS (checked above) + this application
                // handshake together are exactly "the expected paired peer
                // is authenticated" for every route — arm the same bounded
                // stabilization window Remote previously got alone.
                armSessionStabilizationIfNeeded(generation: generation)
                let sink = self.statusSink
                Task { @MainActor in sink.publishStatus("Connected") }
                let previous = lastHello
                lastHello = info
                // Optional adaptive keys (#123); absent = today's behaviour.
                // The Mac's own path first, so a first capture already runs
                // the right data policy (no restart ~2 s later).
                adaptiveHelloAccepted(obj)
                // A receiver that sends receipts gets the request now, not with the first ~2 s
                // ping, and the window holds from the first frame (PROTOCOL.md 8.3).
                if VideoReceiptWire.receiverSendsReceipts(hello: obj) {
                    pipelineState.expectVideoReceipts()
                    sendJSONFrame(VideoReceiptWire.requestPing(announcingAdaptive: adaptive.announcesAdaptive))
                }
                // Receiver-enforced max FPS (PART 3): load this peer's own
                // stored preference the first time it's known, same
                // convention as Extend shape — a live `maxFPSRequest` (or
                // the Mac's own per-device picker) takes over from here.
                if previous == nil, let peerID = info.id,
                   let stored = ReceiverMaxFPSStore.load(peerID: peerID) {
                    receiverMaxFPSPreference = stored
                    let sink = self.statusSink
                    Task { @MainActor in sink.publishMaxFPSChanged(stored) }
                }
                // A fresh dial classifies before the hello names the device —
                // now that it has, decide again (see the comment on the func).
                if let conn = transportController.currentConnection {
                    transportController.refreshDirectLinkClassification(
                        for: conn, transport: transport, peerDevice: lastHello?.device)
                    // The path's wording also depends on the peer kind.
                    transportController.republishPathDescription(for: conn)
                }
                let helloSelfBox = self.selfBox
                Task { @MainActor in
                    guard let self = helloSelfBox.resolve() else { return }
                    self.onHello?(info)
                }
                let addrs = info.addrs ?? []
                if addrs != peerAddrs {
                    let firstHello = peerAddrs.isEmpty
                    peerAddrs = addrs
                    // A re-hello with a changed address set usually means a
                    // cable was just plugged — probe now, not in up to 10s,
                    // and cancel any stale round still in flight.
                    if transportController.isUpgradeProbingActive, !firstHello {
                        Log.info("receiver addrs changed (\(addrs.count)) — probing cable paths now")
                        transportController.probeForCablePath(transport: transport, peerAddrs: addrs, force: true)
                    }
                }
                replyToHello(info, newConnection: outcome == .newConnection)
                if let continuation = helloContinuation {
                    helloContinuation = nil
                    continuation.resume(returning: ApplicationReadySession(
                        info: info, generation: generation))
                } else if mode == .window, let previous,
                          previous.pixelsWide != info.pixelsWide || previous.pixelsHigh != info.pixelsHigh {
                    // Receiver rotated or resized: same windows, new canvas.
                    guard sessionAuthorization.isAdmitted else { return }
                    let resizeSelfBox = self.selfBox
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard let self = resizeSelfBox.resolve(), let current = self.lastHello,
                              current.pixelsWide == info.pixelsWide, current.pixelsHigh == info.pixelsHigh else { return }
                        await self.resizeWindowWorkspace(for: info)
                    }
                } else if mode == .extend, virtualDisplay != nil, let previous,
                          previous.pixelsWide != info.pixelsWide
                          || previous.pixelsHigh != info.pixelsHigh {
                    // Phone rotated — rebuild after a short debounce so a
                    // flurry of orientation flips settles into one rebuild.
                    // A connection that isn't admitted gets no new display
                    // or capture: the rebuild waits for its admission.
                    guard sessionAuthorization.isAdmitted else {
                        deferredRotationRebuild = true
                        return
                    }
                    let rotationSelfBox = self.selfBox
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard let self = rotationSelfBox.resolve(),
                              let current = self.lastHello,
                              current.pixelsWide == info.pixelsWide,
                              current.pixelsHigh == info.pixelsHigh else { return }
                        await self.reconfigure(info)
                    }
                }
            }
        case "touch":
            guard lockScreenPointerAdmits(type: "touch", obj), receiverInputIsAllowed(.touch) else { return }
            if let phase = obj["phase"] as? String,
               let x = obj["x"] as? Double,
               let y = obj["y"] as? Double {
                inputInjector?.perform(for: InputEpisode(tag: LockScreenInputTag(message: obj))) {
                    inputInjector?.handleTouch(phase: phase, x: x, y: y)
                }
                if let t = obj["t"] as? Double {
                    let delta = Date().timeIntervalSince1970 * 1000 - t
                    if delta > -50, delta < 1000 {
                        inputLatencies.append(max(delta, 0))
                        if inputLatencies.count > 240 { inputLatencies.removeFirst(120) }
                    }
                }
            }
        case "scroll":
            guard receiverInputIsAllowed() else { return }
            let desktopTrackpad = allowsDesktopTrackpad(obj)
            guard obj[WorkspaceTrackpadWire.inputKey] as? Bool != true || desktopTrackpad else { return }
            if let dx = obj["dx"] as? Double, let dy = obj["dy"] as? Double {
                let atCursor = obj[WireMessage.scrollAtCursor] as? Bool == true
                inputInjector?.handleScroll(dx: dx, dy: dy, desktopTrackpad: desktopTrackpad,
                                            atCurrentCursor: atCursor)
            }
        case "pointer":
            // M7: absolute/relative cursor movement decoupled from button
            // state, plus explicit left/right down/up with click counts.
            guard let action = obj["action"] as? String else { return }
            let pointerEvent: LockScreenInputEvent = switch action {
            case "move", "moveRelative": .pointerMove
            case "down": PointerButton.parse(obj["button"]).map { .pointerButton($0) } ?? .other
            case "up": .release
            default: .other
            }
            guard lockScreenPointerAdmits(type: "pointer", obj), receiverInputIsAllowed(pointerEvent) else { return }
            let desktopTrackpad = allowsDesktopTrackpad(obj)
            if obj[WorkspaceTrackpadWire.inputKey] as? Bool == true {
                guard desktopTrackpad, usesTrackpadPoints(obj), action == "moveRelative" || action == "down" else { return }
            }
            // A Trackpad pane moves the real cursor: the panes' marks follow it while it's in use.
            if desktopTrackpad, action == "moveRelative", mode == .window, obj[WorkspaceTrackpadWire.inputKey] as? Bool == true {
                workspaceEngine?.noteDesktopTrackpadInput()
            }
            inputInjector?.perform(for: InputEpisode(tag: LockScreenInputTag(message: obj))) {
                switch action {
                case "move":
                    if let x = obj["x"] as? Double, let y = obj["y"] as? Double {
                        inputInjector?.handlePointerMove(x: x, y: y)
                    }
                case "moveRelative":
                    if let dx = obj["dx"] as? Double, let dy = obj["dy"] as? Double {
                        let trackpadPoints = usesTrackpadPoints(obj)
                        inputInjector?.handlePointerMoveRelative(dx: dx, dy: dy,
                                                                 trackpadPoints: trackpadPoints,
                                                                 desktopTrackpad: desktopTrackpad,
                                                                 followsView: WorkspaceAutoPanWire.followsView(
                                                                     obj, trackpadPoints: trackpadPoints))
                    }
                case "down":
                    if let button = PointerButton.parse(obj["button"]) {
                        var workspacePoint: CGPoint?
                        if mode == .window, videoEnabled, !usesTrackpadPoints(obj),
                           let x = obj["x"] as? Double, let y = obj["y"] as? Double,
                           (0...1).contains(x), (0...1).contains(y) {
                            workspacePoint = CGPoint(x: x, y: y)
                        }
                        inputInjector?.handlePointerDown(button: button, clickCount: obj["clickCount"] as? Int ?? 1,
                                                         desktopTrackpad: desktopTrackpad, workspacePoint: workspacePoint)
                    }
                case "up":
                    if let button = PointerButton.parse(obj["button"]) {
                        inputInjector?.handlePointerUp(button: button, clickCount: obj["clickCount"] as? Int ?? 1)
                    }
                default:
                    break   // unknown pointer action from a newer peer — ignore
                }
            }
        case "pencil":
            guard receiverInputIsAllowed() else { return }
            if let phase = obj["phase"] as? String,
               let x = obj["x"] as? Double,
               let y = obj["y"] as? Double {
                inputInjector?.handlePencil(
                    phase: phase, x: x, y: y,
                    pressure: obj["pressure"] as? Double ?? 0,
                    azimuth: obj["azimuth"] as? Double ?? 0,
                    altitude: obj["altitude"] as? Double ?? (.pi / 2),
                    rotation: obj["rotation"] as? Double ?? 0)
                if let t = obj["t"] as? Double {
                    let delta = Date().timeIntervalSince1970 * 1000 - t
                    if delta > -50, delta < 1000 {
                        inputLatencies.append(max(delta, 0))
                        if inputLatencies.count > 240 { inputLatencies.removeFirst(120) }
                    }
                }
            }
        case WireMessage.smartTouchProbe:
            // Smart Touch (Experimental). Always answers, so the receiver
            // never waits out its fallback window for a probe the Mac saw;
            // anything but a confident classification is `false` for both
            // `scrollable` and the additive `windowDrag`.
            guard let id = obj["id"] as? Int else { return }
            guard receiverInputIsAllowed(), let injector = inputInjector,
                  let x = obj["x"] as? Double, let y = obj["y"] as? Double,
                  let point = injector.globalPoint(x: x, y: y) else {
                sendJSONObject(["type": WireMessage.smartTouchProbeResult, "id": id,
                                "scrollable": false, "windowDrag": false])
                return
            }
            let selfBox = self.selfBox
            SmartTouchTargetClassifier.queue.async {
                let decision = SmartTouchTargetClassifier.classify(at: point)
                #if DEBUG
                Log.info("smartTouch: probe id=\(id) decision=\(decision)")
                #endif
                let scrollable: Bool
                if case .scrollable = decision { scrollable = true } else { scrollable = false }
                selfBox.resolve()?.sendJSONObject(
                    ["type": WireMessage.smartTouchProbeResult, "id": id,
                     "scrollable": scrollable, "windowDrag": decision == .windowDrag])
            }
        case "proximity":
            guard receiverInputIsAllowed() else { return }
            if let entering = obj["entering"] as? Bool,
               let x = obj["x"] as? Double,
               let y = obj["y"] as? Double {
                inputInjector?.handleProximity(entering: entering, x: x, y: y)
            }
        case "keyboard":
            // M4: stricter than touch/pencil/proximity — keyboard requires
            // the capture lifecycle to be fully running, not merely
            // "recovering" (see receiverKeyboardInputIsAllowed), on top of
            // the usual Allow Input requirement.
            guard let action = obj["action"] as? String else { return }
            // Typed for the lock screen (tagged) goes only to a live lock screen view; untagged
            // typing while it is live is refused. Refused keystrokes are reported, never dropped
            // silently. Releases always go.
            let tag = LockScreenInputTag(message: obj)
            if let refusal = LockScreenTaggedInput.refusal(
                action: action, tag: tag, liveView: liveLockScreenView, unlocked: privacyGate.allowsInput) {
                reportRefusedLockScreenInput(action: action, text: obj["text"] as? String, refusal)
                return
            }
            guard receiverKeyboardInputIsAllowed() else { return }
            if !privacyGate.allowsInput {
                let modifiers = obj["modifiers"] as? [String] ?? []
                let keyEvent: LockScreenInputEvent = switch action {
                case "text": (obj["text"] as? String).map { .text($0) } ?? .other
                case "press", "down": HIDKeyUsage.parse(obj["usage"]).map { .key($0, modifiers: modifiers) } ?? .other
                case "up", "modifierUp", "cancel": .release
                case "modifierDown": (obj["modifier"] as? String).map { .modifier($0) } ?? .other
                default: .other
                }
                guard receiverInputIsAllowed(keyEvent) else { return }
            }
            inputInjector?.perform(for: InputEpisode(tag: tag)) {
                switch action {
                case "text":
                    if let text = obj["text"] as? String {
                        inputInjector?.handleKeyboardText(text)
                    }
                case "press":
                    if let usage = HIDKeyUsage.parse(obj["usage"]) {
                        #if DEBUG
                        if usage == .deleteOrBackspace, privacyGate.allowsInput {   // nothing typed on the lock screen is logged
                            Log.info("keyboardDebug: specialPress received usage=42")
                        }
                        #endif
                        inputInjector?.handleKeyboardPress(
                            usage, modifiers: obj["modifiers"] as? [String] ?? [],
                            exactModifiers: ExactKeyModifiersWire.isExact(obj))
                    }
                case "down":
                    if let usage = HIDKeyUsage.parse(obj["usage"]) {
                        inputInjector?.handleKeyboardDown(usage: usage, modifiers: obj["modifiers"] as? [String] ?? [],
                                                          isRepeat: obj["repeat"] as? Bool == true,
                                                          exactModifiers: ExactKeyModifiersWire.isExact(obj))
                    }
                case "up":
                    if let usage = HIDKeyUsage.parse(obj["usage"]) {
                        inputInjector?.handleKeyboardUp(usage: usage, modifiers: obj["modifiers"] as? [String] ?? [],
                                                        exactModifiers: ExactKeyModifiersWire.isExact(obj))
                    }
                case "modifierDown", "modifierUp":
                    if let name = obj["modifier"] as? String {
                        inputInjector?.handleModifier(name: name, down: action == "modifierDown")
                    }
                case "cancel":
                    inputInjector?.cancelActiveInput()
                default:
                    break   // unknown keyboard action from a newer peer — ignore
                }
            }
            // The caret just moved (or is about to): read it soon. Never on the lock screen.
            if privacyGate.allowsInput { textCaretFollower.noteInput() }
        case LockScreenWire.request:
            guard sessionAuthorization.isAdmitted else { return }
            if obj["show"] as? Bool == true {
                beginLockScreen()
            } else {
                if lockScreenActive { Log.info("lockScreen: closed by the receiver") }
                endLockScreen()
                sendLockState()
            }
        case WireMessage.keyboardState:
            // Optional (PROTOCOL.md 6.11). Reached only for an admitted
            // session (gate above); the follower re-checks control on every
            // step, so an open keyboard without a grant reads nothing.
            guard let open = TextCaretWire.parseKeyboardState(obj) else { return }
            textCaretFollower.setKeyboardOpen(open)
        case WireMessage.windowCatalogRequest, WireMessage.windowThumbnailRequest, WireMessage.appCatalogRequest,
             WireMessage.appLaunch, WireMessage.windowClose, DisplayActionsWire.identify, DisplayActionsWire.moveCursor,
             DisplayActionsWire.overviewCursorWatch,
             WireMessage.windowAction where obj["action"] as? String == "activate" && obj["ifOffscreen"] as? Bool == true:
            // Admitted sessions only (gate above). Browsing works in EVERY display mode, so Stage
            // Peek can restore a listed window without changing the display mode.
            // Launching and restoring still need control (checked by the service).
            guard lastHello?.supportsWindowWorkspace == true, WindowStreamingPolicy.isAllowed() else { return }
            if obj[TrackpadStagePeekWire.tokenKey] != nil {
                handleTrackpadPeek(type: type, message: obj)
                return
            }
            // Same gates as the picture itself: no titles or stills while paused, Video Off or not admitted.
            let phase = captureStateSnapshot().phase
            guard videoEnabled, sessionAuthorization.isAdmitted, privacyGate.allowsContent,
                  phase != .pausing, phase != .paused, phase != .stopped else { return }
            // An app opens only if control still holds right before (asked again, side-effect free).
            let generation = activeConnectionGeneration
            let selfBox = self.selfBox
            ensureWindowBrowser().handle(type: type, message: obj, inputGranted: receiverInputIsAllowed()) {
                selfBox.resolve()?.controlStillAllowed(generation: generation) ?? false
            }
        case LockMacWire.request:
            // Admitted sessions only (gate above), every mode; needs control.
            let req = obj["req"] as? Int
            let selfBox = self.selfBox, queue = self.queue
            let reply: @Sendable (LockMacResult) -> Void = { result in
                queue.async {
                    var m: [String: Any] = ["type": LockMacWire.result, "result": result.rawValue]
                    if let req { m["req"] = req }
                    selfBox.currentOnQueue()?.sendJSONObject(m)
                }
            }
            guard sessionAuthorization.isAdmitted else { return }
            if !privacyGate.allowsContent { reply(.locked); return }   // already locked: nothing to do
            guard receiverInputIsAllowed() else { reply(.control); return }
            Log.info("lock mac: requested by the device")
            DispatchQueue.main.async { MacScreenLock.lock(done: reply) }
        case WireMessage.displayArrangeRequest, WireMessage.displayArrangeKeep, WireMessage.displayArrangeRevert:
            // Display arrangement (PROTOCOL.md 6.10). Admitted sessions only (gate above). A request
            // needs the advertised feature and control (`receiverInputIsAllowed()`, asked again
            // right before anything is applied); the service then asks the Mac's owner. Keep and
            // Revert only ever reach a request this service already holds; Keep needs control too.
            guard sessionAuthorization.isAdmitted else { return }
            let generation = activeConnectionGeneration
            let selfBox = self.selfBox
            let tls = transport.tls
            let preapproved = type == WireMessage.displayArrangeRequest
                && TrustStore.shared.pin(peerID: tls.peerID) == tls.pinnedPeerSPKI
                && DisplayArrangementAuthorization.allows(peerID: tls.peerID, pin: tls.pinnedPeerSPKI)
            let stillAllowed: () -> Bool = {
                guard selfBox.resolve()?.controlStillAllowed(generation: generation) == true,
                      TrustStore.shared.pin(peerID: tls.peerID) == tls.pinnedPeerSPKI else { return false }
                return !preapproved || DisplayArrangementAuthorization.allows(peerID: tls.peerID, pin: tls.pinnedPeerSPKI)
            }
            if type == WireMessage.displayArrangeRequest {
                guard lastHello?.supportsWindowWorkspace == true, WindowStreamingPolicy.isAllowed() else { return }
                ensureDisplayArrangement().handle(type: type, message: obj, inputGranted: receiverInputIsAllowed(),
                                                  preapproved: preapproved,
                                                  controlStillAllowed: stillAllowed)
            } else {
                displayArrangement?.handle(type: type, message: obj, inputGranted: receiverInputIsAllowed(),
                                           controlStillAllowed: stillAllowed)
            }
        case WorkspaceExtendedDisplayWire.request:
            handleWorkspaceExtendedDisplay(obj)
        case WireMessage.filesRequest:
            // Admitted sessions only. Read-only, owner-approved folders; the service checks
            // the Mac's switch, the owner's per-session approval and every path.
            let phase = captureStateSnapshot().phase
            guard sessionAuthorization.isAdmitted, privacyGate.allowsContent,
                  phase != .pausing, phase != .paused, phase != .stopped else { return }
            ensureFileBrowser().handle(obj, inputGranted: receiverInputIsAllowed())
        case ClipboardWire.type:
            // Admitted sessions only (gate above); every mode. The hub on the main actor decides.
            // Nothing goes to or comes from the Mac's clipboard while it's locked.
            guard privacyGate.allowsContent else { return holdClipboardJoin(obj) }
            deliverClipboardMessage(obj)
        case WindowFrameWire.request:
            // Fill Window on Mac / Restore Previous Size on Mac (admitted sessions only, gate above): the
            // only change to a real Mac window's size, from a pane's explicit menu item. Needs control
            // (asked again, side-effect free, right before the Mac acts) and a Window-mode pane showing
            // that window. Always answered, so the device never guesses.
            guard lastHello?.supportsWindowWorkspace == true, WindowStreamingPolicy.isAllowed() else { return }
            guard receiverInputIsAllowed() else { replyWindowFrame(obj, .control); return }
            guard mode == .window, let engine = workspaceEngine else { replyWindowFrame(obj, .stale); return }
            let generation = activeConnectionGeneration
            let selfBox = self.selfBox
            engine.handleWindowFrame(obj, inputGranted: true) {
                selfBox.resolve()?.controlStillAllowed(generation: generation) ?? false
            }
        case WireMessage.workspaceRequest, WireMessage.workspaceFocus, WireMessage.windowAction,
             WireMessage.menuRequest, WireMessage.menuPress, WireMessage.workspaceRetry, WireMessage.workspaceBackdropRequest:
            // Admitted sessions only (gate above). Window metadata exists only
            // while this receiver is in Window mode on this Mac.
            guard mode == .window, lastHello?.supportsWindowWorkspace == true, WindowStreamingPolicy.isAllowed() else { return }
            guard let engine = workspaceEngine else {
                // Window mode, but its engine isn't running (startup still in progress, or it failed):
                // say so, instead of leaving the receiver's picker silently empty. It asks again.
                Log.info("workspace: \(type) before Window mode started — ignored")
                return
            }
            let generation = activeConnectionGeneration
            let selfBox = self.selfBox
            engine.handle(type: type, message: obj, inputGranted: receiverInputIsAllowed()) {
                selfBox.resolve()?.controlStillAllowed(generation: generation) ?? false
            }
        case WireMessage.displayModeRequest
            where (obj["mode"] as? String) == WindowWorkspaceWire.mode:
            guard let info = lastHello, info.supportsWindowWorkspace, WindowStreamingPolicy.isAllowed(),
                  desiredVideoEnabled else {
                sendDisplayModeState()
                return
            }
            inputInjector?.cancelActiveInput()
            sendJSONObject(["type": WireMessage.inputReset])
            if mode == .window {
                sendDisplayModeState()
            } else {
                let windowSelfBox = self.selfBox
                Task { @MainActor in
                    guard let self = windowSelfBox.resolve() else { return }
                    self.onWindowModeRequest?()
                }
            }
        case WireMessage.displayModeRequest:
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.displayModeWireVersion,
                  let rawMode = obj["mode"] as? String,
                  let requestedMode = ReceiverDisplayMode(rawValue: rawMode) else { return }
            guard desiredVideoEnabled || requestedMode == .mirror else {
                sendDisplayModeState()
                return
            }
            inputInjector?.cancelActiveInput()
            sendJSONObject(["type": WireMessage.inputReset])
            if requestedMode == mode.receiverMode, mode != .window {
                sendDisplayModeState()
            } else {
                let displayModeSelfBox = self.selfBox
                Task { @MainActor in
                    guard let self = displayModeSelfBox.resolve() else { return }
                    self.onDisplayModeRequest?(requestedMode)
                }
            }
        case WireMessage.sessionInviteResponse:
            guard let response = SessionInvitationResponse(message: obj),
                  response.id == sessionInvitation.id else {
                Log.info("sessionInvite: ignored stale or unknown response")
                return
            }
            Log.info("sessionInvite: response id=\(response.id) result=\(response.result.rawValue)")
            // Counts only for the live, verified connection it arrived on.
            sessionAuthorization.receiverResponded(response.result, generation: activeConnectionGeneration)
            evaluateSessionAdmission()
        case WireMessage.allowInputRequest:
            // Reached only for an admitted connection (see the gate above):
            // a session still being negotiated has nothing to control.
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.allowInputWireVersion,
                  let requested = obj["allowed"] as? Bool else { return }
            if requested {
                if sessionAuthorization.hasInputGrant {
                    // Already granted — just re-confirm, covering a
                    // receiver that missed an earlier push (e.g. it
                    // connected mid-flight).
                    sendAllowInputState()
                } else {
                    // NEVER auto-grants here: only `SenderController.
                    // handleInputControlRequested` decides (policy lookup +
                    // Mac prompt), keeping the Mac authoritative and this
                    // session's grant independent of every other session's.
                    // The decision is bound to THIS connection's generation.
                    let allowInputSelfBox = self.selfBox
                    let requestGeneration = activeConnectionGeneration
                    let revision = inputRequestRevision.withLock { $0 }
                    Task { @MainActor in
                        guard let self = allowInputSelfBox.resolve(),
                              self.inputRequestIsCurrent(generation: requestGeneration, revision: revision) else { return }
                        self.onAllowInputRequest?(requestGeneration, revision)
                    }
                }
            } else {
                // An answer to a withdrawn prompt must never grant control.
                let revision = inputRequestRevision.withLock { current in
                    current &+= 1
                    return current
                }
                let generation = activeConnectionGeneration
                let selfBox = self.selfBox
                Task { @MainActor in
                    guard let self = selfBox.resolve(),
                          self.inputRequestIsCurrent(generation: generation, revision: revision) else { return }
                    self.onAllowInputCancelled?()
                }
                denySessionInput(state: .off)
            }
        case TrackpadLayoutWire.watch:
            guard let on = obj["on"] as? Bool else { return }
            watchTrackpadLayout(on: on, inWindow: obj[WorkspaceTrackpadWire.inputKey] as? Bool == true)
        case WireMessage.videoRequest:
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.videoControlWireVersion,
                  let requested = obj["enabled"] as? Bool else { return }
            let resumeWindow = requested && info.supportsWindowWorkspace && WindowStreamingPolicy.isAllowed()
                && obj[WorkspaceTrackpadWire.resumeWindowKey] as? Bool == true
            if requested == desiredVideoEnabled && !resumeWindow {
                applyVideoEnabled(requested)
            } else {
                let preserveMode = !requested && obj[WireMessage.preserveCaptureMode] as? Bool == true
                let videoEnabledSelfBox = self.selfBox
                let generation = activeConnectionGeneration
                Task { @MainActor in
                    guard let self = videoEnabledSelfBox.resolve(),
                          self.sessionAuthorization.isAdmitted(generation: generation) else { return }
                    self.onVideoEnabledRequest?(requested, preserveMode, resumeWindow)
                }
            }
        case WireMessage.streamingProfileRequest:
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.streamingProfileRequestWireVersion,
                  let raw = obj["profile"] as? String,
                  let profile = StreamingProfile(rawValue: raw) else { return }
            let custom = (obj["customFrameRate"] as? String).flatMap(CustomFrameRateSelection.init(rawValue:))
            let streamingProfileSelfBox = self.selfBox
            Task { @MainActor in
                guard let self = streamingProfileSelfBox.resolve() else { return }
                self.onStreamingProfileRequest?(profile, custom)
            }
        case WireMessage.streamingPriorityRequest:
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.streamingPriorityWireVersion,
                  let raw = obj["priority"] as? String,
                  let priority = StreamingPriority(rawValue: raw) else { return }
            let streamingPrioritySelfBox = self.selfBox
            Task { @MainActor in
                guard let self = streamingPrioritySelfBox.resolve() else { return }
                self.onStreamingPriorityRequest?(priority)
            }
        case WireMessage.mirrorDisplayRequest:
            // Like every controller-handled request, reached only for an
            // admitted connection (see the gate at the top of `handleControl`).
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.mirrorDisplayWireVersion else { return }
            let requestedUUID = obj["selectedUUID"] as? String
            let mirrorDisplaySelfBox = self.selfBox
            Task { @MainActor in
                guard let self = mirrorDisplaySelfBox.resolve() else { return }
                self.onMirrorDisplayRequest?(requestedUUID)
            }
        case WireMessage.extendShapeRequest:
            // Same gate as `mirrorDisplayRequest` above: admitted only.
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.extendShapeWireVersion,
                  var preference = ExtendDisplayShapePreference(message: obj) else { return }
            // A receiver that predates Desktop Size omits the field; its
            // shape request must not reset the size chosen on the Mac.
            if ExtendDisplayShapePreference.desktopSize(inMessage: obj) == nil {
                preference.desktopSize = extendShapePreference.desktopSize
            }
            applyExtendShape(preference, info: info)
        case WireMessage.maxFPSRequest:
            // Same gate as `extendShapeRequest` above: admitted only.
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.maxFPSWireVersion,
                  let preference = ReceiverMaxFPSPreference(message: obj) else { return }
            applyMaxFPS(preference, info: info)
        case WireMessage.promoteInteractiveWake:
            // Reached only for an admitted connection (the gate above holds
            // an earlier request for admission): pinned mutual TLS proves
            // who asked, admission proves this Mac agreed to the session.
            performInteractiveWakePromotion()
        case WireMessage.audioRequest:
            // Per-receiver, unlike Video/Allow Input: no Mac-wide policy to
            // check, so this applies directly rather than bouncing through
            // an app-level callback (SESSION BEHAVIOR — Audio On/Off).
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.audioWireVersion,
                  let requested = obj["enabled"] as? Bool else { return }
            applyAudioEnabled(requested)
        case WireMessage.nativeAppGesture:
            guard let info = lastHello,
                  info.protocolVersion >= WireProtocol.nativeAppGestureWireVersion,
                  receiverInputIsAllowed(),
                  let update = NativeAppGestureUpdate(message: obj),
                  nativeAppGestureState.accept(update) else { return }
            // CGEvent can post mouse/keyboard/scroll/tablet events, while
            // AppKit exposes magnification/rotation only as read-only fields
            // on received NSEvents. There is no public cross-process event
            // constructor carrying these payloads/phases. Keep the complete
            // wire lifecycle for a future supported backend, but never fall
            // back to keyboard shortcuts or undocumented event fields.
            if !loggedNativeGestureLimitation {
                loggedNativeGestureLimitation = true
                Log.info("native app magnify/rotate unavailable: macOS has no public cross-process injection API")
            }
        case "gesture":
            guard let name = obj["name"] as? String,
                  let gesture = ReceiverGesture(rawValue: name),
                  receiverInputIsAllowed(),
                  ReceiverGesture.shouldRoute(name: name, inputAllowed: true) else { return }
            // The receiver normally sent a touch cancellation immediately
            // before this semantic message. Release again here as a safeguard
            // against an in-flight or missing cancellation.
            inputInjector?.cancelActiveInput()
            let sessionInputGrant = self.sessionInputGrant
            let privacyGate = self.privacyGate
            Task { @MainActor in
                // Locked in the meantime: never onto the lock screen.
                guard EffectiveInputAuthorization.allowed(masterEnabled: InputPolicy.allowsInput(),
                                                           sessionGranted: sessionInputGrant.get()),
                      privacyGate.allowsInput else { return }
                SystemGestureInvoker.invoke(gesture)
            }
        case "kf":
            // The phone's decoder lost sync (e.g. it attached mid-GOP and
            // periodic keyframes are off) — force an IDR on the next frame.
            Log.info("phone requested keyframe")
            needsKeyframe = true
        case WireMessage.sleeping:
            // The device locked and is about to close on us. Hand the
            // session to the controller right away: it tears the virtual
            // display down (returning the cursor to a visible screen) and
            // starts a wake-waiting replacement session.
            Log.info("receiver went to sleep — ending session, reconnect armed for wake")
            let sleepingSink = statusSink
            Task { @MainActor in sleepingSink.publishPeerSleeping() }
        case WireMessage.closing:
            // The app on the device is quitting for real — end the session
            // without the silence grace and without waiting for a wake.
            Log.info("receiver app closed — ending session")
            let closedSink = statusSink
            Task { @MainActor in closedSink.publishPeerClosed() }
        default:
            // Unknown types are a normal consequence of the additive wire
            // protocol: a newer peer can send messages this build predates.
            // Log each type once per session, never per message. A peer can
            // drive this at input rates (a pencil stroke is ~240 messages/sec),
            // so the policy also caps distinct types and reports that cap once.
            switch unknownTypeLogPolicy.record(type) {
            case .logType(let type):
                Log.info("unknown control message type: \(type) — ignoring (logged once)")
            case .logSuppression(let limit):
                Log.info("additional unknown control message types suppressed after \(limit) distinct types")
            case .none:
                break
            }
        }
    }

    /// On `queue`, for the live admitted connection only.
    private func performInteractiveWakePromotion() {
        let peerID = lastHello?.id ?? "unknown"
        Log.info("wakeDebug: remote promoteInteractiveWake requested")
        Log.info("wakeDebug: peerID=\(peerID)")
        Log.info("wakeDebug: userActivityType=remote")
        let attempt = InteractiveWakePromotion.promote()
        var result: [String: Any] = ["type": WireMessage.promoteInteractiveWakeResult]
        if attempt.result == kIOReturnSuccess, let assertionID = attempt.assertionID {
            result["success"] = true
            result["assertionID"] = Int(assertionID)
            // Only after a successful Promote — see
            // WakeStabilizationAssertion's doc comment for why this is a
            // separate, longer hold from the one-shot declaration above.
            if wakeStabilizationAssertion == nil { wakeStabilizationAssertion = WakeStabilizationAssertion() }
            wakeStabilizationAssertion?.begin(generation: activeConnectionGeneration, route: transportController.route?.rawValue)
        } else {
            result["success"] = false
            result["code"] = Int(attempt.result)
        }
        sendJSONObject(result)
    }

    // MARK: - Session invitation (pv 21)

    /// Suspends startup until the live connection is admitted (or the
    /// session is refused), returning the generation that was admitted —
    /// the one capture then belongs to, which is not necessarily the
    /// generation whose hello `waitForHello` returned (a reconnect can land
    /// while the Mac's user or the receiver is still deciding).
    private func awaitSessionAdmission() async throws -> UInt64 {
        let selfBox = self.selfBox
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt64, Error>) in
            queue.async {
                guard let self = selfBox.currentOnQueue(), !self.stopped,
                      self.sessionAuthorization.snapshot.gate != nil else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.admissionContinuation?.resume(throwing: CancellationError())
                self.admissionContinuation = continuation
                self.evaluateSessionAdmission()
            }
        }
    }

    /// Called on `queue` for every verified hello: (re)sends the invitation.
    /// A re-send once the session was admitted on any connection is marked
    /// automatic, so an in-place reconnect can never raise a new prompt on
    /// the receiver — but the receiver still has to accept it on THIS
    /// connection before anything is admitted again.
    private func sendSessionInviteIfSupported(_ info: PhoneInfo) {
        let authorization = sessionAuthorization.snapshot
        // Publish at once (e.g. `.admitted` for a pre-pv 21 receiver), not
        // only when startup reaches its gate.
        defer { evaluateSessionAdmission() }
        guard info.protocolVersion >= WireProtocol.sessionInvitationWireVersion,
              let gate = authorization.gate else { return }
        if authorization.everAdmitted { sessionInvitation.intent = .automatic }
        var invitation = sessionInvitation
        invitation.mode = mode.receiverMode
        invitation.awaitingSenderApproval = !gate.senderApproved
        sendJSONObject(invitation.message)
    }

    private func evaluateSessionAdmission() {
        guard let gate = sessionAuthorization.snapshot.gate else { return }
        if let progress = gate.progress, progress != lastPublishedInvitationProgress {
            lastPublishedInvitationProgress = progress
            let sink = statusSink
            Task { @MainActor in sink.publishInvitationProgress(progress) }
        }
        if case .refused(let result) = gate.state {
            Log.info("sessionInvite: refused id=\(sessionInvitation.id) result=\(result.rawValue)")
            admissionContinuation?.resume(throwing: CancellationError())
            admissionContinuation = nil
            return
        }
        if let admission = sessionAuthorization.consumeNewAdmission() {
            connectionAdmitted(generation: admission.generation, first: admission.first)
        }
        if let generation = sessionAuthorization.admittedGeneration, let continuation = admissionContinuation {
            admissionContinuation = nil
            continuation.resume(returning: generation)
        }
    }

    /// On `queue`: `generation` just became the admitted connection. The
    /// first admission of the session is picked up by `awaitStartup`; a
    /// later one (reconnect, route migration) resumes what the unadmitted
    /// gap held back, on this connection only.
    private func connectionAdmitted(generation: UInt64, first: Bool) {
        Log.info("sessionInvite: admitted generation=\(generation) first=\(first)")
        // Only what this admission's own invitation declared: an invitation re-sent after the
        // first admission is always automatic (`sendSessionInviteIfSupported`).
        admittedSessionIntent = AdmittedSessionIntent(
            generation: generation, intent: StartWakePolicy.recordedIntent(invitation: sessionInvitation.intent, first: first))
        syncWorkspaceSuspension()
        if let info = lastHello, info.protocolVersion >= WireProtocol.mirrorDisplayWireVersion {
            sendMirrorDisplayState()
        }
        // Every admission, once: a new session to a Mac whose displays already sleep (Extend has
        // no readiness wait) would otherwise never hear it, and a re-admission usually follows a
        // transport the sleep dropped.
        sendDisplaySleepSnapshot()
        if !first {
            // Nothing reached this connection while it waited: start it on
            // a fresh keyframe and a fresh audio timeline, and tell it where
            // input stands (off until it asks again).
            needsKeyframe = true
            if audioEnabled { beginAudioGeneration() }
            resetCursorEcho()
            sendAllowInputState()
            if deferredRotationRebuild, let info = lastHello {
                deferredRotationRebuild = false
                let selfBox = self.selfBox
                Task { await selfBox.resolve()?.reconfigure(info) }
            } else {
                reconcileCaptureAfterReadmission()
            }
        }
        let promote = pendingPromoteGeneration == generation
        pendingPromoteGeneration = nil
        if promote { performInteractiveWakePromotion() }
        sendRemoteEndpointsIfSupported(generation: generation)
        // Locked: say so now (#255). The lock state goes only to an admitted
        // connection, and the two earlier chances on a new connection, the
        // welcome and this device's permit (`onHello`), usually come just
        // before the receiver accepts the invitation. Both were dropped then,
        // so the receiver never learned the Mac was locked: it showed the
        // video-off trackpad, or waited on "Switching to Full Desktop…".
        if !privacyGate.allowsContent { sendLockState() }
        deliverHeldClipboardJoin()
    }

    /// On `queue`: keeps only the latest `join`, and a `leave` drops it. Nothing else waits.
    private func holdClipboardJoin(_ message: [String: Any]) {
        switch message["op"] as? String {
        case "join":
            heldClipboardJoin = (activeConnectionGeneration, message)
            Log.info("clipboard: join held until the session is admitted and this Mac is unlocked")
        case "leave": heldClipboardJoin = nil
        default: break
        }
    }

    /// On `queue`: called on admission and on unlock.
    private func deliverHeldClipboardJoin() {
        guard let held = heldClipboardJoin, sessionAuthorization.isAdmitted, privacyGate.allowsContent else { return }
        heldClipboardJoin = nil
        guard held.generation == activeConnectionGeneration else { return }
        Log.info("clipboard: held join handed over")
        deliverClipboardMessage(held.message)
    }

    private func deliverClipboardMessage(_ message: [String: Any]) {
        let box = WorkspaceMessageBox(value: message)
        let generation = activeConnectionGeneration
        let selfBox = self.selfBox
        Task { @MainActor in selfBox.resolve()?.onClipboardMessage?(generation, box.value) }
    }

    /// On `queue`, admitted connections only: this Mac's Tailscale addresses (PROTOCOL.md 6.17),
    /// or an empty report when automatic Remote Access is off here. Checked on admission and with
    /// every ping; sent when new to this connection or changed.
    private func sendRemoteEndpointsIfSupported(generation: UInt64) {
        guard (lastHello?.remoteEndpoints ?? 0) >= RemoteEndpointsWire.helloVersion else { return }
        let report = RemoteEndpointsWire.ownReport(.sender)
        guard remoteEndpointsOutbox.shouldSend(connection: generation, report: report,
                                               now: ProcessInfo.processInfo.systemUptime) else { return }
        sendJSONObject(RemoteEndpointsWire.message(report))
    }

    /// On `queue`, admitted connections only (`SenderControlAuthority`): what the receiver says
    /// about its own Tailscale addresses, kept for this pinned peer apart from any typed address.
    private func receiveRemoteEndpoints(_ payload: Data) {
        let peerID = transport.tls.peerID
        guard AutomaticRemoteAccessPreference.isEnabled(.sender),
              let report = RemoteEndpointsWire.decode(frame: payload),
              remoteEndpointsInbound.admit(now: ProcessInfo.processInfo.systemUptime),
              let pin = TrustStore.shared.pin(peerID: peerID) else { return }
        AutomaticRemoteEndpointStore(role: .sender).record(report, forPeerID: peerID, pin: pin, device: lastHello?.device)
        Log.info("remoteEndpoints: receiver reported \(report.ips.count) address(es), \(report.names.count) name(s)")
    }

    /// On `queue`: capture that could not start while the connection was
    /// unadmitted (a deferred Video On, a resume, or a recovery that found
    /// no admitted owner) starts now that one is admitted again.
    private func reconcileCaptureAfterReadmission() {
        // A start still in flight was prepared for an earlier admission and
        // cannot commit for this one; the start below supersedes it.
        guard !stopped, captureOwnership.liveStream == nil else { return }
        // A Window start waiting for a display (it follows this re-admission)
        // builds the carrier itself; a second start here collides with it.
        guard DisplayReadinessWait.wakeMayRebuildCarrier(startAwaitingDisplay: windowStartAwaitingDisplay) else {
            Log.info("displayDebug: windowReadiness readmission recovery left to the waiting start")
            readmissionReconcileDeferred = true
            return
        }
        let selfBox = self.selfBox
        switch captureStateSnapshot().phase {
        case .resuming:
            Task { await selfBox.resolve()?.resumeCapture() }
        case .recovering:
            scheduleCaptureRecovery()
        case .running:
            guard videoEnabled || desiredAudioEnabled else { return }
            Task { await selfBox.resolve()?.restartVideoCapture() }
        case .pausing, .paused, .stopped:
            break
        }
    }

    /// On `queue`: the transport generation changed (or ended). Whatever
    /// input the old connection held — a grant, or a request still waiting
    /// on the Mac owner — belonged to that connection and is gone.
    private func connectionAuthorityEnded(dropped: Bool) {
        textCaretFollower.stop()
        stopTrackpadPeek()
        workspaceExtendedDisplay = nil
        // Display arrangement belongs to the connection that asked: its prompt goes and an
        // arrangement it hasn't kept is put back (a new connection must ask again).
        displayArrangement?.sessionEnded()
        // The lock screen view belongs to the connection that asked: a new one starts without it
        // and must ask again (F2). Nothing is sent here; the new connection hears the lock state.
        // Adaptive changes it held are dropped, not applied on the way out
        // (#123 F7); the next capture start re-checks the raster.
        _ = adaptiveLockScreenDeferral.take()
        if stopLockScreenView() { Log.info("lockScreen: ended (connection ended)") }
        lockScreenShowLimit.reset()
        // No admitted receiver: window streams stop until one is admitted again.
        workspaceEngine?.setSuspended(true)
        windowBrowser?.setActive(false)
        streamingDisplayAwake.set(watching: false)
        if dropped {
            sessionInputGrant.set(false)
            inputInjector?.cancelActiveInput()
            let sink = statusSink
            Task { @MainActor in sink.publishSessionInputGrantChanged(false) }
        }
        let sink = statusSink
        Task { @MainActor in sink.publishInputAuthorityReset() }
    }

    /// This Mac's user decided a receiver-initiated request (main-actor
    /// approval flow in `SenderController`). Safe before the first hello.
    func resolveSenderApproval(accept: Bool) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            if accept {
                self.needsSenderApproval = false
            } else {
                self.sendJSONObject(["type": WireMessage.sessionInviteCancel, "id": self.sessionInvitation.id])
            }
            self.sessionAuthorization.senderDecided(accept: accept)
            // Re-send so the receiver's "Waiting for the Mac" state clears.
            if accept, let info = self.lastHello, self.sessionAuthorization.snapshot.verifiedGeneration != nil {
                self.sendSessionInviteIfSupported(info)
            }
            self.evaluateSessionAdmission()
        }
    }

    /// This Mac's user cancelled a pending invitation. The caller ends the
    /// session right after; this only tells the receiver to drop its prompt.
    func cancelSessionInvitation() {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue() else { return }
            self.sendJSONObject(["type": WireMessage.sessionInviteCancel, "id": self.sessionInvitation.id])
        }
    }

    /// The admitted connection capture belongs to. No virtual display,
    /// capture or media until the receiver accepted this session's
    /// invitation on the live connection (and this Mac's user approved a
    /// receiver-initiated request that needed it).
    ///
    /// Startup runs once per session, so a connection superseded before
    /// capture starts must not end it: the Personal Hotspot hot swap to TCP
    /// lands ~60 ms after the QUIC hello, and giving up there left a session
    /// connected and admitted with no capture and no Window mode engine
    /// (an empty window picker). Startup follows the session to its next
    /// live, admitted connection instead; capture still belongs only to that
    /// admitted connection (`prepareCaptureStart`).
    private func awaitAdmittedConnection() async throws -> (ApplicationReadySession, UInt64) {
        for attempt in 0..<StartupHandoffPolicy.limit {
            let ready = try await waitForHello()
            switch StartupHandoffPolicy.afterHello(isLive: authenticatedSession.isLive(generation: ready.generation),
                                                   attempt: attempt, stopped: stopped) {
            case .proceed: break
            case .follow:
                Log.info("sessionDebug: startup follows the session — hello generation=\(ready.generation) was superseded before capture")
                try await Task.sleep(for: .milliseconds(50))
                continue
            case .giveUp:
                Log.info("sessionDebug: ignored stale capture start generation=\(ready.generation)")
                throw CancellationError()
            }
            let admittedGeneration = try await awaitSessionAdmission()
            let admitted = try await waitForHello()
            switch StartupHandoffPolicy.afterAdmission(
                admittedGeneration: admittedGeneration, helloGeneration: admitted.generation,
                isAdmitted: sessionAuthorization.isAdmitted(generation: admittedGeneration), attempt: attempt, stopped: stopped) {
            case .proceed:
                return (admitted, admittedGeneration)
            case .follow:
                Log.info("sessionDebug: startup follows the session — admitted generation=\(admittedGeneration) was superseded before capture")
                try await Task.sleep(for: .milliseconds(50))
            case .giveUp:
                Log.info("sessionDebug: ignored stale capture start generation=\(admittedGeneration)")
                throw CancellationError()
            }
        }
        Log.info("sessionDebug: ignored stale capture start — the connection kept changing before capture")
        throw CancellationError()
    }

    private func waitForHello() async throws -> ApplicationReadySession {
        if let lastHello, let generation = authenticatedSession.liveGeneration {
            return ApplicationReadySession(info: lastHello, generation: generation)
        }
        let selfBox = self.selfBox
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let self = selfBox.currentOnQueue() else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let hello = self.lastHello,
                   let generation = self.authenticatedSession.liveGeneration {
                    continuation.resume(returning: ApplicationReadySession(
                        info: hello, generation: generation))
                } else {
                    self.helloContinuation = continuation
                }
            }
        }
    }

    // MARK: - Encoder setup

    /// Create (and fully configure) the compression session inside
    /// `videoEncoder`, optionally requiring an encoder that supports
    /// low-latency rate control, for the given codec. Every attempt replaces
    /// whatever session was installed before, invalidating it deterministically
    /// — including the three reconfiguration paths (live FPS change, Video
    /// On, encoder-failure-streak recovery) that previously overwrote the
    /// session reference without ever invalidating the session it retired.
    private func createCompressionSession(width: Int, height: Int, fps: Int,
                                          lowLatency: Bool, codec: StreamCodec) -> OSStatus {
        stillRefinementFPS.withLock { $0 = max(fps, 1) }
        return videoEncoder.create(MacSenderVideoEncoder.Configuration(
            width: width, height: height, fps: fps,
            bitrate: adaptive.encoderBitrate(today: quality.bitrate), codec: codec, lowLatency: lowLatency))
    }

    /// Decides the codec for the NEXT `setupEncoder` call, per
    /// `CodecSelectionPolicy` (AUTO POLICY in the HEVC milestone spec).
    /// `EncoderCapability.codecSafeFPS` — H.264's macroblock-rate ceiling —
    /// is what "would H.264 need to reduce the request" means here.
    /// `fps` MUST be the COMMON, non-codec-specific target
    /// (`StreamingFPSPolicy.commonTargetFPS` — decode-ceiling raster is
    /// already applied via `width`/`height`, but NEVER H.264's own
    /// throughput ceiling), never an already-H.264-clamped value: clamping
    /// first and asking Auto second is exactly the bug this doc comment used
    /// to describe as correct and isn't — see `effectiveFPS`'s doc comment.
    /// `effectiveFPS` is the one caller-facing entry point that gets this
    /// right; `setupEncoder`'s own internal call is safe only because every
    /// external caller already routes `fps` through `effectiveFPS` first.
    private func selectCodec(width: Int, height: Int, fps: Int) -> CodecSelectionPolicy.Result {
        let receiverSupportsHEVC = lastHello?.receiverSupportsHEVC ?? false
        let input = CodecSelectionPolicy.Input(
            preference: codecPreference,
            senderSupportsHEVC: Self.senderSupportsHEVC,
            receiverSupportsHEVC: receiverSupportsHEVC,
            requestedWidth: width, requestedHeight: height, requestedFPS: fps,
            hevcFailedAtRuntime: hevcFailedAtRuntime)
        return CodecSelectionPolicy.select(input)
    }

    private func setupEncoder(width: Int, height: Int, fps: Int) throws {
        // Low-latency rate control: the hardware encoder emits every frame
        // immediately instead of pipelining. (`-lowlatency NO` for A/B.)
        let lowLatency = UserDefaults.standard.object(forKey: "lowlatency") == nil
            || UserDefaults.standard.bool(forKey: "lowlatency")
        // Mutable: the runtime-HEVC-failure fallback below reduces this to
        // H.264's safe ceiling — `fps` may be an UNCLAMPED common target
        // (HEVC has no throughput ceiling of its own), which would silently
        // recreate the exact throughput failure `EncoderCapability` exists
        // to prevent if reused as-is for the H.264 encoder it falls back to.
        var fps = fps
        let decision = selectCodec(width: width, height: height, fps: fps)
        var codec = decision.codec
        var reason = decision.reason
        // The spec filters which encoder VideoToolbox is allowed to pick, so an
        // unsupported key fails creation outright rather than being ignored the
        // way the properties below are: this key *requires* an encoder that
        // offers the mode, and Macs whose only encoder is AMD have none (#133).
        // Retrying without it is close to free — the guarantees the mode makes
        // (infinite GOP, no reordering, High profile) are all set explicitly
        // below, and the default rate controller only pipelines when it is fed
        // faster than real time, which the pendingEncodes backpressure already
        // prevents. Measured on Apple silicon at a paced 60fps: 5.3ms mean
        // submit→emit without the spec vs 6.1ms with it, 1 frame held either
        // way. (Overfeeding it at ~320fps does queue ~8 frames, hence the cap.)
        var status = createCompressionSession(width: width, height: height, fps: fps, lowLatency: lowLatency, codec: codec)
        var usedFallback = false
        if !videoEncoder.isActive, lowLatency {
            Log.info("VTCompressionSessionCreate failed with low-latency rate control (status \(status)) — retrying without an encoder specification")
            status = createCompressionSession(width: width, height: height, fps: fps, lowLatency: false, codec: codec)
            usedFallback = true
        }
        // Runtime HEVC failure despite advertised/probed capability: recover
        // safely to H.264 rather than throwing and killing the session. This
        // is the ONLY codec fallback that happens post-decision — every
        // other case is decided up front by `CodecSelectionPolicy`.
        if !videoEncoder.isActive, codec == .hevc {
            let safeFPS = EncoderCapability.codecSafeFPS(width: width, height: height)
            Log.info("HEVC encoder creation failed at runtime (status \(status)) despite advertised capability — "
                + "falling back to H.264" + (fps > safeFPS ? " at its safe FPS (\(fps) -> \(safeFPS))" : ""))
            codec = .h264
            reason = CodecSelectionPolicy.Reason.runtimeFallback.rawValue
            usedFallback = false
            // The failed HEVC attempt may have been targeting an FPS that
            // was never clamped to H.264's throughput ceiling (HEVC has
            // none) — reduce it now, or the H.264 encoder we're about to
            // create inherits the same size*fps product that just failed
            // for a different codec.
            fps = min(fps, safeFPS)
            status = createCompressionSession(width: width, height: height, fps: fps, lowLatency: lowLatency, codec: codec)
            if !videoEncoder.isActive, lowLatency {
                status = createCompressionSession(width: width, height: height, fps: fps, lowLatency: false, codec: codec)
                usedFallback = true
            }
        }
        guard videoEncoder.isActive else {
            // Returning here used to leave the session "connected, all green"
            // with a dead encoder and a black receiver. Throw so the failure
            // reaches the UI as a red "Failed:" status.
            Log.info("FATAL: VTCompressionSessionCreate failed (status \(status))")
            throw NSError(domain: "MacSender", code: 4, userInfo: [
                NSLocalizedDescriptionKey:
                    "This Mac's video encoder could not be started (VideoToolbox error \(status))"
            ])
        }
        // Reporting state only (`sendStreamCodecState`, the log line below):
        // `queue`-confined, and no longer read from the VideoToolbox output
        // thread — that thread now gets the codec of the session that
        // actually produced each frame, straight from `videoEncoder`.
        activeCodec = codec
        activeCodecReason = reason
        // Every path that sets a new encode rate goes through here (initial
        // start, resize, live FPS change, encoder-failure recovery) — the
        // single choke point to resync frame ADMISSION to match, so
        // VideoToolbox never actually receives more than `fps` submissions/
        // sec regardless of how fast ScreenCaptureKit delivers frames.
        frameAdmission.reconfigure(fps: fps)
        Log.info("receiver codecs: \(lastHello?.codecs?.joined(separator: ", ") ?? "h264") "
            + "codec preference: \(codecPreference.rawValue) effective codec: \(codec.wireValue) reason: \(reason)")
        Log.info("encoder ready: \(width)x\(height)@\(fps) \(codec == .hevc ? "HEVC" : "H.264") \(adaptive.encoderBitrate(today: quality.bitrate) / 1_000_000)Mbps quality=\(quality.rawValue) profile=\(streamingProfile.rawValue) lowLatencyRC=\(lowLatency && !usedFallback)\(usedFallback ? " (fallback)" : "")")
        sendStreamCodecState()
    }

    /// PROTOCOL.md 6.9 / `WireProtocol.hevcCodecWireVersion`. Meaningful
    /// regardless of mode, same pattern as `sendExtendShapeState`/
    /// `sendMaxFPSState` — an old receiver simply ignores it and correctly
    /// assumes H.264, the only codec it can ever be sent. Gated on `codecs`
    /// having been sent at all (the capability signal — see `PhoneInfo.
    /// codecs`' doc comment), NOT on overall `pv`: a receiver that
    /// advertises a `pv` below `hevcCodecWireVersion` still fully implements
    /// this message when it sends `codecs` at all.
    private func sendStreamCodecState() {
        guard let info = lastHello, CodecCapabilityProbe.shouldConfirmCodecOnHello(codecs: info.codecs) else { return }
        sendJSONObject(StreamCodecStateUpdate(codec: activeCodec, reason: activeCodecReason).wireFields,
                       channel: .video)
    }

    // MARK: - Capture callback

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard stream === self.stream, CMSampleBufferIsValid(sampleBuffer) else { return }

        switch type {
        case .screen:
            if mode != .window, diagnostics.isEnabled { recordCaptureDiagnostics(sampleBuffer) }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                if wakeCaptureAwaitingFirstFrameGeneration != nil {
                    Log.info("wakeCapture: frameMissingSurface")
                }
                return
            }
            if mode == .window {
                lastCaptureAt = Date()   // the carrier is alive; frames come from the workspace
                return
            }
            // While the Privacy Shield asks for the login password no new picture leaves this
            // Mac (the prompt can be in a frame before the capture filter leaves it out):
            // devices keep the last frame from before. Capture stays alive.
            if PrivacyShieldWindows.isUnlocking {
                lastCaptureAt = Date()
                return
            }
            let generation = captureGenerationNow
            if wakeCaptureAwaitingFirstFrameGeneration == generation {
                wakeCaptureAwaitingFirstFrameGeneration = nil
                logWakeCaptureFirstFrame(sampleBuffer: sampleBuffer, pixelBuffer: pixelBuffer)
            }

            lastPixelBuffer = pixelBuffer
            lastCaptureAt = Date()
            capFrames += 1
            armStillScreenRefinement()
            // Always paired with `lastPixelBuffer`: a frame taken while
            // diagnostics were off has no known PTS (never an older one).
            diagnosticsLastCapturePTS = diagnostics.isEnabled
                ? CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds : nil
            #if DEBUG
            debugSCKWindow += 1
            #endif

            #if DEBUG
            // BLACK-VIDEO forensics: answers "did ScreenCaptureKit itself
            // hand us real desktop pixels, or an all-black frame?" for the
            // first few frames of every capture generation (covers both
            // Mirror and Extend — same callback — so the two can be
            // compared directly from the log). Cheap: a sparse ~32x32 grid
            // sample, not a full-frame scan, and capped at 5 frames/generation.
            if debugSCKFrameLogGeneration != generation {
                debugSCKFrameLogGeneration = generation
                debugSCKFrameLogCount = 0
            }
            startTrace?.markOnce("firstFrameCaptured")
            if debugSCKFrameLogCount < 5 {
                debugSCKFrameLogCount += 1
                let n = debugSCKFrameLogCount
                let w = CVPixelBufferGetWidth(pixelBuffer)
                let h = CVPixelBufferGetHeight(pixelBuffer)
                let luma = Self.debugAverageLuma(pixelBuffer)
                Log.info("extendDebug: SCK frame mode=\(mode.rawValue) gen=\(generation) #\(n) "
                    + "\(w)x\(h) avgLuma=\(luma.map { String(format: "%.1f", $0) } ?? "n/a")")
            }
            #endif

            // No receiver, video off, a connection that isn't admitted (a
            // reconnect the receiver hasn't accepted again yet), or a
            // pipeline stage is backed up: skip this frame. The pixels are
            // kept above, so admission can replay them as a keyframe. Video
            // off never tears down an audio-only stream (see startCapture),
            // so this guard — not stream teardown — is what makes "no
            // encoding, no network video packets" true then.
            guard transportController.isReady, videoEnabled, sessionAuthorization.isAdmitted else { return }
            offerLatestFrame(pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                             generation: generation, source: .display)

        case .audio:
            guard transportController.isReady, audioEnabled, sessionAuthorization.isAdmitted else { return }
            let generation = captureGenerationNow
            let audioGen = audioGenerationNow
            let encoder = audioCaptureEncoder
            let boxed = MediaSampleBox(sampleBuffer)
            #if DEBUG
            // `activeAudioIsPCM` was latched for `audioGen` by
            // `beginAudioGeneration` — never re-read live here, so a
            // defaults change mid-generation cannot steer this specific
            // callback's encode down the other codec's path.
            if activeAudioIsPCM {
                let selfBox = self.selfBox
                let queue = self.queue
                Task {
                    guard let packet = await encoder.encodePCM(boxed) else { return }
                    queue.async {
                        guard let self = selfBox.currentOnQueue(),
                              generation == self.captureGenerationNow,
                              audioGen == self.audioGenerationNow,
                              self.audioEnabled else { return }
                        self.sendPCMConfigIfNeeded()
                        self.sendPCMPacket(packet)
                    }
                }
                return
            }
            #endif
            let selfBox = self.selfBox
            let queue = self.queue
            Task {
                let packets = await encoder.encode(boxed)
                guard !packets.isEmpty else { return }
                queue.async {
                    guard let self = selfBox.currentOnQueue(),
                          generation == self.captureGenerationNow,
                          audioGen == self.audioGenerationNow,
                          self.audioEnabled else { return }
                    self.sendAudioConfigIfNeeded()
                    for packet in packets { self.sendAudioPacket(packet) }
                }
            }

        default:
            break
        }
    }

    /// Where a held frame came from, so its retry passes the same gates the original did.
    private enum FrameSource { case display, workspace }

    /// The frame `frameAdmission` holds. Its pixels are `lastPixelBuffer`.
    private struct HeldFrame {
        let pts: CMTime
        let generation: UInt64
        let source: FrameSource
    }

    /// `queue` only. The newest captured frame, past its source's own gates:
    /// through the rate limit and the pipeline's backpressure to the encoder.
    ///
    /// Rate-gate BEFORE backpressure: SCK's capture headroom means frames can
    /// arrive up to ~2x the target rate, and neither `minimumFrameInterval`
    /// nor `kVTCompressionPropertyKey_ExpectedFrameRate` stops VideoToolbox
    /// from being handed more than the authoritative effective FPS (see
    /// `FrameRateLimiter`). A frame the limit turns away must not count as an
    /// enc↓/net↓ backpressure drop (that mislabels normal rate limiting as a
    /// stalled pipeline) or arm the drop-replay timer. It is held instead,
    /// and goes out if nothing newer does (see `FrameAdmission`).
    private func offerLatestFrame(_ pixelBuffer: CVPixelBuffer, pts: CMTime, generation: UInt64, source: FrameSource,
                                  origin: DiagnosticsSubmitOrigin = .live) {
        let now = ProcessInfo.processInfo.systemUptime
        let held = HeldFrame(pts: pts, generation: generation, source: source)
        // A display frame that waited in ScreenCaptureKit's queue behind a busy
        // encoder: a newer one is already captured (see `FrameAdmission`).
        // Only a new frame is asked: its retry comes back as `.heldRetry`, so
        // it always goes out. No admission counter: none was asked, and encoder
        // busy is a share of admitted frames. "Source age at encoder submit"
        // shows the effect.
        if source == .display, origin == .live,
           frameAdmission.isLate(captureAge: Self.captureAge(pts: pts, hostNow: CMClockGetTime(CMClockGetHostTimeClock()))),
           case .hold(let retryAt) = frameAdmission.late(now: now) {
            return holdLatestFrame(held, retryAt: retryAt, now: now)
        }
        if case .hold(let retryAt) = frameAdmission.offer(now: now) {
            noteAdmissionDiagnostics(.heldByRateLimit)
            return holdLatestFrame(held, retryAt: retryAt, now: now)
        }
        noteAdmissionDiagnostics(.admittedLive)
        cancelHeldFrame()
        #if DEBUG
        debugAdmittedWindow += 1
        #endif
        if shouldDropFrame(reason: "pending_encode") {  // encoder busy
            noteAdmissionDiagnostics(.heldEncoderBusy)
            // The next captured frame would take its place, but there may be
            // none: this one may be the last change on screen.
            if case .hold(let retryAt) = frameAdmission.encoderBusy(now: now) {
                holdLatestFrame(held, retryAt: retryAt, now: now)
            }
            return
        }
        if shouldDropFrame(reason: "pending_sends") {  // TCP send queue full; the drop replay retries
            noteAdmissionDiagnostics(.droppedPendingSends)
            return
        }
        encode(pixelBuffer, pts: pts, generation: generation, connectionGeneration: activeConnectionGeneration,
               origin: source == .workspace && origin == .live ? .workspace : origin)
    }

    /// `queue` only. Diagnostics: one admission outcome.
    private func noteAdmissionDiagnostics(_ counter: DiagnosticsCounter) {
        guard diagnostics.isEnabled else { return }
        diagnostics.increment(counter, at: StreamDiagnosticsClock.nowMs())
    }

    /// `queue` only, diagnostics on, display capture: one ScreenCaptureKit
    /// callback's status (idle frames carry no pixels, so this runs first).
    private func recordCaptureDiagnostics(_ sampleBuffer: CMSampleBuffer) {
        var status = DiagnosticsCaptureStatus.other
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int, let frameStatus = SCFrameStatus(rawValue: raw) {
            switch frameStatus {
            case .complete: status = CMSampleBufferGetImageBuffer(sampleBuffer) != nil ? .complete : .other
            case .idle: status = .idle
            default: status = .other
            }
        }
        diagnostics.recordCapture(status, at: StreamDiagnosticsClock.nowMs())
    }

    /// `queue` only, diagnostics on: one encoder submission.
    private func recordSubmitDiagnostics(pts: CMTime, origin: DiagnosticsSubmitOrigin, generation: UInt64, at nowMs: Double) {
        diagnostics.noteGeneration(generation, at: nowMs)
        let sourcePTS = Self.diagnosticsSourcePTS(origin: origin, windowMode: mode == .window,
                                                  lastCapturePTS: diagnosticsLastCapturePTS, livePTS: pts.seconds)
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let validPTS = sourcePTS.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        diagnostics.recordSubmit(
            origin: origin,
            sourceKey: validPTS.map { Int64(($0 * 1_000_000).rounded()) },
            sourceAgeMs: validPTS.map { (hostNow - $0) * 1000 },
            pendingEncodes: pipelineState.pendingEncodesNow,
            at: nowMs)
    }

    /// Pure: the capture PTS of a submission's pixels, for duplicate and
    /// source-age accounting; nil = unknown. Window view never has one (its
    /// frames are composed and stamped at composition), so a replay there is
    /// never matched against a stale display-capture timestamp.
    static func diagnosticsSourcePTS(origin: DiagnosticsSubmitOrigin, windowMode: Bool,
                                     lastCapturePTS: Double?, livePTS: Double?) -> Double? {
        guard !windowMode else { return nil }
        switch origin {
        case .workspace: return nil   // stamped at composition; see the compose counters
        case .dropReplay, .reconnectReplay, .stillRefinement: return lastCapturePTS
        case .live, .heldRetry: return livePTS
        }
    }

    /// Pure: how long ago a frame stamped `pts` was captured, in seconds, or
    /// nil when either time is not a number. ScreenCaptureKit stamps frames on
    /// the host time clock; `FrameAdmission.isLate` rejects anything that
    /// isn't plausibly a queue wait.
    static func captureAge(pts: CMTime, hostNow: CMTime) -> TimeInterval? {
        guard pts.isNumeric, hostNow.isNumeric else { return nil }
        return CMTimeSubtract(hostNow, pts).seconds
    }

    /// `queue` only. Keeps `frame` as the one to send if nothing newer goes
    /// out, and arms its retry unless one is armed already.
    private func holdLatestFrame(_ frame: HeldFrame, retryAt: TimeInterval?, now: TimeInterval) {
        heldFrame = frame
        guard let retryAt else { return }
        heldFrameTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + max(retryAt - now, 0), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.retryHeldFrame() }
        timer.resume()
        heldFrameTimer = timer
    }

    /// `queue` only. Nothing newer went out since the frame was held: the
    /// picture stopped changing. Offers it again through its source's gates.
    private func retryHeldFrame() {
        heldFrameTimer = nil
        let held = heldFrame
        heldFrame = nil
        guard frameAdmission.retryFired(), let held, let pixelBuffer = lastPixelBuffer, !stopped,
              transportController.isReady, videoEnabled, sessionAuthorization.isAdmitted else { return }
        switch held.source {
        case .display:
            guard mode != .window, !PrivacyShieldWindows.isUnlocking else { return }
        case .workspace:
            guard mode == .window, workspaceEngine != nil, captureOwnership.liveStream != nil,
                  captureStateSnapshot().phase == .running else { return }
        }
        noteAdmissionDiagnostics(.heldRetryFired)
        offerLatestFrame(pixelBuffer, pts: held.pts, generation: held.generation, source: held.source, origin: .heldRetry)
    }

    /// `queue` only. The latest frame went out, or nothing may go out any
    /// more: nothing is held and no retry is armed.
    private func cancelHeldFrame() {
        frameAdmission.clearHold()
        heldFrame = nil
        heldFrameTimer?.cancel()
        heldFrameTimer = nil
    }

    private func isPipelineBackedUp() -> Bool {
        pipelineState.isBackedUp()
    }

    /// Schedule (or reset) a one-shot replay of `lastPixelBuffer` after drops.
    private func scheduleDropReplayTimer() {
        dropReplayTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(30))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.dropReplayTimer = nil
            self.replayLastFrameAfterDrop()
        }
        timer.resume()
        dropReplayTimer = timer
    }

    private func cancelDropReplayTimer() {
        dropReplayTimer?.cancel()
        dropReplayTimer = nil
    }

    /// Settings ▸ Streaming ▸ Experimental changed: applies to this stream
    /// at once, with no restart. Turning an experiment off stops it here.
    func applyExperimentalStreaming(_ settings: ExperimentalStreamingSettings) {
        let selfBox = self.selfBox
        queue.async {
            guard let self = selfBox.currentOnQueue(), !self.stopped else { return }
            let refinementTurnedOn = settings.stillScreenRefinement && !self.experimental.stillScreenRefinement
            self.experimental = settings
            if settings.remoteKeepWarm { self.armKeepWarm() } else { self.parkKeepWarm() }
            if !settings.stillScreenRefinement {
                self.cancelStillScreenRefinement()
            } else if refinementTurnedOn, self.lastPixelBuffer != nil {
                // A still screen sends no new frame: start from the one shown now.
                self.armStillScreenRefinement()
            }
        }
    }

    /// `queue` only. Whether Sharpen Still Screens may run on this stream now.
    private var stillScreenRefinementAvailable: Bool {
        StillScreenRefinement.isAvailable(
            enabled: experimental.stillScreenRefinement, windowMode: mode == .window,
            hardwareEncoder: videoEncoder.usesHardwareEncoder, savingData: adaptive.appliedDataPolicy == .saver,
            targetBitrate: adaptive.encoderBitrate(today: quality.bitrate))
    }

    /// `queue` only. A frame was captured (or replayed after a reconnect):
    /// refinement restarts once the screen is still.
    private func armStillScreenRefinement() {
        guard experimental.stillScreenRefinement else { return }
        stillRefinementGeneration = captureGenerationNow
        stillRefinement.interval = 1.0 / Double(stillRefinementFPS.withLock { $0 })
        scheduleStillScreenRefinement(at: stillRefinement.frameCaptured(at: ProcessInfo.processInfo.systemUptime))
    }

    /// `queue` only. One timer, rescheduled rather than recreated: frames
    /// arrive at up to 120 Hz.
    private func scheduleStillScreenRefinement(at uptime: TimeInterval) {
        let timer: DispatchSourceTimer
        if let existing = stillRefinementTimer {
            timer = existing
        } else {
            timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.stillScreenRefinementFired() }
            timer.resume()
            stillRefinementTimer = timer
        }
        let delay = max(0, uptime - ProcessInfo.processInfo.systemUptime)
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(2))
    }

    private func cancelStillScreenRefinement() {
        stillRefinement.reset()
        stillRefinementTimer?.cancel()
        stillRefinementTimer = nil
    }

    /// Keep Remote Connections Ready's message: a `pong` without `t` and `mt`.
    /// Every shipped receiver drops it before reading anything (PROTOCOL.md 6.2).
    static let keepWarmMessage = #"{"type":"pong"}"#

    /// `queue` only. Starts the keep-warm timer when it can do anything: on,
    /// through the integrated Tailscale node, on a path slow enough to need
    /// it. The next video frame re-arms it after it parks.
    private func armKeepWarm() {
        guard keepWarmTimer == nil, experimental.remoteKeepWarm, dialThroughTailnetNode,
              let due = keepWarm.nextDue(lastWrite: lastWriteUptime.withLock { $0 }) else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.keepWarmFired() }
        timer.resume()
        keepWarmTimer = timer
        // From the last write, not from now: armed by a receipt, a round trip after the frame.
        scheduleKeepWarm(at: due)
    }

    /// `queue` only.
    private func scheduleKeepWarm(at uptime: TimeInterval) {
        guard let timer = keepWarmTimer else { return }
        let delay = max(0, uptime - ProcessInfo.processInfo.systemUptime)
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(5))
        keepWarmDueAt = uptime
    }

    /// `queue` only. Stops the timer until the next write (or setting change)
    /// arms it again; the round trip estimate is kept.
    private func parkKeepWarm() {
        keepWarmTimer?.cancel()
        keepWarmTimer = nil
        keepWarmDueAt = nil
    }

    /// `queue` only. A video receipt measured the path. The first frame on a
    /// connection goes out before any round trip is known: once one shows a
    /// slow path, keep-warm starts without waiting for another frame (a
    /// still screen may send none).
    private func keepWarmLearnedRoundTrip(_ seconds: TimeInterval) {
        keepWarm.noteRoundTrip(seconds)
        guard experimental.remoteKeepWarm else { return }
        guard keepWarmTimer != nil else { return armKeepWarm() }
        // A shorter interval brings the next message forward.
        if let due = keepWarm.nextDue(lastWrite: lastWriteUptime.withLock { $0 }), let current = keepWarmDueAt,
           due < current {
            scheduleKeepWarm(at: due)
        }
    }

    /// `queue` only. A media frame is going out: keep-warm waits from now,
    /// and a video frame starts it again after it parked.
    private func noteMediaWritten(kind: String) {
        let writtenAt = ProcessInfo.processInfo.systemUptime
        lastWriteUptime.withLock { $0 = writtenAt }
        guard kind == "video" else { return }
        // Only video re-arms a parked keep-warm: steady sound would re-arm it 50 times a second.
        if keepWarmTimer == nil, experimental.remoteKeepWarm { armKeepWarm() }
    }

    /// `queue` only.
    private func keepWarmFired() {
        guard !stopped, experimental.remoteKeepWarm, dialThroughTailnetNode, transportController.isReady,
              sessionAuthorization.isAdmitted else {
            parkKeepWarm()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        switch keepWarm.step(now: now, lastWrite: lastWriteUptime.withLock { $0 }) {
        case .stop:
            parkKeepWarm()
        case .wait(let until):
            scheduleKeepWarm(at: until)
        case .send(let next):
            // Not through `sendJSONFrame`: this write must not count as the
            // connection's own traffic, or it would never go idle.
            #if DEBUG
            sentControlObserverForTesting?(Self.keepWarmMessage)
            #endif
            transportController.sendFromAnyContext(
                channel: .control, content: QUICFrameAssembler.frame(Data(Self.keepWarmMessage.utf8))) { _ in }
            scheduleKeepWarm(at: next)
        }
    }

    /// `queue` only. Re-encodes the last frame through the same path as the
    /// drop replay, and only where a live frame could go out now: capture
    /// running, from the capture it was armed in (not after a pause or a
    /// capture restart).
    private func stillScreenRefinementFired() {
        guard !stopped, stillScreenRefinementAvailable, stillRefinementGeneration == captureGenerationNow,
              captureStateSnapshot().phase == .running,
              transportController.isReady, videoEnabled, sessionAuthorization.isAdmitted,
              !PrivacyShieldWindows.isUnlocking, let pixelBuffer = lastPixelBuffer else {
            stillRefinement.reset()
            return
        }
        // The frame rate may have changed (and the encoder with it) since the frame was captured.
        stillRefinement.interval = 1.0 / Double(stillRefinementFPS.withLock { $0 })
        let now = ProcessInfo.processInfo.systemUptime
        // Stricter than live frames: never spend the delivery window's probe on a re-encode.
        if pipelineState.isBackedUpForOptionalFrame() {
            if let due = stillRefinement.deferred(at: now) { scheduleStillScreenRefinement(at: due) }
            return
        }
        switch stillRefinement.fire(at: now) {
        case .idle:
            return
        case .wait(let until):
            scheduleStillScreenRefinement(at: until)
        case .encode(let next):
            // Host-clock PTS, as the drop and reconnect replays use: the gap since the last frame
            // is what gives the re-encode its bit budget.
            encode(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()), generation: stillRefinementGeneration,
                   connectionGeneration: activeConnectionGeneration, origin: .stillRefinement)
            if let next { scheduleStillScreenRefinement(at: next) }
        }
    }

    /// Re-encode the most recent pixel buffer once backpressure clears.
    private func replayLastFrameAfterDrop() {
        guard !stopped, transportController.isReady, let pixelBuffer = lastPixelBuffer else { return }
        if isPipelineBackedUp() {
            scheduleDropReplayTimer()
            return
        }
        encode(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()),
               generation: captureGenerationNow, connectionGeneration: activeConnectionGeneration, origin: .dropReplay)
    }

    /// Drop when encode or send pipeline is busy.
    /// Pre-encode drops are invisible to the decoder — the H.264 reference
    /// chain stays intact, so the next frame can be a normal P-frame (n → n+2).
    /// Do NOT force keyframes here; that causes IDR pulsing / blockiness.
    private func shouldDropFrame(reason: String) -> Bool {
        guard pipelineState.admitFrame(reason: reason) else { return false }
        // Only arm the replay for genuine network backpressure. With
        // `maxPendingEncodes` now a real (>1) pipeline and the
        // FrameRateLimiter already gating admission upstream, an
        // encoder-busy drop here is usually followed by the next
        // rate-eligible frame once a slot frees. Replaying it too would
        // bypass the limiter and inject an extra, arbitrarily-timed frame
        // outside its cadence; if no frame follows, `offerLatestFrame`
        // holds this one and sends it through the limiter instead.
        // A send-queue drop is different: TCP backpressure on a real link
        // can outlast a frame interval, so proactively retrying once it
        // clears (rather than waiting on the limiter's next tick) still
        // earns its keep recovering from genuine LAN stalls.
        if reason == "pending_sends" {
            scheduleDropReplayTimer()
        }
        return true
    }

    private func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, generation: UInt64, connectionGeneration: UInt64,
                        origin: DiagnosticsSubmitOrigin = .live) {
        // Every video path (capture, drop replay, the reconnect replay)
        // funnels through here: nothing is encoded for a connection that is
        // not admitted, and a pending keyframe request stays pending for it.
        guard generation == captureGenerationNow, videoEncoder.isActive,
              sessionAuthorization.mayEmitMedia(on: connectionGeneration) else { return }
        // Diagnostics (#123): measured here, locally; the wire `cap` below is
        // untouched. Note `cap` is stamped now, at submission — not at capture.
        let diagnostics = self.diagnostics
        let diagnosticsOn = diagnostics.isEnabled
        let diagnosticsSubmitMs = diagnosticsOn ? StreamDiagnosticsClock.nowMs() : 0
        if diagnosticsOn {
            recordSubmitDiagnostics(pts: pts, origin: origin, generation: generation, at: diagnosticsSubmitMs)
            // Colour metadata (#241), read-only, once per generation / pixel format.
            diagnostics.sampleColourSubmitted(pixelBuffer, windowComposite: mode == .window, generation: generation)
        }
        let encodeSignpost = StreamDiagnosticsSignposts.begin("Encode", enabled: diagnosticsOn)
        // Adaptive Automatic (#123 A1): the encode latency the controller's
        // headroom check uses. Measured only while the controller runs.
        let adaptiveSubmitNs = adaptiveMeasuresEncodeLatency ? DispatchTime.now().uptimeNanoseconds : 0
        pipelineState.incrementPendingEncodes()
        let capturedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Latched here, on `queue`, and handed to the encoder as an immutable
        // per-submission decision: `needsKeyframe` is streaming/recovery
        // POLICY (reconnect, codec/FPS change, capture restart, recovery, an
        // explicit phone "kf" request), not encoder mechanism, so it stays
        // owned by this class.
        let forceKeyframe = needsKeyframeState.withLock { pending in
            defer { pending = false }
            return pending
        }
        // The completion below runs on VideoToolbox's own callback thread,
        // not `queue` ("sender.video"), so it must not capture non-Sendable
        // `self` directly. Everything it needs off-queue is either an
        // immutable value captured here, or `pipelineState` — the existing
        // `@unchecked Sendable` owner of this pipeline's cross-thread
        // counters/generation state. `selfBox` is resolved only from inside
        // the nested `queue.async` blocks below, which already run on
        // `sender.video` — matching `MacSenderSelfBox.currentOnQueue()`'s
        // documented precondition — for the two operations
        // (`recoverFromEncoderFailureStreak`, `sendFramed`) that genuinely
        // need live `MacSender` state.
        let pipelineState = self.pipelineState
        let queue = self.queue
        let selfBox = self.selfBox
        let startTraceLock = self.startTraceLock
        let encoderPTS = stillRefinementTimestamps.encoderTimestamp(for: pts, refinement: origin == .stillRefinement)
        let submitStatus = videoEncoder.submit(
            pixelBuffer, pts: encoderPTS, forceKeyframe: forceKeyframe
        ) { status, buffer, sessionCodec in
            defer {
                if adaptiveSubmitNs != 0, status == noErr, buffer != nil {
                    let ns = DispatchTime.now().uptimeNanoseconds &- adaptiveSubmitNs
                    pipelineState.decrementPendingEncodes(adaptiveEncodeLatencyMs: Double(ns) / 1_000_000)
                } else {
                    pipelineState.decrementPendingEncodes()
                }
            }
            defer { StreamDiagnosticsSignposts.end("Encode", encodeSignpost) }
            func noteOutput(_ outcome: StreamDiagnosticsRecorder.EncodeOutcome, bytes: Int = 0, keyframe: Bool = false) {
                guard diagnosticsOn else { return }
                let now = StreamDiagnosticsClock.nowMs()
                diagnostics.recordEncodeOutput(durationMs: now - diagnosticsSubmitMs, bytes: bytes, keyframe: keyframe,
                                               outcome: outcome, at: now)
            }
            guard status == noErr, let buffer else {
                noteOutput(.failed)
                // A session rejecting every frame looks healthy in all other
                // counters — the receiver just stays black. Don't be silent.
                let (logAction, shouldAttemptRecovery) = pipelineState.recordEncodeOutputFailure(
                    status, at: ProcessInfo.processInfo.systemUptime, generation: generation
                )
                MacSender.handleEncodeOutputFailureLogAction(logAction, queue: queue, pipelineState: pipelineState)
                if pipelineState.wakeCaptureAwaitingEncodedFrameGeneration == generation {
                    pipelineState.wakeCaptureAwaitingEncodedFrameGeneration = nil
                    Log.info("wakeCapture: encoderRejectedFirstFrame error=\(status)")
                }
                if shouldAttemptRecovery {
                    queue.async { selfBox.currentOnQueue()?.recoverFromEncoderFailureStreak(generation: generation) }
                }
                return
            }
            pipelineState.recordEncodeSuccess(generation: generation)
            #if DEBUG
            pipelineState.incrementDebugVTCompletedWindow()
            #endif
            guard generation == pipelineState.captureGenerationNow else { return noteOutput(.stale) }
            if pipelineState.wakeCaptureAwaitingEncodedFrameGeneration == generation {
                pipelineState.wakeCaptureAwaitingEncodedFrameGeneration = nil
                Log.info("wakeCapture: firstEncodedFrame")
                Log.info("wakeCapture: ready")
            }
            #if DEBUG
            // BLACK-VIDEO forensics (encoder stage): proves VideoToolbox is
            // actually emitting non-trivial output — and whether it's the
            // keyframe/parameter-set-bearing packet a dimension change
            // needs — for the first few encoded frames of every generation.
            startTraceLock.withLock { $0 }?.markOnce("firstFrameEncoded")
            let encodeLogNumber = pipelineState.nextDebugEncodeLogNumber(generation: generation)
            if let encodeLogNumber {
                let dims = CMSampleBufferGetFormatDescription(buffer).map { CMVideoFormatDescriptionGetDimensions($0) }
                Log.info("extendDebug: encoder output gen=\(generation) #\(encodeLogNumber) "
                    + "dims=\(dims.map { "\($0.width)x\($0.height)" } ?? "?") "
                    + "bytes=\(CMSampleBufferGetTotalSampleSize(buffer)) keyframe=\(MacSender.isKeyframe(buffer))")
            }
            #endif
            // STALE OUTPUT. `sessionCodec` is nil once the compression
            // session that encoded this frame has been retired — which can
            // happen without `captureGeneration` moving at all, because the
            // live-FPS-change, Video-On and encoder-failure-streak recovery
            // paths all recreate the session in place. Such a frame belongs
            // to a dead reference chain, and packaging it would use the NEW
            // session's codec to read the OLD session's parameter sets
            // (`CodecSelectionPolicy` can flip H.264/HEVC on an FPS change
            // alone). It is a genuine encode success — counted above — but
            // it must never be published as if the current session made it.
            guard let sessionCodec else { return noteOutput(.stale) }
            let keyframe = MacSender.isKeyframe(buffer)
            let sndMs = Int64(Date().timeIntervalSince1970 * 1000)
            let telemetry = Data("{\"cap\":\(capturedAtMs),\"snd\":\(sndMs)}".utf8)
            guard let packaged = MacSender.package(buffer, codec: sessionCodec, keyframe: keyframe, prefix: telemetry)
            else { return noteOutput(.failed) }
            noteOutput(.sent, bytes: packaged.annexBByteCount, keyframe: keyframe)
            // Colour metadata (#241), read-only: keyframes only, once per generation / format description.
            if diagnosticsOn, keyframe, let fmt = CMSampleBufferGetFormatDescription(buffer) {
                diagnostics.sampleColourEncoderOutput(fmt, generation: generation)
            }
            let wireFrame = packaged.wireFrame
            // The encode above ran asynchronously on VideoToolbox's own
            // callback thread. `activeConnectionGeneration` and `connection`
            // are `queue`-confined, so hop back before touching either — and
            // re-check both the capture AND connection generation there: a
            // live-migrate/reconnect (which bumps `activeConnectionGeneration`
            // via `becomeReady` without rebuilding capture) can complete this
            // encode after the old connection is gone, and this frame must
            // not be delivered onto the new one.
            queue.async {
                guard let self = selfBox.currentOnQueue(),
                      generation == self.captureGenerationNow,
                      connectionGeneration == self.activeConnectionGeneration else { return }
                // Locked: only the lock screen view's own frames (encoded after it began, keyframe first).
                let lockScreenFrame = !self.privacyGate.allowsContent && self.lockScreenLive
                    && self.lockScreenFrames.accepts(encodedAtMs: capturedAtMs, keyframe: keyframe)
                self.sendWireFrame(wireFrame, lockScreenFrame: lockScreenFrame, videoStamp: sndMs)
            }
        }
        if submitStatus == noErr {
            // Encode submission commits this frame to the pipeline; stale in-flight
            // encodes started before a drop won't reach here again, so cancel replay.
            cancelDropReplayTimer()
            // Every encode is of the newest frame, so nothing older stays held.
            cancelHeldFrame()
            #if DEBUG
            pipelineState.incrementDebugVTSubmitted()
            #endif
        } else {
            // A dead encoder session keeps failing, and this runs per frame, so
            // an unthrottled line here is ~60/sec for as long as the problem
            // lasts. Report at most once a second and carry the count: the
            // status code is the diagnosis, the rate is just a number.
            if diagnosticsOn {
                let now = StreamDiagnosticsClock.nowMs()
                diagnostics.recordEncodeOutput(durationMs: nil, bytes: 0, keyframe: false, outcome: .failed, at: now)
            }
            let (logAction, shouldAttemptRecovery) = pipelineState.recordEncodeSubmitFailure(
                submitStatus, at: ProcessInfo.processInfo.systemUptime, generation: generation
            )
            handleEncodeFailureLogAction(logAction)
            if shouldAttemptRecovery {
                queue.async { selfBox.currentOnQueue()?.recoverFromEncoderFailureStreak(generation: generation) }
            }
        }
    }

    private func handleEncodeFailureLogAction(_ action: ThrottledLogPolicy<OSStatus>.Action) {
        switch action {
        case .report(let report):
            Self.reportEncodeFailures(report)
        case .schedule(let delay):
            // `pipelineState` is the existing Sendable owner of this policy
            // (see MacSenderPipelineState) — captured weakly here instead of
            // `self` so the closure needs no MacSenderSelfBox resolution and
            // still no-ops once nothing else keeps the sender alive.
            queue.asyncAfter(deadline: .now() + delay) { [weak pipelineState] in
                guard let report = pipelineState?.flushEncodeSubmitFailureLog(
                    at: ProcessInfo.processInfo.systemUptime
                ) else { return }
                Self.reportEncodeFailures(report)
            }
        case .none:
            break
        }
    }

    private static func reportEncodeFailures(_ report: ThrottledLogPolicy<OSStatus>.Report) {
        Log.info("VTCompressionSessionEncodeFrame failed: \(report.detail) (\(report.count) since last report)")
    }

    private static func handleEncodeOutputFailureLogAction(
        _ action: ThrottledLogPolicy<OSStatus>.Action, queue: DispatchQueue, pipelineState: MacSenderPipelineState
    ) {
        switch action {
        case .report(let report):
            Self.reportEncodeOutputFailures(report)
        case .schedule(let delay):
            queue.asyncAfter(deadline: .now() + delay) { [weak pipelineState] in
                guard let report = pipelineState?.flushEncodeOutputFailureLog(
                    at: ProcessInfo.processInfo.systemUptime
                ) else { return }
                Self.reportEncodeOutputFailures(report)
            }
        case .none:
            break
        }
    }

    private static func reportEncodeOutputFailures(_ report: ThrottledLogPolicy<OSStatus>.Report) {
        // VideoToolbox can reject a frame with noErr + a nil buffer (e.g.
        // above the H.264 level pixel-rate ceiling) — call that case out.
        let cause = report.detail == noErr ? "nil buffer despite noErr" : "status \(report.detail)"
        Log.info("encoder output rejected: \(cause) (\(report.count) since last report)")
    }

    // Runs on `queue`, where the policy and the control connection both live.
    private func handleUnparseableControlLogAction(_ action: ThrottledLogPolicy<Int>.Action) {
        switch action {
        case .report(let report):
            reportUnparseableControl(report)
        case .schedule(let delay):
            let selfBox = self.selfBox
            queue.asyncAfter(deadline: .now() + delay) {
                selfBox.currentOnQueue()?.flushUnparseableControlLog()
            }
        case .none:
            break
        }
    }

    private func flushUnparseableControlLog() {
        if let report = unparseableControlLogPolicy.flush(at: ProcessInfo.processInfo.systemUptime) {
            reportUnparseableControl(report)
        }
    }

    private func reportUnparseableControl(_ report: ThrottledLogPolicy<Int>.Report) {
        Log.info("unparseable control message (\(report.detail) bytes, \(report.count) since last report)")
    }

    // MARK: - H.264 -> Annex B

    #if DEBUG
    /// BLACK-VIDEO forensics: a cheap, sparse-sampled average luma over a
    /// pixel buffer — never a full-frame scan — to answer "is this frame
    /// actually black?" without the cost/privacy weight of dumping frame
    /// data. Handles the two formats this pipeline ever produces (420v
    /// biplanar, the encoder's native input, and BGRA behind the `-pixfmt`
    /// debug switch); returns `nil` for anything else rather than guessing.
    static func debugAverageLuma(_ pixelBuffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        var sum = 0.0
        var count = 0
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            guard width > 0, height > 0 else { return nil }
            let buf = base.assumingMemoryBound(to: UInt8.self)
            let stepX = max(width / 32, 1), stepY = max(height / 32, 1)
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    sum += Double(buf[y * stride + x])
                    count += 1
                    x += stepX
                }
                y += stepY
            }
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            guard width > 0, height > 0 else { return nil }
            let buf = base.assumingMemoryBound(to: UInt8.self)
            let stepX = max(width / 32, 1), stepY = max(height / 32, 1)
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let o = y * stride + x * 4
                    sum += 0.114 * Double(buf[o]) + 0.587 * Double(buf[o + 1]) + 0.299 * Double(buf[o + 2])
                    count += 1
                    x += stepX
                }
                y += stepY
            }
        default:
            return nil
        }
        guard count > 0 else { return nil }
        return sum / Double(count)
    }
    #endif

    /// `codec` is the codec the compression session that produced `sample`
    /// was configured for — passed in rather than read from `activeCodec`,
    /// which is `queue`-confined while this runs on VideoToolbox's output
    /// thread, and which by then may already describe a newer session.
    ///
    /// The whole wire frame (length prefix, `prefix`, the sample in Annex B) in one buffer
    /// (`EncodedVideoFramePackager`). The sample's bytes are read in place when its block buffer is
    /// contiguous; otherwise they are copied out first (reading `totalLength` bytes from the first
    /// segment's pointer, as this did before, would run past that segment).
    static func package(_ sample: CMSampleBuffer, codec: StreamCodec, keyframe: Bool,
                                prefix: Data) -> EncodedVideoFramePackager.Packaged? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var len = 0, total = 0
        var ptr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0,
                lengthAtOffsetOut: &len, totalLengthOut: &total,
                dataPointerOut: &ptr) == noErr, let ptr else { return nil }

        // On keyframes, the codec's parameter sets (they live in the format
        // description) go first: SPS/PPS for H.264, VPS/SPS/PPS for HEVC.
        // Deliberately codec-specific APIs, not shared logic — HEVC's
        // parameter sets are a different count and a different NAL-type
        // space (32/33/34) than H.264's (7/8), and the SUBMITTING session's
        // codec is the authoritative, non-heuristic source of which one this
        // sample is. The pointers stay valid while `sample` holds the description.
        var parameterSets: [UnsafeRawBufferPointer] = []
        if keyframe, let fmt = CMSampleBufferGetFormatDescription(sample) {
            // CoreMedia reports the ACTUAL parameter-set count on
            // `parameterSetCountOut` from the very same call used to fetch
            // each set — query it once at index 0 rather than hardcoding
            // VPS+SPS+PPS=3 / SPS+PPS=2, which assumes VideoToolbox never
            // produces more (or fewer) sets than the common case. Falls
            // back to that historical assumption only if the probe itself
            // fails to report a sane count (e.g. index 0 fetch fails),
            // never silently drops below it.
            var probePtr: UnsafePointer<UInt8>?
            var probeLen = 0
            var reportedCount = 0
            let probeStatus: OSStatus = codec == .hevc
                ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    fmt, parameterSetIndex: 0, parameterSetPointerOut: &probePtr,
                    parameterSetSizeOut: &probeLen, parameterSetCountOut: &reportedCount, nalUnitHeaderLengthOut: nil)
                : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    fmt, parameterSetIndex: 0, parameterSetPointerOut: &probePtr,
                    parameterSetSizeOut: &probeLen, parameterSetCountOut: &reportedCount, nalUnitHeaderLengthOut: nil)
            let parameterSetCount = (probeStatus == noErr && reportedCount > 0)
                ? reportedCount : (codec == .hevc ? 3 : 2)   // HEVC: VPS,SPS,PPS. H.264: SPS,PPS.
            for i in 0..<parameterSetCount {
                var psPtr: UnsafePointer<UInt8>?
                var psLen = 0
                let status: OSStatus
                if codec == .hevc {
                    status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        fmt, parameterSetIndex: i,
                        parameterSetPointerOut: &psPtr,
                        parameterSetSizeOut: &psLen,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                } else {
                    status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        fmt, parameterSetIndex: i,
                        parameterSetPointerOut: &psPtr,
                        parameterSetSizeOut: &psLen,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                }
                if status == noErr, let psPtr {
                    parameterSets.append(UnsafeRawBufferPointer(start: psPtr, count: psLen))
                }
            }
        }
        // The sample is AVCC (4-byte length-prefixed NAL units); the packager writes start codes.
        if len >= total {
            return EncodedVideoFramePackager.package(prefix: prefix, parameterSets: parameterSets,
                                                     avcc: UnsafeRawBufferPointer(start: ptr, count: total))
        }
        var contiguous = [UInt8](repeating: 0, count: total)
        let copied = contiguous.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: $0.baseAddress!)
        }
        guard copied == noErr else { return nil }
        return contiguous.withUnsafeBytes {
            EncodedVideoFramePackager.package(prefix: prefix, parameterSets: parameterSets, avcc: $0)
        }
    }

    private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
              let dict = (arr as? [[CFString: Any]])?.first else { return true }
        return !(dict[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
    }

    // MARK: - Wire framing: [4-byte big-endian length][payload]

    /// The sender's reply to an accepted application hello, sent on every hello (new connection
    /// or re-hello): its identity and version, the invitation, and the state messages the
    /// receiver must never infer. `newConnection`: any input grant belonged to the previous
    /// connection. `queue` only. MacTests/AndroidReceiverCompatibilityTests replays what this
    /// sends to the released Android receiver.
    private func replyToHello(_ info: PhoneInfo, newConnection: Bool) {
        // Version handshake (issue #132). Reply with our identity, and
        // if the receiver is below the version we support, tell it to
        // update. Both are additive: older receivers ignore unknown
        // message types. Sending on every hello is idempotent — the
        // phone dedupes by content.
        sendWelcome()
        sendSessionInviteIfSupported(info)
        if newConnection {
            // Any grant belonged to the previous connection; tell
            // this one input is off until it asks again.
            sendAllowInputState()
        }
        sendStreamingProfileState()
        sendStreamingPriorityState()
        sendWakeInfo()
        sendDisplayModeState()
        sendMaxFPSState()
        // Re-confirm whatever codec is ALREADY active (`activeCodec`,
        // last set by `setupEncoder`) on every hello — same
        // re-sent-on-every-hello pattern as the state messages
        // above, and internally gated on `info.codecs != nil`
        // exactly like `setupEncoder`'s own call. Deliberately NOT a
        // fresh `selectCodec`/Auto recomputation: a reconnect or
        // route migration (new TCP connection, no dimension/FPS
        // change) never re-runs `setupEncoder`, so the encoder
        // simply keeps running whatever codec it already had — but
        // the RECEIVER's own `receivedStreamCodec` only lives in
        // that StreamReceiver instance's memory, defaulting back to
        // `.h264` if the receiver app/process restarted while the
        // Mac's encoder stayed on HEVC. Without this resend, the
        // receiver would misclassify the next HEVC keyframe's
        // VPS/SPS/PPS using H.264's `&0x1F` NAL-type space.
        //
        // Unless this hello no longer offers HEVC (a reconnect can
        // land on an H.264-only build of the receiver): then the
        // live encoder is rebuilt for the codec this hello allows,
        // and that rebuild announces it.
        if activeCodec == .hevc, !info.receiverSupportsHEVC,
           captureOwnership.liveStream != nil {
            Log.info("receiver no longer offers HEVC — re-selecting the codec for the live stream")
            applyEffectiveFPSChange(rebuildEncoder: true)
        } else {
            sendStreamCodecState()
        }
        if info.protocolVersion >= WireProtocol.mirrorDisplayWireVersion {
            sendMirrorDisplayState()
        }
        if info.protocolVersion >= WireProtocol.videoControlWireVersion {
            applyVideoEnabled(desiredVideoEnabled)
        } else {
            applyVideoEnabled(true)
        }
        // Audio has no legacy fallback (like keyboard, unlike
        // pointer/pencil): below `audioWireVersion` it just stays
        // off, and the receiver never sends `audioRequest` to ask.
        sendAudioState()
        if info.protocolVersion < WireProtocol.minSupportedPeer {
            Log.info("receiver protocol \(info.protocolVersion) below supported \(WireProtocol.minSupportedPeer) — requesting update")
            sendUpdateRequired(kind: info.kind)
        }
    }

    /// Control messages on the video channel (pong etc.) — framed JSON without
    /// start codes; the receiver routes payloads starting with '{'.
    // MARK: - Version handshake (issue #132)

    /// Identify ourselves to the receiver: our protocol version and the oldest
    /// receiver version we still support.
    private func sendWelcome() {
        var welcome: [String: Any] = ["type": WireMessage.welcome, "pv": WireProtocol.version,
                                      "min": WireProtocol.minSupportedPeer]
        // The device shows whether this Mac's screens are covered while it's connected.
        welcome["privacyShield"] = PrivacyShieldPolicy.isOn(remote: isRemoteSession)
        // Paired devices show who uses this Mac (welcome only goes over the authenticated session).
        if let user = PairedMacUserName.outgoing() { welcome["user"] = user }
        if let welcomed = onWelcomed { Task { @MainActor in welcomed() } }
        welcome.merge(QUICPeerCapability.advertisedFields(quicAvailable: QUICRuntimeAvailability.isAvailable)) { $1 }
        let windowStreaming = WindowStreamingPolicy.isAllowed()
        welcome["features"] = Self.welcomeFeatures(windowStreamingAllowed: windowStreaming)
        if windowStreaming {
            welcome["workspaceFeatures"] = [
                TrackpadStagePeekWire.welcomeFeature, TrackpadStagePeekWire.textOnlyFeature,
                WorkspaceExtendedDisplayWire.feature, WorkspaceTrackpadWire.feature,
            ]
        }
        sendJSONObject(welcome)
        // Connected while locked (Wake & Connect, a reconnect): said at once, before anything else.
        if !privacyGate.allowsContent { sendLockState() }
    }

    /// `welcome.features`: what this Mac offers beyond its `pv`. A receiver
    /// reads a bounded prefix. Keep existing features in the same prefix for older clients. Window-mode features,
    /// Fill/Restore on Mac (`windowFrame`) among them, only while Window mode is allowed.
    static func welcomeFeatures(windowStreamingAllowed: Bool) -> [String] {
        var features = [TextCaretWire.welcomeFeature, RemoteFilesWire.welcomeFeature, ClipboardWire.welcomeFeature, LockMacWire.welcomeFeature]
        if windowStreamingAllowed {
            features.insert(WindowWorkspaceWire.welcomeFeature, at: 0)
            features.append(AppMenuWire.welcomeFeature)
            features.append(WindowCloseWire.welcomeFeature)
            features.append(WindowWorkspaceWire.floatFeature)
            features.append(WindowWorkspaceWire.floatLiftFeature)
            features.append(WindowFrameWire.welcomeFeature)
            // Display arrangement edits the catalog's `displays`, so it comes with browsing.
            // The overview's display actions (Identify, Move Cursor Here) come with it: one entry,
            // since a receiver reads at most 16.
            features.append(DisplayArrangeWire.welcomeFeature)
            features.append(WindowWorkspaceWire.overviewPaneFeature)
        }
        features.append(RemoteEndpointsWire.welcomeFeature)
        features.append(ExactKeyModifiersWire.welcomeFeature)
        features.append(MacLockWire.welcomeFeature)
        features.append(LockScreenWire.welcomeFeature)
        if windowStreamingAllowed { features.append(WindowWorkspaceWire.restoreOffscreenFeature) }
        features.append(TrackpadLayoutWire.welcomeFeature)
        features.append(WireMessage.scrollAtCursor)
        features.append(WireMessage.preserveCaptureMode)
        return features
    }

    private func sendStreamingProfileState() {
        sendJSONFrame(StreamingProfileStateUpdate(
            profile: streamingProfile, mode: reportedStreamingMode,
            customFrameRate: reportedCustomFrameRate).wireJSON)
    }

    /// Re-reports the streaming settings this session runs with, after the
    /// Mac declined or didn't need to apply a receiver's request: the
    /// receiver's picker returns to what is actually in effect, without
    /// rebuilding anyone's stream (issue #142).
    func resendStreamingSettingsState() {
        let selfBox = self.selfBox
        queue.async {
            guard let sender = selfBox.currentOnQueue(), sender.lastHello != nil else { return }
            sender.sendStreamingProfileState()
            sender.sendStreamingPriorityState()
        }
    }

    private func sendStreamingPriorityState() {
        sendJSONFrame("{\"type\":\"\(WireMessage.streamingPriorityState)\",\"priority\":\"\(streamingPriority.rawValue)\"}")
    }

    /// Best-effort LAN wake hint (Remote Wake-on-LAN foundation): this Mac's
    /// own MAC/interface/broadcast, self-labeled with our own install ID so
    /// the receiver can key its local `WakeMetadataStore` cache. Additive
    /// and non-authoritative like `sendWelcome` — an older receiver ignores
    /// unknown message types, and the label is never used for trust.
    private func sendWakeInfo() {
        guard let metadata = WakeInspector.currentInterfaceWakeMetadata(),
              let peerID = TrustStore.shared.installID() else { return }
        var dict: [String: Any] = [
            "type": WireMessage.wakeInfo,
            "peer": peerID,
            "mac": metadata.macAddress,
            "interface": metadata.interfaceName,
        ]
        if let ipv4 = metadata.ipv4 { dict["ipv4"] = ipv4 }
        if let subnet = metadata.subnetMask { dict["subnet"] = subnet }
        if let broadcast = metadata.broadcastAddress { dict["broadcast"] = broadcast }
        sendJSONObject(dict)
    }

    /// Reports the canonical Mirror capture-source selection (this session's
    /// own `mirrorDisplayUUID`, resolved the same nil-means-Auto way
    /// `startMirrorCaptureUsingPreference` does) plus the Mac's current
    /// display inventory. Mirror-only — Extend always uses MEOW's own
    /// virtual display, so there is nothing to report there. Async because
    /// `SCShareableContent` is: hops back onto `queue` before touching any
    /// sender state or sending, exactly like `runWakeCaptureRecovery` does.
    private func sendMirrorDisplayState() {
        // This Mac's display list is for an admitted session only; it is
        // (re)sent on admission (`connectionAdmitted`).
        guard mode == .mirror, sessionAuthorization.isAdmitted else { return }
        let selfBox = self.selfBox
        Task {
            guard selfBox.resolve() != nil else { return }
            let candidates = await MirrorDisplayCandidate.listCandidates()
            selfBox.resolve()?.queue.async {
                guard let self = selfBox.currentOnQueue(), self.mode == .mirror, !self.stopped,
                      self.sessionAuthorization.isAdmitted else { return }
                let displays = candidates.compactMap { candidate -> [String: Any]? in
                    guard let uuid = candidate.persistentID else { return nil }
                    return [
                        "uuid": uuid, "name": candidate.name, "isMain": candidate.isMain,
                        "displayID": Int(candidate.displayID),
                        "logicalWidth": Int(candidate.logicalSize.width),
                        "logicalHeight": Int(candidate.logicalSize.height),
                        "pixelWidth": Int(candidate.pixelSize.width),
                        "pixelHeight": Int(candidate.pixelSize.height),
                        "likelyVirtual": candidate.likelyVirtual,
                    ]
                }
                var dict: [String: Any] = [
                    "type": WireMessage.mirrorDisplayState, "displays": displays,
                ]
                if let mirrorDisplayUUID = self.mirrorDisplayUUID { dict["selectedUUID"] = mirrorDisplayUUID }
                self.sendJSONObject(dict)
            }
        }
    }

    /// A display attaching/detaching must refresh what a connected
    /// receiver's Manual picker offers — `didChangeScreenParametersNotification`
    /// is the same signal `PowerLifecycleLogger` already logs (DEBUG-only,
    /// observation only) for display-topology changes; this reacts to it in
    /// every build, but only ever to re-report the inventory, never to touch
    /// capture itself.
    private func startMirrorDisplayTopologyObserver() {
        guard mirrorDisplayTopologyObserver == nil else { return }
        let queue = self.queue
        let selfBox = self.selfBox
        mirrorDisplayTopologyObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            queue.async {
                guard let self = selfBox.currentOnQueue() else { return }
                self.sendMirrorDisplayState()
                self.topologyChanged(reason: "didChangeScreenParameters")
                // The overview's arrangement follows the Mac's (a no-op unless browsing).
                self.windowBrowser?.displaysChanged()
            }
        }
    }

    /// Ask the receiver to update (built via JSONSerialization because the
    /// message text is user-facing prose). Dormant while minSupportedPeer is
    /// 1, but the copy must fit the platform the day a floor is raised: a
    /// Mac receiver updates via Sparkle or the GitHub repo and an Android
    /// receiver from Google Play, neither from the App Store
    /// (`ReceiverUpdatePlatform`).
    private func sendUpdateRequired(kind: String) {
        let dict = ReceiverUpdatePlatform.updateRequiredMessage(receiverKind: kind)
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           let json = String(data: data, encoding: .utf8) {
            sendJSONFrame(json)
        }
    }

    private func sendJSONObject(_ object: [String: Any], channel: TransportChannel = .control) {
        // Locked: window lists, titles, stills, icons, Files, Clipboard and menus stay on the Mac.
        guard LockedContentPolicy.allows(type: object["type"] as? String, privacy: privacyGate.state) else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        guard data.count >= ControlChunkWire.threshold else {
            guard let json = String(data: data, encoding: .utf8) else { return }
            return sendJSONFrame(json, channel: channel)
        }
        // Too long for one control frame (PROTOCOL.md 4): every receiver would drop it. Sent in
        // parts to a receiver that reassembles them (6.14). Only previews, stills and backdrops
        // get this big, and they are all sent from `queue`, where `lastHello` lives.
        let type = object["type"] as? String ?? "?"
        guard lastHello?.supportsControlChunks == true,
              let parts = ControlChunkWire.split(data, id: nextControlChunkID()) else {
            Log.info("control: \(type) of \(data.count) bytes not sent (receiver can't take it in parts)")
            return
        }
        for part in parts {
            guard let partData = try? JSONSerialization.data(withJSONObject: part),
                  let json = String(data: partData, encoding: .utf8) else { return }
            sendJSONFrame(json, channel: channel)
        }
    }

    /// `queue` only.
    private var controlChunkID = 0
    private func nextControlChunkID() -> Int {
        controlChunkID = controlChunkID >= 1_000_000_000 ? 1 : controlChunkID + 1
        return controlChunkID
    }

    /// CR2 fix: unlike `sendFramed` below (verified — every call site already
    /// runs on `queue`), this is reached from callers that do NOT run on
    /// `queue`, notably ScreenCaptureKit's async setup chain (`start()` →
    /// `startCapture` → `setupEncoder` → `sendStreamCodecState`) and the
    /// main-thread cursor-sprite poll. `sendFromAnyContext` hops onto
    /// `queue` itself when needed instead of this method touching
    /// `currentConnection`/`isReady` directly — see its doc comment.
    private func sendJSONFrame(_ json: String, channel: TransportChannel = .control) {
        #if DEBUG
        sentControlObserverForTesting?(json)
        #endif
        lastWriteUptime.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        let frame = QUICFrameAssembler.frame(Data(json.utf8))
        transportController.sendFromAnyContext(channel: channel, content: frame) { _ in }
    }

    /// `kind` is DEBUG-only telemetry (never sent on the wire): identifies
    /// which media this write carried, so a slow completion can be
    /// attributed to "audio queued behind a video write already in
    /// flight" (TCP head-of-line blocking — PROTOCOL.md 5A implementer
    /// note) rather than guessed at. Video/audio share this single framed
    /// TCP/TLS stream by design (no separate UDP/second connection); this
    /// only measures that choice, it doesn't change it.
    /// CR2 audit: unlike `sendJSONFrame`, every call site of `sendFramed`
    /// (video encode completion, audio/PCM config+packet sends) already runs
    /// inside a `queue.async`/on-queue callback, so reading `currentConnection`/
    /// `isReady` directly here is safe — no change needed.
    private func sendFramed(_ payload: Data, kind: String = "video", lockScreenFrame: Bool = false) {
        sendWireFrame(QUICFrameAssembler.frame(payload), kind: kind, lockScreenFrame: lockScreenFrame)
    }

    /// `frame` is already framed (its 4-byte length prefix included): `QUICFrameAssembler.frame`,
    /// or `EncodedVideoFramePackager` for video, which builds it without copying the frame again.
    /// `videoStamp`: the frame's `snd` stamp, for the receiver's receipt (`VideoDeliveryWindow`).
    private func sendWireFrame(_ frame: Data, kind: String = "video", lockScreenFrame: Bool = false,
                               videoStamp: Int64? = nil) {
        // Last line for every media frame, video and audio alike: only the
        // live admitted connection receives any.
        guard transportController.currentConnection != nil, transportController.isReady,
              sessionAuthorization.isAdmitted else { return }
        // Locked: no picture or sound leaves, including a frame captured or queued just before;
        // only the lock screen view's video, which the encoder output vetted (`LockScreenFrameGate`).
        guard privacyGate.allowsContent
              || (kind == "video" && lockScreenFrame && lockScreenLive) else { return }
        noteMediaWritten(kind: kind)
        // Media rides its own channel: over QUIC, Video and Audio are
        // independent streams, and the in-flight accounting is per channel
        // (video backpressure never gates audio) and per transport epoch (a
        // completion from a retired connection never touches the new one's
        // counters).
        let channel: TransportChannel = kind == "audio" ? .audio : .video
        let frameByteCount = frame.count
        let (pendingSendsAfterIncrement, sendEpoch) = pipelineState.beginMediaSend(
            channel: channel, videoStamp: channel == .video ? videoStamp : nil)
        let diagnostics = self.diagnostics
        let diagnosticsOn = channel == .video && diagnostics.isEnabled
        let diagnosticsSendStartMs = diagnosticsOn ? StreamDiagnosticsClock.nowMs() : 0
        if diagnosticsOn {
            diagnostics.observeGauge(.pendingSends, Double(pendingSendsAfterIncrement), at: diagnosticsSendStartMs)
        }
        let sendSignpost = StreamDiagnosticsSignposts.begin("Send", enabled: diagnosticsOn)
        #if DEBUG
        let queuedAt = Date()
        let queuedByteCount = frame.count
        debugSendsStartedWindow += 1
        if channel == .video {
            debugPeakPendingSends = max(debugPeakPendingSends, pendingSendsAfterIncrement)
        }
        #endif
        let selfBox = self.selfBox
        #if DEBUG
        let protocolLabel = transportController.activeNetworkProtocol?.rawValue ?? "none"
        #endif
        let handed = transportController.send(channel: channel, content: frame) { error in
            guard let self = selfBox.currentOnQueue() else { return }
            // A retired transport's late completion is ignored wholesale.
            guard self.pipelineState.completeMediaSend(channel: channel, epoch: sendEpoch) else { return }
            StreamDiagnosticsSignposts.end("Send", sendSignpost)
            if diagnosticsOn {
                let now = StreamDiagnosticsClock.nowMs()
                diagnostics.recordSendCompletion(durationMs: now - diagnosticsSendStartMs, bytes: frameByteCount,
                                                 error: error != nil, at: now)
            }
            self.lastSendCompletionAt = Date()
            self.sendStallReported = false
            if let error {
                Log.info("send error: \(error)")
                return
            }
            self.framesSent += 1
            self.bytesSent += frameByteCount
            if channel == .video {
                self.adaptive.noteVideoSent(bytes: frameByteCount, now: ProcessInfo.processInfo.systemUptime)
            }
            #if DEBUG
            self.debugSendsCompletedWindow += 1
            if kind == "audio" {
                let writeMs = Date().timeIntervalSince(queuedAt) * 1000
                self.debugAudioSendTimingsMs.append(writeMs)
                // A normal LAN write completes in low single-digit ms; a
                // multi-KB video keyframe already in flight ahead of this
                // small audio packet is the primary suspect for anything
                // much slower — this is evidence-gathering, not a fix.
                if writeMs > 15 {
                    Log.info("audioTrace: \(protocolLabel) write latency \(String(format: "%.1f", writeMs))ms bytes=\(queuedByteCount) pendingSends=\(self.pipelineState.pendingSendsNow) lastVideoBytes=\(self.lastVideoFrameByteCount)")
                }
            } else {
                self.lastVideoFrameByteCount = queuedByteCount
                self.debugSendTimingsMs.append(Date().timeIntervalSince(queuedAt) * 1000)
            }
            #endif
            // Report stats roughly once a second.
            let elapsed = Date().timeIntervalSince(self.statsWindowStart)
            if elapsed >= 1.0 {
                let mbps = Double(self.bytesSent) * 8 / elapsed / 1_000_000
                let frames = self.framesSent
                self.bytesSent = 0
                self.statsWindowStart = Date()
                let videoActive = self.videoEnabled
                let audioActive = self.audioEnabled
                let width = self.capturePixelsWide
                let height = self.capturePixelsHigh
                let fps = self.captureTargetFPS
                let statsSink = self.statusSink
                Task { @MainActor in
                    statsSink.publishStats(frames: frames, mbps: mbps)
                    statsSink.publishMediaState(videoActive: videoActive, audioActive: audioActive,
                                                 width: width, height: height, fps: fps)
                }
                #if DEBUG
                let vtWindow = self.pipelineState.drainDebugVTWindow()
                let sendTimings = self.debugSendTimingsMs.sorted()
                let sendP50 = sendTimings.isEmpty ? 0 : sendTimings[sendTimings.count / 2]
                let sendP95 = sendTimings.isEmpty ? 0 :
                    sendTimings[min(sendTimings.count - 1, Int(Double(sendTimings.count) * 0.95))]
                let sendMax = sendTimings.last ?? 0
                let audioTimings = self.debugAudioSendTimingsMs.sorted()
                let audioP50 = audioTimings.isEmpty ? 0 : audioTimings[audioTimings.count / 2]
                let audioP95 = audioTimings.isEmpty ? 0 :
                    audioTimings[min(audioTimings.count - 1, Int(Double(audioTimings.count) * 0.95))]
                let audioMax = audioTimings.last ?? 0
                Log.info("senderPipeline: sck=\(self.debugSCKWindow) admit=\(self.debugAdmittedWindow) "
                    + "vtSub=\(vtWindow.submitted) vtOK=\(vtWindow.completed) "
                    + "encDrop=\(self.pipelineState.dropsEncThisWindow) netDrop=\(self.pipelineState.dropsNetThisWindow) "
                    + "pending=\(self.pipelineState.pendingSendsNow) peakPending=\(self.debugPeakPendingSends) "
                    + "sendStart=\(self.debugSendsStartedWindow) sendOK=\(self.debugSendsCompletedWindow) "
                    + "sendMs(p50=\(String(format: "%.1f", sendP50)) p95=\(String(format: "%.1f", sendP95)) max=\(String(format: "%.1f", sendMax))) "
                    + "audioMs(p50=\(String(format: "%.1f", audioP50)) p95=\(String(format: "%.1f", audioP95)) max=\(String(format: "%.1f", audioMax))) "
                    + "pendingAudio=\(self.pipelineState.pendingAudioSendsNow) "
                    + "protocol=\(protocolLabel) route=\(self.transportController.route?.rawValue ?? "none") "
                    + "frames=\(frames) mbps=\(String(format: "%.2f", mbps))"
                    + Self.deliveryLogSuffix(self.pipelineState))
                self.debugSCKWindow = 0
                self.debugAdmittedWindow = 0
                self.debugSendsStartedWindow = 0
                self.debugSendsCompletedWindow = 0
                self.debugPeakPendingSends = self.pipelineState.pendingSendsNow
                self.debugSendTimingsMs.removeAll(keepingCapacity: true)
                self.debugAudioSendTimingsMs.removeAll(keepingCapacity: true)
                #endif
            }
        }
        if !handed {
            // Nothing was queued (e.g. a QUIC media stream is gone): release
            // the in-flight slot taken above instead of leaking it.
            pipelineState.completeMediaSend(channel: channel, epoch: sendEpoch)
        }
    }

    // MARK: - Helpers

    private func status(_ text: String) async {
        let sink = statusSink
        await MainActor.run { sink.publishStatus(text) }
    }

    /// Invalidate the retired ScreenCaptureKit/VideoToolbox callbacks before
    /// changing the display or encoder they feed.
    ///
    /// Deliberately does NOT touch `captureDisplayID`: that field has its own
    /// single lifecycle rule (set once in `startCapture`, right after a
    /// target display is confirmed; cleared explicitly wherever capture
    /// genuinely stops with no immediate restart — `stop()`, a failed
    /// `startCapture`, `pauseDisplay()`). This function runs on every
    /// rebuild — including mid-`startCapture`, before the new display is
    /// fully live — so it must never clear state describing the CURRENT
    /// capture attempt's target; doing so previously left `captureDisplayID`
    /// at 0 for the entire lifetime of every capture session, silently
    /// gating cursor position/image polling (`pollCursorPosition`/
    /// `pollCursorImage` both guard on `captureDisplayID != 0`) even while
    /// capture was healthy and streaming.
    private func invalidateCapturePipeline(discardingLastFrame: Bool = false) {
        pipelineState.bumpCaptureGeneration()
        if discardingLastFrame {
            lastPixelBuffer = nil
            diagnosticsLastCapturePTS = nil
            lastCaptureAt = .distantPast
        }
    }
}

// MARK: - MacSenderTransportController delegate (Phase 1 of MT-C1)
//
// Every method here runs synchronously on `queue`, called directly from
// `transportController` (never hopped) — see MacSenderTransportController.swift.
// This is the ONLY place `MacSender` is reached from transport-owned code:
// `transportController` never captures `self` (MacSender) in any closure it
// installs, only `weak var delegate: MacSenderTransportDelegate?`.
extension MacSender: MacSenderTransportDelegate {
    /// The non-transport bookkeeping `becomeReady` used to perform inline,
    /// at the exact point the controller flips `isReady` true and before it
    /// installs the viability/path handlers or begins receiving — same
    /// relative ordering the pre-Phase-1 code had.
    func transportSessionBecameReady(on connection: NWConnection) {
        activeConnectionGeneration = authenticatedSession.beginTransport()
        // The owner's Remote Finder approval belonged to the old connection.
        fileBrowser?.stop()
        fileBrowser = nil
        // A new connection starts unverified and unadmitted, whichever path
        // replaced the old one (redial, `switchTransport`, or the transport
        // controller's own migration) — see `SenderSessionAuthorization`.
        connectionAuthorityEnded(dropped: sessionAuthorization.transportBegan(generation: activeConnectionGeneration))
        // Nothing sent on the old transport will be receipted on this one, whichever path replaced it.
        pipelineState.resetDeliveryWindow()
        Log.info("sessionDebug: generation=\(activeConnectionGeneration)")
        Log.info("sessionDebug: tlsReady")
        Log.info("connectDebug: tlsReady peer=\(endpointName)")
        Log.info("connectDebug: authenticated peer=\(endpointName) generation=\(activeConnectionGeneration)")
        Log.info("connectDebug: connected peer=\(endpointName)")
        let networkProtocol: NetworkTransportProtocol? = {
            if case .usb = transport { return nil }
            return transportController.activeNetworkProtocol
        }()
        dialingProtocol = networkProtocol
        Log.info("connectDebug: protocol=\(networkProtocol?.rawValue ?? "usb") peer=\(endpointName)")
        let protocolSink = statusSink
        Task { @MainActor in protocolSink.publishNetworkProtocol(networkProtocol) }
        cursorSeq = 0   // per-session; the receiver rewound its floor with the connection
        consecutiveRefusals = 0
        redialAttempts = 0
        disconnectedSince = nil
        needsKeyframe = true   // new peer needs SPS/PPS + IDR
        // Keep cached pixels: ScreenCaptureKit stays quiet on a static
        // display, and the watchdog needs them to force the reconnect IDR.
        cancelDropReplayTimer()
        cancelStillScreenRefinement()
        // A new connection may take another path: its round trip is learned again.
        parkKeepWarm()
        keepWarm.reset()
        // A reconnect can recreate the phone's video view with no cursor
        // sprite; the sprite is otherwise only sent on shape change, so the
        // cursor would stay invisible until the user hovers something that
        // changes it. Reset the dedup state to re-send sprite + position to
        // the fresh peer — the cursor analogue of forcing a keyframe.
        resetCursorEcho()
        lastReceived = Date()  // fresh grace period for the watchdog
        lastSendCompletionAt = Date()   // fresh grace period for the outbound-stall watchdog
        sendStallReported = false
        // A reconnect is also a fresh audio generation — see the FORENSIC
        // FIX note this carried before Phase 1.
        if audioEnabled {
            beginAudioGeneration()
        }
    }

    func transportShouldBeginReceiving(on connection: NWConnection) {
        receiveControl(on: connection)
    }

    func transportPathChanged(_ route: ConnectionRoute?) {
        // The controller already classifies/logs/publishes the route change
        // itself; nothing else currently needs the effect.
    }

    func transportSessionInvalidated(reason: String) {
        invalidateApplicationSession(reason: reason)
    }

    func transportLinkDied(_ detail: String) {
        linkDied(detail)
    }

    func transportCancelActiveInput() {
        inputInjector?.cancelActiveInput()
    }

    func transportPeerDeviceKind() -> String? {
        lastHello?.device
    }

    func transportDialingContext() -> (transport: SenderTransport, peerAddrs: [String]) {
        (transport, peerAddrs)
    }

    /// The receiver is this Mac's gateway (it shares its Personal Hotspot
    /// with the Mac). QUIC to a hotspot host handshakes and then stops
    /// delivering data, so Auto moves the session to secure TCP right after
    /// hello through the ordinary hot transport swap (input cancelled,
    /// re-authentication, re-admission). Explicit QUIC is left alone.
    private func moveOffQUICBecauseReceiverHostsNetwork() {
        guard case .tcp(let endpoint, let tls) = transport,
              protocolSelector.receiverHostsNetwork(preference: networkPreference, current: .quic) else { return }
        QUICCooldownStore.shared.start(peerID: tls.peerID, routeKind: NetworkRouteKind(endpoint: endpoint))
        Log.info("quic: \(endpointName) hosts this Mac's network (Personal Hotspot) — moving to secure TCP")
        switchTransport(to: transport)
    }

    func transportCableUpgradeAllowed() -> Bool {
        networkPreference != .quic
    }

    /// The Auto/TCP/QUIC consequence of a failed QUIC dial or live session
    /// (see `TransportProtocolSelector.quicFailed`): retry QUIC, fall back to
    /// secure TCP (Auto + ordinary reachability failure only, with a
    /// cooldown), or stop on a security/protocol failure — never a silent
    /// downgrade.
    func transportQUICFailed(_ failure: QUICTransportFailure) {
        guard !stopped, case .tcp(let endpoint, let tls) = transport else { return }
        let action = protocolSelector.quicFailed(failure.failureClass, preference: networkPreference,
                                                 established: failure.established, liveAge: failure.liveAge)
        Log.info("quic: policy class=\(failure.failureClass.rawValue) established=\(failure.established)"
            + " preference=\(networkPreference.rawValue) action=\(action)")
        switch action {
        case .stop(.security) where quicDialUsedDiscoveryHint && !failure.established:
            // A spoofed or stale discovery record answered: drop the hint and dial again, which
            // derives the endpoint from the TCP service (still the same pinned mutual TLS). No
            // trust failure and no "Forget" prompt for what the network claimed.
            QUICDiscoveryHintStore.shared.remove(peerID: tls.peerID)
            // Auto then uses secure TCP for the cooldown, so a record that keeps reappearing
            // can't loop the dial (explicit QUIC ignores the cooldown and uses the derived endpoint).
            QUICCooldownStore.shared.start(peerID: tls.peerID, routeKind: NetworkRouteKind(endpoint: endpoint))
            quicDialUsedDiscoveryHint = false
            Log.info("SECURITY: the QUIC discovery hint for \(endpointName) answered with another identity; hint dropped")
            invalidateApplicationSession(reason: "quicHintMismatch")
            scheduleReconnect()
        case .stop(.security):
            invalidateApplicationSession(reason: "certificateRejected")
            reportTrustFailure()
        case .stop:
            reportQUICProtocolFailure(detail: failure.detail)
        case .fallbackToTCP:
            QUICCooldownStore.shared.start(peerID: tls.peerID, routeKind: NetworkRouteKind(endpoint: endpoint))
            Log.info("quic: unreachable for \(endpointName) — secure TCP for the rest of this session"
                + " (QUIC cooldown \(Int(QUICCooldownStore.defaultDuration / 60))min)")
            invalidateApplicationSession(reason: "quicUnreachable")
            scheduleReconnect()
        case .retryQUIC:
            invalidateApplicationSession(reason: "quicFailed")
            if case .posix(let code)? = failure.error, code == .ECONNREFUSED { dialRefused() }
            if networkPreference == .quic {
                let sink = statusSink
                let text = "Waiting for \(endpointName) over QUIC…"
                Task { @MainActor in sink.publishStatus(text) }
            }
            scheduleReconnect()
        }
    }
}

// MARK: - Window mode (WindowWorkspaceEngine)

/// A composited workspace frame crossing from the engine's queue to ours.
private struct WorkspaceFrameBox: @unchecked Sendable { let buffer: CVPixelBuffer }
/// A JSON control message crossing queues (plain property-list values).
private struct WorkspaceMessageBox: @unchecked Sendable { let value: [String: Any] }

extension MacSender {
    /// The canvas Window mode composites into: the receiver's panel at this
    /// Mac's quality setting, inside its decode ceiling, even dimensions.
    private func windowCanvasSize(for info: PhoneInfo) -> (Int, Int) {
        let (maxWide, maxHigh) = CodecDecodeCeiling.applicable(
            codec: .h264, legacyMaxEncodeWide: info.maxEncodeWide, legacyMaxEncodeHigh: info.maxEncodeHigh)
        let canvas = PeerDisplayBounds.windowCanvas(
            pixelsWide: info.pixelsWide, pixelsHigh: info.pixelsHigh, scale: quality.scale,
            maxWide: maxWide, maxHigh: maxHigh)
        return (canvas.width, canvas.height)
    }

    /// Window mode start: the workspace engine plus a tiny display stream
    /// that keeps Mac audio and the capture lifecycle. Works on a headless
    /// Mac too, as long as macOS has some display (even a virtual one)
    /// holding the windows; it never creates one.
    func startWindowWorkspace(info: PhoneInfo, sessionGeneration: UInt64) async throws {
        // From before the first display probe until this start is over, the
        // carrier is this start's to build (see `topologyChanged`), and the
        // hold is released on every exit, including a throw from the
        // readiness wait.
        let selfBox = self.selfBox
        try await DisplayReadinessWait.whileAwaitingDisplay(
            begin: { try await self.onQueue { sender in sender.windowStartAwaitingDisplay = true } },
            end: {
                self.queue.async {
                    guard let sender = selfBox.currentOnQueue() else { return }
                    sender.windowStartAwaitingDisplay = false
                    // The start may have ended without a carrier (its connection was replaced
                    // past the readiness wait): the reconcile it deferred runs now. It does
                    // nothing when the start built one.
                    if sender.readmissionReconcileDeferred {
                        sender.readmissionReconcileDeferred = false
                        sender.reconcileCaptureAfterReadmission()
                    }
                }
            },
            body: { try await self.startWindowWorkspaceHoldingCarrier(info: info, sessionGeneration: sessionGeneration) })
    }

    /// A real error, not a cancellation: the start failure path stops the
    /// sender, where a cancellation is read as a user stop and would leave a
    /// running Window sender with no workspace engine.
    private static func windowSessionChangedError() -> NSError {
        NSError(domain: "MacSender", code: 22, userInfo: [
            NSLocalizedDescriptionKey: "the connection kept changing while Window mode waited for a display"])
    }

    private func startWindowWorkspaceHoldingCarrier(info startInfo: PhoneInfo,
                                                    sessionGeneration startGeneration: UInt64) async throws {
        var info = startInfo
        var sessionGeneration = startGeneration
        let contentClock = ContinuousClock.now
        let content = try await ShareableContent.content()
        Self.logStartupStep("windowModeContent", since: contentClock)
        var found = Self.windowCarrier(in: content.displays)
        var follows = 0
        while found == nil {
            do {
                found = try await awaitWindowCarrierReadiness(sessionGeneration: sessionGeneration)
                break
            } catch is CancellationError {
                // Stopped, or the generation was superseded mid-wait. A
                // superseded session is followed to its next admitted
                // connection (as startup does); anything else must not leave
                // a running sender with no workspace engine.
                switch DisplayReadinessWait.afterCancelledWait(stopped: stopped, follows: follows) {
                case .endQuietly:
                    throw CancellationError()
                case .follow:
                    follows += 1
                    Log.info("displayDebug: windowReadiness generation=\(sessionGeneration) superseded — following the session")
                    do {
                        let (admitted, generation) = try await awaitAdmittedConnection()
                        info = admitted.info
                        sessionGeneration = generation
                    } catch is CancellationError {
                        guard !stopped else { throw CancellationError() }
                        throw Self.windowSessionChangedError()
                    }
                case .fail:
                    throw Self.windowSessionChangedError()
                }
            }
        }
        guard let carrier = found else {
            await status("Window mode needs a desktop on this Mac. Connect in Extend instead.")
            throw NSError(domain: "MacSender", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "no display is available for Window mode"])
        }
        let (canvasW, canvasH) = windowCanvasSize(for: info)
        let hostID = TrustStore.shared.installID() ?? "mac"
        try await onQueue { sender in
            let fps = sender.todayEffectiveFPS(width: canvasW, height: canvasH).fps
            sender.installWorkspaceEngine(hostID: hostID, canvas: CGSize(width: canvasW, height: canvasH), fps: fps)
        }
        try await startCapture(display: carrier, pixelsWide: canvasW, pixelsHigh: canvasH,
                               sessionGeneration: sessionGeneration)
        Log.info("workspace: Window mode started canvas=\(canvasW)x\(canvasH) carrier=\(carrier.displayID)")
    }

    /// The display Window mode's carrier stream captures: the main display,
    /// else any display macOS lists.
    private static func windowCarrier(in displays: [SCDisplay]) -> SCDisplay? {
        let main = CGMainDisplayID()
        return displays.first(where: { $0.displayID == main }) ?? displays.first
    }

    /// Window mode found no display to carry its stream at admission (#255).
    /// A Mac reached while its displays sleep (a dark wake keeps the network
    /// up) lists none, and failing there ended every Wake & Connect and
    /// reconnect until someone woke the Mac by hand. Same answer as Mirror's
    /// `awaitMirrorDisplayReadiness`: ask macOS once to wake its displays
    /// (one public user-activity call, for this admitted session only) and
    /// give them the same bounded grace to be listed. Nil when none appears,
    /// which keeps today's failure. Not reached when a display is listed, so
    /// it adds no wait then. Wake recovery is Mirror-only, so nothing else
    /// starts a capture for this session meanwhile. Only a session the user
    /// asked for may wake the Mac (`StartWakePolicy`); any other does not, and
    /// stays pending while the displays sleep instead of failing with code 21.
    private func awaitWindowCarrierReadiness(sessionGeneration: UInt64) async throws -> SCDisplay? {
        let grace = MirrorUnavailableOfferPolicy.readinessGrace
        let start = ContinuousClock.now
        let mayWake = try await startMayWake(sessionGeneration: sessionGeneration)
        Log.info("displayDebug: windowReadiness no display listed yet — waiting up to \(Int(grace))s "
            + (mayWake ? "" : "without waking the Mac (not requested by the user)"))
        let polls = DisplayReadinessWait.polls(grace: grace, interval: 0.5)
        let probe = { () async -> SCDisplay? in
            // A failed listing while displays come up is "not yet".
            guard let content = try? await ShareableContent.content() else { return nil }
            return Self.windowCarrier(in: content.displays)
        }
        let pause = { try await Task.sleep(for: .milliseconds(500)) }
        let stillWanted = { !self.stopped && self.authenticatedSession.isLive(generation: sessionGeneration) }
        var carrier = try await DisplayReadinessWait.firstAvailable(
            polls: polls,
            wake: {
                guard mayWake else { return }
                let promotion = InteractiveWakePromotion.promote(reason: "MEOW Window Mode Display")
                Log.info("displayDebug: windowReadiness promoteResult=\(promotion.result)")
            },
            probe: probe, pause: pause, stillWanted: stillWanted)
        // A session that may not wake the Mac stays pending while its displays sleep: the user's
        // Wake Mac, or macOS waking by itself, makes one listed and this start builds the carrier
        // (a wake rebuild is left to it, `windowStartAwaitingDisplay`).
        while carrier == nil {
            let asleep = try await onQueue { sender in sender.currentDisplaysAsleep() }
            guard StartWakePolicy.keepsWaitingAfterGrace(mayWake: mayWake, displaysAsleep: asleep) else { break }
            carrier = try await DisplayReadinessWait.firstAvailable(
                polls: polls, wake: {}, probe: probe, pause: pause, stillWanted: stillWanted)
        }
        if carrier != nil {
            Log.info("displayDebug: windowReadiness display ready after \(ContinuousClock.now - start)")
        } else {
            Log.info("displayDebug: windowReadiness no display after \(Int(grace))s")
        }
        return carrier
    }

    /// Capture recovery in Window mode: restart the carrier display stream.
    func reattachWindowCarrier() async throws {
        guard let info = lastHello else { throw CancellationError() }
        let content = try await ShareableContent.content()
        guard let carrier = Self.windowCarrier(in: content.displays) else {
            throw NSError(domain: "MacSender", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "no display is available for Window mode"])
        }
        let (w, h) = windowCanvasSize(for: info)
        try await startCapture(display: carrier, pixelsWide: w, pixelsHigh: h)
    }

    /// `queue` only.
    private func installWorkspaceEngine(hostID: String, canvas: CGSize, fps: Int) {
        stopWorkspaceEngine()
        let engine = WindowWorkspaceEngine(hostID: hostID, canvas: canvas, fps: fps, browser: ensureWindowBrowser(),
                                           allowFloats: lastHello?.supportsWindowFloats == true,
                                           diagnostics: diagnostics)
        let selfBox = self.selfBox
        let queue = self.queue
        // Only the CURRENT engine may reach this session: a stopped one's late
        // frames or messages (a thumbnail batch mid-loop) are dropped.
        engine.deliverFrame = { [weak engine] buffer in
            let box = WorkspaceFrameBox(buffer: buffer)
            queue.async {
                guard let sender = selfBox.currentOnQueue(), let engine, sender.workspaceEngine === engine else { return }
                sender.deliverWorkspaceFrame(box.buffer)
            }
        }
        engine.sendMessage = { [weak engine] message in
            let box = WorkspaceMessageBox(value: message)
            queue.async {
                guard let sender = selfBox.currentOnQueue(), let engine, sender.workspaceEngine === engine,
                      sender.sessionAuthorization.isAdmitted else { return }
                sender.sendJSONObject(box.value)
            }
        }
        engine.releaseHeldInput = {
            queue.async { selfBox.currentOnQueue()?.inputInjector?.cancelActiveInput() }
        }
        engine.onAudioSources = { [weak engine] sources in
            queue.async {
                guard let sender = selfBox.currentOnQueue(), let engine, sender.workspaceEngine === engine else { return }
                sender.applyWindowAudio(sources)
            }
        }
        engine.setPointerDriven(lastHello?.inputMode == "trackpad")   // PointerInputMode.trackpad
        workspaceEngine = engine
        // Input is mapped per tile to the window under it; the display id is
        // only the fallback for releases.
        inputInjector = makeInputInjector(displayID: CGMainDisplayID())
        inputInjector?.setTargetMapper(engine)
        engine.start()
    }

    /// `queue` only. One Remote Finder per connection; its replies pass the admission gate.
    private func ensureFileBrowser() -> RemoteFileBrowser {
        if let fileBrowser { return fileBrowser }
        let browser = RemoteFileBrowser()
        #if DEBUG
        if let override = remoteFileRootsForTesting {
            browser.roots = { override.roots }
            browser.home = override.home
        }
        #endif
        let selfBox = self.selfBox
        let queue = self.queue
        let generation = activeConnectionGeneration
        browser.sendMessage = { [weak browser] message in
            let box = WorkspaceMessageBox(value: message)
            queue.async {
                guard let sender = selfBox.currentOnQueue(), let browser, sender.fileBrowser === browser,
                      sender.sessionAuthorization.isAdmitted else { return }
                sender.sendJSONObject(box.value)
            }
        }
        browser.askConsent = { capabilities in
            Task { @MainActor in selfBox.resolve()?.onFilesConsentRequest?(generation, capabilities) }
        }
        // The device's stored policy, read on every request: an owner's change applies at once.
        if let peerID = lastHello?.id {
            browser.livePolicy = { FilesDevicePolicyStore.policy(peerID: peerID) }
        }
        fileBrowser = browser
        return browser
    }

    /// `queue` only. This session's display arrangement service: the live Quartz configurator,
    /// timers on `queue`, and the Mac owner's prompt through the controller
    /// (`onDisplayArrangeConfirm`; without one every request is denied, never applied).
    private func ensureDisplayArrangement() -> DisplayArrangementService {
        if let displayArrangement { return displayArrangement }
        let ownerID = ObjectIdentifier(self)
        let selfBox = self.selfBox
        let queue = self.queue
        let confirmer = ClosureDisplayArrangementConfirmer(
            present: { request, decide in
                Task { @MainActor in
                    guard let present = selfBox.resolve()?.onDisplayArrangeConfirm else { return decide(.unavailable) }
                    present(request, decide)
                }
            },
            dismiss: { token in
                Task { @MainActor in selfBox.resolve()?.onDisplayArrangeDismiss?(token) }
            })
        let service = DisplayArrangementService(
            configurator: LiveDisplayOriginConfigurator(ownDisplayIDs: {
                VirtualDisplayRegistry.shared.displayIDs(ownedBy: ownerID)
            }),
            confirmer: confirmer, scheduler: QueueDisplayArrangementScheduler(queue: queue),
            deviceName: endpointName,
            perform: { work in queue.async { work() } })
        service.onArrangementRestored = { origins in
            // On `queue`. An arrangement edit moved this session's own display and was reported
            // to the saved arrangement by the origin poll; its revert may come during teardown,
            // after the last poll. Record where it really is now, so the next connection does
            // not restore an arrangement nobody kept.
            guard let sender = selfBox.currentOnQueue(), let id = sender.virtualDisplay?.displayID,
                  let origin = origins[id],
                  let key = sender.ownArrangementKeyState.withLockUnchecked({ $0 }) else { return }
            DisplayArrangement.save(origin: origin, size: CGDisplayBounds(id).size, device: key)
        }
        service.sendMessage = { [weak service] message in
            // Called on `queue` (every service step runs there).
            guard let sender = selfBox.currentOnQueue(), let service, sender.displayArrangement === service,
                  sender.sessionAuthorization.isAdmitted else { return }
            sender.sendJSONObject(message)
        }
        displayArrangement = service
        return service
    }

    func displayArrangementAuthorizationChanged() {
        let selfBox = self.selfBox
        queue.async { selfBox.currentOnQueue()?.displayArrangement?.authorizationChanged() }
    }

    /// `queue` only. One browser per session; its messages pass the same admission gate.
    @discardableResult
    private func ensureWindowBrowser() -> WindowBrowserService {
        if let windowBrowser { return windowBrowser }
        let browser = WindowBrowserService(hostID: TrustStore.shared.installID() ?? "mac")
        let ownerID = ObjectIdentifier(self)
        browser.ownDisplayIDs = { VirtualDisplayRegistry.shared.displayIDs(ownedBy: ownerID) }
        let selfBox = self.selfBox
        let queue = self.queue
        browser.sendMessage = { [weak browser] message in
            let box = WorkspaceMessageBox(value: message)
            queue.async {
                guard let sender = selfBox.currentOnQueue(), let browser, sender.windowBrowser === browser,
                      sender.sessionAuthorization.isAdmitted, sender.videoEnabled,
                      sender.privacyGate.allowsContent else { return }
                sender.sendJSONObject(box.value)
            }
        }
        windowBrowser = browser
        syncWorkspaceSuspension()
        return browser
    }

    private func trackpadPeekAllowed(generation: UInt64) -> Bool {
        !stopped && !videoEnabled && transportController.isReady && privacyGate.allowsContent
            && controlStillAllowed(generation: generation)
    }

    private func stopTrackpadPeek() {
        trackpadPeekAuthority.withLock { $0 = nil }
        trackpadPeekBrowser?.stop()
        trackpadPeekBrowser = nil
        trackpadPeekToken = nil
    }

    /// Window mode can capture the added display through its existing display-source path.
    /// The session owns the extra monitor separately from its carrier and ordinary Extend.
    private func handleWorkspaceExtendedDisplay(_ message: [String: Any]) {
        guard let request = (message["request"] as? String).flatMap(UUID.init(uuidString:)),
              let action = message["action"] as? String,
              action == "create" || action == "remove" else { return }
        let generation = activeConnectionGeneration
        guard mode == .window, videoEnabled, let engine = workspaceEngine,
              receiverInputIsAllowed(), controlStillAllowed(generation: generation),
              CGPreflightScreenCaptureAccess(), !workspaceExtendedDisplayOperationInFlight,
              let info = lastHello else {
            sendJSONObject(["type": WorkspaceExtendedDisplayWire.state, "request": request.uuidString,
                            "status": "unavailable"])
            return
        }
        let setup = WorkspaceExtendedDisplayWire.Setup(message)
        guard action == "remove" || setup != nil else { return }
        let plan = setup?.plan(maximumReceiverEdge: max(info.pixelsWide, info.pixelsHigh))
        let fps = plan.map { todayEffectiveFPS(width: $0.wide * 2, height: $0.high * 2).fps } ?? 60
        let serial = displaySerial
        let productID: UInt32 = 0x5753  // "WS": Window mode's additional monitor
        let owner = ObjectIdentifier(self)
        let engineID = ObjectIdentifier(engine)
        let name = String(localized: "MeowDisplay — Extended Display")
        let queue = self.queue
        let selfBox = self.selfBox
        workspaceExtendedDisplayOperationInFlight = true
        Task { @MainActor in
            guard let sender = selfBox.resolve() else { return }
            var existing: VirtualDisplay?
            var canCreate = false
            var result = "unavailable"
            sender.onQueueSync {
                guard sender.workspaceExtendedDisplayAllowed(generation: generation, engineID: engineID) else { return }
                if action == "remove" {
                    sender.workspaceExtendedDisplay = nil
                    result = "removed"
                } else if let current = sender.workspaceExtendedDisplay,
                          DisplayUsability.evaluate(DisplayHealth.reading(for: current.displayID)) == .usable {
                    existing = current
                    canCreate = true
                } else {
                    sender.workspaceExtendedDisplay = nil
                    canCreate = true
                }
            }
            var ready: (id: UInt32, uuid: String)?
            if canCreate, let plan, sender.controlStillAllowed(generation: generation), CGPreflightScreenCaptureAccess() {
                let candidate = existing ?? VirtualDisplay(
                    name: name, pointsWide: plan.wide, pointsHigh: plan.high,
                    sizeInMillimeters: ExtendPhysicalSize.millimetres(pointsWide: plan.unscaledWide, pointsHigh: plan.unscaledHigh),
                    serialNum: serial, productID: productID, refreshRate: fps,
                    reservedPointsPerAxis: plan.reservedPointsPerAxis, owner: owner)
                if let candidate {
                    ShareableContent.invalidate()
                    let id = candidate.displayID
                    let listed = await Self.workspaceExtendedDisplayIsListed(id, generation: generation, sender: selfBox)
                    sender.onQueueSync {
                        guard listed, sender.workspaceExtendedDisplayAllowed(generation: generation, engineID: engineID),
                              DisplayUsability.evaluate(DisplayHealth.reading(for: id)) == .usable,
                              let uuid = MirrorDisplayIdentity.uuidString(for: id) else { return }
                        sender.workspaceExtendedDisplay = candidate
                        ready = (id, uuid)
                    }
                }
            }
            let status = ready == nil ? result : "ready"
            let display = ready
            queue.async {
                guard let sender = selfBox.currentOnQueue() else { return }
                sender.workspaceExtendedDisplayOperationInFlight = false
                guard sender.sessionAuthorization.isAdmitted(generation: generation) else { return }
                var reply: [String: Any] = ["type": WorkspaceExtendedDisplayWire.state,
                                            "request": request.uuidString, "status": status]
                if let display {
                    reply["display"] = Int(display.id)
                    reply["uuid"] = display.uuid
                }
                sender.sendJSONObject(reply)
                sender.windowBrowser?.refresh(sendCatalog: true)
            }
        }
    }

    private func workspaceExtendedDisplayAllowed(generation: UInt64, engineID: ObjectIdentifier) -> Bool {
        videoEnabled && workspaceEngine.map(ObjectIdentifier.init) == engineID
            && controlStillAllowed(generation: generation) && CGPreflightScreenCaptureAccess()
    }

    private static func workspaceExtendedDisplayIsListed(
        _ id: UInt32, generation: UInt64, sender selfBox: MacSenderSelfBox
    ) async -> Bool {
        guard let sender = selfBox.resolve() else { return false }
        return (try? await sender.findSCDisplay(id: id, budget: .seconds(10)) {
            selfBox.resolve()?.controlStillAllowed(generation: generation) != true
        }) != nil
    }

    /// This browser is never attached to the compositor and never accepts still requests.
    private func handleTrackpadPeek(type: String, message: [String: Any]) {
        let generation = activeConnectionGeneration
        guard trackpadPeekAllowed(generation: generation),
              let token = TrackpadStagePeekWire.token(in: message) else { return }
        switch type {
        case WireMessage.windowCatalogRequest, WireMessage.appCatalogRequest, WireMessage.appLaunch, WireMessage.windowThumbnailRequest:
            break
        case WireMessage.windowAction:
            guard message["action"] as? String == "activate" else { return }
        default: return
        }
        if trackpadPeekToken != token {
            guard type == WireMessage.windowCatalogRequest else { return }
            stopTrackpadPeek()
            let browser = WindowBrowserService(hostID: TrustStore.shared.installID() ?? "mac", allowsStills: false)
            let queue = self.queue
            let selfBox = self.selfBox
            browser.sendMessage = { [weak browser] message in
                guard let type = message["type"] as? String,
                      [WireMessage.windowCatalog, WireMessage.appCatalog, WireMessage.appIcon].contains(type) else { return }
                let box = WorkspaceMessageBox(value: message)
                queue.async {
                    guard let sender = selfBox.currentOnQueue(), let browser,
                          sender.trackpadPeekBrowser === browser,
                          sender.trackpadPeekAllowed(generation: generation) else { return }
                    var reply = box.value
                    reply[TrackpadStagePeekWire.tokenKey] = token.uuidString
                    sender.sendJSONObject(reply)
                }
            }
            trackpadPeekToken = token
            trackpadPeekBrowser = browser
            trackpadPeekAuthority.withLock { $0 = UUID() }
            browser.setActive(true)
        }
        let selfBox = self.selfBox
        guard let authority = trackpadPeekAuthority.withLock({ $0 }) else { return }
        trackpadPeekBrowser?.handle(type: type, message: message, inputGranted: true, trackpadPeek: true) {
            guard let sender = selfBox.resolve() else { return false }
            return sender.trackpadPeekAuthority.withLock { $0 == authority }
                && sender.controlStillAllowed(generation: generation)
        }
    }

    /// `queue` only. Window streams run only while video is on and the
    /// display isn't paused or stopping: a Video On request during a pause
    /// must not restart them.
    func syncWorkspaceSuspension() {
        let phase = captureStateSnapshot().phase
        let paused = phase == .pausing || phase == .paused || phase == .stopped
        // Locked: every window capture and listing stops (and is started again on unlock).
        let hidden = !privacyGate.allowsContent
        displayArrangement?.authorizationChanged()
        if paused || !trackpadPeekAllowed(generation: activeConnectionGeneration) { stopTrackpadPeek() }
        workspaceEngine?.setSuspended(!videoEnabled || paused || !sessionAuthorization.isAdmitted || hidden)
        windowBrowser?.setActive(videoEnabled && !paused && sessionAuthorization.isAdmitted && !hidden)
        // Without Screen Recording there is nothing to keep the display awake for.
        streamingDisplayAwake.set(watching: videoEnabled && !paused && sessionAuthorization.isAdmitted
                                  && CGPreflightScreenCaptureAccess())
    }


    /// `queue` only. Stops every window stream this receiver owns.
    func stopWorkspaceEngine() {
        guard let engine = workspaceEngine else { return }
        workspaceEngine = nil
        windowAudioSources = nil
        windowAudioGeneration &+= 1
        inputInjector?.setTargetMapper(nil)
        engine.stop()
    }

    /// `queue` only: one composited frame, through the same gates as a
    /// captured display frame.
    private func deliverWorkspaceFrame(_ pixelBuffer: CVPixelBuffer) {
        guard mode == .window, workspaceEngine != nil, captureOwnership.liveStream != nil,
              captureStateSnapshot().phase == .running else { return }
        lastPixelBuffer = pixelBuffer
        // A composed frame has no capture PTS: a replay of it is never
        // matched against a display capture's timestamp.
        diagnosticsLastCapturePTS = nil
        lastCaptureAt = Date()
        capFrames += 1
        guard transportController.isReady, videoEnabled, sessionAuthorization.isAdmitted else { return }
        // The engine composes only when a window changed, so a composed frame
        // the limit turns away may be the last one for a while: it is held.
        offerLatestFrame(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()),
                         generation: captureGenerationNow, source: .workspace)
    }

    /// The receiver rotated or resized: same tiles and windows, a new
    /// canvas and encoder. No capture restart, no display change.
    func resizeWindowWorkspace(for info: PhoneInfo) async {
        let (w, h) = windowCanvasSize(for: info)
        _ = try? await onQueue { sender in
            guard sender.mode == .window, let engine = sender.workspaceEngine else { return }
            sender.invalidateCapturePipeline(discardingLastFrame: true)
            sender.videoEncoder.invalidate()
            sender.capturePixelsWide = w
            sender.capturePixelsHigh = h
            sender.adaptive.noteCaptureStarted(width: w, height: h, scale: sender.quality.scale)
            let fps = sender.effectiveFPS(width: w, height: h).fps
            do {
                try sender.setupEncoder(width: w, height: h, fps: fps)
            } catch {
                Log.info("workspace: encoder rebuild failed \(error)")
            }
            sender.needsKeyframe = true
            engine.update(canvas: CGSize(width: w, height: h), fps: fps)
            Log.info("workspace: canvas resized to \(w)x\(h)")
        }
    }
}

#if DEBUG
// MARK: - Input test harness
//
// Lets `MacSenderInputRevocationTests` drive this sender's real control
// gate, input grant, revocation and connection bookkeeping with no network,
// ScreenCaptureKit or stores. The test plays the receiver, and the injector
// posts into the test's sink instead of the HID event tap. Only the hello's
// identity proof is stood in for; it has its own tests
// (`SenderSessionAuthorizationTests`).
extension MacSender {
    enum InputHarnessError: Error { case helloRejected, notAdmitted }

    /// A new connection, verified for the device in `helloJSON` and admitted,
    /// with capture running. Returns its generation. As on a real redial,
    /// whatever the previous connection held is released and its grant is gone.
    func admitConnectionForTesting(helloJSON: Data, pinnedSPKI: Data,
                                   eventSink: SyntheticEventSink,
                                   sent: @escaping @Sendable (String) -> Void) async throws -> UInt64 {
        try await onQueue { sender in
            sender.inputEventSink = eventSink
            sender.sentControlObserverForTesting = sent
            let generation = sender.authenticatedSession.beginTransport()
            sender.activeConnectionGeneration = generation
            sender.connectionAuthorityEnded(dropped: sender.sessionAuthorization.transportBegan(generation: generation))
            let info = try JSONDecoder().decode(PhoneInfo.self, from: helloJSON)
            let outcome = sender.sessionAuthorization.acceptHello(
                generation: generation, intendedPeerID: sender.transport.tls.peerID, claimedPeerID: info.id,
                authenticatedSPKI: pinnedSPKI, currentPinnedSPKI: pinnedSPKI,
                receiverSupportsInvitations: info.protocolVersion >= WireProtocol.sessionInvitationWireVersion,
                needsSenderApproval: false)
            if case .rejected = outcome { throw InputHarnessError.helloRejected }
            _ = sender.authenticatedSession.markApplicationReady(generation: generation)
            sender.lastHello = info
            sender.sessionAuthorization.receiverResponded(.accepted, generation: generation)
            guard sender.sessionAuthorization.isAdmitted(generation: generation) else {
                throw InputHarnessError.notAdmitted
            }
            _ = sender.updateCaptureState { $0.captureStarted() }
            if sender.inputInjector == nil {
                sender.inputInjector = sender.makeInputInjector(displayID: CGMainDisplayID())
            }
            return generation
        }
    }

    /// The reply to an accepted hello from the device in `helloJSON`, on the connection
    /// `admitConnectionForTesting` admitted: `replyToHello`, as the real hello path calls it.
    func replyToHelloForTesting(helloJSON: Data, newConnection: Bool = true) async throws {
        try await onQueue { sender in
            let info = try JSONDecoder().decode(PhoneInfo.self, from: helloJSON)
            sender.lastHello = info
            sender.replyToHello(info, newConnection: newConnection)
        }
    }

    /// Fixes the displays' sleep state for every later snapshot, whatever this Mac's own displays do.
    func setDisplaysAsleepForTesting(_ asleep: Bool) async throws {
        try await onQueue { $0.displaysAsleepForTesting = asleep }
    }

    /// The admission step for `generation` (first or re-admission) with the displays' sleep state fixed.
    func runAdmissionForTesting(generation: UInt64, first: Bool, displaysAsleep: Bool) async throws {
        try await onQueue { sender in
            sender.displaysAsleepForTesting = displaysAsleep
            sender.connectionAdmitted(generation: generation, first: first)
        }
    }

    /// A control message from the receiver on the live connection.
    func receiveControlForTesting(_ payload: Data) async throws {
        try await onQueue { $0.handleCurrentConnectionControl(payload) }
    }

    /// Like `admitConnectionForTesting`, but stops before the receiver accepts the session
    /// invitation: the hello is verified, the connection isn't admitted yet. Finish it with
    /// `acceptInvitationForTesting`, the real admission path.
    func helloWithoutAdmissionForTesting(helloJSON: Data, pinnedSPKI: Data,
                                         eventSink: SyntheticEventSink,
                                         sent: @escaping @Sendable (String) -> Void) async throws -> UInt64 {
        try await onQueue { sender in
            sender.inputEventSink = eventSink
            sender.sentControlObserverForTesting = sent
            let generation = sender.authenticatedSession.beginTransport()
            sender.activeConnectionGeneration = generation
            sender.connectionAuthorityEnded(dropped: sender.sessionAuthorization.transportBegan(generation: generation))
            let info = try JSONDecoder().decode(PhoneInfo.self, from: helloJSON)
            let outcome = sender.sessionAuthorization.acceptHello(
                generation: generation, intendedPeerID: sender.transport.tls.peerID, claimedPeerID: info.id,
                authenticatedSPKI: pinnedSPKI, currentPinnedSPKI: pinnedSPKI,
                receiverSupportsInvitations: info.protocolVersion >= WireProtocol.sessionInvitationWireVersion,
                needsSenderApproval: false)
            if case .rejected = outcome { throw InputHarnessError.helloRejected }
            _ = sender.authenticatedSession.markApplicationReady(generation: generation)
            sender.lastHello = info
            return generation
        }
    }

    /// Whether the connection at `generation` is admitted to the session.
    func isAdmittedForTesting(generation: UInt64) async throws -> Bool {
        try await onQueue { $0.sessionAuthorization.isAdmitted(generation: generation) }
    }

    /// The receiver accepts the session invitation on the live connection (`sessionInviteResponse`).
    func acceptInvitationForTesting() async throws {
        try await onQueue { sender in
            sender.sessionAuthorization.receiverResponded(.accepted, generation: sender.activeConnectionGeneration)
            sender.evaluateSessionAdmission()
        }
    }

    /// The live connection ended (the receiver's control stream hit EOF).
    func loseConnectionForTesting() async throws {
        try await onQueue { $0.invalidateApplicationSession(reason: "controlEOF") }
    }

    /// Capture never starts, and a failed start schedules no recovery, so what this sender sends
    /// doesn't depend on whether the test runner may record the screen.
    func refuseCaptureForTesting() async throws {
        try await onQueue { sender in
            sender.refuseCaptureForTesting = true
            sender.suppressCaptureRecoveryTimerForTesting = true
        }
    }

    struct CaptureRefusedForTesting: Error {}

    /// Remote Finder offers `roots` (a test's own folders) instead of the folders the owner approved
    /// in Settings, and checks protected locations against `home`. Only where files are: whether
    /// and how much a device may see still comes from the owner's answer
    /// (`resolveFilesConsent`) or the device's stored policy. Set before the first files request.
    func useRemoteFileRootsForTesting(_ roots: [RemoteFileRoot], home: URL) async throws {
        try await onQueue { $0.remoteFileRootsForTesting = (roots, home) }
    }

    /// Waits for everything already queued on the sender queue.
    func settleForTesting() async throws {
        try await onQueue { _ in }
    }

    struct CaptureRecoveryRoundProbe: Sendable {
        let failedAttempts: Int
        let phase: String
        let endedSession: Bool
    }

    enum AudioCarrierContextForTesting: Equatable, Sendable {
        case ready, starting, rebuilding, paused, resuming, stopped, startup
    }

    struct AudioCarrierProbe: Sendable {
        let admitted: Bool
        let requested: Bool
        let phase: String
        let recoveryScheduled: Bool
    }

    /// A live session with no carrier, without starting capture or timers.
    func prepareAudioCarrierForTesting(_ context: AudioCarrierContextForTesting,
                                      video: Bool = false) async throws {
        try await onQueue { sender in
            sender.videoEnabled = video
            sender.audioEnabled = false
            sender.desiredAudioEnabled = false
            sender.suppressCaptureRecoveryTimerForTesting = true
            if context == .startup {
                _ = sender.updateCaptureState { $0 = CaptureLifecycleState(); return true }
            } else {
                _ = sender.updateCaptureState { $0.captureStarted() }
            }
            switch context {
            case .starting: _ = sender.captureOwnership.reserveStart()
            case .rebuilding: _ = sender.captureRebuild.requestGeometry()
            case .paused:
                _ = sender.updateCaptureState { $0.requestPause() }
                _ = sender.updateCaptureState { $0.pauseCompleted() }
            case .resuming:
                _ = sender.updateCaptureState { $0.requestPause() }
                _ = sender.updateCaptureState { $0.pauseCompleted() }
                _ = sender.updateCaptureState { $0.requestResume() }
            case .stopped: _ = sender.updateCaptureState { $0.stop(); return true }
            case .ready, .startup: break
            }
        }
    }

    var audioCarrierProbeForTesting: AudioCarrierProbe {
        get async throws {
            try await onQueue { sender in
                AudioCarrierProbe(admitted: sender.sessionAuthorization.isAdmitted,
                                  requested: sender.desiredAudioEnabled,
                                  phase: sender.captureStateSnapshot().phase.rawValue,
                                  recoveryScheduled: sender.captureRecoveryScheduled)
            }
        }
    }

    /// Models the suppressed timer returning after both media kinds were
    /// disabled; the live timer clears its flag before checking that guard.
    func expireUnwantedAudioCarrierRecoveryForTesting() async throws {
        try await onQueue { sender in
            precondition(sender.suppressCaptureRecoveryTimerForTesting
                         && !sender.videoEnabled && !sender.desiredAudioEnabled)
            sender.captureRecoveryScheduled = false
        }
    }

    /// Exercises failed-round bookkeeping without starting a capture or
    /// scheduling a real retry. Tests call this on a fresh, never-started sender.
    func failedCaptureRecoveryRoundsForTesting(video: Bool, audio: Bool, interactive: Bool,
                                              rounds: Int) async throws -> [CaptureRecoveryRoundProbe] {
        try await onQueue { sender in
            sender.videoEnabled = video
            sender.desiredAudioEnabled = audio
            // Suppress scheduleCaptureRecovery's wall-clock callback; the
            // test advances completed rounds explicitly instead.
            sender.captureRecoveryScheduled = true
            return (0..<rounds).map { _ in
                sender.recoveryRoundEnded(interactive: interactive)
                return CaptureRecoveryRoundProbe(
                    failedAttempts: sender.captureRecoveryBudget.failedAttempts,
                    phase: sender.captureStateSnapshot().phase.rawValue,
                    endedSession: sender.goneReported)
            }
        }
    }

    /// What the adaptive raster re-check did at its real call sites (#123 F1/F7).
    struct AdaptiveRecheckProbe: Sendable {
        var restartRequested: Bool
        var deferred: AdaptiveApplyPath
        var hasManagedRaster: Bool
        var work: AdaptiveStreamingCoordinator.WorkCounters
    }

    /// Runs, on `queue`: the hello's data policy when `saveData` is given
    /// (`helloAccepted`, as on a real hello), then the capture-start note
    /// `prepareCaptureStart` makes for a capture started at
    /// `pixelsWide`×`pixelsHigh` on `displayID`, then `commitCaptureStart`'s
    /// raster re-check, optionally while the lock screen view is shown.
    func adaptiveCaptureStartRecheckForTesting(
        displayID: CGDirectDisplayID, displayWidth: Int, displayHeight: Int, pixelsWide: Int, pixelsHigh: Int,
        saveData: NetworkCost.DataPreference? = nil, lockScreenShown: Bool = false
    ) async throws -> AdaptiveRecheckProbe {
        try await onQueue { sender in
            if let saveData {
                sender.adaptive.helloAccepted(AdaptiveHelloFields(saveData: saveData),
                                              now: ProcessInfo.processInfo.systemUptime)
            }
            sender.noteAdaptiveCaptureStart(displayID: displayID, displayWidth: displayWidth,
                                            displayHeight: displayHeight, pixelsWide: pixelsWide,
                                            pixelsHigh: pixelsHigh)
            let wasShown = sender.lockScreenActive
            if lockScreenShown { sender.lockScreenActive = true }
            let requested = sender.recheckAdaptiveRasterAfterCaptureStart()
            sender.lockScreenActive = wasShown
            return AdaptiveRecheckProbe(restartRequested: requested, deferred: sender.adaptiveLockScreenDeferral.pending,
                                        hasManagedRaster: sender.adaptive.hasManagedRaster, work: sender.adaptive.work)
        }
    }

    /// The adaptive change held for the end of the lock screen view.
    var adaptiveLockScreenDeferralForTesting: AdaptiveApplyPath {
        get async throws { try await onQueue { $0.adaptiveLockScreenDeferral.pending } }
    }

    var hasInputGrantForTesting: Bool { sessionAuthorization.hasInputGrant }

    /// The hello the sender acts on (its panel size) and whether the live connection is still
    /// admitted: what a refused hello must leave alone, or end.
    var helloStateForTesting: (pixelsWide: Int, pixelsHigh: Int, admitted: Bool)? {
        get async throws {
            try await onQueue { sender in
                sender.lastHello.map { ($0.pixelsWide, $0.pixelsHigh, sender.sessionAuthorization.isAdmitted) }
            }
        }
    }

    /// Records what the session's stop-with-message path (`onTrustFailure`) is told.
    func observeTrustFailuresForTesting(_ handler: @escaping @Sendable (String) -> Void) async {
        let selfBox = self.selfBox
        await MainActor.run { selfBox.resolve()?.onTrustFailure = handler }
    }

    /// Changes the device's permit without the review a real change runs (F5: the per-event check
    /// alone must refuse).
    func setLockScreenPermitWithoutReviewForTesting(policy: PeerInputRequestPolicy, allowed: Bool) async throws {
        try await onQueue { $0.lockScreenPermit = (policy, allowed, false) }
    }

    /// Lets a test show the lock screen again on the same connection without waiting out the
    /// rate limit (which has its own tests).
    func resetLockScreenShowLimitForTesting() async throws {
        try await onQueue { $0.lockScreenShowLimit.reset() }
    }

    var lockScreenRefusalLogCountForTesting: Int {
        get async throws { try await onQueue { $0.lockScreenRefusalLogCount } }
    }

    var lockScreenWakeCountForTesting: Int {
        get async throws { try await onQueue { $0.lockScreenWakeCount } }
    }

    /// Whether the lock screen view may drive capture recovery now (#255).
    var lockScreenViewNeedsCaptureForTesting: Bool {
        get async throws { try await onQueue { $0.lockScreenViewNeedsCapture } }
    }

    /// Stands in for a capture established on `displayID` (0: none yet).
    func setCaptureDisplayForTesting(_ displayID: CGDirectDisplayID) async throws {
        try await onQueue { $0.captureDisplayID = displayID }
    }

    /// Whether the encoder output would hand a fresh lock-screen keyframe to `sendFramed` now.
    func lockScreenFramesWouldSendForTesting() async throws -> Bool {
        try await onQueue { sender in
            !sender.privacyGate.allowsContent && sender.lockScreenLive
                && sender.lockScreenFrames.accepts(encodedAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 1, keyframe: true)
        }
    }

    /// The cursor position and sprite paths as the pollers reach them (`queue`).
    func sendCursorForTesting(_ fields: String) async throws {
        try await onQueue { $0.sendCursor(fields) }
    }

    func sendCursorSpriteForTesting(_ json: String) async throws {
        try await onQueue { $0.sendCursorSprite(json) }
    }

    /// Marks a position and sprite as already sent, as a poll would.
    func markCursorSentForTesting() async throws {
        try await onQueue { sender in
            sender.lastCursorSent = (0.5, 0.5, true)
            let key = CursorSpriteCache.Key(tiff: Data([42]), displaySize: .zero, imageSize: .zero, hotSpot: .zero)
            sender.cursorSpriteCache.withLock { _ = $0.record(key, generation: $0.generation) }
        }
    }

    /// Whether the next poll sends the position and sprite again.
    func cursorEchoWillResendForTesting() async throws -> Bool {
        try await onQueue { sender in sender.lastCursorSent.x < 0 && sender.cursorSpriteCache.withLock { $0.last == nil } }
    }
}
#endif

private struct WindowAudioStreamBox: @unchecked Sendable { let stream: SCStream }

// MARK: - Adaptive Automatic (#123, phase 2)
//
// Every change goes through a path this sender already had, and only ever
// touches this receiver's own pipeline (one `MacSender` per receiver).

extension MacSender: AdaptiveStreamingApplying {
    static func adaptiveMode(_ mode: CaptureMode) -> RefreshNegotiation.DisplayMode {
        switch mode {
        case .mirror: return .mirror
        case .extend: return .extend
        case .window: return .window
        }
    }

    /// The physical display's active mode refresh; ProMotion and some
    /// panels report 0 there, so the screen's maximum is the fallback.
    static func physicalRefreshHz(_ displayID: CGDirectDisplayID, mode: CGDisplayMode?) -> Int? {
        if let rate = mode?.refreshRate,
           let hz = PeerNumber.int(rate.rounded(), in: AdaptiveStreamingCoordinator.minimumSourceRefreshHz...1000) {
            return hz
        }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
        }
        guard let fps = screen?.maximumFramesPerSecond, fps > 0 else { return nil }
        return fps
    }

    /// What the receiver shows the stream on, for the readability floor.
    /// Peer-supplied: the scale is range-checked before it divides anything,
    /// and the point sizes go through `PeerNumber` (#123 F1), so a hello with
    /// `"scale":1e-300` (or NaN, or a huge size) reads as absent, never traps.
    static let adaptiveReceiverScaleRange = 0.5...8.0
    static let adaptiveReceiverPointsRange = 1...100_000

    static func adaptiveReceiverDisplay(_ info: PhoneInfo) -> AdaptiveReceiverDisplay? {
        guard info.scale.isFinite, adaptiveReceiverScaleRange.contains(info.scale),
              info.pixelsWide > 0, info.pixelsHigh > 0,
              let pointsWide = PeerNumber.int(Double(info.pixelsWide) / info.scale, in: adaptiveReceiverPointsRange,
                                              integral: false),
              let pointsHigh = PeerNumber.int(Double(info.pixelsHigh) / info.scale, in: adaptiveReceiverPointsRange,
                                              integral: false) else { return nil }
        let sizeClass: AdaptiveReceiverDisplay.SizeClass
        switch info.device {
        case "iPhone": sizeClass = .phone
        case "iPad": sizeClass = .tablet
        case "Mac": sizeClass = .desktop
        default: return nil
        }
        return AdaptiveReceiverDisplay(pointsWide: pointsWide, pointsHigh: pointsHigh,
                                       scale: info.scale, sizeClass: sizeClass)
    }

    /// `queue` only: the live media connection's own cost evidence (the
    /// coordinator ignores an epoch it has seen). Also called on hello, so
    /// the Mac's Low Data Mode is known before the first capture is
    /// configured whenever the path already is.
    fileprivate func adaptiveRefreshSenderPath(now: TimeInterval) {
        // An epoch the coordinator has seen changes nothing: skip the report.
        let epoch = transportController.routeEpoch
        guard epoch > adaptive.routeEpoch, let report = transportController.pathCostReport else { return }
        adaptive.senderPathChanged(report, epoch: epoch, now: now)
    }

    /// `queue` only: an accepted hello's optional adaptive keys (#123),
    /// after the Mac's own path. Absent keys = today's behaviour.
    fileprivate func adaptiveHelloAccepted(_ object: [String: Any],
                                           now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        adaptiveRefreshSenderPath(now: now)
        adaptive.helloAccepted(AdaptiveHelloFields.parse(object), now: now)
    }

    /// `queue` only, once per ping window. With the switch off and no data
    /// saving the coordinator returns at once: the inputs and the window are
    /// autoclosures it never evaluates then.
    fileprivate func adaptiveTick(capturedFrames: Int, drops: (enc: Int, net: Int),
                                  now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        dispatchPrecondition(condition: .onQueue(queue))
        let windowStart = adaptiveWindowStart
        adaptiveWindowStart = now
        adaptiveRefreshSenderPath(now: now)
        let encodeLatency = adaptiveMeasuresEncodeLatency ? pipelineState.drainAdaptiveEncodeLatencyMs() : nil
        adaptive.tick(
            generation: activeConnectionGeneration, mode: Self.adaptiveMode(mode),
            inputs: lastHello.map { info in
                AdaptiveStreamingCoordinator.Inputs(
                    mode: Self.adaptiveMode(mode), profile: streamingProfile, customFPS: customFPS,
                    receiverMaxFPS: info.maxFPS, userMaxFPS: receiverMaxFPSPreference.userCeilingFPS,
                    codec: activeCodec, receiver: Self.adaptiveReceiverDisplay(info))
            },
            window: AdaptiveStreamingCoordinator.SenderWindow(
                start: windowStart, end: now, capturedFrames: capturedFrames,
                encoderDrops: drops.enc, networkDrops: drops.net,
                thermal: AdaptiveThermalLevel(ProcessInfo.processInfo.thermalState),
                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, encodeLatencyMs: encodeLatency),
            now: now)
    }

    /// `queue` only: tells the coordinator how the starting capture was
    /// sized (#123 A4/A5). The source size and decode ceiling are read here
    /// the same way the capture paths read them, so the coordinator can
    /// check which plan the started size really matches.
    fileprivate func noteAdaptiveCaptureStart(displayID: CGDirectDisplayID, displayWidth: Int, displayHeight: Int,
                                              pixelsWide: Int, pixelsHigh: Int) {
        let source: (width: Double, height: Double)
        switch mode {
        case .window:
            adaptive.noteCaptureStarted(width: pixelsWide, height: pixelsHigh, scale: quality.scale)
            return
        case .mirror:
            let displayMode = CGDisplayCopyDisplayMode(displayID)
            source = (Double(displayMode?.pixelWidth ?? displayWidth), Double(displayMode?.pixelHeight ?? displayHeight))
        case .extend:
            guard let vd = virtualDisplay else {
                adaptive.noteCaptureStarted(width: pixelsWide, height: pixelsHigh, scale: captureScale)
                return
            }
            source = (Double(vd.pointsWide) * 2, Double(vd.pointsHigh) * 2)
        }
        let ceiling: (width: Int?, height: Int?) = lastHello.map {
            CodecDecodeCeiling.applicable(codec: .h264, legacyMaxEncodeWide: $0.maxEncodeWide,
                                          legacyMaxEncodeHigh: $0.maxEncodeHigh)
        } ?? (nil, nil)
        adaptive.noteCaptureStarted(
            sizing: AdaptiveCaptureSizing(sourceWidth: source.width, sourceHeight: source.height,
                                          todayScale: quality.scale, maxWide: ceiling.width, maxHigh: ceiling.height),
            width: pixelsWide, height: pixelsHigh)
    }

    /// `queue` only, after a capture start committed: if the started size is
    /// not what the plan now asks for (a raster change arrived while it was
    /// starting, or its restart was skipped with no live stream), restart
    /// once more through the arbiter (#123 A5). Off: one locked compare, and
    /// never a restart, a log line or a deferral, because no plan has ever
    /// asked for another raster (#123 F1). During the lock screen view the
    /// restart is held, not lost (#123 F7). Returns whether it asked for one.
    @discardableResult
    fileprivate func recheckAdaptiveRasterAfterCaptureStart() -> Bool {
        guard mode != .window, adaptive.captureNeedsRasterRestart(today: quality.scale) else { return false }
        guard !lockScreenActive else {
            adaptiveLockScreenDeferral.record(.captureRestart)
            Log.info("adaptive: raster re-check deferred while the lock screen is shown")
            return false
        }
        Log.info("adaptive: the capture started at an older raster — restarting at the planned one")
        let selfBox = self.selfBox
        Task { await selfBox.resolve()?.restartCaptureForAdaptiveRaster() }
        return true
    }

    /// `queue` only: what waited for the lock screen view to end (#123 A7).
    fileprivate func applyAdaptiveChangesDeferredByLockScreen() {
        let path = adaptiveLockScreenDeferral.take()
        guard path != .none, !stopped else { return }
        Log.info("adaptive: applying \(path.rawValue) deferred by the lock screen view")
        adaptiveApply(path)
    }

    /// `queue` only (the coordinator calls it from its queue-confined inputs).
    func adaptiveApply(_ path: AdaptiveApplyPath) {
        dispatchPrecondition(condition: .onQueue(queue))
        // The lock screen view's frames are validated at the encoder; leave
        // that pipeline alone. The change is kept and applied when the view
        // ends (`stopLockScreenView`), never dropped.
        guard !lockScreenActive else {
            adaptiveLockScreenDeferral.record(path)
            Log.info("adaptive: \(path.rawValue) deferred while the lock screen is shown")
            return
        }
        switch path {
        case .none:
            return
        case .liveFPSUpdate:
            applyEffectiveFPSChange()
        case .encoderRebuild:
            applyEffectiveFPSChange(rebuildEncoder: true)
        case .captureRestart:
            guard mode != .window, captureOwnership.liveStream != nil,
                  adaptive.captureNeedsRasterRestart(today: quality.scale) else {
                // No raster in Window view; no live stream to restart (the
                // capture start in progress or the next one uses the new
                // size, and `recheckAdaptiveRasterAfterCaptureStart` catches
                // one that started with the old size); or the running capture
                // already has the planned size. Bitrate/FPS now.
                applyEffectiveFPSChange(rebuildEncoder: true)
                return
            }
            let selfBox = self.selfBox
            Task { await selfBox.resolve()?.restartCaptureForAdaptiveRaster() }
        }
    }

    /// Restart-class raster change (rate-limited by the controller): the
    /// same release/stop/start sequence as a rotation, without touching the
    /// virtual display, the mirrored display choice or the connection.
    private func restartCaptureForAdaptiveRaster() async {
        let began = (try? await onQueue { sender -> Bool in
            guard !sender.stopped, !sender.lockScreenActive, sender.mode != .window,
                  sender.captureOwnership.liveStream != nil,
                  sender.captureStateSnapshot().phase == .running,
                  sender.adaptive.captureNeedsRasterRestart(today: sender.quality.scale) else {
                // While the lock screen view is shown the restart waits for
                // it to end instead of being lost (#123 A7).
                if sender.lockScreenActive { sender.adaptiveLockScreenDeferral.record(.captureRestart) }
                // A turn handed over by `finish` that will not run is released.
                if sender.captureRebuild.owner == .adaptiveRaster, sender.captureRebuild.reserved {
                    sender.finishCaptureRebuild()
                }
                return false
            }
            // Deferred (not lost) while a rotation or another rebuild runs.
            guard sender.captureRebuild.requestAdaptiveRaster() else { return false }
            // Whatever asked for it (a plan change, the re-check after a
            // start, the lock screen view ending, a rebuild finishing), the
            // limits count from the restart that really runs (#123 F6).
            sender.adaptive.noteAdaptiveRestartBegan(now: ProcessInfo.processInfo.systemUptime)
            return true
        }) ?? false
        guard began else { return }
        let selfBox = self.selfBox
        defer { queue.async { selfBox.currentOnQueue()?.finishCaptureRebuild() } }
        // On `queue`, where the old stream's frames still land (#123 A10).
        if let retired = try? await onQueue({ sender -> SCStream? in
            // The cached frame is the old size: never replay it into the new encoder.
            sender.invalidateCapturePipeline(discardingLastFrame: true)
            return sender.releaseCaptureStream()
        }) {
            try? await retired.stopCapture()
        }
        _ = try? await onQueue { sender in
            sender.videoEncoder.invalidate()
            sender.needsKeyframe = true
        }
        do {
            switch mode {
            case .mirror: try await rebuildMirrorCapturePipeline()
            case .extend: try await reattachExtendCapture()
            case .window: return
            }
        } catch is CancellationError {
            return
        } catch let error as NSError where error.domain == "MacSender" && error.code == 6 {
            // Capture recovery, the lock screen view, Video On or a Mirror
            // display change restarted capture in the gap (they do not go
            // through `CaptureRebuildArbiter`). That start is live and owns
            // the pipeline; its commit re-checks the raster
            // (`recheckAdaptiveRasterAfterCaptureStart`), so this restart
            // must not also enter recovery and tear it down (#123 A7).
            Log.info("adaptive: raster restart found capture already restarted by another path — leaving it")
        } catch {
            guard updateCaptureState({ $0.unexpectedStop() }) else { return }
            Log.info("adaptive: raster restart failed: \(error) — entering capture recovery")
            scheduleCaptureRecovery()
        }
    }

    /// `queue` only: the current capture rebuild ended; run whatever waited
    /// for it (#123 F3). Geometry first, for the latest hello; a deferred
    /// adaptive restart only if the running capture still has the old raster.
    fileprivate func finishCaptureRebuild() {
        dispatchPrecondition(condition: .onQueue(queue))
        let next = captureRebuild.finish()
        guard !stopped else { return }
        let selfBox = self.selfBox
        switch next {
        case .none:
            return
        case .geometry:
            // The turn is reserved for this rebuild; give it back if it can't run.
            guard let hello = lastHello else { return finishCaptureRebuild() }
            Log.info("reconfigure: running the rotation queued behind an adaptive restart")
            Task { await selfBox.resolve()?.reconfigure(hello) }
        case .adaptiveRaster:
            guard mode != .window, adaptive.captureNeedsRasterRestart(today: quality.scale) else {
                return finishCaptureRebuild()
            }
            Log.info("adaptive: running the raster restart deferred by a capture rebuild")
            Task { await selfBox.resolve()?.restartCaptureForAdaptiveRaster() }
        }
    }
}

#if DEBUG
// MARK: - Adaptive call-site harness (#123 churn)
//
// Drives the real hello step, ping-window tick and lock screen view end of
// this sender's adaptive coordinator with an injected clock, so tests can
// cover the data-policy dwell and the switch-off state at the call sites.
extension MacSender {
    struct AdaptiveCallSiteState: Equatable, Sendable {
        var plan: AdaptiveStreamingPlan?
        var desiredPlan: AdaptiveStreamingPlan?
        /// What the evidence asks for.
        var requestedDataPolicy: NetworkCost.DataPolicy
        var appliedDataPolicy: NetworkCost.DataPolicy
        var hasManagedRaster: Bool
        var work: AdaptiveStreamingCoordinator.WorkCounters
        var deferred: AdaptiveApplyPath
        var monitorWrites: Int
    }

    /// A hello's optional adaptive keys through `adaptiveHelloAccepted` at `now`.
    func adaptiveHelloForTesting(_ json: Data, now: TimeInterval) async throws {
        try await onQueue { sender in
            let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:]
            sender.adaptiveHelloAccepted(object, now: now)
        }
    }

    /// One ping window (`adaptiveTick`) at `now`; `lockScreenShown` starts the
    /// view's flag first (end it with `endLockScreenViewForTesting`).
    func adaptiveTickForTesting(now: TimeInterval, lockScreenShown: Bool = false) async throws {
        try await onQueue { sender in
            if lockScreenShown { sender.lockScreenActive = true }
            sender.adaptiveTick(capturedFrames: 120, drops: (0, 0), now: now)
        }
    }

    /// The `ping` JSON `schedulePing` sends for one window (`buildPingJSON`,
    /// which also ends the window), on `queue`, with the window's input
    /// latencies set to `inputLatencies` first.
    func pingJSONForTesting(inputLatencies: [Double] = []) async throws -> String {
        try await onQueue { sender in
            sender.inputLatencies = inputLatencies
            return sender.buildPingJSON()
        }
    }

    /// Ends the lock screen view the sender's own way (`stopLockScreenView`),
    /// which applies what the view held.
    func endLockScreenViewForTesting() async throws {
        try await onQueue { sender in _ = sender.stopLockScreenView() }
    }

    /// The live connection's path changed (what `adaptiveRefreshSenderPath`
    /// passes on for a new route epoch).
    func adaptiveRouteChangeForTesting(_ report: NetworkCost.EndpointReport, epoch: UInt64,
                                       now: TimeInterval) async throws {
        try await onQueue { sender in _ = sender.adaptive.senderPathChanged(report, epoch: epoch, now: now) }
    }

    var adaptiveCallSiteStateForTesting: AdaptiveCallSiteState {
        get async throws {
            try await onQueue { sender in
                let a = sender.adaptive
                return AdaptiveCallSiteState(
                    plan: a.plan, desiredPlan: a.desiredPlan, requestedDataPolicy: a.dataPolicy.policy,
                    appliedDataPolicy: a.appliedDataPolicy, hasManagedRaster: a.hasManagedRaster, work: a.work,
                    deferred: sender.adaptiveLockScreenDeferral.pending, monitorWrites: a.monitor.writeCount)
            }
        }
    }
}
#endif

#if DEBUG
// MARK: - Experimental settings harness
//
// Lets `ExperimentalStreamingSenderTests` drive Settings ▸ Streaming ▸
// Experimental on a real sender (no network, no ScreenCaptureKit) and read
// what each experiment did at its call sites.
extension MacSender {
    struct ExperimentalStateForTesting: Equatable, Sendable {
        let settings: ExperimentalStreamingSettings
        let refinement: StillScreenRefinement
        let refinementTimerArmed: Bool
    }

    func experimentalStateForTesting() async throws -> ExperimentalStateForTesting {
        try await onQueue { sender in
            ExperimentalStateForTesting(settings: sender.experimental, refinement: sender.stillRefinement,
                                        refinementTimerArmed: sender.stillRefinementTimer != nil)
        }
    }

    /// What the capture callback does for refinement when a frame arrives:
    /// keeps a (blank) frame as the last one and arms refinement.
    func noteCapturedFrameForTesting() async throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = SendablePixelBufferForTesting(buffer: buffer)
        try await onQueue { sender in
            sender.lastPixelBuffer = frame.buffer
            sender.armStillScreenRefinement()
        }
    }

    private struct SendablePixelBufferForTesting: @unchecked Sendable {
        let buffer: CVPixelBuffer?
    }

    struct KeepWarmStateForTesting: Equatable, Sendable {
        let keepWarm: RemoteKeepWarm
        let timerArmed: Bool
        let throughTailnetNode: Bool
    }

    func keepWarmStateForTesting() async throws -> KeepWarmStateForTesting {
        try await onQueue { sender in
            KeepWarmStateForTesting(keepWarm: sender.keepWarm, timerArmed: sender.keepWarmTimer != nil,
                                    throughTailnetNode: sender.dialThroughTailnetNode)
        }
    }

    /// What a dial and the receiver's video receipts tell keep-warm: whether
    /// the dial went through the integrated Tailscale node, then one round
    /// trip (seconds) per receipt.
    func noteRouteForTesting(throughTailnetNode: Bool, roundTrips: [TimeInterval]) async throws {
        try await onQueue { sender in
            sender.dialThroughTailnetNode = throughTailnetNode
            for sample in roundTrips { sender.keepWarmLearnedRoundTrip(sample) }
        }
    }

    /// What `sendWireFrame` does for keep-warm when it writes a frame of `kind`.
    func noteMediaWrittenForTesting(kind: String) async throws {
        try await onQueue { sender in sender.noteMediaWritten(kind: kind) }
    }

    /// Runs the keep-warm timer's handler now; `sent` sees any control message it writes.
    func fireKeepWarmForTesting(sent: @escaping @Sendable (String) -> Void) async throws {
        try await onQueue { sender in
            sender.sentControlObserverForTesting = sent
            sender.keepWarmFired()
        }
    }
}
#endif
