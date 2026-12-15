import Foundation

// Phase 2 of adaptive Automatic streaming (issue #123): one coordinator per
// `MacSender` (one sender per receiver), so a decision for one receiver can
// only ever reach that receiver's pipeline. It turns the pure phase 1 pieces
// (`RefreshNegotiation`, `NetworkCost`, `AdaptiveStreamingController`) and
// the optional wire keys into a plan the sender applies through its existing
// paths. With the Beta switch off and no data saving it returns nil
// everywhere, and the sender runs exactly today's fixed Automatic policy.
// See docs/performance/adaptive-streaming.md.

/// Settings ▸ Streaming ▸ "Adaptive Automatic (Beta)". Off by default.
enum AdaptiveStreamingSettings {
    static let defaultsKey = "adaptiveAutomaticBeta"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }
}

/// What the sender runs instead of today's fixed values. nil = today.
struct AdaptiveStreamingPlan: Equatable, Sendable, CustomStringConvertible {
    enum Origin: String, Sendable {
        /// The adaptive controller's current operating point.
        case controller
        /// "Use less data": the conservative static point.
        case dataSaver
    }

    /// Multiplies the quality's own capture scale (1.0 in Automatic).
    var rasterScale: Double
    var bitrate: Int
    var fpsCap: Int?
    var origin: Origin

    var description: String {
        String(format: "%@ %.3f×/%.1fMbps/%@", origin.rawValue, rasterScale, Double(bitrate) / 1_000_000,
               fpsCap.map { "\($0)fps" } ?? "-")
    }
}

/// The existing pipeline path a plan change takes (cheapest that covers it).
enum AdaptiveApplyPath: String, Equatable, Sendable {
    case none
    /// FPS: `SCStream.updateConfiguration` + encoder recreate
    /// (`applyEffectiveFPSChange()`).
    case liveFPSUpdate
    /// Bitrate (and FPS with it): VideoToolbox session recreate with a
    /// keyframe (`applyEffectiveFPSChange(rebuildEncoder: true)`).
    case encoderRebuild
    /// Raster: capture restart at the new size.
    case captureRestart
}

enum AdaptiveStreamingPlanner {
    /// The ladder top: today's Best target. Never exceeded.
    static let bitrateCeiling = AdaptiveStreamingLadder.bitrateCeiling
    /// "Use less data" with the controller off: an existing quality level.
    static let saverQuality = StreamQuality.balanced
    static let saverFPSCap = 60

    /// nil = today's behaviour. Custom is never overridden. The controller's
    /// point wins only while it manages this receiver (Beta on and the
    /// receiver sends telemetry); otherwise "Use less data" can still pick
    /// the static saver point.
    static func plan(streamingMode: StreamingMode, adaptiveEnabled: Bool, dataPolicy: NetworkCost.DataPolicy,
                     decision: AdaptiveStreamingDecision?, mode: RefreshNegotiation.DisplayMode) -> AdaptiveStreamingPlan? {
        guard streamingMode == .automatic else { return nil }
        if adaptiveEnabled, let decision, let point = decision.point,
           decision.action != .fixedPolicy, decision.action != .bypass {
            return AdaptiveStreamingPlan(rasterScale: point.rasterScale, bitrate: min(point.bitrate, bitrateCeiling),
                                         fpsCap: point.fps, origin: .controller)
        }
        if dataPolicy == .saver {
            // Window view composes at a fixed canvas: no raster change there.
            return AdaptiveStreamingPlan(rasterScale: mode == .window ? 1.0 : saverQuality.scale,
                                         bitrate: min(saverQuality.bitrate, bitrateCeiling),
                                         fpsCap: saverFPSCap, origin: .dataSaver)
        }
        return nil
    }

    /// Today's result, lowered by the plan and (adaptive on) the source cadence.
    static func resolveFPS(today: StreamingFPSPolicy.Result, plan: AdaptiveStreamingPlan?,
                           sourceCapFPS: Int?) -> StreamingFPSPolicy.Result {
        var fps = today.fps
        if let cap = plan?.fpsCap, cap > 0 { fps = min(fps, cap) }
        if let source = sourceCapFPS, source > 0 { fps = min(fps, source) }
        return fps == today.fps ? today : StreamingFPSPolicy.Result(fps: fps, reason: today.reason)
    }

    static func resolveBitrate(today: Int, plan: AdaptiveStreamingPlan?) -> Int {
        guard let plan else { return today }
        return min(plan.bitrate, today, bitrateCeiling)
    }

    static func resolveScale(today: Double, plan: AdaptiveStreamingPlan?) -> Double {
        today * (plan?.rasterScale ?? 1)
    }

    /// Which path takes `old` to `new`. A raster change restarts capture
    /// (which rebuilds everything); otherwise an FPS change is a live
    /// capture update, and a bitrate change alone (or with FPS) rebuilds the
    /// encoder.
    static func applyPath(from old: AdaptiveStreamingPlan?, to new: AdaptiveStreamingPlan?) -> AdaptiveApplyPath {
        // nil is today's Automatic point: native raster at the Best bitrate.
        let oldRaster = old?.rasterScale ?? 1, newRaster = new?.rasterScale ?? 1
        if abs(oldRaster - newRaster) > 1e-9 { return .captureRestart }
        let today = AdaptiveStreamingLadder.fixedPolicyBitrate
        let bitrateChanged = (old?.bitrate ?? today) != (new?.bitrate ?? today)
        let fpsChanged = old?.fpsCap != new?.fpsCap
        if bitrateChanged { return .encoderRebuild }
        if fpsChanged { return .liveFPSUpdate }
        return .none
    }
}

/// The sender's own side of one pipeline, for `AdaptiveStreamingCoordinator`.
protocol AdaptiveStreamingApplying: AnyObject {
    /// Called on the sender's queue. Must only touch this receiver's pipeline.
    func adaptiveApply(_ path: AdaptiveApplyPath)
}

/// How the running capture's size was derived (#123 A4/A5): the source size
/// at scale 1.0, today's quality scale and the receiver's decode ceiling.
/// `captureSize(scale:)` is the sender's own formula, so the coordinator can
/// tell what any raster would really capture: a step whose size equals the
/// current one is a no-op and never restarts capture, and the controller's
/// native size is the true size before the ceiling.
struct AdaptiveCaptureSizing: Equatable, Sendable {
    /// Pixels at scale 1.0 (Extend: points × 2; Mirror: the display mode's
    /// pixels; Window view: the canvas).
    var sourceWidth: Double
    var sourceHeight: Double
    /// The quality's own scale (1.0 in Automatic): the controller's raster 1.0.
    var todayScale: Double
    var maxWide: Int?
    var maxHigh: Int?

