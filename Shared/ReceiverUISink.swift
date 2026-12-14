import Foundation
import Network
import CoreGraphics

/// Receiver Swift6-B1: the MainActor-facing publication proxy for the
/// narrow subset of `StreamReceiver`'s own UI-facing state that a
/// `@Sendable` coordinator (`ReceiverPipelineActor`, via its `UIEffects`)
/// needs to publish across an isolation boundary without capturing
/// non-Sendable `StreamReceiver` to do it.
///
/// Unlike `MacSender`/`MacSenderStatusSink` — where the sink is itself the
/// authoritative store for callback-shaped UI state external code
/// subscribes to — `StreamReceiver` IS the `ObservableObject` SwiftUI views
/// bind to directly (`status`, `session`, ... stay `@Published` on
/// `StreamReceiver`; moving that storage here would change every existing
/// view-binding call site, which B1 explicitly does not do). This sink is
/// therefore a thin, one-way WRITE proxy: it holds a `weak` reference back
/// to the `StreamReceiver` whose properties it publishes into (never
/// strong — see `StreamReceiver.init`, which hands this sink `self` weakly
/// right after construction) and every method here does exactly one
/// publish, never a read-back, never a policy decision, never anything
/// `StreamReceiver`'s own internal call sites still do directly (most
/// `setStatus`/session-snapshot call sites are ordinary method calls inside
/// `StreamReceiver` itself, with no `@Sendable` closure involved, and are
/// untouched by this — see that file's B1 audit).
///
/// Because `target` is only ever touched while isolated to `MainActor`, this
/// type can conform to `Sendable` for real (not `@unchecked`) — same
/// reasoning as `MacSenderStatusSink`.
@MainActor
final class ReceiverUISink: Sendable {
    /// Weak by design: this sink must never extend `StreamReceiver`'s
    /// lifetime. `StreamReceiver` owns it via a strong `let` property and
    /// assigns this once, right after `init` completes (see
    /// `StreamReceiver.init`'s existing `Task { @MainActor ... }` block).
    weak var target: StreamReceiver?

    /// `nonisolated` so `StreamReceiver`'s own (non-MainActor) init can
    /// create one without an `await` — safe because it only leaves `target`
    /// at its default `nil`, which needs no actor isolation to write once
    /// at construction (same convention as `MacSenderStatusSink.init`).
    nonisolated init() {}

    /// Mirrors `StreamReceiver.setStatus(_:)` (log, then publish) for the
    /// one boundary crossing that used to need a `@Sendable` closure
    /// capturing `self` to reach it: `ReceiverPipelineActor.UIEffects.
    /// setStatus`. `StreamReceiver`'s many other, ordinary-method-call
    /// sites keep calling `setStatus(_:)` directly — untouched by B1.
    func publishStatus(_ text: String) {
        Log.info("status: \(text)")
        target?.status = text
    }

    /// The established connection's route (Settings' Active Connection), each time the live
    /// path changes or the connection goes.
    func publishConnectionPath(_ path: ConnectionPathDescription?) {
        target?.applyConnectionPath(path)
    }

    /// Mirrors `StreamReceiver.publishSessionSnapshot(_:)` for the same
    /// single boundary crossing (`UIEffects.publishSessionSnapshot`).
    func publishSessionSnapshot(_ snapshot: ReceiverSessionState) {
        target?.applyUISessionSnapshot(snapshot)
    }

    /// Mirrors `StreamReceiver.applyConnectedUIMirror(_:)` for the same
    /// single boundary crossing (`UIEffects.applyConnectedUIMirror`) — the
    /// UI-mirror-only fields that reset when a connection drops, distinct
    /// from the `reconnectContext` host-state clear that stays on the
    /// pipeline side of that boundary.
    func publishConnectedUIMirror(_ value: Bool) {
        target?.applyConnectedUIMirrorFields(value)
    }

    /// Mirrors the `videoSize` publish half of `StreamReceiver`'s
    /// `codecConfigurationChanged` output effect — the other single boundary
    /// crossing this sink exists for, alongside `publishStatus` (used for
    /// the accompanying "Receiving WxH" text). UI-only: writes only the
    /// already-`@MainActor` `videoSize` field, no read-back, no policy.
    func publishVideoSize(_ size: CGSize) {
        target?.videoSize = size
    }