    /// Larger sizes (a hostile hello) are unknown here, never a trap.
    static let maximumDimension = 1_000_000.0

    /// `Int(source × scale) & ~1`, then the decode ceiling: exactly how the
    /// sender sizes a capture. nil when out of range.
    func captureSize(scale: Double) -> AdaptivePixelSize? {
        guard let raw = unclampedSize(scale: scale) else { return nil }
        let clamped = DecodeCeiling.clamp(width: raw.width, height: raw.height, maxWide: maxWide, maxHigh: maxHigh)
        return AdaptivePixelSize(width: clamped.width, height: clamped.height)
    }

    /// Today's raster before the decode ceiling: the controller's native size.
    var nativeSize: AdaptivePixelSize? { unclampedSize(scale: todayScale) }

    /// True when the decode ceiling shrinks the capture at `scale`. The same
    /// guard as `DecodeCeiling.clamp`: a ceiling needs both dimensions, each
    /// above 0; with only one, nothing is clamped (#123 F3).
    func isClampedByCeiling(scale: Double) -> Bool {
        guard let maxWide, let maxHigh, maxWide > 0, maxHigh > 0,
              let raw = unclampedSize(scale: scale) else { return false }
        return raw.width > maxWide || raw.height > maxHigh
    }

    /// The two scales capture the same picture: the same size, or both
    /// shrunk to the decode ceiling (the same size up to rounding).
    func capturesTheSame(_ a: Double, _ b: Double) -> Bool {
        if abs(a - b) <= 1e-9 { return true }
        if isClampedByCeiling(scale: a), isClampedByCeiling(scale: b) { return true }
        guard let sizeA = captureSize(scale: a), let sizeB = captureSize(scale: b) else { return false }
        return sizeA == sizeB
    }

    /// `size` is what the capture at `scale` produces (rounding to the
    /// decode ceiling's edge allowed when that scale is clamped).
    func matches(_ size: AdaptivePixelSize, scale: Double) -> Bool {
        guard let expected = captureSize(scale: scale) else { return false }
        if expected == size { return true }
        guard isClampedByCeiling(scale: scale) else { return false }
        return abs(expected.width - size.width) <= 2 && abs(expected.height - size.height) <= 2
    }

    private func unclampedSize(scale: Double) -> AdaptivePixelSize? {
        let width = sourceWidth * scale, height = sourceHeight * scale
        guard scale.isFinite, scale > 0, width.isFinite, height.isFinite, width >= 2, height >= 2,
              width < Self.maximumDimension, height < Self.maximumDimension else { return nil }
        return AdaptivePixelSize(width: Int(width) & ~1, height: Int(height) & ~1)
    }
}

struct AdaptivePixelSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

/// Adaptive changes that waited while the lock screen view was shown (#123
/// A7): the costliest one is applied when the view ends, instead of being
/// dropped until some unrelated rebuild. Pure; the sender keeps one on `queue`.
struct AdaptiveApplyDeferral: Equatable, Sendable {
    private(set) var pending: AdaptiveApplyPath = .none

    private static func rank(_ path: AdaptiveApplyPath) -> Int {
        switch path {
        case .none: return 0
        case .liveFPSUpdate: return 1
        case .encoderRebuild: return 2
        case .captureRestart: return 3
        }
    }

    mutating func record(_ path: AdaptiveApplyPath) {
        if Self.rank(path) > Self.rank(pending) { pending = path }
    }

    /// What to apply now; clears it.
    mutating func take() -> AdaptiveApplyPath {
        defer { pending = .none }
        return pending
    }
}

/// Thread-safe read side for the UI: app payload sent and the current plan.
/// Written at most once per sender tick (never per frame, #123).
final class AdaptiveStreamingMonitor: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        /// Encoded video payload handed to the network (app payload, not
        /// carrier-billed bytes: no TLS/QUIC/IP overhead, no retransmits).
        var videoPayloadBytes: Int64
        /// Mean over the time since the first video payload, bits per second.
        var averageBitsPerSecond: Double?
        var plan: AdaptiveStreamingPlan?
        var dataPolicy: NetworkCost.DataPolicy
        var lastReason: AdaptiveStreamingDecision.Reason?
    }

    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var firstSendAt: TimeInterval?
    private var plan: AdaptiveStreamingPlan?
    private var dataPolicy: NetworkCost.DataPolicy = .normal
    private var lastReason: AdaptiveStreamingDecision.Reason?
    private var writes = 0

    /// Lock-taking writes so far (tests: the off state must not write per frame).
    var writeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return writes
    }

    func noteVideoPayload(bytes count: Int, now: TimeInterval) {
        addPayload(bytes: Int64(max(count, 0)), firstSendAt: now)
    }

    /// Adds payload counted on the sender's queue since the last publish.
    func addPayload(bytes count: Int64, firstSendAt first: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        writes &+= 1
        if firstSendAt == nil { firstSendAt = first }
        bytes &+= max(count, 0)
    }

    func update(plan: AdaptiveStreamingPlan?, dataPolicy: NetworkCost.DataPolicy,
                lastReason: AdaptiveStreamingDecision.Reason?) {
        lock.lock(); defer { lock.unlock() }
        writes &+= 1
        self.plan = plan
        self.dataPolicy = dataPolicy
        if let lastReason { self.lastReason = lastReason }
    }

    func snapshot(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        var average: Double?
        if let firstSendAt, now - firstSendAt >= 1 {
            average = Double(bytes) * 8 / (now - firstSendAt)
        }
        return Snapshot(videoPayloadBytes: bytes, averageBitsPerSecond: average, plan: plan,
                        dataPolicy: dataPolicy, lastReason: lastReason)
    }
}

/// Per-receiver glue between the sender and the phase 1 controller. Every
/// mutating call happens on the sender's queue; the plan and the capture
/// sizing are also read from capture-start code off the queue, so those are
/// lock-protected.
final class AdaptiveStreamingCoordinator: @unchecked Sendable {
    /// What configures the controller, rebuilt by the sender on every tick
    /// while the controller runs (never while it is off).
    struct Inputs: Equatable, Sendable {
        var mode: RefreshNegotiation.DisplayMode
        var profile: StreamingProfile
        var customFPS: Int?
        var receiverMaxFPS: Int?
        var userMaxFPS: Int?
        var codec: StreamCodec
        var receiver: AdaptiveReceiverDisplay?
    }

    /// The sender's counters for one tick window (~2 s, the ping cadence).
    struct SenderWindow: Equatable, Sendable {
        var start: TimeInterval
        var end: TimeInterval
        /// ScreenCaptureKit frames with pixels, or composed Window view frames.
        var capturedFrames: Int
        var encoderDrops: Int
        var networkDrops: Int
        var thermal: AdaptiveThermalLevel
        var lowPower: Bool
        /// Mean submit → compressed-output time of the window's encodes
        /// (`MacSenderPipelineState`); nil when nothing was encoded.
        var encodeLatencyMs: Double? = nil
    }

    /// Work done so far (tests: with the switch off and no data saving, the
    /// coordinator must stay idle).
    struct WorkCounters: Equatable, Sendable {
        var activeTicks = 0
        var inputsBuilt = 0
        var samplesBuilt = 0
        var replans = 0
        var telemetryParsed = 0
    }

    let enabled: Bool
    let streamingMode: StreamingMode
    /// This pipeline's display mode (refreshed on every tick).
    private(set) var displayMode: RefreshNegotiation.DisplayMode
    let monitor = AdaptiveStreamingMonitor()
    weak var applier: AdaptiveStreamingApplying?
    /// Where decisions are recorded while diagnostics are on. Set once by
    /// the owning sender right after init, before any input arrives.
    var recorder: StreamDiagnosticsRecorder?
    private let log: (String) -> Void

    /// A source refresh below this is treated as unknown (no source cap):
    /// no real display refreshes that slowly, so a lower reading is noise.
    static let minimumSourceRefreshHz = 24
    /// At most one capture restart per this interval per receiver, whatever
    /// asked for it: the controller, a data-policy change, a clamp, a reset
    /// on reconnect or a managed/unmanaged flip (#123 A3). A restart asked
    /// for inside it waits (latest plan wins) while its bitrate/FPS part
    /// applies at once. One exception (#123 F2): the controller's own lower
    /// raster (a probe revert or a protective step down, which the controller
    /// already spaces itself) is never held. Measured from the later of the
    /// plan change and the restart that really ran (`noteAdaptiveRestartBegan`).
    static let restartIntervalSeconds = AdaptiveStreamingThresholds.standard.minRestartIntervalSeconds
    /// Data-policy changes use the same interval (kept name).
    static let policyRestartIntervalSeconds = restartIntervalSeconds
    /// No receiver telemetry for this long after some arrived: the
    /// controller stops managing and today's fixed point returns through the
    /// usual limits, until telemetry comes back (#123 F4). Five stale periods.
    static let telemetryLossSeconds = AdaptiveStreamingThresholds.standard.staleAfterSeconds * 5
    /// A bitrate change rebuilds the VideoToolbox session and sends a
    /// keyframe: at most one bitrate change per this interval (#123 A8),
    /// latest wins. FPS-only changes are not held.
    static let encoderRebuildIntervalSeconds = 4.0
    /// Leaving "Use less data" waits until saving has been in effect this
    /// long; a change toward saving never waits (#123 churn). A receiver
    /// that flips its preference or cost hint on every hello then gets at
    /// most one return to full quality per interval instead of an FPS or
    /// encoder update per hello. The same 20 s as the restart limit, so a
    /// return normally lands together with its own raster restart.
    static let saverMinimumDwellSeconds = restartIntervalSeconds

    private let lock = NSLock()
    /// The plan the pipeline runs (what the sender reads).
    private var planValue: AdaptiveStreamingPlan?
    private var sourceRefreshValue: Int?
    private var sizing: AdaptiveCaptureSizing?
    /// The size the running capture was started at.
    private var startedSize: AdaptivePixelSize?
    /// The capture scale that size matches; nil when it matched no plan at
    /// the time it was noted (a plan changed while the capture started).
    private var startedScale: Double?
    /// Some plan has asked for a raster other than today's, and no capture
    /// has since been verified at today's size with no plan. Otherwise every
    /// capture is sized exactly as before adaptive streaming existed, so no
    /// raster re-check may restart it (#123 F1: with the switch off and no
    /// data saving this stays false for the sender's whole life; after a
    /// data-saving episode it clears at the first start back at today's size).
    private var rasterManaged = false
    /// Capture starts in a row whose size matched no plan. A restart that
    /// cannot produce the planned size is not repeated without end: after
    /// `maximumUnmatchedStarts` the running capture is kept until the plan's
    /// raster changes (#123 churn review).
    private var unmatchedStarts = 0
    static let maximumUnmatchedStarts = 2

    private(set) var hello: AdaptiveHelloFields?
    /// The policy the evidence asks for (diagnostics and the UI read it).
    private(set) var dataPolicy = NetworkCost.PolicyDecision(policy: .normal, reason: .notReported)
    /// The policy the plan and the controller run. Follows `dataPolicy` at
    /// once toward saving; only the raster part of the plan it leads to can
    /// be held by the restart limit (`gated`), never its bitrate or FPS part
    /// (#123 F6). Away from saving it follows after `saverDwellSeconds`
    /// (`requestDataPolicy`), latest request wins.
    private(set) var appliedDataPolicy: NetworkCost.DataPolicy = .normal
    /// When saving began to cost this pipeline something (saver applied
    /// while a capture runs). nil while saving is not in effect, or when it
    /// was applied before the first capture (no live change to undo then).
    private(set) var saverInEffectSince: TimeInterval?
    private let saverDwellSeconds: TimeInterval
    /// The plan the controller and policy ask for. Differs from `plan`
    /// only while a rate limit holds part of it.
    private(set) var desiredPlan: AdaptiveStreamingPlan?
    /// When this coordinator last applied a capture restart (any origin), or
    /// a restart it asked for really began, whichever is later (#123 F6).
    private(set) var lastRestartAt: TimeInterval?
    /// When the controller last received a telemetry sample; nil before the first.
    private(set) var lastTelemetryAt: TimeInterval?
    /// Telemetry stopped for `telemetryLossSeconds`: the controller's point
    /// is not used (the plan follows today's fixed policy) until it resumes.
    private(set) var telemetryLost = false
    /// When the previous tick ran, to measure a window in which no video
    /// was sent (see the telemetry-loss clock in `tick`).
    private var lastTickAt: TimeInterval?
    /// When it last applied any change (every path rebuilds the encoder).
    private(set) var lastEncoderRebuildAt: TimeInterval?
    private(set) var routeEpoch: UInt64 = 0
    private(set) var generation: UInt64 = 0
    private(set) var lastDecision: AdaptiveStreamingDecision?
    private(set) var work = WorkCounters()
    /// The running controller's configuration (diagnostics and tests).
    var controllerConfiguration: AdaptiveStreamingController.Configuration? { controller?.configuration }
    private var senderCost: NetworkCost.EndpointReport?
    private var controller: AdaptiveStreamingController?
    private var pendingTelemetry: AdaptiveReceiverTelemetry?
    private var sentFrames = 0
    private var sentBytes = 0
    private var unpublishedPayload: Int64 = 0
    private var firstPayloadAt: TimeInterval?
    private var lastRecordedReason: AdaptiveStreamingDecision.Reason?