    /// Mirrors the UI-publish half of the former
    /// `onConnectionReadyHostWork` — the one boundary crossing that method
    /// needed `self` for, now that its other work (`reconnectContext`,
    /// `framePipeline.syncState`, `transportState`) runs through directly
    /// captured owners in `makePipelineHostEffects()`. UI-only: writes only
    /// the already-`@MainActor` `authenticatedPeerID` field via the
    /// existing `private(set)` setter, no read-back, no policy, no
    /// reconnect/network behavior.
    func publishAuthenticatedPeerID(_ peerID: String?) {
        target?.applyAuthenticatedPeerIDUpdate(peerID)
    }

    /// The UI-publish half of `startMacPairingBrowser`'s
    /// `browseResultsChangedHandler` — discovery results are UI-facing
    /// state (see `StreamReceiver.discoveredMacs`'s doc), so this is the
    /// same one-way, immutable-payload-in, `@MainActor`-only shape as
    /// `publishVideoSize` above, reached from the browser callback's
    /// existing `DispatchQueue.main.async` hop instead of a `weak self`
    /// capture.
    func publishDiscoveredMacs(_ results: [NWBrowser.Result]) {
        target?.applyDiscoveredMacsUpdate(results)
    }

    /// `ReceiverPortHealth`'s observer: which receiver ports fail to bind.
    func publishPortFailures(_ failures: [ReceiverPortFailure]) {
        target?.applyPortFailures(failures)
    }

    /// Mirrors `StreamReceiver.notePairingSucceeded()` for the pairing
    /// listener's `newConnectionHandler`/nested `Task` (Receiver
    /// Swift6-Pairing-Listener) — the one boundary crossing that closure
    /// graph needed `self` for. UI-only: bumps the already-`@MainActor`
    /// `pairingSuccessCount` via the existing `private(set)` setter, no
    /// read-back, no policy.
    func publishPairingSucceeded() {
        target?.applyPairingSucceededUpdate()
    }

    /// The combined UI-reset half of `StreamReceiver.disconnect(_:)`/
    /// `closeSession(...)`'s teardown completion — display mode, extend
    /// shape, max FPS, status, and `displayState`/`onDisplayStateChange` all
    /// reset together, once `pipeline.disconnectCurrentConnection` has been
    /// awaited. Bundled as one boundary crossing (rather than one method
    /// per mirror) because both call sites always fire this exact group
    /// together, differing only in `status`; this replaces the `self`
    /// capture the group previously needed to reach `resetDisplayModeState`/
    /// `resetExtendShapeState`/`resetMaxFPSState`/`setStatus`/
    /// `publishDisplayState` from inside a `queue.async` continuation
    /// nested in a `Task`.
    func publishTeardownUIReset(status: String) {
        target?.applyTeardownUIReset(status: status)
    }

    // MARK: - Cluster A: handleVideoChannelJSON / queue-side UI mirrors
    //
    // Everything below replaces a `publishToUI { self... }` call site that
    // used to capture non-Sendable `StreamReceiver` directly. Each method
    // takes only Sendable payloads and forwards to a matching `apply*`
    // method on `StreamReceiver`, mirroring the shape of the methods above.

    func publishSessionNegotiation(pendingApproval: PendingSessionApproval?, awaitingSenderName: String?) {
        target?.applySessionNegotiationUpdate(pendingApproval: pendingApproval, awaitingSenderName: awaitingSenderName)
    }

    func publishLastForgottenPeerID(_ peerID: String) {
        target?.applyLastForgottenPeerIDUpdate(peerID)
    }

    func publishCursorReset() {
        target?.applyCursorReset()
    }

    func publishCursorPosition(x: Double, y: Double, visible: Bool) {
        target?.applyCursorPositionUpdate(x: x, y: y, visible: visible)
    }

    func publishCursorOffDisplay(_ p: CursorLocatorTarget?) {
        target?.applyCursorOffDisplayUpdate(p)
    }

    func publishTextCaret(_ rect: CGRect?) {
        target?.applyTextCaretUpdate(rect)
    }

    func publishCursorPaneSize(_ size: CursorPaneSize?) {
        target?.applyCursorPaneSizeUpdate(size)
    }

    func publishCursorSprite(image: CGImage, anchor: CGPoint, normSize: CGSize) {
        target?.applyCursorSpriteUpdate(image: image, anchor: anchor, normSize: normSize)
    }

    func publishConfirmedDisplayMode(_ mode: ReceiverDisplayMode) {
        target?.applyConfirmedDisplayMode(mode)
    }

    func publishMirrorAvailabilitySignal() {
        target?.applyMirrorAvailabilitySignal()
    }

    func publishMirrorDisplayState(_ update: MirrorDisplayStateUpdate) {
        target?.applyMirrorDisplayStateUpdate(update)
    }

    func publishConfirmedExtendShape(_ preference: ExtendDisplayShapePreference, reportsDesktopSize: Bool) {
        target?.applyConfirmedExtendShape(preference, reportsDesktopSize: reportsDesktopSize)
    }

    func publishStreamingProfile(_ update: StreamingProfileStateUpdate) {
        target?.applyStreamingProfileUpdate(update)
    }

    func publishStreamingPriority(_ priority: StreamingPriority) {
        target?.applyStreamingPriorityUpdate(priority)
    }

    func publishConfirmedMaxFPS(_ update: MaxFPSStateUpdate) {
        target?.applyConfirmedMaxFPS(update)
    }

    func publishMacProtocolVersion(_ macPV: Int) {
        target?.applyMacProtocolVersionUpdate(macPV)
    }

    func publishPeerSignal(_ signal: PeerUpdateSignal) {
        target?.applyPeerSignalUpdate(signal)
    }

    func publishAudioEnabled(_ enabled: Bool) {
        target?.applyAudioEnabledUpdate(enabled)
    }

    func publishPromoteInteractiveWakeResult(_ text: String) {
        target?.applyPromoteInteractiveWakeResultUpdate(text)
    }

    func publishReceiverUIPreferences(_ update: ReceiverUIPreferenceUpdate) {
        target?.applyReceiverUIPreferencesUpdate(update)
    }

    func publishSmartTouchProbeResult(id: Int, target smartTouchTarget: SmartTouchTarget?) {
        target?.applySmartTouchProbeResult(id: id, target: smartTouchTarget)
    }

    func publishInputResetBump() {
        target?.applyInputResetBump()
    }

    func publishFreshFrameSinceVideoReset(_ fresh: Bool) {
        target?.applyFreshFrameSinceVideoReset(fresh)
    }

    func publishMacNeedsScreenRecording(_ needs: Bool) {
        target?.applyMacNeedsScreenRecording(needs)
    }

    func publishMacDisplayAsleep(_ asleep: Bool) {
        target?.applyMacDisplayAsleep(asleep)
    }

    func publishMacLock(_ notice: MacLockNotice) {
        target?.applyMacLockUpdate(notice)
    }

    func publishLockScreenInputRefusal(_ refusal: LockScreenInputRefusal) {
        target?.applyLockScreenInputRefusal(refusal)
    }

    func publishAllowInputStateChange(_ state: SessionInputWireState) {
        target?.applyAllowInputStateChangeUpdate(state)
    }

    func publishVideoState(width: Int?, height: Int?, enabled: Bool) {
        target?.applyVideoStateUpdate(width: width, height: height, enabled: enabled)
    }

    func publishTrackpadLayoutSupport(_ supported: Bool) {
        target?.applyTrackpadLayoutSupport(supported)
    }

    func publishTrackpadLayout(_ sample: TrackpadLayoutWire.Sample) {
        target?.applyTrackpadLayout(sample)
    }

    func publishActiveStreamCodec(_ codec: StreamCodec) {
        target?.applyActiveStreamCodecUpdate(codec)
    }

    func publishMirrorUnavailableClear() {
        target?.applyMirrorUnavailableClear()
    }

    func publishMirrorRejectionClear() {
        target?.applyMirrorRejectionClear()
    }

    func publishDisplayModeStateReset() {
        target?.applyDisplayModeStateReset()
    }

    func publishExtendShapeStateReset() {
        target?.applyExtendShapeStateReset()
    }

    func publishMaxFPSStateReset() {
        target?.applyMaxFPSStateReset()
    }

    func publishPerf(fps: Int, perf: PerfStats) {
        target?.applyPerfUpdate(fps: fps, perf: perf)
    }

    func publishDisplayState(_ state: DisplayState) {
        target?.applyDisplayStateUpdate(state)
    }
}