    init(enabled: Bool, streamingMode: StreamingMode?, displayMode: RefreshNegotiation.DisplayMode,
         recorder: StreamDiagnosticsRecorder? = nil,
         saverDwellSeconds: TimeInterval = AdaptiveStreamingCoordinator.saverMinimumDwellSeconds,
         log: @escaping (String) -> Void = { _ in }) {
        self.enabled = enabled
        self.displayMode = displayMode
        self.saverDwellSeconds = saverDwellSeconds
        // A sender built without a reported mode is a test or a legacy
        // caller: treat it like Custom (never managed).
        self.streamingMode = streamingMode ?? .custom
        self.recorder = recorder
        self.log = log
    }

    // MARK: Read side (any thread)

    var plan: AdaptiveStreamingPlan? {
        lock.lock(); defer { lock.unlock() }
        return planValue
    }

    var sourceRefreshHz: Int? {
        lock.lock(); defer { lock.unlock() }
        return sourceRefreshValue
    }

    /// True while this pipeline runs the controller: the Mac adds the
    /// announce key to its ping. Fixed for the coordinator's life.
    var announcesAdaptive: Bool { enabled && streamingMode == .automatic }

    /// The Mirror/Extend source cap applies with the switch on, to every
    /// receiver this coordinator serves, old ones included (PROTOCOL.md 6.20).
    func resolveFPS(_ today: StreamingFPSPolicy.Result) -> StreamingFPSPolicy.Result {
        lock.lock()
        let plan = planValue
        let source = announcesAdaptive ? sourceRefreshValue : nil
        lock.unlock()
        return AdaptiveStreamingPlanner.resolveFPS(today: today, plan: plan, sourceCapFPS: source)
    }

    func encoderBitrate(today: Int) -> Int {
        AdaptiveStreamingPlanner.resolveBitrate(today: today, plan: plan)
    }

    func captureScale(today: Double) -> Double {
        AdaptiveStreamingPlanner.resolveScale(today: today, plan: plan)
    }

    /// The source's distinct-frame cadence (any thread). Kept for the
    /// diagnostics context even while the controller is off. Below
    /// `minimumSourceRefreshHz` it is unknown (no cap).
    func setSourceRefresh(_ hz: Int?) {
        lock.lock(); defer { lock.unlock() }
        sourceRefreshValue = hz.flatMap { $0 >= Self.minimumSourceRefreshHz ? $0 : nil }
    }

    /// A capture (re)started at `width`×`height`, sized by `sizing` (#123
    /// A4/A5). The scale is not taken on trust: the capture matches the
    /// current plan only if the plan's size is exactly what started, so a
    /// plan that changed while the capture was being set up is still seen as
    /// unapplied (`captureNeedsRasterRestart`).
    func noteCaptureStarted(sizing newSizing: AdaptiveCaptureSizing, width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        let started = AdaptivePixelSize(width: width, height: height)
        let planned = newSizing.todayScale * (planValue?.rasterScale ?? 1)
        sizing = newSizing
        startedSize = started
        startedScale = newSizing.matches(started, scale: planned) ? planned : nil
        // No plan, and this capture really has today's size: nothing
        // adaptive is left to fix, so every later start is again sized and
        // checked exactly as before adaptive streaming, until a plan asks
        // for another raster again (`replan`). Without this, a "Use less
        // data" episode with the switch off kept the re-check armed for the
        // sender's life (#123 churn, part 3).
        unmatchedStarts = startedScale == nil ? unmatchedStarts + 1 : 0
        // The same when restarting did not produce today's size: the usual
        // sizing path made this capture, so it is today's capture.
        if planValue == nil, startedScale != nil || unmatchedStarts > Self.maximumUnmatchedStarts {
            rasterManaged = false
        }
    }

    /// A capture started at `width`×`height` with `scale` applied and no
    /// decode ceiling (Window view's canvas, tests): its scale-1.0 raster is
    /// that size divided by the scale.
    func noteCaptureStarted(width: Int, height: Int, scale: Double) {
        guard width > 0, height > 0, scale > 0, scale.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        sizing = AdaptiveCaptureSizing(sourceWidth: Double(width) / scale, sourceHeight: Double(height) / scale,
                                       todayScale: 1, maxWide: nil, maxHigh: nil)
        startedSize = AdaptivePixelSize(width: width, height: height)
        startedScale = scale
        unmatchedStarts = 0
    }

    /// True when the running capture does not have the size the plan now
    /// asks for (`today` × plan raster): a deferred or lost adaptive raster
    /// restart still has work to do. A raster step whose size equals the
    /// running one (the decode ceiling) needs no restart.
    /// Never true before any plan asked for a non-today raster, or after a
    /// capture with no plan was verified at today's size (#123 F1): the
    /// sizing here is re-read at preparation time, so a display-mode change
    /// or a missing mode between sizing and preparation could otherwise read
    /// as a raster to fix and restart capture with the switch off.
    func captureNeedsRasterRestart(today: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard rasterManaged, unmatchedStarts <= Self.maximumUnmatchedStarts,
              let startedSize, let sizing else { return false }
        let desired = today * (planValue?.rasterScale ?? 1)
        if let startedScale { return !sizing.capturesTheSame(startedScale, desired) }
        guard sizing.captureSize(scale: desired) != nil else { return false }
        return !sizing.matches(startedSize, scale: desired)
    }

    /// Whether a plan asked for a raster other than today's and the capture
    /// has not been verified back at today's size since (any thread).
    var hasManagedRaster: Bool {
        lock.lock(); defer { lock.unlock() }
        return rasterManaged
    }

    private var captureStarted: Bool {
        lock.lock(); defer { lock.unlock() }
        return startedSize != nil
    }

    /// Sender queue: a raster restart this coordinator asked for really
    /// began (planned, re-checked after a start, held by the lock screen or
    /// by another rebuild). The limits count from now, and the controller
    /// learns the restart time too, so its own raster steps wait for the
    /// same interval instead of being held here behind its back (#123 F2/F6).
    func noteAdaptiveRestartBegan(now: TimeInterval) {
        lastRestartAt = max(lastRestartAt ?? now, now)
        // A capture restart rebuilds the encoder too.
        lastEncoderRebuildAt = max(lastEncoderRebuildAt ?? now, now)
        if var controller {
            controller.noteCaptureRestarted(at: now)
            self.controller = controller
        }
    }

    /// Whether going from raster `old` to `new` changes the captured size.
    private func rasterChangeRestarts(from old: Double, to new: Double) -> Bool {
        guard abs(old - new) > 1e-9 else { return false }
        lock.lock()
        let sizing = self.sizing
        lock.unlock()
        guard let sizing else { return true }
        return !sizing.capturesTheSame(sizing.todayScale * old, sizing.todayScale * new)
    }

    /// The pipeline path from `old` to `new`, where a raster change that
    /// keeps the captured size (decode ceiling) is not a capture restart.
    func applyPath(from old: AdaptiveStreamingPlan?, to new: AdaptiveStreamingPlan?) -> AdaptiveApplyPath {
        let path = AdaptiveStreamingPlanner.applyPath(from: old, to: new)
        guard path == .captureRestart,
              !rasterChangeRestarts(from: old?.rasterScale ?? 1, to: new?.rasterScale ?? 1) else { return path }
        var sameRaster = old ?? AdaptiveStreamingPlan(rasterScale: 1, bitrate: AdaptiveStreamingLadder.fixedPolicyBitrate,
                                                      fpsCap: nil, origin: new?.origin ?? .controller)
        sameRaster.rasterScale = new?.rasterScale ?? 1
        return AdaptiveStreamingPlanner.applyPath(from: sameRaster, to: new)
    }

    // MARK: Inputs (sender queue)

    /// Nothing to do: the switch is off (or Custom), no data saving is in
    /// effect or pending, and the plan is today's. Every input then returns
    /// at once: no input building, no replanning, no per-frame lock.
    private var isIdle: Bool {
        !announcesAdaptive && appliedDataPolicy == .normal && desiredPlan == nil && plan == nil
    }

    /// An accepted hello (first or re-sent).
    func helloAccepted(_ fields: AdaptiveHelloFields, now: TimeInterval) {
        hello = fields
        updateDataPolicy(now: now)
        guard !isIdle else { return }
        replan(now: now)
    }

    /// The live media connection's path. Older or equal epochs are stale
    /// route callbacks and are ignored.
    @discardableResult
    func senderPathChanged(_ report: NetworkCost.EndpointReport, epoch: UInt64, now: TimeInterval) -> Bool {
        guard epoch > routeEpoch else { return false }
        routeEpoch = epoch
        senderCost = report
        if var controller {
            let decision = controller.routeDidChange(epoch: epoch, now: now)
            self.controller = controller
            note(decision, now: now)
        }
        updateDataPolicy(now: now)
        guard !isIdle else { return true }
        replan(now: now)
        return true
    }

    /// A receiver `stats` message. Parsed only while the controller runs:
    /// with the switch off its telemetry is never used.
    func receiverStats(json object: [String: Any]) {
        guard announcesAdaptive else { return }
        work.telemetryParsed += 1
        receiverStats(AdaptiveReceiverTelemetry.parse(object))
    }

    func receiverStats(_ telemetry: AdaptiveReceiverTelemetry?) {
        guard let telemetry else { return }
        pendingTelemetry = telemetry
    }

    /// Every video send completion (sender queue): plain counters, no lock.
    func noteVideoSent(bytes: Int, now: TimeInterval) {
        let count = max(bytes, 0)
        if firstPayloadAt == nil { firstPayloadAt = now }
        unpublishedPayload &+= Int64(count)
        guard announcesAdaptive else { return }
        sentFrames += 1
        sentBytes += count
    }

    /// Hands the payload counted since the last call to the UI monitor (one
    /// lock per tick, and none when nothing was sent).
    func publishUsage() {
        guard unpublishedPayload > 0, let first = firstPayloadAt else { return }
        monitor.addPayload(bytes: unpublishedPayload, firstSendAt: first)
        unpublishedPayload = 0
    }