/// Window mode: the cursor sprite's size where it is now (normalized to the picture: its size
/// in Mac points times the pane's scale) and that pane's rotation in degrees.
struct CursorPaneSize: Equatable, Sendable {
    var normSize: CGSize
    var rotation: Int
}

/// Window mode's cursor size bounds (view points, longest side): visible over a window shown
/// small in a narrow pane, never huge over one zoomed 8x. The shape is always kept.
enum PaneCursorSizing {
    static let minLongestSide: CGFloat = 16
    static let maxLongestSide: CGFloat = 44
    /// In an Overview pane every display is drawn small at 1x, so the Mac's cursor would be a few
    /// points there: it is drawn at least as large as a pointer on a real screen.
    static let overviewMinLongestSide: CGFloat = 24

    /// `inOverview`: the cursor is in the focused Overview pane (`overviewMinLongestSide`).
    static func bounded(_ size: CGSize, inOverview: Bool = false) -> CGSize {
        let longest = max(size.width, size.height)
        guard longest > 0, longest.isFinite else { return size }
        let minimum = inOverview ? overviewMinLongestSide : minLongestSide
        let f = min(max(longest, minimum), maxLongestSide) / longest
        return CGSize(width: size.width * f, height: size.height * f)
    }
}

/// Where the Mac cursor is while it is not drawn: `point` in the stream's normalized
/// coordinates (outside the picture, or outside `pane`). `pane` (Window mode) is the active
/// pane's visible rectangle, normalized to the canvas: the locator points from that pane.
/// `resume` (Mirror/Extend, `"why":"display"` only) is where this receiver's pointer input
/// would take over on its display, normalized to the picture and inside 0...1: the place to
/// mark so the user sees where a touch or click lands while the Mac cursor is elsewhere.
struct CursorLocatorTarget: Equatable, Sendable {
    var point: CGPoint
    var pane: CGRect?
    var resume: CGPoint?
}

/// A hidden `cursor` report that says where the Mac cursor is (PROTOCOL.md 6.2): on another
/// display (`"why":"display"`, Mirror/Extend) or over no pane (`"why":"pane"` with the
/// active pane's `px`,`py`,`pw`,`ph`, Window mode). A display report may also carry the
/// re-entry point `rx`,`ry`. Pure, for tests.
enum CursorOffDisplayReport {
    /// Positions this far outside the display are clamped: the locator only needs a direction
    /// and a rough distance, and a bogus value must not overflow view geometry.
    static let limit = 64.0

    /// The off-display position, or nil: visible reports, hidden ones without a reason or
    /// position, and non-finite values carry none.
    static func position(visible: Bool, why: String?, x: Double?, y: Double?) -> CGPoint? {
        guard !visible, why == "display" || why == "pane", let x, let y, x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: min(max(x, -limit), limit), y: min(max(y, -limit), limit))
    }

    /// The locator target of a report, or nil. `"pane"` needs a pane rectangle inside the canvas
    /// with a positive size; otherwise the report says nothing usable. A display report's
    /// `rx`,`ry` become `resume` when both are finite (clamped into the picture, since the
    /// point is on the receiver's own display); otherwise the report still locates the cursor
    /// and just has no resume point. A pane report never carries one: its pointer is the
    /// workspace's, not a display point.
    static func target(visible: Bool, why: String?, x: Double?, y: Double?,
                       px: Double? = nil, py: Double? = nil, pw: Double? = nil, ph: Double? = nil,
                       rx: Double? = nil, ry: Double? = nil) -> CursorLocatorTarget? {
        guard let point = position(visible: visible, why: why, x: x, y: y) else { return nil }
        guard why == "pane" else {
            var resume: CGPoint?
            if let rx, let ry, rx.isFinite, ry.isFinite {
                resume = CGPoint(x: min(max(rx, 0), 1), y: min(max(ry, 0), 1))
            }
            return CursorLocatorTarget(point: point, pane: nil, resume: resume)
        }
        guard let px, let py, let pw, let ph, [px, py, pw, ph].allSatisfy(\.isFinite) else { return nil }
        let pane = CGRect(x: px, y: py, width: pw, height: ph).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !pane.isNull, pane.width > 0, pane.height > 0 else { return nil }
        return CursorLocatorTarget(point: point, pane: pane)
    }
}