    /// Once per sender ping window. `generation` is the connection
    /// generation: a newer one (reconnect) resets the controller. `inputs`
    /// and `window` are only built while there is work to do.
    func tick(generation newGeneration: UInt64, mode: RefreshNegotiation.DisplayMode? = nil,
              inputs makeInputs: @autoclosure () -> Inputs?, window makeWindow: @autoclosure () -> SenderWindow,
              now: TimeInterval) {
        publishUsage()
        if let mode { displayMode = mode }
        let previousTickAt = lastTickAt
        lastTickAt = now
        defer {
            sentFrames = 0
            sentBytes = 0
        }
        guard !isIdle else { return }
        work.activeTicks += 1
        if newGeneration != generation {
            generation = newGeneration
            pendingTelemetry = nil
            lastTelemetryAt = nil
            telemetryLost = false
            if var controller {
                let window = makeWindow()
                let decision = controller.reset(generation: newGeneration, routeEpoch: routeEpoch,
                                                thermal: window.thermal, power: window.lowPower ? .lowPower : .normal,
                                                now: now)
                self.controller = controller
                note(decision, now: now)
            }
        }
        // A return from saving that waited for its dwell applies here when
        // no hello or route change comes after it.
        requestDataPolicy(dataPolicy.policy, now: now)
        guard announcesAdaptive else {
            replan(now: now)
            return
        }
        work.inputsBuilt += 1
        let inputs = makeInputs()
        if let inputs { displayMode = inputs.mode }
        if let inputs, let configuration = configuration(for: inputs) {
            if var controller {
                if controller.configuration != configuration {
                    let decision = controller.reconfigure(configuration, now: now)
                    self.controller = controller
                    note(decision, now: now)
                }
            } else {
                let created = AdaptiveStreamingController(configuration: configuration, generation: generation,
                                                          routeEpoch: routeEpoch, dataPolicy: appliedDataPolicy)
                controller = created
                note(created.initialDecision(), now: now)
            }
        }
        if var controller {
            let decision: AdaptiveStreamingDecision
            if let telemetry = pendingTelemetry {
                if telemetryLost {
                    // Telemetry is back after the loss: manage again from the
                    // initial point, with none of the stale history (#123 F4).
                    telemetryLost = false
                    note(controller.reset(generation: generation, routeEpoch: routeEpoch, now: now), now: now)
                    log("adaptive: receiver telemetry is back — managing again from the initial point")
                }
                lastTelemetryAt = now
                work.samplesBuilt += 1
                decision = controller.ingest(Self.makeSample(
                    generation: generation, routeEpoch: routeEpoch, mode: controller.configuration.mode,
                    window: makeWindow(), sentFrames: sentFrames, sentBytes: sentBytes, telemetry: telemetry,
                    dataPolicy: appliedDataPolicy, now: now))
                pendingTelemetry = nil
            } else {
                decision = controller.tick(now: now)
                if sentFrames == 0, let last = lastTelemetryAt, let previousTickAt, now > previousTickAt {
                    // No video left in this window (a still screen, video
                    // off): the receiver reports on frames it presents, so
                    // it had nothing to report. Its silence here is not
                    // lost telemetry; the loss clock does not run.
                    lastTelemetryAt = min(now, last + (now - previousTickAt))
                }
                if !telemetryLost, let last = lastTelemetryAt, now - last >= Self.telemetryLossSeconds {
                    // A lowered point is never kept on old evidence: back to
                    // today's fixed point, through the usual limits (#123 F4).
                    telemetryLost = true
                    log("adaptive: no receiver telemetry for \(Int(now - last)) s — back to the fixed policy")
                }
            }
            self.controller = controller
            note(decision, now: now)
        }
        replan(now: now)
    }

    // MARK: Sample builder (the only one production uses)

    /// One controller sample from the sender's window and the receiver's
    /// `stats` telemetry: exactly what production feeds the controller. The
    /// simulation and the tests build their samples here too, so they can't
    /// feed a field production never sets (#123 A1).
    static func makeSample(generation: UInt64, routeEpoch: UInt64, mode: RefreshNegotiation.DisplayMode,
                           window: SenderWindow, sentFrames: Int, sentBytes: Int,
                           telemetry: AdaptiveReceiverTelemetry, dataPolicy: NetworkCost.DataPolicy,
                           now: TimeInterval) -> AdaptiveStreamingSample {
        let seconds = max(now - window.start, 0.001)
        var s = AdaptiveStreamingSample(generation: generation, routeEpoch: routeEpoch, mode: mode,
                                        windowStart: window.start, windowEnd: now)
        let captured = Double(window.capturedFrames) / seconds
        s.sourceUniqueFPS = captured
        s.captureFPS = captured
        s.encodedFPS = Double(sentFrames) / seconds
        s.deliveredFPS = telemetry.deliveredFPS
        s.decodedFPS = telemetry.decodedFPS
        s.enqueuedFPS = telemetry.enqueuedFPS
        s.encodeQueueAgeMs = window.encodeLatencyMs
        s.decodeTimeP95Ms = telemetry.decodeP95Ms
        s.presentationQueueAgeMs = telemetry.presentationAgeMs
        s.drops = AdaptiveStreamingSample.Drops(encoder: window.encoderDrops, network: window.networkDrops,
                                                receiverLate: telemetry.lateDrops ?? 0)
        s.rttMs = telemetry.rttMs
        s.jitterMs = telemetry.jitterMs
        // Share of the frames that reached the send gate and found it full.
        s.sendBackpressure = Double(window.networkDrops) / Double(max(window.networkDrops + sentFrames, 1))
        s.payloadBytesPerSecond = Double(sentBytes) / seconds
        s.senderThermal = window.thermal
        s.receiverThermal = telemetry.thermal
        s.power = window.lowPower || telemetry.lowPower == true ? .lowPower : .normal
        s.dataPolicy = dataPolicy
        return s
    }

    // MARK: Internals

    /// Ladder steps relative to the native size before the decode ceiling;
    /// steps that would capture the same size as the next higher one are
    /// dropped, so a step never restarts capture for nothing (#123 A4).
    static func distinctRasterSteps(_ steps: [Double], sizing: AdaptiveCaptureSizing) -> [Double] {
        var kept: [Double] = []
        for step in steps.sorted(by: >) {
            if let last = kept.last, sizing.capturesTheSame(sizing.todayScale * last, sizing.todayScale * step) {
                continue
            }
            kept.append(step)
        }
        return kept.reversed()
    }

    private func configuration(for inputs: Inputs) -> AdaptiveStreamingController.Configuration? {
        lock.lock()
        let sizing = self.sizing
        let source = sourceRefreshValue
        lock.unlock()
        guard let sizing, let native = sizing.nativeSize, native.width > 0, native.height > 0,
              let top = sizing.captureSize(scale: sizing.todayScale) else { return nil }
        // FPS capability (H.264's macroblock guard) at the largest raster
        // that is really encoded: today's size after the decode ceiling.
        let negotiation = RefreshNegotiation.negotiate(RefreshNegotiation.Input(
            mode: inputs.mode, profile: inputs.profile, customFPS: inputs.customFPS, sourceRefreshHz: source,
            receiverMaxFPS: inputs.receiverMaxFPS, receiverEffectiveRefreshHz: hello?.effectiveRefreshHz,
            userMaxFPS: inputs.userMaxFPS, encodeWidth: top.width, encodeHeight: top.height,
            codec: inputs.codec))
        var ladder = AdaptiveStreamingLadder.standard
        if inputs.mode == .window {
            // Window view composes into a fixed canvas: raster is not a
            // dimension there (bitrate and FPS only).
            ladder.rasterSteps = [1.0]
            ladder.saverRasterTop = 1.0
        } else {
            ladder.rasterSteps = Self.distinctRasterSteps(ladder.rasterSteps, sizing: sizing)
        }
        return AdaptiveStreamingController.Configuration(
            streamingMode: streamingMode, mode: inputs.mode, negotiation: negotiation,
            nativeEncodeWidth: native.width, nativeEncodeHeight: native.height, receiver: inputs.receiver,
            receiverTelemetryAvailable: hello?.telemetry == true, ladder: ladder,
            maxEncodeWidth: sizing.maxWide, maxEncodeHeight: sizing.maxHigh)
    }

    private func updateDataPolicy(now: TimeInterval) {
        // Mac-side evidence: only the Mac's own Low Data Mode counts.
        let sender = senderCost.map(NetworkCost.macSidePolicyEvidence) ?? .unknown
        let path = NetworkCost.combine(sender: sender, receiver: hello?.cost ?? .unknown)
        dataPolicy = NetworkCost.receiverDataPolicy(path: path, preference: hello?.saveData,
                                                    answer: hello?.saveDataAnswer)
        requestDataPolicy(dataPolicy.policy, now: now)
    }

    /// The one data-policy gate (#123 churn). Toward saving: applies at
    /// once; only the raster part of the plan it leads to can wait for the
    /// restart limit (`gated`), never its FPS and bitrate parts (#123 F6,
    /// PROTOCOL.md 6.20). Away from saving (Automatic only): applies once
    /// `mayLeaveSaving`. Until then nothing changes and nothing is stored:
    /// `dataPolicy` keeps the latest request, which every later hello, route
    /// change and tick re-offers here, so a request back to saving simply
    /// cancels it and the last one always wins.
    private func requestDataPolicy(_ policy: NetworkCost.DataPolicy, now: TimeInterval) {
        guard policy != appliedDataPolicy else { return }
        if policy == .normal, streamingMode == .automatic, let since = saverInEffectSince,
           !mayLeaveSaving(since: since, now: now) {
            return
        }
        applyDataPolicy(policy, now: now)
    }

    /// Saving has been in effect for the dwell, and the return lands whole:
    /// if it restarts capture, the restart limit allows that now, so FPS and
    /// bitrate never come back ahead of the raster as a separate update.
    /// After a second dwell the return goes ahead regardless, so it is never
    /// put off for longer than that.
    private func mayLeaveSaving(since: TimeInterval, now: TimeInterval) -> Bool {
        let inEffect = now - since
        guard inEffect >= saverDwellSeconds else { return false }
        if inEffect >= 2 * saverDwellSeconds || restartAllowed(now: now) { return true }
        let returned = AdaptiveStreamingPlanner.plan(
            streamingMode: streamingMode, adaptiveEnabled: announcesAdaptive, dataPolicy: .normal,
            decision: managedDecision, mode: displayMode)
        return !rasterChangeRestarts(from: plan?.rasterScale ?? 1, to: returned?.rasterScale ?? 1)
    }

    /// The controller keeps its history (restart time, backoffs): it is
    /// told the policy, never replaced.
    private func applyDataPolicy(_ policy: NetworkCost.DataPolicy, now: TimeInterval) {
        appliedDataPolicy = policy
        saverInEffectSince = policy == .saver && captureStarted ? now : nil
        guard var controller else { return }
        let decision = controller.setDataPolicy(policy, now: now)
        self.controller = controller
        note(decision, now: now)
    }

    private func restartAllowed(now: TimeInterval) -> Bool {
        guard let lastRestartAt else { return true }
        return now - lastRestartAt >= Self.restartIntervalSeconds
    }

    private func encoderRebuildAllowed(now: TimeInterval) -> Bool {
        guard let lastEncoderRebuildAt else { return true }
        return now - lastEncoderRebuildAt >= Self.encoderRebuildIntervalSeconds
    }

    private func note(_ decision: AdaptiveStreamingDecision, now: TimeInterval) {
        lastDecision = decision
        guard let recorder, recorder.isEnabled else {
            lastRecordedReason = decision.reason
            return
        }
        if decision.isChange || decision.reason != lastRecordedReason {
            recorder.recordAdaptiveDecision(StreamDiagnosticsAdaptiveDecision(decision, atMs: StreamDiagnosticsClock.nowMs()))
        }
        lastRecordedReason = decision.reason
    }

    /// The one rate limiter for this receiver (#123 A3/A8): from the plan
    /// that runs to the plan wanted, holding back a raster change inside
    /// `restartIntervalSeconds` of the last capture restart and a bitrate
    /// change inside `encoderRebuildIntervalSeconds` of the last encoder
    /// rebuild. FPS always passes. What is held is re-evaluated on every
    /// tick against the latest wanted plan. The controller's own lower
    /// raster (a probe revert or a protective step down) is never held: the
    /// controller already spaces those, and holding them made it act on a
    /// point the pipeline was not running (#123 F2).
    private func gated(from applied: AdaptiveStreamingPlan?, to desired: AdaptiveStreamingPlan?,
                       now: TimeInterval) -> AdaptiveStreamingPlan? {
        guard desired != applied, captureStarted else { return desired }
        let fixedBitrate = AdaptiveStreamingLadder.fixedPolicyBitrate
        let appliedRaster = applied?.rasterScale ?? 1, appliedBitrate = applied?.bitrate ?? fixedBitrate
        var raster = desired?.rasterScale ?? 1, bitrate = desired?.bitrate ?? fixedBitrate
        var held = false
        var restarts = rasterChangeRestarts(from: appliedRaster, to: raster)
        let controllerStepsDown = desired?.origin == .controller && raster < appliedRaster - 1e-9
        if restarts, !controllerStepsDown, !restartAllowed(now: now) {
            raster = appliedRaster
            restarts = false
            held = true
        }
        // A capture restart rebuilds the encoder anyway: no separate limit.
        if bitrate != appliedBitrate, !restarts, !encoderRebuildAllowed(now: now) {
            bitrate = appliedBitrate
            held = true
        }
        guard held else { return desired }
        if desired == nil, abs(raster - 1) <= 1e-9, bitrate == fixedBitrate { return nil }
        return AdaptiveStreamingPlan(rasterScale: raster, bitrate: bitrate, fpsCap: desired?.fpsCap,
                                     origin: desired?.origin ?? applied?.origin ?? .controller)
    }

    /// The controller's decision while it manages this receiver.
    private var managedDecision: AdaptiveStreamingDecision? {
        controller == nil || telemetryLost ? nil : lastDecision
    }

    private func replan(now: TimeInterval) {
        work.replans += 1
        let wanted = AdaptiveStreamingPlanner.plan(
            streamingMode: streamingMode, adaptiveEnabled: announcesAdaptive, dataPolicy: appliedDataPolicy,
            decision: managedDecision, mode: displayMode)
        desiredPlan = wanted
        let oldPlan = plan
        let newPlan = gated(from: oldPlan, to: wanted, now: now)
        monitor.update(plan: newPlan, dataPolicy: appliedDataPolicy, lastReason: lastDecision?.reason)
        guard newPlan != oldPlan else { return }
        let path = applyPath(from: oldPlan, to: newPlan)
        lock.lock()
        if abs((newPlan?.rasterScale ?? 1) - (planValue?.rasterScale ?? 1)) > 1e-9 { unmatchedStarts = 0 }
        planValue = newPlan
        if let raster = newPlan?.rasterScale, abs(raster - 1) > 1e-9 { rasterManaged = true }
        lock.unlock()
        if path == .captureRestart, captureStarted { lastRestartAt = now }
        if path != .none { lastEncoderRebuildAt = now }
        let reason = lastDecision.map { "\($0.action.rawValue)/\($0.reason.rawValue) cause=\($0.cause.rawValue)" } ?? "-"
        let heldNote = newPlan == wanted ? "" : " held=\(wanted.map(String.init(describing:)) ?? "today")"
        log("adaptive: \(oldPlan.map(String.init(describing:)) ?? "today") → \(newPlan.map(String.init(describing:)) ?? "today") "
            + "path=\(path.rawValue) decision=\(reason) data=\(appliedDataPolicy.rawValue) "
            + "evidence=\(dataPolicy.policy.rawValue)/\(dataPolicy.reason.rawValue)\(heldNote)")
        if path != .none { applier?.adaptiveApply(path) }
    }
}

/// Who may tear down and rebuild a sender's capture (one at a time), and
/// what runs next (#123 F3). User-driven geometry (an Extend rotation or
/// shape change, a recovery rebuild) always wins over adaptive tuning: a
/// geometry request that arrives while an adaptive raster restart holds the
/// pipeline is queued and runs as soon as it finishes, never dropped; an
/// adaptive restart that arrives while anything holds it waits, and runs
/// only after every queued geometry rebuild. Pure value type: the sender
/// keeps one on `queue`.
struct CaptureRebuildArbiter: Equatable, Sendable {
    enum Owner: Equatable, Sendable {
        case geometry
        case adaptiveRaster
    }

    enum Next: Equatable, Sendable {
        case none
        /// Run the geometry reconfigure for the latest hello.
        case geometry
        /// Run the deferred adaptive raster restart (if still needed).
        case adaptiveRaster
    }

    private(set) var owner: Owner?
    private(set) var pendingGeometry = false
    private(set) var pendingAdaptiveRaster = false
    /// `finish` handed the pipeline to the queued owner, which has not
    /// started yet: its own request takes it (nothing can jump in between),
    /// except that geometry may still take an adaptive turn.
    private(set) var reserved = false

    var isBusy: Bool { owner != nil }

    /// A user-driven geometry rebuild wants the pipeline. True: it owns it
    /// now. False: a geometry rebuild is already running (it loops on the
    /// latest hello itself), or it was queued behind an adaptive restart.
    mutating func requestGeometry() -> Bool {
        switch owner {
        case nil:
            owner = .geometry
            pendingGeometry = false
            return true
        case .geometry:
            guard reserved else { return false }
            reserved = false
            return true
        case .adaptiveRaster:
            if reserved {
                // The adaptive restart has not started: geometry goes first,
                // the adaptive restart waits behind it.
                owner = .geometry
                reserved = false
                pendingAdaptiveRaster = true
                return true
            }
            pendingGeometry = true
            return false
        }
    }

    /// An adaptive raster restart wants the pipeline. True: it owns it now.
    /// False: deferred until the pipeline is free and no geometry waits.
    mutating func requestAdaptiveRaster() -> Bool {
        if owner == .adaptiveRaster, reserved {
            reserved = false
            return true
        }
        guard owner == nil, !pendingGeometry else {
            pendingAdaptiveRaster = true
            return false
        }
        owner = .adaptiveRaster
        pendingAdaptiveRaster = false
        return true
    }

    /// The owner finished or gave up (also: a reserved turn that will not
    /// run). Hands the pipeline to what waits, geometry first, and returns it.
    mutating func finish() -> Next {
        owner = nil
        reserved = false
        if pendingGeometry {
            pendingGeometry = false
            owner = .geometry
            reserved = true
            return .geometry
        }
        if pendingAdaptiveRaster {
            pendingAdaptiveRaster = false
            owner = .adaptiveRaster
            reserved = true
            return .adaptiveRaster
        }
        return .none
    }
}

/// Wording for the Streaming page's per-device rows.
enum AdaptiveUsageText {
    static func payload(_ snapshot: AdaptiveStreamingMonitor.Snapshot) -> String {
        let megabytes = Double(snapshot.videoPayloadBytes) / 1_000_000
        let amount = megabytes >= 1000
            ? String(format: "%.2f GB", megabytes / 1000)
            : String(format: "%.1f MB", megabytes)
        guard let bps = snapshot.averageBitsPerSecond else { return amount }
        return amount + String(format: " · %.1f Mbit/s average", bps / 1_000_000)
    }

    /// nil while today's fixed Automatic point runs.
    static func plan(_ snapshot: AdaptiveStreamingMonitor.Snapshot) -> String? {
        guard let plan = snapshot.plan else { return nil }
        let source = plan.origin == .dataSaver ? "Saving data" : "Adaptive"
        let fps = plan.fpsCap.map { " · up to \($0) fps" } ?? ""
        return "\(source): \(Int((plan.rasterScale * 100).rounded()))% · "
            + String(format: "%.0f Mbit/s", Double(plan.bitrate) / 1_000_000) + fps
    }
}
