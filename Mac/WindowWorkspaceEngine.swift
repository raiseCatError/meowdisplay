import AppKit
import ApplicationServices
import Security
import CoreImage
import CoreMedia
import Metal
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

// Window mode for one receiver: native per-window capture
// (`SCContentFilter(desktopIndependentWindow:)`), composited on the GPU into
// one canvas the size of the receiver's panel, encoded by the session's
// existing encoder. No virtual display, and no Mac window is moved, resized
// or put on another Space. See WINDOW_MODE.md for the measurements behind it.

// MARK: - One window's stream

/// A pane stream's capture size and rate (#256).
struct TileCaptureSettings: Equatable, Sendable {
    var width: Int
    var height: Int
    var fps: Int

    init(size: CGSize, fps: Int) {
        width = Int(size.width)
        height = Int(size.height)
        self.fps = max(fps, 1)
    }
}

/// How one `WindowTileCapture.applyRequested()` ended (#256).
enum TileRetuneOutcome: Equatable, Sendable {
    /// The stream now has the latest request.
    case applied
    /// It already had it.
    case unchanged
    /// A change already running for this stream takes the request up.
    case coalesced
    /// ScreenCaptureKit refused the latest change (its error code). The stream keeps what it had.
    case failed(Int)
    /// The stream stopped. Nothing was applied to it after that.
    case stopped
}

/// One `WindowTileCapture.applyRequested()`: how it ended, and how many changes it recorded as
/// applied on the way. A call that takes up coalesced requests can apply more than one, and one
/// can be applied before a later one fails (#256).
struct TileRetuneResult: Equatable, Sendable {
    var outcome: TileRetuneOutcome
    var accepted = 0
}

final class WindowTileCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// One captured frame: the pixels, where the source's content sits in them (ScreenCaptureKit
    /// pads to the configured size, e.g. 1200x656 content in a 1200x800 buffer, measured), and
    /// the source's own size in points (Stage Manager can't fake this one).
    struct Frame {
        var pixels: CVPixelBuffer
        /// Content in buffer pixels, top-left origin.
        var content: CGRect
        var sourcePoints: CGSize?
    }

    /// What the stream has said so far, for the tile's health (`TileCaptureWatch`).
    struct Health: Equatable {
        var startedAt: TimeInterval = 0
        var firstCompleteAt: TimeInterval?
        var lastCompleteAt: TimeInterval?
        var lastAnyAt: TimeInterval?
        var lastStatus: SCFrameStatus?
        var completeFrames = 0
    }

    let tileID: String
    let windowID: UInt32
    let assignmentGeneration: UInt64
    private let lock = NSLock()
    private var latest: Frame?
    private var health = Health()
    private var stream: SCStream?
    /// Set by `stop()`, never cleared: a capture stopped while it was still starting must
    /// not come up afterwards with nobody holding its stream.
    private var stopRequested = false
    /// Under `lock`. What the engine last asked this stream for, in the order it decided (#256).
    private var requested: TileCaptureSettings?
    /// Under `lock`. What the live stream really has: set at start and by each change
    /// ScreenCaptureKit accepted for this stream, never by a refused or stale one.
    private var applied: TileCaptureSettings?
    /// Under `lock`. One configuration change at a time per stream; requests made meanwhile
    /// are taken up by the change already running, latest first.
    private var applying = false
    private let outputQueue = DispatchQueue(label: "meow.workspace.tile", qos: .userInteractive)
    var onFrame: (@Sendable () -> Void)?
    var onStop: (@Sendable (Int) -> Void)?
    /// A status other than `.complete` changed (suspended, idle, blank...).
    var onStatus: (@Sendable (SCFrameStatus) -> Void)?
    /// Applies a configuration to the live stream: ScreenCaptureKit's `updateConfiguration`.
    /// Tests pass their own, so no capture runs there.
    private let reconfigure: @Sendable (SCStream, SCStreamConfiguration) async throws -> Void

    init(tileID: String, windowID: UInt32, assignmentGeneration: UInt64,
         reconfigure: @escaping @Sendable (SCStream, SCStreamConfiguration) async throws -> Void = { try await $0.updateConfiguration($1) }) {
        self.tileID = tileID
        self.windowID = windowID
        self.assignmentGeneration = assignmentGeneration
        self.reconfigure = reconfigure
        // The first-frame wait counts from now: a Full Desktop pane asks macOS for its content
        // before its stream exists, and with no start time the watch called it stalled at once.
        health = Health(startedAt: ProcessInfo.processInfo.systemUptime)
    }

    /// The whole window. Never `sourceRect`: on a single-window filter it returns the crop at
    /// 1:1 in a corner of the buffer instead of scaling it (measured), so zoom is applied when composing.
    func start(window: SCWindow, size: CGSize, fps: Int) async throws {
        try await start(filter: SCContentFilter(desktopIndependentWindow: window), size: size, fps: fps)
    }

    /// A whole display (Full Desktop in a tile). MeowDisplay's own windows are left out.
    func start(display: SCDisplay, size: CGSize, fps: Int) async throws {
        let own = (try? await ShareableContent.content())?
            .applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier } ?? []
        try await start(filter: SCContentFilter(display: display, excludingApplications: own, exceptingWindows: []),
                        size: size, fps: fps)
    }

    /// The stream's whole configuration for `settings`. Every change sends all of it, so a
    /// live change never resets the rest (#172).
    static func configuration(_ settings: TileCaptureSettings) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = settings.width
        config.height = settings.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(settings.fps))
        config.showsCursor = false   // the receiver draws one workspace pointer
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        config.capturesAudio = false
        if #available(macOS 14.2, *) { config.ignoreShadowsSingleWindow = true }
        return config
    }

    private func start(filter: SCContentFilter, size: CGSize, fps: Int) async throws {
        let settings = TileCaptureSettings(size: size, fps: fps)
        let s = SCStream(filter: filter, configuration: Self.configuration(settings), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        let installed = lock.withLock { () -> Bool in
            guard !stopRequested else { return false }
            stream = s
            requested = settings
            applied = settings
            health = Health(startedAt: ProcessInfo.processInfo.systemUptime)
            return true
        }
        guard installed else { throw CancellationError() }
        try await s.startCapture()
        // stop() may have run while startCapture was in flight: it took the stream and
        // asked it to stop before it had started, which doesn't stick. Stop it now.
        if lock.withLock({ stopRequested }) {
            try? await s.stopCapture()
            throw CancellationError()
        }
    }

    /// Re-size or re-rate without restarting (the last frame stays), step one: records what the
    /// tile wants now. Call it where the engine decides (its queue), so a later decision always
    /// wins whatever order the tasks applying them run in. Returns true when the live stream
    /// doesn't have these settings yet, so `applyRequested()` should run.
    func request(size: CGSize, fps: Int) -> Bool {
        let wanted = TileCaptureSettings(size: size, fps: fps)
        return lock.withLock {
            guard stream != nil, !stopRequested else { return false }
            requested = wanted
            return wanted != applied
        }
    }

    /// Step two: brings the live stream to the latest requested settings, one change at a time.
    /// A change that fails is not recorded as applied, so the next request for the same settings
    /// tries again; nothing retries on its own. A stream stopped meanwhile is left alone.
    func applyRequested() async -> TileRetuneResult {
        var outcome = TileRetuneOutcome.unchanged
        var accepted = 0
        var claimed = false
        while true {
            let next = lock.withLock { () -> (SCStream, TileCaptureSettings)? in
                guard !stopRequested, let stream else {
                    if claimed { applying = false }
                    outcome = .stopped
                    return nil
                }
                if !claimed {
                    // A change is already running: it takes this request up when it finishes.
                    guard !applying else { outcome = .coalesced; return nil }
                    applying = true
                    claimed = true
                }
                guard let wanted = requested, wanted != applied else { applying = false; return nil }
                return (stream, wanted)
            }
            guard let next else { return TileRetuneResult(outcome: outcome, accepted: accepted) }
            let (s, wanted) = next
            do {
                try await reconfigure(s, Self.configuration(wanted))
                let recorded = lock.withLock { () -> Bool in
                    // Only this stream, still running, has it now.
                    guard !stopRequested, stream === s else { return false }
                    applied = wanted
                    return true
                }
                if recorded { accepted += 1 }
                outcome = .applied
            } catch {
                let code = (error as NSError).code
                let retry = lock.withLock { () -> Bool in
                    // A newer request came in while this one failed: try that one. Each try
                    // answers a new request, so this can't spin.
                    if !stopRequested, stream === s, let latest = requested, latest != wanted { return true }
                    applying = false
                    return false
                }
                if !retry {
                    let stopped = lock.withLock { stopRequested || stream !== s }
                    return TileRetuneResult(outcome: stopped ? .stopped : .failed(code), accepted: accepted)
                }
                outcome = .failed(code)
            }
        }
    }

    /// What the live stream has (nil before it started and after it stopped).
    var appliedSettings: TileCaptureSettings? { lock.withLock { stream == nil ? nil : applied } }

    /// Tests: a stream that was never started stands in for a live one, at `size` and `fps`.
    func installStreamForTesting(_ s: SCStream, size: CGSize, fps: Int) {
        let settings = TileCaptureSettings(size: size, fps: fps)
        lock.withLock { stream = s; requested = settings; applied = settings }
    }

    func stop() async {
        let s = lock.withLock { () -> SCStream? in
            defer { stream = nil; latest = nil; stopRequested = true }
            return stream
        }
        try? await s?.stopCapture()
    }

    func latestFrame() -> Frame? { lock.withLock { latest } }
    var healthNow: Health { lock.withLock { health } }
    /// Complete frames arrived recently: the source is being captured.
    var isDelivering: Bool { lock.withLock { health.lastCompleteAt.map { ProcessInfo.processInfo.systemUptime - $0 < 2 } ?? false } }
    var hasFrame: Bool { lock.withLock { latest != nil } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first, let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var frame: Frame?
        if status == .complete, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            frame = Frame(pixels: pixels, content: Self.contentRect(info, pixels: pixels), sourcePoints: Self.sourcePoints(info))
        }
        let (current, changed) = lock.withLock { () -> (Bool, Bool) in
            guard self.stream === stream else { return (false, false) }
            let changed = health.lastStatus != status
            health.lastStatus = status
            health.lastAnyAt = now
            if let frame {
                // While the Privacy Shield asks for the login password panes keep their last
                // picture (a Full Desktop pane could show the prompt); health still counts.
                if !PrivacyShieldWindows.isUnlocking { latest = frame }
                health.completeFrames += 1
                health.lastCompleteAt = now
                if health.firstCompleteAt == nil { health.firstCompleteAt = now }
            }
            return (true, changed)
        }
        guard current else { return }
        if frame != nil { onFrame?() }
        if changed, status != .complete { onStatus?(status) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let code = (error as NSError).code
        let current = lock.withLock { self.stream === stream }
        if current { onStop?(code) }
    }

    /// The content's place in the buffer, in pixels: `contentRect` (points) x `scaleFactor`,
    /// clamped to the buffer; the whole buffer when ScreenCaptureKit doesn't say.
    static func contentRect(_ info: [SCStreamFrameInfo: Any], pixels: CVPixelBuffer) -> CGRect {
        let bw = CGFloat(CVPixelBufferGetWidth(pixels)), bh = CGFloat(CVPixelBufferGetHeight(pixels))
        let whole = CGRect(x: 0, y: 0, width: bw, height: bh)
        guard let dict = info[.contentRect] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict),
              r.width > 0, r.height > 0 else { return whole }
        let factor = CGFloat((info[.scaleFactor] as? NSNumber)?.doubleValue ?? 1)
        var px = CGRect(x: r.minX * factor, y: r.minY * factor, width: r.width * factor, height: r.height * factor)
        // A factor that doesn't fit the buffer means the rect was in pixels already.
        if px.maxX > bw + 2 || px.maxY > bh + 2 { px = r }
        let clamped = px.intersection(whole)
        return clamped.width >= 1 && clamped.height >= 1 ? clamped : whole
    }

    /// The source's real size in points (content size / content scale), when it is known.
    static func sourcePoints(_ info: [SCStreamFrameInfo: Any]) -> CGSize? {
        guard let dict = info[.contentRect] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict),
              let scale = (info[.contentScale] as? NSNumber)?.doubleValue, scale > 0 else { return nil }
        return CGSize(width: r.width / scale, height: r.height / scale)
    }
}

/// What a tile captures: a window, or a whole display (ScreenCaptureKit objects, read-only here).
private struct CaptureSource: @unchecked Sendable { let window: SCWindow?; let display: SCDisplay? }
private struct BackdropJob: @unchecked Sendable { let pixels: CVPixelBuffer; let content: CGRect }

// MARK: - Compositor

/// Draws tiles into one BGRA canvas. Each tile: its window's latest frame
/// placed by `TileContentTransform` (fit/fill, rotation), clipped to the
/// tile; a quiet placeholder while there is no frame. Nothing from a tile's
/// previous window is ever drawn: frames are looked up by the CURRENT capture.
final class WorkspaceCompositor {
    struct Item {
        var rect: WorkspaceRect
        var transform: TileContentTransform?
        var frame: CVPixelBuffer?
        var sourceSize: CGSize
        var dimmed: Bool
        /// A sheet open on the window: its frame and where it sits, in whole-window points.
        var overlay: Overlay? = nil
        /// Where the source's content sits in `frame`, in pixels (top-left). Nil: all of it.
        var content: CGRect? = nil
        /// An Overview pane: each display drawn into its own rectangle (canvas pixels, top-left),
        /// clipped to the pane, over the canvas background. Nil for every other pane.
        var parts: [Part]? = nil
    }

    struct Part {
        var rect: WorkspaceRect
        var frame: CVPixelBuffer?
        var content: CGRect? = nil
    }

    struct Overlay {
        var frame: CVPixelBuffer
        var rect: CGRect
        var content: CGRect? = nil
    }

    /// `pixels`' content region drawn so that it covers `rect` (source points, top-left) after
    /// `map` (source points -> canvas, top-left), clipped to `clip` (CoreImage canvas coordinates).
    private func place(_ pixels: CVPixelBuffer, content: CGRect?, covering rect: CGRect, clip: CGRect,
                       map: (WorkspacePoint) -> WorkspacePoint) -> CIImage {
        let w = Double(CVPixelBufferGetWidth(pixels)), h = Double(CVPixelBufferGetHeight(pixels))
        let c = content ?? CGRect(x: 0, y: 0, width: w, height: h)
        guard c.width > 0, c.height > 0 else { return CIImage.empty() }
        // Buffer pixel (CoreImage: origin bottom-left) -> source point -> canvas (CoreImage).
        func toCanvas(_ u: Double, _ v: Double) -> CGPoint {
            let src = WorkspacePoint(x: rect.minX + (u - c.minX) / c.width * rect.width,
                                     y: rect.minY + ((h - v) - c.minY) / c.height * rect.height)
            let q = map(src)
            return CGPoint(x: q.x, y: size.height - q.y)
        }
        let p0 = toCanvas(0, 0), p1 = toCanvas(w, 0), p2 = toCanvas(0, h)
        let affine = CGAffineTransform(a: (p1.x - p0.x) / w, b: (p1.y - p0.y) / w,
                                       c: (p2.x - p0.x) / h, d: (p2.y - p0.y) / h, tx: p0.x, ty: p0.y)
        // Only the content: ScreenCaptureKit's padding never reaches the picture.
        let ciContent = CGRect(x: c.minX, y: h - c.maxY, width: c.width, height: c.height)
        return CIImage(cvPixelBuffer: pixels).cropped(to: ciContent).transformed(by: affine).cropped(to: clip)
    }

    private let context: CIContext
    private var pool: CVPixelBufferPool?
    private(set) var size: CGSize = .zero
    private let background = CIImage(color: CIColor(red: 0.07, green: 0.07, blue: 0.08))
    private let placeholder = CIImage(color: CIColor(red: 0.13, green: 0.13, blue: 0.15))
    private let dim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45))

    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false, .name: "MeowDisplay.workspace"])
    }

    func resize(to newSize: CGSize) {
        guard newSize != size, newSize.width >= 2, newSize.height >= 2 else { return }
        size = newSize
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(newSize.width),
            kCVPixelBufferHeightKey as String: Int(newSize.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var newPool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: 4] as CFDictionary, attrs as CFDictionary, &newPool)
        pool = newPool
    }

    func compose(_ items: [Item]) -> CVPixelBuffer? {
        guard let pool, size.width > 0 else { return nil }
        var out: CVPixelBuffer?
        // Bounded: if the encoder still holds every buffer, skip this tick.
        let auxAttrs = [kCVPixelBufferPoolAllocationThresholdKey as String: 10] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, auxAttrs, &out) == kCVReturnSuccess,
              let buffer = out else { return nil }
        let canvas = CGRect(origin: .zero, size: size)
        var image = background.cropped(to: canvas)
        for item in items {
            let px = item.rect.pixelAligned(in: WorkspaceSize(width: size.width, height: size.height))
            let tileCI = CGRect(x: px.x, y: size.height - px.maxY, width: px.width, height: px.height)
            if let parts = item.parts {
                var tile = background.cropped(to: tileCI)
                for part in parts {
                    let r = part.rect
                    let clip = CGRect(x: r.x, y: size.height - r.maxY, width: r.width, height: r.height).intersection(tileCI)
                    guard !clip.isNull, clip.width > 0, clip.height > 0 else { continue }
                    guard let frame = part.frame else { tile = placeholder.cropped(to: clip).composited(over: tile); continue }
                    // The display's whole content (a unit square) onto its rectangle in the pane.
                    tile = place(frame, content: part.content, covering: CGRect(x: 0, y: 0, width: 1, height: 1), clip: clip) {
                        WorkspacePoint(x: r.x + $0.x * r.width, y: r.y + $0.y * r.height)
                    }.composited(over: tile)
                }
                if item.dimmed { tile = dim.cropped(to: tileCI).composited(over: tile) }
                image = tile.composited(over: image)
                continue
            }
            guard let frame = item.frame, let t = item.transform else {
                image = placeholder.cropped(to: tileCI).composited(over: image)
                continue
            }
            let whole = CGRect(x: 0, y: 0, width: t.source.width, height: t.source.height)
            var tile = place(frame, content: item.content, covering: whole, clip: tileCI, map: t.canvasPoint(fromSource:))
            if let o = item.overlay {
                // The sheet, mapped through the same window -> canvas transform (zoom, fit, rotation).
                tile = place(o.frame, content: o.content, covering: o.rect, clip: tileCI, map: t.canvasPoint(fromSource:)).composited(over: tile)
            }
            if item.dimmed { tile = dim.cropped(to: tileCI).composited(over: tile) }
            // Letterbox bars match the canvas background: no gray strips beside a fitted window.
            image = tile.composited(over: background.cropped(to: tileCI)).composited(over: image)
        }
        // Wait for the GPU: `render(_:to:)` on a Metal context returns before
        // the draw lands, and the encoder (or any CPU reader) would then see
        // the previous contents of a recycled pool buffer (found by
        // WindowWorkspaceEngineIntegrationTests).
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        do {
            try context.startTask(toRender: image, from: canvas, to: destination, at: .zero).waitUntilCompleted()
        } catch {
            return nil
        }
        return buffer
    }
}

// MARK: - Engine

/// One receiver's window workspace. Thread model: state lives on `queue`;
/// input mapping (called from the injector on the network queue) reads the
/// targeting model under `inputLock`.
/// When the Mac may bring back a minimized or hidden window for a tile: only when the person
/// chose that window for the tile while it was already off screen, and only once. A window that
/// was on screen when the tile first showed it is never restored by the Mac later, so Minimize on
/// Mac (or minimizing it on the Mac itself) sticks, and showing the same tile again (a float
/// un-tucked) never brings a window back. Show on Mac still restores it, on request.
struct WorkspaceRestoreLedger {
    struct Key: Hashable {
        var tile: String
        var window: UInt32
        var generation: UInt64
    }

    private(set) var seen = Set<Key>()

    /// Called for each assigned window at every listing. True only the first time this tile shows
    /// this window, when it is off screen and its capture delivers nothing.
    mutating func observe(tile: String, window: UInt32, generation: UInt64, offscreen: Bool, delivering: Bool) -> Bool {
        seen.insert(Key(tile: tile, window: window, generation: generation)).inserted && offscreen && !delivering
    }

    /// Forgets windows that are no longer listed, keeping the ledger small. A tile that is only
    /// hidden for now (a tucked float) keeps its entry while its window is still listed.
    mutating func prune(keeping isListed: (Key) -> Bool) {
        seen = seen.filter(isListed)
    }
}

/// A tile the receiver chose by arranging its own view (a float moved, resized, tucked or docked,
/// fullscreen on the device, a zoom) becomes the keyboard target without its Mac window coming
/// forward: nothing changes on the Mac (no app activation, no Stage Manager or Space change).
/// The window comes forward once, when the first authorized key for that tile arrives and the
/// Mac's focus is elsewhere; a press in the tile does it as before. Keys still go only to a window
/// that is really in front (`WorkspaceKeyboardGate`).
struct WorkspaceDeferredRaise: Equatable {
    private(set) var tile: String?

    /// A focus request: `raiseNow` false defers the raise for `tile`; true (or another tile) drops it.
    mutating func focused(_ tile: String?, raiseNow: Bool) {
        self.tile = raiseNow ? nil : tile
    }

    /// A press brought a window forward: nothing is pending any more.
    mutating func clear() { tile = nil }

    /// Asked when a key for the active tile is checked. True once: raise the window now. Either way
    /// the pending raise is used up, so a later change of focus on the Mac pauses typing as before.
    mutating func takeForKey(active: String?, decision: WorkspaceKeyboardGate.Decision) -> Bool {
        guard let pending = tile, pending == active else { return false }
        tile = nil
        return decision == .hostFocusElsewhere || decision == .otherWindowFocused
    }

    /// What the receiver is told: while the raise waits for the first key, typing will reach the
    /// tile, so it shows no "typing paused" notice.
    func reported(_ decision: WorkspaceKeyboardGate.Decision, active: String?) -> WorkspaceKeyboardGate.Decision {
        guard let pending = tile, pending == active, decision == .hostFocusElsewhere || decision == .otherWindowFocused else { return decision }
        return .deliver
    }
}

final class WindowWorkspaceEngine: InputTargetMapper, @unchecked Sendable {
    /// All receivers together: window streams this Mac will run at once.
    static let globalCaptureLimit = 16
    private static let budgetLock = NSLock()
    nonisolated(unsafe) private static var globalCaptures = 0

    let hostID: String
    private let queue = DispatchQueue(label: "meow.workspace.engine", qos: .userInteractive)
    /// When the last Stage Manager change a device asked for didn't take effect (sent as "failed" for a few seconds).
    private var stageManagerFailedAt: TimeInterval?
    /// Stage Manager's one owner (counts Window-mode devices; tests pass a stand-in).
    private let stageManager: any StageManagerCoordinating
    /// This engine's place in that count, from start to stop.
    private var stageManagerHold: StageManagerHold?
    /// Mission Control is open on the Mac: macOS pauses every window capture until it closes, so
    /// panes say so and nothing restarts (no reconnect loop); they resume when it closes.
    private var missionControlOpen = false
    private var missionControlWatch: UUID?
    /// The last Add to Current Stage: window, result, when (sent in the state for 8 s).
    private var stageAdd: (window: CGWindowID, result: StageStripAccess.Result, at: TimeInterval)?
    private let inputLock = NSRecursiveLock()
    private var targeting = WorkspaceInputTargeting()
    /// The receiver moves the pointer itself (Trackpad mode: relative motion), so it is shown
    /// the workspace pointer, not wherever the Mac's own cursor is. Under `inputLock`.
    private var pointerDriven = false
    private var canvas: CGSize
    private var streamFPS: Int
    /// Listings, stills and app launches (shared with Mirror/Extend browsing).
    let browser: WindowBrowserService
    private var snapshot: WindowCatalogSnapshot?
    private let liveLock = NSLock()
    private var liveWhole: [UInt32: WindowTileCapture] = [:]
    private var catalog: [UInt32: WindowCatalogEntry] = [:]
    private var assignments: [WorkspaceTileAssignment] = []
    private var captures: [String: WindowTileCapture] = [:]
    /// The Overview pane's captures, by tile then display (one per display; each counts against
    /// `globalCaptureLimit`), and when a display's capture may start again after it stopped.
    private var overviewCaptures: [String: [UInt32: WindowTileCapture]] = [:]
    private var overviewRetry: [UInt32: (attempts: Int, notBefore: TimeInterval)] = [:]
    /// Under `inputLock`: live Overview displays, the camera and the last position of the Mac cursor.
    private var overviewDisplays: [OverviewPaneLayout.Display] = []
    private struct OverviewCamera {
        let generation: UInt64
        let viewEpoch: Int
        let requested: WorkspacePaneZoom
        var applied: WorkspacePaneZoom
    }
    private var overviewCamera: OverviewCamera?
    private var overviewStatePending = false   // queue
    /// Under `inputLock`: window and Full Desktop panes (floats too) whose view followed the
    /// pointer (Auto-Pan), kept while the receiver asks for the view they moved from: the same
    /// pane, zoom, turn and fit. A pane move or resize keeps it.
    private struct PaneCamera {
        let generation: UInt64
        let requested: WorkspacePaneZoom
        let rotation: WorkspaceRotation
        let fit: WorkspaceFit
        var applied: WorkspacePaneZoom
    }
    private var paneCameras: [String: PaneCamera] = [:]
    /// `queue`: a followed view waits to be drawn; the state that tells the receiver goes out
    /// right after the frame that shows it (`composeTick`), at most every `paneStateInterval`.
    private var paneStateAfterFrame = false
    private var lastPaneStateAt: TimeInterval = 0
    /// `queue`: per followed pane, the view the last composed frame drew and the view asked for
    /// then. State echoes this, never a camera not yet drawn, so a receiver gesture starts from
    /// a picture it has.
    private var drawnPaneViews: [String: DrawnPaneView] = [:]
    private struct DrawnPaneView: Equatable {
        let generation: UInt64
        let viewEpoch: Int
        let requested: WorkspacePaneZoom
        let zoom: WorkspacePaneZoom
    }
    /// What a frame composed now draws for `a`'s followed view (nil: it shows the asked view).
    private static func drawnView(_ a: WorkspaceTileAssignment) -> DrawnPaneView? {
        a.requestedZoom.map { DrawnPaneView(generation: a.assignmentGeneration, viewEpoch: a.viewEpoch, requested: $0, zoom: a.zoom) }
    }
    private static let paneStateInterval: TimeInterval = 0.03
    /// Under `inputLock`: a `paneCamerasMoved` is already queued.
    private var paneCameraPending = false
    private var overviewCursor: (point: WorkspacePoint, at: TimeInterval)?
    /// A sheet open on a tile's window ("Save changes?"), captured beside it and drawn over it.
    private var sheetCaptures: [String: WindowTileCapture] = [:]
    private var sheetFrames: [UInt32: CGRect] = [:]
    private var sheetFailed = Set<UInt32>()
    /// Sheets whose own capture shows their whole window (macOS 27): the window's capture already
    /// draws them in place, so no second capture is started or drawn (`WindowCaptureExtent`).
    private var sheetInTree = Set<UInt32>()
    /// Windows whose capture showed more than the window at the last compose (their extents).
    private var lastExtents: [UInt32: CGRect] = [:]
    /// When a capture's content last didn't match its window or any known sheet (refresh asked).
    private var unexplainedExtentAt: TimeInterval = 0
    /// Sheets that may cover a tiled window where a press lands: they are part of it (inputLock).
    private var sheetCovers: [UInt32: Set<UInt32>] = [:]
    /// Sheets the app confirmed from the live window list that the latest listing doesn't have
    /// yet, by window (inputLock). The listing can stay behind a sheet for as long as it's open
    /// (Chrome's Open panel, QA 9000037: minutes), so its capture extent, its presses and typing
    /// into it use these too. Replaced by each live look; ids aren't reused, so a closed one is inert.
    private var liveSheets: [UInt32: [UInt32: CGRect]] = [:]
    /// The latest listing's sheet frames by window (inputLock), for the keyboard check.
    private var ownSheetFrames: [UInt32: [CGRect]] = [:]
    /// `queue`: when each window's live sheets were last looked for (at most twice a second).
    private var liveSheetLookAt: [UInt32: TimeInterval] = [:]
    /// The listing `sheetCovers` came from (diagnostics for refused presses): when it was taken
    /// and which windows it listed.
    private var coversListing: (at: TimeInterval, listed: Set<UInt32>) = (0, [])
    /// Per pane: restarts so far, when the next may start, when macOS paused it. Reset when the
    /// pane shows another source or the receiver asks to retry.
    private struct Recovery {
        var generation: UInt64 = 0; var attempts = 0; var notBefore: TimeInterval = 0; var suspendedSince: TimeInterval?; var failed = false
        /// The window as the catalog described it when a pause it couldn't explain last got a fresh
        /// stream (`TileCaptureWatch.unexplainedPause`). Kept across frames, so it can't loop.
        var pauseRestartSignature: String?
    }
    private var recovery: [String: Recovery] = [:]
    /// The view epochs last echoed to the receiver (`workspaceView`).
    private var echoedViews: [String: Int] = [:]
    /// Counters for the performance log.
    private var reconfigurations = 0
    private var restarts = 0
    private var lastBackdropAt: [String: TimeInterval] = [:]
    private var tileState: [String: String] = [:]
    private var rejected: [String: String] = [:]
    private var nextGeneration: UInt64 = 1
    private let compositor = WorkspaceCompositor()
    private var composeTimer: DispatchSourceTimer?
    private var refreshTimer: DispatchSourceTimer?
    private var dirty = true
    private var lastComposeAt: TimeInterval = 0
    private var running = false
    private var lastStateSent: String = ""
    private var stopped = false
    private var keyboardDecision: WorkspaceKeyboardGate.Decision = .noActiveTile
    /// The tile whose window comes forward at its first key (see `WorkspaceDeferredRaise`).
    private var deferredRaise = WorkspaceDeferredRaise()
    private var keyboardCheckedAt: TimeInterval = 0
    private var topmostCache: [UInt32: (at: TimeInterval, rect: CGRect, ok: Bool)] = [:]
    /// Display-wide surfaces already logged (`noteDisplayWideSurface`), under `inputLock`.
    private var loggedSurfaces: Set<String> = []
    /// Input checks already logged (`noteCover`), by target and verdict.
    private var loggedCovers: Set<String> = []

    /// A composited frame (engine queue). The sender hops to its own queue.
    var deliverFrame: ((CVPixelBuffer) -> Void)?
    /// A control message for the receiver.
    var sendMessage: (([String: Any]) -> Void)?
    /// Whose sound this receiver should hear: the shown windows' apps, or everything when a
    /// pane shows a whole desktop. Reported on change.
    var onAudioSources: ((WindowAudioSources) -> Void)?
    private var lastAudioSources: WindowAudioSources?
    /// Release every held key/button on the Mac (source changed under it).
    var releaseHeldInput: (() -> Void)?

    /// The receiver speaks floating panes (`hello.ws` >= 2) and this Mac offers them: a tile
    /// with `layer: "float"` may overlap. Fixed for the session.
    let allowFloats: Bool
    /// The session's streaming diagnostics (#123); measurement only.
    private let diagnostics: StreamDiagnosticsRecorder?

    init(hostID: String, canvas: CGSize, fps: Int, browser: WindowBrowserService, allowFloats: Bool = false,
         stageManager: any StageManagerCoordinating = StageManagerController.shared,
         diagnostics: StreamDiagnosticsRecorder? = nil) {
        self.diagnostics = diagnostics
        self.hostID = hostID
        self.browser = browser
        self.stageManager = stageManager
        self.canvas = canvas
        self.streamFPS = max(fps, 1)
        self.allowFloats = allowFloats
        targeting.canvas = canvas
    }

    deinit {
        // Dropped without stop(): still leave the count, or Stage Manager would never come back on.
        if let hold = stageManagerHold { stageManager.windowModeEnded(hold) }
    }

    /// The capture rate for `a`: the shared budget, lower for a pane floats hide, at least the
    /// float floor for a visible float.
    private func budgetFPS(_ a: WorkspaceTileAssignment, active: String?, coverage: [String: Double], available: Bool) -> Int {
        WorkspaceCaptureBudget.fps(isActive: a.tileID == active, tileCount: assignments.count, streamFPS: streamFPS,
                                   available: available, covered: coverage[a.tileID] ?? 0, isFloat: a.isFloat)
    }

    // MARK: Lifecycle

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            if missionControlWatch == nil {
                missionControlWatch = MissionControlMonitor.shared.addListener { [weak self] open in
                    self?.queue.async { self?.missionControlChanged(open) }
                }
            }
            // Counted: with the owner's setting on, only the first device turns Stage Manager off.
            stageManagerHold = stageManager.windowModeStarted { [weak self] in self?.queue.async { self?.refreshSoon() } }
            compositor?.resize(to: canvas)
            browser.onSnapshot = { [weak self] snap in self?.queue.async { self?.apply(snap) } }
            browser.liveFrame = { [weak self] id in self?.liveWholeFrame(id) }
            startTimers()
            refresh(sendCatalog: false)
        }
    }

    /// A tile streaming this WHOLE window (no zoom): its latest frame is an exact, free still.
    func liveWholeFrame(_ id: UInt32) -> (CVPixelBuffer, CGRect)? {
        liveLock.withLock { liveWhole[id] }?.latestFrame().map { ($0.pixels, $0.content) }
    }

    private func updateLiveWhole() {
        var map: [UInt32: WindowTileCapture] = [:]
        // Every pane captures its whole source now: any live frame is an exact still.
        for a in assignments where a.displayID == nil { if let c = captures[a.tileID] { map[a.windowID] = c } }
        liveLock.withLock { liveWhole = map }
    }

    func stop(completion: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            // The last device to leave restores it (after a grace period a new start cancels).
            if let hold = stageManagerHold { stageManager.windowModeEnded(hold); stageManagerHold = nil }
            running = false
            stopped = true
            if let watch = missionControlWatch { MissionControlMonitor.shared.removeListener(watch); missionControlWatch = nil }
            deliverFrame = nil
            sendMessage = nil
            releaseHeldInput = nil
            browser.onSnapshot = nil
            browser.liveFrame = nil
            liveLock.withLock { liveWhole = [:] }
            composeTimer?.cancel(); composeTimer = nil
            refreshTimer?.cancel(); refreshTimer = nil
            let all = Array(captures.values) + Array(sheetCaptures.values) + overviewCaptures.values.flatMap(\.values)
            captures.removeAll()
            sheetCaptures.removeAll()
            overviewCaptures.removeAll()
            Self.releaseBudget(all.count)
            Task {
                for c in all { await c.stop() }
                completion?()
            }
        }
    }

    /// Paused display or Video Off: every window stream stops (nothing is
    /// captured or composited) but the tiles, their windows and the focus
    /// are kept, so resuming shows the same workspace.
    func setSuspended(_ suspended: Bool) {
        queue.async { [self] in
            guard !stopped else { return }
            if suspended {
                guard running else { return }
                running = false
                composeTimer?.cancel(); composeTimer = nil
                refreshTimer?.cancel(); refreshTimer = nil
                let all = Array(captures.values) + Array(sheetCaptures.values) + overviewCaptures.values.flatMap(\.values)
                captures.removeAll()
                sheetCaptures.removeAll()
                overviewCaptures.removeAll()
                Self.releaseBudget(all.count)
                for id in assignments.map(\.tileID) where tileState[id] == "live" { tileState[id] = "waiting" }
                Task { for c in all { await c.stop() } }
            } else {
                guard !running else { return }
                running = true
                dirty = true
                startTimers()
                refresh(sendCatalog: false)
            }
        }
    }

    func update(canvas newCanvas: CGSize, fps: Int) {
        queue.async { [self] in
            canvas = newCanvas
            streamFPS = max(fps, 1)
            compositor?.resize(to: newCanvas)
            inputLock.withLock { targeting.canvas = newCanvas }
            dirty = true
            if running { startTimers() }
            retuneCaptures()
        }
    }

    private func startTimers() {
        composeTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / Double(streamFPS)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.composeTick() }
        t.resume()
        composeTimer = t
        if refreshTimer == nil {
            let r = DispatchSource.makeTimerSource(queue: queue)
            r.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
            r.setEventHandler { [weak self] in self?.refresh(sendCatalog: false) }
            r.resume()
            refreshTimer = r
        }
    }

    private func composeTick() {
        guard running, let compositor else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Static windows produce no frames; resend ~1/s so a lost frame heals.
        guard dirty || now - lastComposeAt >= 1 else { return }
        let staticResend = !dirty
        let diagnosticsOn = diagnostics?.isEnabled == true
        let composeStartMs = diagnosticsOn ? StreamDiagnosticsClock.nowMs() : 0
        let composeSignpost = StreamDiagnosticsSignposts.begin("Compose", enabled: diagnosticsOn)
        defer { StreamDiagnosticsSignposts.end("Compose", composeSignpost) }
        dirty = false
        lastComposeAt = now
        updateCaptureExtents(now: now)
        let targetingNow = inputLock.withLock { targeting }
        var drawn: [String: Int] = [:]
        var inTree: [(tile: String, sheet: UInt32)] = []
        // A lifted float isn't drawn (the receiver draws it under the finger); its view is echoed
        // once it is drawn again.
        let items = assignments.filter(\.isOnCanvas).map { a -> WorkspaceCompositor.Item in
            if a.isOverview {
                // Every display into its rectangle at the camera now (the cursor may just have moved it).
                let layout = inputLock.withLock { overviewLayout(a) }
                let caps = overviewCaptures[a.tileID] ?? [:]
                let parts = layout?.displays.map { d -> WorkspaceCompositor.Part in
                    let c = caps[d.id]
                    let f = c?.assignmentGeneration == a.assignmentGeneration ? c?.latestFrame() : nil
                    return .init(rect: layout?.rect(for: d) ?? d.bounds, frame: f?.pixels, content: f?.content)
                } ?? []
                if parts.contains(where: { $0.frame != nil }) { drawn[a.tileID] = a.viewEpoch }
                return WorkspaceCompositor.Item(rect: a.rect, transform: nil, frame: nil, sourceSize: .zero,
                                                dimmed: tileState[a.tileID] == "paused", parts: parts)
            }
            let capture = captures[a.tileID]
            let frame = capture?.assignmentGeneration == a.assignmentGeneration ? capture?.latestFrame() : nil
            let state = tileState[a.tileID]
            var overlay: WorkspaceCompositor.Overlay?
            if let sheet = sheetCaptures[a.tileID], sheet.assignmentGeneration == a.assignmentGeneration,
               let f = sheet.latestFrame(), let rect = sheetFrames[sheet.windowID], let parent = targetingNow.drawnFrame(a.windowID) {
                if WindowCaptureExtent.isSheetOnly(sheet: rect.size, content: f.sourcePoints) {
                    // Only while the sheet's stream is live: a closed sheet's stream turns suspended
                    // and keeps its last frame (measured), which must not stay drawn.
                    if Self.isLiveStatus(sheet.healthNow.lastStatus) {
                        overlay = .init(frame: f.pixels, rect: rect.offsetBy(dx: -parent.minX, dy: -parent.minY), content: f.content)
                    }
                } else if f.sourcePoints != nil {
                    inTree.append((a.tileID, sheet.windowID))
                }
            }
            if frame != nil { drawn[a.tileID] = a.viewEpoch }
            return WorkspaceCompositor.Item(rect: a.rect, transform: targetingNow.transform(for: a), frame: frame?.pixels,
                                            sourceSize: .zero, dimmed: state == "offscreen" || state == "closed" || state == "paused",
                                            overlay: overlay, content: frame?.content)
        }
        for (tile, sheet) in inTree { dropSheetInTree(tile: tile, sheet: sheet) }
        var didDeliver = false
        if let buffer = compositor.compose(items) {
            didDeliver = true
            if diagnosticsOn, let diagnostics {
                let now = StreamDiagnosticsClock.nowMs()
                let floats = assignments.filter { $0.isOnCanvas && $0.isFloat }.count
                diagnostics.recordCompose(durationMs: now - composeStartMs, staticResend: staticResend, tiles: items.count,
                                          floats: floats, dimmed: items.filter(\.dimmed).count,
                                          withFrame: items.filter { $0.frame != nil }.count, at: now)
            }
            deliverFrame?(buffer)
            for a in assignments where a.isOnCanvas && !a.isOverview {
                let view = Self.drawnView(a)
                // A followed view drawn for the first time (whichever path set it): tell the receiver.
                if view != drawnPaneViews[a.tileID] {
                    if view != nil { paneStateAfterFrame = true }
                    drawnPaneViews[a.tileID] = view
                }
            }
            // The receiver holds its instant local zoom until a frame with its latest view is out.
            let changed = drawn.filter { echoedViews[$0.key] != $0.value }
            if !changed.isEmpty {
                echoedViews.merge(changed) { _, new in new }
                sendMessage?(["type": WireMessage.workspaceView, "tiles": changed])
            }
        }
        // Nothing drawn while a followed view waits: the next tick tries again.
        if !didDeliver, assignments.contains(where: { $0.isOnCanvas && !$0.isOverview && Self.drawnView($0) != drawnPaneViews[$0.tileID] }) {
            dirty = true
        }
        // A view Auto-Pan moved is now drawn: the receiver hears of it (coalesced; a later tick
        // sends what is still waiting, and that tick composes because `dirty` stays set). Nothing
        // drawn (no buffer): it waits for a frame that is.
        if paneStateAfterFrame {
            if didDeliver, now - lastPaneStateAt >= Self.paneStateInterval {
                paneStateAfterFrame = false
                lastPaneStateAt = now
                sendState()
            } else {
                dirty = true
            }
        }
    }

    // MARK: Messages from the receiver (admitted session only; MacSender gates)

    func handle(type: String, message obj: [String: Any], inputGranted: Bool,
                stillAllowed: @escaping @Sendable () -> Bool = { true }) {
        queue.async { [self] in
            // Paused, Video Off or no admitted receiver: no titles, stills or changes.
            guard running, !stopped else { return }
            switch type {
            case WireMessage.workspaceRequest:
                applyWorkspace(obj)
            case WireMessage.workspaceFocus:
                let id = obj["tile"] as? String
                // `raise: false`: chosen by arranging the receiver's own view. The window stays
                // where it is on the Mac until a key or a press for it needs it in front.
                let raiseNow = obj["raise"] as? Bool ?? true
                inputLock.withLock {
                    targeting.setActive(id); keyboardCheckedAt = 0
                    deferredRaise.focused(id, raiseNow: raiseNow)
                }
                retuneCaptures()
                if raiseNow, inputGranted, let a = inputLock.withLock({ targeting.keyboardTarget }) {
                    activateBounded(a)
                }
                sendState(force: true)
            case WireMessage.windowAction:
                guard inputGranted else {   // changing the Mac needs control
                    Log.info("workspace: window action \(obj["action"] as? String ?? "?") ignored: this session has no control")
                    return
                }
                performWindowAction(obj, stillAllowed: stillAllowed)
            case WireMessage.menuRequest:
                // A pane's app menus: a control feature (reading them alone is of no use, and
                // Open Recent lists file names), so only with this session's input grant.
                guard inputGranted else { return replyMenu(obj, error: "control") }
                readMenu(obj)
            case WireMessage.menuPress:
                guard inputGranted else { return replyMenuPress(obj, ok: false, error: "control") }
                pressMenu(obj)
            case WireMessage.workspaceRetry:
                // Viewing only: starts the pane's capture again now, backoff forgotten.
                guard let tile = obj["tile"] as? String, assignments.contains(where: { $0.tileID == tile }) else { return }
                Log.info("workspace: tile=\(tile) retry asked by the receiver")
                recovery[tile] = nil
                if let c = captures[tile] { captures[tile] = nil; Self.releaseBudget(1); Task { await c.stop() } }
                if let caps = overviewCaptures.removeValue(forKey: tile) {
                    overviewRetry.removeAll()
                    Self.releaseBudget(caps.count)
                    Task { for c in caps.values { await c.stop() } }
                }
                setState(tile, "waiting")
                ensureCaptures()
                sendState(force: true)
            case WireMessage.workspaceBackdropRequest:
                sendBackdrop(obj)
            default:
                break
            }
        }
    }

    // MARK: Fill Window on Mac / Restore Previous Size on Mac (PROTOCOL.md 6.10)

    /// Resizes the real Mac window shown in one of this receiver's panes, on that pane's explicit
    /// menu item only. `inputGranted`: MacSender's gate when the message arrived. `stillAllowed`
    /// (side-effect free) is asked again right before the first Accessibility write. Always answered.
    func handleWindowFrame(_ obj: [String: Any], inputGranted: Bool, stillAllowed: @escaping @Sendable () -> Bool) {
        queue.async { [self] in
            guard !stopped, let r = WindowFrameRequest.parse(obj) else { return }
            guard inputGranted else { return replyWindowFrame(r, pid: nil, .control) }
            guard running else { return replyWindowFrame(r, pid: nil, .failed) }   // paused or Video Off
            if missionControlOpen || MissionControlMonitor.shared.isOpen { return replyWindowFrame(r, pid: nil, .missionControl) }
            // Exactly the window listed to this session (id + gen + owner), shown in one of this receiver's panes.
            guard let entry = catalog[r.windowID], entry.generation == r.generation,
                  browser.knows(windowID: r.windowID, generation: r.generation),
                  assignments.contains(where: { $0.displayID == nil && $0.windowID == r.windowID && $0.windowGeneration == r.generation })
            else { return replyWindowFrame(r, pid: nil, .stale) }
            if entry.inStageStrip { return replyWindowFrame(r, pid: entry.pid, .stageStrip) }
            if entry.availability == .offscreen { return replyWindowFrame(r, pid: entry.pid, .offscreen) }
            let key = WindowFrameMemoryKey(windowID: r.windowID, pid: entry.pid)
            if r.op == .restore, WindowFrameMemory.shared.entry(key) == nil { return replyWindowFrame(r, pid: entry.pid, .nothingToRestore) }
            Log.info("workspace: \(r.op.rawValue) window \(r.windowID) on Mac requested by the device")
            let job = WindowFrameSetter.Job(op: r.op, windowID: r.windowID, pid: entry.pid, title: entry.title, stillAllowed: stillAllowed)
            WindowFrameSetter.perform(job) { [weak self] result in
                self?.queue.async {
                    guard let self, !self.stopped else { return }
                    self.replyWindowFrame(r, pid: entry.pid, result)
                    self.refreshSoon()
                    self.sendState(force: true)   // the pane's `restore` flag
                }
            }
        }
    }

    private func replyWindowFrame(_ r: WindowFrameRequest, pid: Int32?, _ result: WindowFrameResult) {
        let restorable = pid.map { WindowFrameMemory.shared.entry(WindowFrameMemoryKey(windowID: r.windowID, pid: $0)) != nil } ?? false
        sendMessage?(WindowFrameWire.resultMessage(r.op, window: r.windowID, req: r.req, result: result, restorable: restorable))
    }

    /// Forgets Fill's earlier frames for windows that closed (or whose id another app now has) and
    /// for windows moved or resized on the Mac since: Restore never applies a stale size.
    private func reconcileFrameMemory(_ snap: WindowCatalogSnapshot) {
        let memory = WindowFrameMemory.shared
        guard !memory.isEmpty else { return }
        let listed = Dictionary(snap.windows.filter { $0.availability == .visible && !$0.inStageStrip }
            .map { (WindowFrameMemoryKey(windowID: $0.windowID, pid: $0.pid), $0.frame) }, uniquingKeysWith: { a, _ in a })
        memory.reconcile(existing: WindowFrameMemory.existingWindows(), listed: listed, listedAt: snap.takenAt)
    }

    // MARK: Catalog

    /// When the Mac may bring back a tile's minimized or hidden window (see the ledger).
    private var restoreLedger = WorkspaceRestoreLedger()

    /// Windows the receiver holds but isn't showing now (other tabs, tucked or hidden floats), from
    /// its last `workspaceRequest` (`watch`); with the shown ones, checked for closing on the Mac.
    private var watchedByReceiver: Set<WindowGoneTracker.Watch> = []
    private var goneTracker = WindowGoneTracker()

    /// Every window the receiver holds, by the generation it holds it under (whole displays and
    /// panes that follow an app aren't windows that close).
    private var watchedWindows: Set<WindowGoneTracker.Watch> {
        watchedByReceiver.union(assignments.compactMap { a in
            a.isWindow && a.follow == .window ? WindowGoneTracker.Watch(window: a.windowID, generation: a.windowGeneration) : nil
        })
    }

    /// Bounds what one request may ask to watch (8 tabs in each of the most panes, and floats).
    static let maximumWatched = 128

    static func parseWatch(_ raw: Any?) -> Set<WindowGoneTracker.Watch> {
        let list = (raw as? [[String: Any]] ?? []).prefix(maximumWatched)
        return Set(list.compactMap { w in
            guard let id = (w["window"] as? Int).flatMap({ UInt32(exactly: $0) }), id != 0, !WorkspaceSource.isDisplayKey(id),
                  let gen = (w["gen"] as? Int).flatMap({ UInt64(exactly: $0) }) else { return nil }
            return WindowGoneTracker.Watch(window: id, generation: gen)
        })
    }

    /// Listings come from the shared browser (one identity ledger for every mode).
    private func refresh(sendCatalog: Bool) {
        guard running || sendCatalog else { return }
        browser.refresh(sendCatalog: sendCatalog)
    }

    private func apply(_ snap: WindowCatalogSnapshot) {
        snapshot = snap
        catalog = Dictionary(snap.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        reconcileFrameMemory(snap)
        followApps(snap)
        var frames: [UInt32: CGRect] = [:]
        updateOverviewCamera()   // displays plugged, unplugged or rearranged
        let previousFrames = inputLock.withLock { targeting.windowFrames }
        let previousStates = tileState
        let displayFrames = browser.displayFrames()
        for a in assignments {
            if a.isOverview {
                // The arrangement's bounds (set by `updateOverviewCamera`).
                if let f = previousFrames[a.windowID] { frames[a.windowID] = f }
                continue
            }
            if let display = a.displayID {
                // A desktop tile: the display's bounds; gone when the display is unplugged.
                if let f = displayFrames[display] {
                    frames[a.windowID] = f
                    if tileState[a.tileID] == "closed" { setState(a.tileID, captures[a.tileID]?.hasFrame == true ? "live" : "waiting") }
                } else {
                    setState(a.tileID, "closed")
                }
                continue
            }
            guard let entry = catalog[a.windowID], entry.generation == a.windowGeneration else {
                if browser.knows(windowID: a.windowID, generation: a.windowGeneration) {
                    // Skipped by this listing only: keep it as it was.
                    if let f = previousFrames[a.windowID] { frames[a.windowID] = f }
                } else {
                    setState(a.tileID, "closed")
                }
                continue
            }
            let delivering = captures[a.tileID]?.isDelivering == true
            // The frame sizes the tile's picture even off screen. Input to a window
            // that isn't on screen is refused at press/hover time (isTopmost checks
            // the window's own current on-screen bounds).
            frames[a.windowID] = sourceFrame(a) ?? entry.frame
            let restore = restoreLedger.observe(tile: a.tileID, window: a.windowID, generation: entry.generation,
                                                offscreen: entry.availability == .offscreen, delivering: delivering)
            if entry.availability == .offscreen {
                setState(a.tileID, delivering ? "live" : "offscreen")
                // Chosen on the receiver while minimized or hidden: bring it back on the Mac without
                // activating its app (ScreenCaptureKit can't capture a minimized window). Only then:
                // Minimize on Mac sticks, and an un-tucked float never restores a window.
                if restore {
                    let (pid, frame, title) = (entry.pid, entry.frame, entry.title)
                    DispatchQueue.main.async { Self.restoreQuietly(pid: pid, frame: frame, title: title) }
                    refreshSoon()
                }
            } else if tileState[a.tileID] == "offscreen" || tileState[a.tileID] == "closed" {
                setState(a.tileID, captures[a.tileID]?.hasFrame == true ? "live" : "waiting")
            }
        }
        restoreLedger.prune { catalog[$0.window]?.generation == $0.generation }
        // Windows of this receiver's layout that closed on the Mac (reported with the state below).
        let listed = Dictionary(snap.windows.map { ($0.windowID, (pid: $0.pid, generation: $0.generation)) }, uniquingKeysWith: { a, _ in a })
        if goneTracker.observe(watched: watchedWindows, listed: listed, existing: snap.existing, now: snap.takenAt) {
            Log.info("workspace: closed on Mac: \(goneTracker.gone.sorted().map { "\($0.window)/\($0.generation)" })")
        }
        sheetFrames = Dictionary(snap.sheets.values.flatMap { $0.map { ($0.windowID, $0.frame) } }, uniquingKeysWith: { a, _ in a })
        let covers = snap.sheets.mapValues { Set($0.map(\.windowID)) }
        let listedIDs = Set(snap.windows.map(\.windowID))
        let listedSheetFrames = snap.sheets.mapValues { $0.map(\.frame) }
        inputLock.withLock {
            targeting.windowFrames = frames; sheetCovers = covers; coversListing = (snap.takenAt, listedIDs)
            ownSheetFrames = listedSheetFrames
        }
        ensureCaptures()
        if WorkspaceCaptureRetune.needed(oldFrames: previousFrames, newFrames: frames,
                                         oldStates: previousStates, newStates: tileState) {
            retuneCaptures()
        }
        watchCaptures()
        sendState()
    }

    /// Tiles that follow an app track its frontmost window (dialogs and new
    /// documents included). Tiles pinned to a window never jump.
    private func followApps(_ snap: WindowCatalogSnapshot) {
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var changed = false
        for (i, a) in assignments.enumerated() where a.follow == .app {
            let front = order.lazy.compactMap { $0[kCGWindowNumber as String] as? UInt32 }
                .first { id in self.catalog[id]?.pid == a.pid }
            guard let front, front != a.windowID, let entry = catalog[front] else { continue }
            assignments[i].windowID = front
            assignments[i].windowGeneration = entry.generation
            assignments[i].assignmentGeneration = nextGeneration
            nextGeneration += 1
            changed = true
        }
        if changed {
            let release = inputLock.withLock { () -> Bool in
                assignments = applyingPaneCameras(assignments)
                return targeting.update(assignments: assignments)
            }
            if release { releaseHeldInput?() }
        }
    }

    // MARK: Workspace

    private func applyWorkspace(_ obj: [String: Any]) {
        let raw = obj["tiles"] as? [[String: Any]] ?? []
        let previous = Dictionary(assignments.map { ($0.tileID, $0) }, uniquingKeysWith: { a, _ in a })
        let displayFrames = browser.displayFrames()
        let result = WorkspaceRequestValidator.validate(tiles: raw, catalog: catalog, hostID: hostID, canvasPixels: canvas,
                                                        previous: previous, nextGeneration: &nextGeneration, displays: displayFrames,
                                                        allowFloats: allowFloats)
        assignments = result.assignments
        updateOverviewCamera(receivedRequest: true)
        rejected = result.rejected
        watchedByReceiver = Self.parseWatch(obj["watch"])
        let sources = WindowAudioSources.of(assignments)
        if sources != lastAudioSources { lastAudioSources = sources; onAudioSources?(sources) }
        for id in Array(tileState.keys) where !assignments.contains(where: { $0.tileID == id }) { tileState[id] = nil }
        for id in Array(drawnPaneViews.keys) where !assignments.contains(where: { $0.tileID == id }) { drawnPaneViews[id] = nil }
        for id in Array(recovery.keys) where !assignments.contains(where: { $0.tileID == id }) { recovery[id] = nil }
        for id in Array(echoedViews.keys) where !assignments.contains(where: { $0.tileID == id }) { echoedViews[id] = nil }
        // Geometry from the catalog right away, so a new tile draws on the next tick.
        let knownFrames = Dictionary(assignments.compactMap { a in
            a.displayID.map { d in displayFrames[d].map { (a.windowID, $0) } } ?? catalog[a.windowID].map { (a.windowID, $0.frame) }
        }, uniquingKeysWith: { a, _ in a })
        let release = inputLock.withLock { () -> Bool in
            targeting.windowFrames.merge(knownFrames) { _, new in new }
            targeting.autoPan = WorkspaceAutoPanWire(wire: obj[WorkspaceAutoPanWire.key])
            assignments = applyingPaneCameras(assignments)
            let r = targeting.update(assignments: assignments)
            if let focus = obj["focus"] as? String { targeting.setActive(focus) }
            return r
        }
        if release { releaseHeldInput?() }
        inputLock.withLock { keyboardCheckedAt = 0 }
        dirty = true
        ensureCaptures()
        retuneCaptures()   // zoom or tile size changed for a running capture
        sendState(force: true)
    }

    private func ensureCaptures() {
        // Stop captures whose tile is gone or now shows another window.
        for (id, capture) in captures {
            let a = assignments.first { $0.tileID == id }
            if a == nil || a?.assignmentGeneration != capture.assignmentGeneration || tileState[id] == "closed" {
                recovery[id] = nil   // obsolete retries end with the source they were for
                captures[id] = nil
                Self.releaseBudget(1)
                Task { await capture.stop() }
            }
        }
        ensureOverviewCaptures()
        guard running else { return }
        let active = inputLock.withLock { targeting.keyboardTarget?.tileID }
        let coverage = WorkspaceCaptureBudget.coverage(assignments)
        let now = ProcessInfo.processInfo.systemUptime
        for a in assignments where !a.isOverview && captures[a.tileID] == nil && tileState[a.tileID] != "closed" {
            if let r = recovery[a.tileID], r.generation != a.assignmentGeneration { recovery[a.tileID] = nil }
            if let r = recovery[a.tileID], r.failed || now < r.notBefore { continue }
            let source = CaptureSource(window: a.displayID == nil ? snapshot?.scWindows[a.windowID] : nil,
                                       display: a.displayID.flatMap { browser.scDisplay($0) })
            guard source.window != nil || source.display != nil else { setState(a.tileID, "waiting"); continue }
            // In Stage Manager's side strip macOS shows only a thumbnail, and capturing it can fail in a
            // way that spoils later captures (SCStreamError -3811/-3812). Wait until it is on the stage.
            if a.displayID == nil, catalog[a.windowID]?.inStageStrip == true { setState(a.tileID, "paused"); continue }
            guard Self.reserveBudget() else { setState(a.tileID, "limit"); continue }
            let capture = WindowTileCapture(tileID: a.tileID, windowID: a.windowID, assignmentGeneration: a.assignmentGeneration)
            capture.onFrame = { [weak self] in
                self?.queue.async {
                    guard let self, self.captures[a.tileID] === capture else { return }
                    self.dirty = true
                    let state = self.tileState[a.tileID]
                    if state != "live" && state != "closed" && state != "offscreen" {
                        let h = capture.healthNow
                        if self.recovery[a.tileID]?.attempts ?? 0 > 0 || state == "paused" {
                            Log.info("workspace: tile=\(a.tileID) live again (was \(state ?? "starting"), attempts=\(self.recovery[a.tileID]?.attempts ?? 0))")
                        } else {
                            Log.info("workspace: tile=\(a.tileID) first frame after \(Int((h.firstCompleteAt ?? h.startedAt) * 1000 - h.startedAt * 1000)) ms")
                        }
                        // Restart counts start over; what an unexplained pause was restarted for stays.
                        self.recovery[a.tileID] = self.recovery[a.tileID]?.pauseRestartSignature.map {
                            Recovery(generation: a.assignmentGeneration, pauseRestartSignature: $0)
                        }
                        self.setState(a.tileID, "live")
                        self.sendState()
                    }
                }
            }
            capture.onStatus = { [weak self] status in
                self?.queue.async {
                    guard let self, self.captures[a.tileID] === capture else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if status == .suspended {
                        if self.recovery[a.tileID]?.suspendedSince == nil {
                            Log.info("workspace: tile=\(a.tileID) window=\(a.windowID) paused by macOS (suspended; Stage Manager strip or hidden)")
                        }
                        self.recovery[a.tileID, default: Recovery(generation: a.assignmentGeneration)].suspendedSince = self.recovery[a.tileID]?.suspendedSince ?? now
                    } else {
                        self.recovery[a.tileID]?.suspendedSince = nil
                    }
                    self.watchCaptures()
                }
            }
            capture.onStop = { [weak self] code in
                self?.queue.async {
                    guard let self, self.captures[a.tileID] === capture else { return }
                    Log.info("workspace: window capture stopped tile=\(a.tileID) code=\(code)")
                    self.captures[a.tileID] = nil
                    Self.releaseBudget(1)
                    // -3815 (no window) / closed: keep the tile, mark it. Other
                    // errors: one restart on the next refresh, never a loop
                    // that touches other tiles.
                    let gone = a.displayID.map { self.browser.displayEntry($0) == nil } ?? (self.catalog[a.windowID] == nil)
                    if gone { self.setState(a.tileID, "closed") } else { self.scheduleRestart(a.tileID, reason: "stopped code=\(code)") }
                    self.sendState()
                }
            }
            captures[a.tileID] = capture
            setState(a.tileID, "waiting")
            let size = captureSize(for: a)
            let fps = budgetFPS(a, active: active, coverage: coverage, available: true)
            Log.info("workspace: tile=\(a.tileID) capture start \(a.displayID.map { "display=\($0)" } ?? "window=\(a.windowID) app=\(a.bundleID)") size=\(Int(size.width))x\(Int(size.height)) srcPt=\(sourceFrame(a).map { "\(Int($0.width))x\(Int($0.height))" } ?? "?") canvas=\(Int(canvas.width))x\(Int(canvas.height)) fps=\(fps) attempt=\(recovery[a.tileID]?.attempts ?? 0)")
            Task { [weak self] in
                do {
                    if let display = source.display {
                        try await capture.start(display: display, size: size, fps: fps)
                    } else if let window = source.window {
                        try await capture.start(window: window, size: size, fps: fps)
                    }
                    // Superseded while starting (stopped, replaced): don't leave it running.
                    let current = await self?.isCurrent(capture) ?? false
                    if !current { await capture.stop() }
                } catch {
                    let code = (error as NSError).code
                    self?.queue.async {
                        guard let self, self.captures[a.tileID] === capture else { return }
                        Log.info("workspace: window capture failed to start tile=\(a.tileID) code=\(code)")
                        self.captures[a.tileID] = nil
                        Self.releaseBudget(1)
                        self.scheduleRestart(a.tileID, reason: "start failed code=\(code)")
                        self.sendState()
                    }
                }
            }
        }
        updateLiveWhole()
        ensureSheetCaptures()
    }

    private func isCurrent(_ capture: WindowTileCapture) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: !stopped && captures[capture.tileID] === capture) }
        }
    }

    /// One sheet per tiled window (the front-most), at the tile's pixels per point, while its window streams.
    private func ensureSheetCaptures() {
        let listedSheets = Set((snapshot?.sheets.values.flatMap { $0.map(\.windowID) }) ?? [])
        sheetInTree.formIntersection(listedSheets)
        for (id, capture) in sheetCaptures {
            let a = assignments.first { $0.tileID == id }
            let want = a.flatMap { snapshot?.sheets[$0.windowID]?.first?.windowID }
            if a == nil || !running || captures[id] == nil || a?.assignmentGeneration != capture.assignmentGeneration
                || want != capture.windowID {
                sheetCaptures[id] = nil
                Self.releaseBudget(1)
                dirty = true
                Task { await capture.stop() }
            }
        }
        guard running else { return }
        let active = inputLock.withLock { targeting.keyboardTarget?.tileID }
        let coverage = WorkspaceCaptureBudget.coverage(assignments)
        for a in assignments where a.displayID == nil && sheetCaptures[a.tileID] == nil && captures[a.tileID] != nil {
            guard let sheet = snapshot?.sheets[a.windowID]?.first, let window = sheet.scWindow,
                  !sheetFailed.contains(sheet.windowID), !sheetInTree.contains(sheet.windowID),
                  Self.reserveBudget() else { continue }
            let capture = WindowTileCapture(tileID: a.tileID, windowID: sheet.windowID, assignmentGeneration: a.assignmentGeneration)
            capture.onFrame = { [weak self] in self?.queue.async { self?.dirty = true } }
            // A sheet closing suspends its stream (measured): redraw without it and relist now.
            capture.onStatus = { [weak self] status in
                guard !Self.isLiveStatus(status) else { return }
                self?.queue.async { self?.dirty = true; self?.refreshSoon() }
            }
            capture.onStop = { [weak self] _ in
                self?.queue.async {
                    guard let self, self.sheetCaptures[a.tileID] === capture else { return }
                    self.sheetCaptures[a.tileID] = nil
                    Self.releaseBudget(1)
                    self.dirty = true
                }
            }
            sheetCaptures[a.tileID] = capture
            let size = sheetCaptureSize(sheet.frame.size, for: a)
            let fps = budgetFPS(a, active: active, coverage: coverage, available: true)
            let sheetID = sheet.windowID
            Task { [weak self] in
                do {
                    try await capture.start(window: window, size: size, fps: fps)
                    let current = await self?.isCurrentSheet(capture) ?? false
                    if !current { await capture.stop() }
                } catch {
                    self?.queue.async {
                        guard let self, self.sheetCaptures[a.tileID] === capture else { return }
                        Log.info("workspace: sheet capture failed tile=\(a.tileID) code=\((error as NSError).code)")
                        self.sheetCaptures[a.tileID] = nil
                        self.sheetFailed.insert(sheetID)   // not retried every second
                        Self.releaseBudget(1)
                    }
                }
            }
        }
    }

    private func isCurrentSheet(_ capture: WindowTileCapture) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: !stopped && sheetCaptures[capture.tileID] === capture) }
        }
    }

    /// The sheet at the same pixels per point as its window's capture (sharp when zoomed in too).
    private func sheetCaptureSize(_ sheet: CGSize, for a: WorkspaceTileAssignment) -> CGSize {
        let windowPoints = sourceFrame(a)?.width ?? 0
        let perPoint = windowPoints > 0 ? captureSize(for: a).width / windowPoints : 2
        func even(_ v: Double) -> Double { max(2, min(4096, (v * perPoint / 2).rounded() * 2)) }
        return CGSize(width: even(sheet.width), height: even(sheet.height))
    }

    private func retuneCaptures() {
        retuneOverviewCaptures()
        let active = inputLock.withLock { targeting.keyboardTarget?.tileID }
        let coverage = WorkspaceCaptureBudget.coverage(assignments)
        for a in assignments {
            guard let capture = captures[a.tileID] else { continue }
            let fps = budgetFPS(a, active: active, coverage: coverage, available: tileState[a.tileID] != "offscreen")
            let size = captureSize(for: a)
            // Recorded here, in the engine's order; applied off the queue, one change at a
            // time per stream. Only a change ScreenCaptureKit accepted counts (#256).
            guard capture.request(size: size, fps: max(fps, 1)) else { continue }
            Task { [weak self] in
                let result = await capture.applyRequested()
                self?.queue.async {
                    // Every change ScreenCaptureKit accepted, including coalesced ones and one
                    // applied before a later change failed.
                    self?.reconfigurations += result.accepted
                    switch result.outcome {
                    case .failed(let code):
                        // The stream keeps its settings; the next retune asks again. A stream
                        // that died reports it through `onStop` and recovers there.
                        Log.info("workspace: tile=\(capture.tileID) capture retune failed code=\(code)")
                    case .applied, .unchanged, .coalesced, .stopped: break
                    }
                }
            }
        }
    }

    // MARK: Overview pane

    /// Under `inputLock`. The Overview pane's layout now: its displays, its place on the canvas and the camera.
    private func overviewLayout(_ a: WorkspaceTileAssignment) -> OverviewPaneLayout? {
        guard a.isOverview, !overviewDisplays.isEmpty else { return nil }
        let pane = a.rect.scaled(to: WorkspaceSize(width: targeting.canvas.width, height: targeting.canvas.height))
        let applied = overviewCamera?.generation == a.assignmentGeneration ? overviewCamera?.applied : nil
        return OverviewPaneLayout(displays: overviewDisplays, pane: pane, zoom: applied ?? a.zoom, fit: a.fit)
    }

    /// Under `inputLock`. Where the real cursor is: where this engine last put it while it is still
    /// moving it (posted events may not have landed yet), else the Mac's own, kept on a display.
    private func overviewCursorPoint(_ layout: OverviewPaneLayout) -> WorkspacePoint {
        let now = ProcessInfo.processInfo.systemUptime
        if let c = overviewCursor, now - c.at < 0.25 { return c.point }
        let g = CGEvent(source: nil).map { WorkspacePoint(x: $0.location.x, y: $0.location.y) } ?? overviewCursor?.point ?? layout.center
        return layout.clampToDisplays(g) ?? g
    }

    /// Under `inputLock`. A new camera for the Overview pane: kept here and in the targeting (its zoom).
    private func setOverviewCamera(_ layout: OverviewPaneLayout, tile: String) {
        let zoom = layout.paneZoom
        overviewCamera?.applied = zoom
        targeting.setZoom(zoom, tile: tile)
        if let u = layout.union { targeting.windowFrames[WorkspaceSource.overviewKey] = CGRect(x: u.x, y: u.y, width: u.width, height: u.height) }
    }

    /// `queue`. Reconcile the arrangement, preserving the live view across repeated requests.
    /// A new viewport or assignment takes its saved Fit/Fill, scale and centre from the receiver.
    private func updateOverviewCamera(receivedRequest: Bool = false) {
        guard let i = assignments.firstIndex(where: \.isOverview) else {
            inputLock.withLock { overviewCamera = nil; overviewCursor = nil; targeting.windowFrames[WorkspaceSource.overviewKey] = nil }
            return
        }
        let displays = browser.overviewDisplays()
        let a = assignments[i]
        let zoom = inputLock.withLock { () -> WorkspacePaneZoom? in
            overviewDisplays = displays
            let changed = overviewCamera?.generation != a.assignmentGeneration ||
                (receivedRequest && (overviewCamera?.viewEpoch != a.viewEpoch || overviewCamera?.requested != a.zoom))
            if changed {
                overviewCamera = OverviewCamera(generation: a.assignmentGeneration, viewEpoch: a.viewEpoch,
                                                requested: a.zoom, applied: a.zoom)
            }
            guard let layout = overviewLayout(a), layout.union != nil else {
                targeting.windowFrames[a.windowID] = nil
                return nil
            }
            setOverviewCamera(layout, tile: a.tileID)
            return layout.paneZoom
        }
        if let zoom { assignments[i].zoom = zoom }
    }

    /// `queue`. The cursor moved the Overview's camera: the next frame and the captures follow it.
    private func overviewCameraMoved() {
        guard let i = assignments.firstIndex(where: \.isOverview) else { return }
        let a = assignments[i]
        guard let zoom = inputLock.withLock({ () -> WorkspacePaneZoom? in
            guard let z = overviewLayout(a)?.paneZoom else { return nil }
            targeting.setZoom(z, tile: a.tileID)   // in case the targeting took `assignments` meanwhile
            return z
        }) else { return }
        assignments[i].zoom = zoom
        dirty = true
        retuneOverviewCaptures()
        // Keep the next receiver gesture anchored to the live camera. Coalesce pointer-rate updates.
        if !overviewStatePending {
            overviewStatePending = true
            queue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self else { return }
                self.overviewStatePending = false
                if self.running { self.sendState() }
            }
        }
    }

    /// `queue`. Each display's capture size and rate for the Overview pane now.
    private func overviewPlan(_ a: WorkspaceTileAssignment, _ layout: OverviewPaneLayout) -> [UInt32: OverviewPaneCapturePlan.Request] {
        let active = inputLock.withLock { targeting.keyboardTarget?.tileID }
        let fps = budgetFPS(a, active: active, coverage: WorkspaceCaptureBudget.coverage(assignments), available: true)
        let scales = Self.activeDisplayScales()
        let backing = Dictionary(layout.displays.map { d in
            (d.id, WorkspaceCaptureSizing.backingScale(source: CGRect(x: d.bounds.x, y: d.bounds.y, width: d.bounds.width, height: d.bounds.height),
                                                       displays: scales))
        }, uniquingKeysWith: { a, _ in a })
        return OverviewPaneCapturePlan.requests(layout, backingScales: backing, fps: fps)
    }

    /// `queue`. One display capture per display the Overview pane shows; the rest stopped.
    private func ensureOverviewCaptures() {
        let overview = running ? assignments.first(where: \.isOverview) : nil
        let wanted: Set<UInt32> = overview == nil ? [] : Set(inputLock.withLock { overviewDisplays.map(\.id) })
        for (tile, caps) in overviewCaptures {
            for (id, c) in caps where tile != overview?.tileID || c.assignmentGeneration != overview?.assignmentGeneration || !wanted.contains(id) {
                overviewCaptures[tile]?[id] = nil
                Self.releaseBudget(1)
                dirty = true
                Task { await c.stop() }
            }
            if overviewCaptures[tile]?.isEmpty == true { overviewCaptures[tile] = nil }
        }
        guard let a = overview, let layout = inputLock.withLock({ overviewLayout(a) }) else { return }
        let plan = overviewPlan(a, layout)
        let now = ProcessInfo.processInfo.systemUptime
        var limited = false
        for d in layout.displays where overviewCaptures[a.tileID]?[d.id] == nil {
            guard now >= overviewRetry[d.id]?.notBefore ?? 0, let display = browser.scDisplay(d.id), let request = plan[d.id] else { continue }
            guard Self.reserveBudget() else { limited = true; continue }
            let tile = a.tileID, id = d.id
            let capture = WindowTileCapture(tileID: tile, windowID: id, assignmentGeneration: a.assignmentGeneration)
            capture.onFrame = { [weak self] in
                self?.queue.async {
                    guard let self, self.overviewCaptures[tile]?[id] === capture else { return }
                    self.dirty = true
                    self.overviewRetry[id] = nil
                    if self.tileState[tile] != "live" { self.setState(tile, "live"); self.sendState() }
                }
            }
            capture.onStop = { [weak self] code in
                self?.queue.async { self?.overviewCaptureEnded(capture, display: id, reason: "stopped code=\(code)") }
            }
            overviewCaptures[tile, default: [:]][id] = capture
            Log.info("workspace: tile=\(tile) overview capture start display=\(id) size=\(Int(request.size.width))x\(Int(request.size.height)) fps=\(request.fps)")
            Task { [weak self] in
                do {
                    try await capture.start(display: display, size: request.size, fps: request.fps)
                    let current = await self?.isCurrentOverview(capture, display: id) ?? false
                    if !current { await capture.stop() }
                } catch {
                    let code = (error as NSError).code
                    self?.queue.async { self?.overviewCaptureEnded(capture, display: id, reason: "start failed code=\(code)") }
                }
            }
        }
        let live = overviewCaptures[a.tileID]?.values.contains { $0.hasFrame } ?? false
        setState(a.tileID, live ? "live" : limited ? "limit" : "waiting")
    }

    /// `queue`. A display's capture stopped or failed to start: started again on a later listing, backing off.
    private func overviewCaptureEnded(_ capture: WindowTileCapture, display id: UInt32, reason: String) {
        guard overviewCaptures[capture.tileID]?[id] === capture else { return }
        overviewCaptures[capture.tileID]?[id] = nil
        Self.releaseBudget(1)
        dirty = true
        let attempts = (overviewRetry[id]?.attempts ?? 0) + 1
        let delay = TileCaptureWatch.retryDelay(attempt: attempts) ?? TileCaptureWatch.backoff.last ?? 16
        overviewRetry[id] = (attempts, ProcessInfo.processInfo.systemUptime + delay)
        Log.info("workspace: tile=\(capture.tileID) overview display=\(id) \(reason): restart in \(delay) s")
    }

    private func isCurrentOverview(_ capture: WindowTileCapture, display id: UInt32) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: !stopped && overviewCaptures[capture.tileID]?[id] === capture) }
        }
    }

    /// `queue`. The Overview's captures at the pixels each display covers in the pane now.
    private func retuneOverviewCaptures() {
        guard let a = assignments.first(where: \.isOverview), let caps = overviewCaptures[a.tileID], !caps.isEmpty,
              let layout = inputLock.withLock({ overviewLayout(a) }) else { return }
        let plan = overviewPlan(a, layout)
        for (id, capture) in caps {
            guard let r = plan[id], capture.request(size: r.size, fps: r.fps) else { continue }
            Task { [weak self] in
                let result = await capture.applyRequested()
                self?.queue.async { self?.reconfigurations += result.accepted }
            }
        }
    }

    /// Under `inputLock`. Relative motion in the Overview pane: the real cursor moves by the finger's
    /// movement through the camera (the receiver's pointer speed is already in `dx`/`dy`), across
    /// every display, kept on one, and the view follows it near the pane's edges.
    private func moveOverviewCursor(_ a: WorkspaceTileAssignment, dx: Double, dy: Double) -> CGPoint? {
        guard var layout = overviewLayout(a) else { return nil }
        let base = overviewCursorPoint(layout)
        let v = layout.globalVector(fromPane: dx, dy)
        guard let g = layout.clampToDisplays(WorkspacePoint(x: base.x + v.x, y: base.y + v.y)) else { return nil }
        overviewCursor = (g, ProcessInfo.processInfo.systemUptime)
        let followed = targeting.autoPan.overview ? layout.following(cursor: g) : layout
        if followed.center != layout.center {
            layout = followed
            setOverviewCamera(layout, tile: a.tileID)
            queue.async { [weak self] in self?.overviewCameraMoved() }
        }
        // The workspace pointer stays on the cursor (Trackpad mode draws it there).
        let q = layout.panePoint(fromGlobal: g)
        if targeting.canvas.width > 0, targeting.canvas.height > 0 {
            targeting.placePointer(at: WorkspacePoint(x: q.x / targeting.canvas.width, y: q.y / targeting.canvas.height))
        }
        return CGPoint(x: g.x, y: g.y)
    }

    /// The tile's source in global points: its window's frame, or its display's bounds. A window's
    /// size comes from its own frames when the listed one is smaller (Stage Manager's strip
    /// reports the thumbnail, not the window).
    private func sourceFrame(_ a: WorkspaceTileAssignment) -> CGRect? {
        if let d = a.displayID { return inputLock.withLock { targeting.windowFrames[a.windowID] } ?? CGDisplayBounds(d) }
        guard let frame = catalog[a.windowID]?.frame else { return nil }
        // Not while a sheet is open on it: then a larger capture is the window with its sheet
        // (`WindowCaptureExtent`), not Stage Manager's thumbnail.
        if snapshot?.sheets[a.windowID]?.isEmpty ?? true,
           let real = captures[a.tileID]?.latestFrame()?.sourcePoints, real.width > frame.width * 1.5 || real.height > frame.height * 1.5 {
            return CGRect(origin: frame.origin, size: real)
        }
        return frame
    }

    /// The whole source, at the pixels the pane draws it with (zoom included), up to its own.
    private func captureSize(for a: WorkspaceTileAssignment) -> CGSize {
        guard let sourceRect = sourceFrame(a), sourceRect.width > 0, sourceRect.height > 0 else {
            return CGSize(width: max(2, (a.rect.width * canvas.width).rounded()), height: max(2, (a.rect.height * canvas.height).rounded()))
        }
        // A window shown with its sheet is captured whole (the sheet past its edge too).
        let frame = lastExtents[a.windowID]?.size ?? sourceRect.size
        let tile = a.rect.scaled(to: WorkspaceSize(width: canvas.width, height: canvas.height))
        let t = TileContentTransform(tile: tile, source: WorkspaceSize(width: frame.width, height: frame.height),
                                     rotation: a.rotation, fit: a.fit, zoom: a.zoom)
        let backing = WorkspaceCaptureSizing.backingScale(source: sourceRect, displays: Self.activeDisplayScales())
        return WorkspaceCaptureSizing.size(source: frame, drawScale: t.scale, backingScale: backing)
    }

    /// Every active display's bounds and mode, for `WorkspaceCaptureSizing.backingScale`.
    private static func activeDisplayScales() -> [WorkspaceCaptureSizing.DisplayScale] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).compactMap { id in
            guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
            return WorkspaceCaptureSizing.DisplayScale(bounds: CGDisplayBounds(id), modeWidth: mode.width,
                                                       modePixelWidth: mode.pixelWidth)
        }
    }

    /// Health of every pane's capture (each refresh and on status changes): live, paused by
    /// macOS, or stuck and restarted with backoff. Never touches other panes' streams.
    private func watchCaptures() {
        let now = ProcessInfo.processInfo.systemUptime
        var changed = false
        for a in assignments {
            guard let c = captures[a.tileID], c.assignmentGeneration == a.assignmentGeneration else { continue }
            let h = c.healthNow
            let r = recovery[a.tileID] ?? Recovery()
            let onStage = a.displayID != nil || (catalog[a.windowID].map { $0.availability == .visible && !$0.inStageStrip } ?? false)
            let verdict = TileCaptureWatch.verdict(now: now, startedAt: h.startedAt, firstCompleteAt: h.firstCompleteAt,
                                                   suspendedSince: r.suspendedSince, sourceLooksAvailable: onStage,
                                                   missionControlOpen: missionControlOpen)
            let state = tileState[a.tileID]
            switch verdict {
            case .waiting:
                break
            case .live:
                if state != "live", state != "offscreen", state != "closed", c.hasFrame { setState(a.tileID, "live"); changed = true }
            case .paused:
                if state != "paused" { setState(a.tileID, "paused"); changed = true }
            case .stalled where r.suspendedSince != nil:
                // Paused by macOS though listed on the stage: one fresh stream per change in the
                // window; otherwise stay Paused and say so, without a restart loop.
                let entry = catalog[a.windowID]
                let signature = TileCaptureWatch.windowSignature(
                    frame: entry?.frame ?? .zero, availability: entry.map { "\($0.availability)" } ?? "gone",
                    inStageStrip: entry?.inStageStrip ?? false, isActive: entry?.isActive ?? false)
                if TileCaptureWatch.unexplainedPause(signature: signature, restartedFor: r.pauseRestartSignature) == .stayPaused {
                    if state != "paused" {
                        Log.info("workspace: tile=\(a.tileID) stays paused: macOS keeps window \(a.windowID) paused; resumes when it changes or sends frames")
                        setState(a.tileID, "paused"); changed = true
                    }
                    continue
                }
                Log.info("workspace: tile=\(a.tileID) paused by macOS though on the stage: one fresh stream (\(signature))")
                recovery[a.tileID, default: Recovery(generation: a.assignmentGeneration)].pauseRestartSignature = signature
                captures[a.tileID] = nil
                Self.releaseBudget(1)
                Task { await c.stop() }
                scheduleRestart(a.tileID, reason: "paused on stage")
                changed = true
            case .stalled:
                Log.info("workspace: tile=\(a.tileID) stalled (status=\(h.lastStatus.map { String($0.rawValue) } ?? "none") frames=\(h.completeFrames) after \(Int(now - h.startedAt)) s)")
                captures[a.tileID] = nil
                Self.releaseBudget(1)
                Task { await c.stop() }
                scheduleRestart(a.tileID, reason: "stalled")
                changed = true
            }
        }
        if changed { dirty = true; sendState() }
    }

    /// Mission Control opened or closed. Closed: macOS resumes the captures it paused; each paused
    /// pane gets the usual short wait, then at most one fresh stream (a pause before it doesn't count).
    private func missionControlChanged(_ open: Bool) {
        guard !stopped, open != missionControlOpen else { return }
        missionControlOpen = open
        if !open {
            let now = ProcessInfo.processInfo.systemUptime
            for id in recovery.keys where recovery[id]?.suspendedSince != nil {
                recovery[id]?.suspendedSince = now
                recovery[id]?.pauseRestartSignature = nil
            }
        }
        dirty = true
        sendState(force: true)
    }

    /// Restart a pane's capture later (backoff), or give up and say so (the receiver offers Retry).
    private func scheduleRestart(_ tile: String, reason: String) {
        var r = recovery[tile] ?? Recovery()
        r.generation = assignments.first { $0.tileID == tile }?.assignmentGeneration ?? 0
        r.attempts += 1
        r.suspendedSince = nil
        restarts += 1
        if let delay = TileCaptureWatch.retryDelay(attempt: r.attempts) {
            r.notBefore = ProcessInfo.processInfo.systemUptime + delay
            setState(tile, "retrying")
            Log.info("workspace: tile=\(tile) \(reason): restart #\(r.attempts) in \(delay) s")
            queue.asyncAfter(deadline: .now() + delay + 0.05) { [weak self] in self?.ensureCaptures(); self?.sendState() }
        } else {
            r.failed = true
            setState(tile, "failed")
            Log.info("workspace: tile=\(tile) \(reason): gave up after \(r.attempts - 1) restarts")
        }
        recovery[tile] = r
    }

    /// The pane's whole source as a JPEG: the receiver's instant zoom draws it where the live
    /// picture doesn't reach yet (zooming out, panning). From the pane's own live frame: no
    /// extra capture. At most every 0.4 s per pane.
    private func sendBackdrop(_ obj: [String: Any]) {
        guard let tile = obj["tile"] as? String, let a = assignments.first(where: { $0.tileID == tile }),
              let c = captures[tile], c.assignmentGeneration == a.assignmentGeneration, let frame = c.latestFrame() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - (lastBackdropAt[tile] ?? 0) >= 0.4 else { return }
        lastBackdropAt[tile] = now
        let width = min(max(obj["max"] as? Int ?? 1024, 160), 1600)
        let req = obj["req"] as? Int
        let stale = tileState[tile] == "paused"
        let job = BackdropJob(pixels: frame.pixels, content: frame.content)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let jpeg = Self.backdropJPEG(job, width: min(width, Int(job.content.width))) else { return }
            self?.queue.async {
                guard let self, self.running else { return }
                var msg: [String: Any] = ["type": WireMessage.workspaceBackdrop, "tile": tile, "window": Int(a.windowID),
                                          "gen": Int(a.assignmentGeneration), "jpeg": jpeg.base64EncodedString()]
                if let req { msg["req"] = req }
                if stale { msg["stale"] = true }
                self.sendMessage?(msg)
            }
        }
    }

    /// The still, re-encoded smaller until its base64 fits the wire limit (a busy 1600-wide window
    /// can exceed it at the first quality); nil if even the smallest try doesn't fit.
    private static func backdropJPEG(_ job: BackdropJob, width: Int) -> Data? {
        for (scale, quality) in [(1.0, 0.6), (1.0, 0.45), (0.7, 0.45), (0.5, 0.4)] {
            let w = max(Int(Double(width) * scale), 2)
            guard let image = WindowBrowserService.downscale(job.pixels, content: job.content, width: w),
                  let jpeg = WindowBrowserService.jpeg(image, quality: quality) else { return nil }
            if (jpeg.count + 2) / 3 * 4 <= WorkspaceBackdrop.maxBase64 { return jpeg }
        }
        return nil
    }

    private func setState(_ tile: String, _ state: String) { tileState[tile] = state }

    private func sendState(force: Bool = false) {
        let (t, decision, cameras) = inputLock.withLock {
            (targeting, deferredRaise.reported(keyboardDecision, active: targeting.keyboardTarget?.tileID), paneCameras)
        }
        let tiles: [[String: Any]] = assignments.map { a in
            let entry = catalog[a.windowID]
            var tile: [String: Any] = [
                "id": a.tileID, "window": Int(a.windowID), "gen": Int(a.windowGeneration),
                "state": tileState[a.tileID] ?? "waiting", "app": entry?.appName ?? "", "bundle": a.bundleID,
                "title": String((entry?.title ?? "").prefix(120)), "follow": a.follow.rawValue,
                "rotation": a.rotation.rawValue, "fit": a.fit.rawValue, "zoom": a.zoom.wire,
            ]
            if let r = recovery[a.tileID], r.attempts > 0 { tile["attempt"] = r.attempts }
            if entry?.inStageStrip == true { tile["strip"] = true }
            // Restore Previous Size on Mac is possible (Fill changed it from here and it hasn't moved since).
            if let entry, a.displayID == nil, entry.generation == a.windowGeneration,
               WindowFrameMemory.shared.entry(WindowFrameMemoryKey(windowID: a.windowID, pid: entry.pid)) != nil {
                tile[WindowFrameWire.tileRestorable] = true
            }
            // What the Mac accepted for a floating pane (only ever set for a receiver that sent one).
            if a.isFloat { tile["layer"] = "float"; tile["z"] = a.z }
            if a.isLifted { tile["lift"] = true }
            // Overview gestures anchor to the applied camera for the current view revision.
            if a.isOverview {
                tile["overview"] = true
                tile["view"] = a.viewEpoch
            } else if let asked = a.requestedZoom, cameras[a.tileID]?.generation == a.assignmentGeneration {
                // Followed the pointer (Auto-Pan): the view last drawn for this asked-for view (the
                // asked one until a moved view is drawn).
                if let d = drawnPaneViews[a.tileID], d.generation == a.assignmentGeneration,
                   d.viewEpoch == a.viewEpoch, d.requested == asked {
                    tile["zoom"] = d.zoom.wire
                    tile[WorkspaceFollowedView.askedKey] = asked.wire
                    tile["view"] = a.viewEpoch   // the request this answers
                } else {
                    tile["zoom"] = asked.wire
                }
            }
            if let d = a.displayID {
                tile["display"] = Int(d)
                tile["app"] = "Desktop"
                tile["title"] = String((browser.displayEntry(d)?.name ?? "").prefix(120))
            }
            return tile
        }
        var msg: [String: Any] = [
            "type": WireMessage.workspaceState, "host": hostID, "tiles": tiles,
            "hostFocus": decision.rawValue, "canvas": [Int(canvas.width), Int(canvas.height)],
            "limit": WorkspaceLayout.maximumTiles,
        ]
        // Stage Manager on or off: receivers offer Turn Off (owner-confirmed) and Turn On, control only.
        let stageManagerOn = stageManager.isOnRecently
        msg["stageManagerState"] = stageManagerOn ? "on" : "off"
        if stageManagerOn { msg["stageManager"] = true }   // older receivers only read this
        // "setup": the owner hasn't made the two shortcuts yet (or they need setting up again so they
        // leave the Dock alone), so a device explains instead of offering it.
        msg["stageManagerControl"] = stageManager.wireControl
        if let failed = stageManagerFailedAt, ProcessInfo.processInfo.systemUptime - failed < 8 { msg["stageManagerControl"] = "failed" }
        if StageStripAccess.isAvailable { msg["stageAddAvailable"] = true }
        // Receivers say video is paused and offer Exit Mission Control (control only).
        if missionControlOpen { msg["missionControl"] = "open" }
        if let add = stageAdd, ProcessInfo.processInfo.systemUptime - add.at < 8 {
            msg["stageAdd"] = ["window": Int(add.window), "result": add.result.rawValue]
        }
        if let active = t.keyboardTarget?.tileID { msg["active"] = active }
        if !rejected.isEmpty { msg["rejected"] = rejected }
        // Held windows that closed on the Mac: the receiver takes them out of its layout.
        let gone = goneTracker.gone.intersection(watchedWindows).sorted()
        if !gone.isEmpty { msg["gone"] = gone.map { ["window": Int($0.window), "gen": Int($0.generation)] } }
        let key = (try? JSONSerialization.data(withJSONObject: msg, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard force || key != lastStateSent else { return }
        lastStateSent = key
        sendMessage?(msg)
    }

    // MARK: Window actions (need this session's input grant)

    private func performWindowAction(_ obj: [String: Any], stillAllowed: @escaping @Sendable () -> Bool) {
        guard let action = obj["action"] as? String else { return }
        switch action {
        case "stageManager":
            // Confirmed on the device by a person with control (the caller checks the grant).
            // Off: remembered and turned back on after Window mode ends. On: turns it on (from the
            // device's Settings), and then there is nothing left to restore.
            // Shortcuts take a moment: never on this queue. A change macOS didn't apply is reported.
            let off = obj["on"] as? Bool == false
            stageManager.deviceAsked(on: !off) { [weak self] ok in
                self?.queue.async {
                    guard let self else { return }
                    self.stageManagerFailedAt = ok ? nil : ProcessInfo.processInfo.systemUptime
                    self.refreshSoon()
                    self.sendState(force: true)
                }
            }
        case "missionControl":
            // Exit Mission Control, asked by a person with control (the caller checks the grant).
            // The Mac checks it is open right now and only then sends Escape: never a blind toggle.
            guard obj["exit"] as? Bool == true else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                guard stillAllowed() else { return }
                MissionControlMonitor.exit(stillAllowed: stillAllowed)
            }
        case "addToStage":
            // Confirmed on the device by a person with control (the caller checks the grant):
            // Stage Manager's own Add to Stage on the strip item holding exactly this window.
            guard StageStripAccess.isAvailable else { return }
            guard let id = (obj["window"] as? Int).flatMap({ UInt32(exactly: $0) }), let entry = catalog[id],
                  (obj["gen"] as? Int).flatMap({ UInt64(exactly: $0) }) == entry.generation else { return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = StageStripAccess.addToStage(windowID: id)
                self?.queue.async {
                    guard let self else { return }
                    self.stageAdd = (id, result, ProcessInfo.processInfo.systemUptime)
                    self.refreshSoon()
                    self.sendState(force: true)
                }
            }
        case "activate":
            guard stillAllowed(), !missionControlOpen, !MissionControlMonitor.shared.isOpen,
                  !MissionControlMonitor.isOpenNow(), stillAllowed(),
                  let id = (obj["window"] as? Int).flatMap({ UInt32(exactly: $0) }), let entry = catalog[id],
                  (obj["gen"] as? Int).flatMap({ UInt64(exactly: $0) }) == entry.generation else { return }
            if entry.availability == .offscreen, !entry.inStageStrip {
                // Show on Mac for a minimized or hidden window: bring it back first, then forward.
                DispatchQueue.main.async {
                    Self.restoreOffscreen(entry, stillAllowed: stillAllowed)
                }
                refreshSoon()
            } else {
                Self.raise(pid: entry.pid, frame: entry.frame)
            }
        case "launch":
            guard let bundle = obj["bundle"] as? String else { return }
            AppCatalog.shared.launch(bundle) { _ in }   // without activating: no focus steal
            refreshSoon()
        case "minimize":
            // Minimizes the real Mac window (explicit, confirmed by gen: a reused id is never touched).
            guard let id = (obj["window"] as? Int).flatMap({ UInt32(exactly: $0) }), let entry = catalog[id],
                  (obj["gen"] as? Int).flatMap({ UInt64(exactly: $0) }) == entry.generation else { return }
            let (pid, frame, title) = (entry.pid, entry.frame, entry.title)
            DispatchQueue.main.async { Self.minimize(pid: pid, frame: frame, title: title) }
            refreshSoon()
        case "close":
            // Closes the real Mac window: a separate, explicit action, never a
            // side effect of removing a tile.
            guard let id = (obj["window"] as? Int).flatMap({ UInt32(exactly: $0) }), let entry = catalog[id],
                  (obj["gen"] as? Int).flatMap({ UInt64(exactly: $0) }) == entry.generation else { return }
            Self.pressClose(pid: entry.pid, frame: entry.frame, title: entry.title)
            refreshSoon()
        default:
            break
        }
    }

    // MARK: Pane menus (PROTOCOL.md 6.13)

    /// The app shown in a tile (a window tile, not a desktop).
    private func menuApp(_ obj: [String: Any]) -> (tile: String, pid: Int32, windowID: UInt32)? {
        guard let tile = obj["tile"] as? String,
              let a = assignments.first(where: { $0.tileID == tile }), !WorkspaceSource.isDisplayKey(a.windowID), a.pid > 0 else { return nil }
        return (tile, a.pid, a.windowID)
    }

    private func menuPath(_ obj: [String: Any]) -> [Int]? {
        let path = (obj["path"] as? [Int]) ?? []
        return path.count < AppMenuReader.maxDepth && path.allSatisfy({ $0 >= 0 && $0 < 500 }) && (path.first.map { $0 >= 1 } ?? true) ? path : nil
    }

    private func replyMenu(tile: String?, path: [Int], req: Int?, error: String) {
        var m: [String: Any] = ["type": WireMessage.menu, "ok": false, "error": error, "path": path]
        if let tile { m["tile"] = String(tile.prefix(32)) }
        if let req { m["req"] = req }
        sendMessage?(m)
    }

    private func replyMenu(_ obj: [String: Any], error: String) {
        replyMenu(tile: obj["tile"] as? String, path: (obj["path"] as? [Int]) ?? [], req: obj["req"] as? Int, error: error)
    }

    private func readMenu(_ obj: [String: Any]) {
        guard let target = menuApp(obj), let path = menuPath(obj) else { return replyMenu(obj, error: "notFound") }
        let req = obj["req"] as? Int
        // AX calls can block for the messaging timeout: never on the engine's queue.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = AppMenuReader.items(pid: target.pid, path: path)
            let trusted = AXIsProcessTrusted()
            let app = result.map { String($0.app.prefix(80)) } ?? ""
            let items = MenuItemsBox(value: result?.items.map(\.wire) ?? [])
            let found = result != nil
            self?.queue.async {
                guard let self, self.running, !self.stopped else { return }
                guard found else { return self.replyMenu(tile: target.tile, path: path, req: req, error: trusted ? "unavailable" : "accessibility") }
                var m: [String: Any] = ["type": WireMessage.menu, "ok": true, "tile": target.tile, "path": path,
                                        "app": app, "items": items.value]
                if let req { m["req"] = req }
                self.sendMessage?(m)
            }
        }
    }

    private func replyMenuPress(req: Int?, ok: Bool, error: String? = nil) {
        var m: [String: Any] = ["type": WireMessage.menuResult, "ok": ok]
        if let error { m["error"] = error }
        if let req { m["req"] = req }
        sendMessage?(m)
    }

    private func replyMenuPress(_ obj: [String: Any], ok: Bool, error: String? = nil) {
        replyMenuPress(req: obj["req"] as? Int, ok: ok, error: error)
    }

    /// Presses one menu item of a pane's app. Like a click in that pane, its window comes
    /// to the front first, so the command acts on the window the pane shows.
    private func pressMenu(_ obj: [String: Any]) {
        let path = (obj["path"] as? [Int]) ?? []
        let titles = ((obj["titles"] as? [String]) ?? []).map { String($0.prefix(120)) }
        let req = obj["req"] as? Int
        guard let target = menuApp(obj), AppMenuReader.isValidPath(path, titles: titles), path.count >= 2 else {
            return replyMenuPress(req: req, ok: false, error: "notFound")
        }
        let frame = catalog[target.windowID]?.frame ?? inputLock.withLock { targeting.windowFrames[target.windowID] } ?? .zero
        DispatchQueue.main.async { [weak self] in
            if frame != .zero { Self.raise(pid: target.pid, frame: frame) }
            let ok = AppMenuReader.press(pid: target.pid, path: path, titles: titles)
            Log.info("workspace: menu item pressed ok=\(ok) depth=\(path.count)")
            self?.queue.async {
                self?.replyMenuPress(req: req, ok: ok, error: ok ? nil : "changed")
                self?.refreshSoon()
            }
        }
    }

    /// Each window's capture extent from the frame drawn now (`WindowCaptureExtent`), shared with
    /// input under `inputLock`. A sheet closing shows here first (the next frame is the window
    /// again, measured on the same frame the Mac drops it): cached cover verdicts for that window
    /// are dropped and the catalog refreshed, so input follows the window at once.
    private func updateCaptureExtents(now: TimeInterval) {
        let frames = inputLock.withLock { targeting.windowFrames }
        var extents: [UInt32: CGRect] = [:]
        var unexplained = false
        for a in assignments where a.displayID == nil {
            guard let capture = captures[a.tileID], capture.assignmentGeneration == a.assignmentGeneration,
                  let f = capture.latestFrame(), let window = frames[a.windowID] else { continue }
            let listed = snapshot?.sheets[a.windowID]?.map(\.frame) ?? []
            var live = Array(inputLock.withLock { liveSheets[a.windowID] ?? [:] }.values)
            var e = WindowCaptureExtent.extent(window: window, children: listed + live, content: f.sourcePoints)
            if e == nil, let c = f.sourcePoints, !WindowCaptureExtent.matches(c, window.size),
               now - (liveSheetLookAt[a.windowID] ?? 0) > 0.5 {
                // More than the window and no known sheet explains it: a sheet the listing hasn't
                // caught up with. Look for it live (the app must confirm it).
                liveSheetLookAt[a.windowID] = now
                let found = Self.liveSheets(windowID: a.windowID, pid: a.pid, frame: window)
                inputLock.withLock { liveSheets[a.windowID] = found }
                live = Array(found.values)
                e = WindowCaptureExtent.extent(window: window, children: listed + live, content: f.sourcePoints)
            }
            if let e {
                extents[a.windowID] = e
            } else if let c = f.sourcePoints, !WindowCaptureExtent.matches(c, window.size), c.width <= window.width * 1.5 + 1 {
                unexplained = true   // a sheet the catalog hasn't listed yet (or one animating)
            }
        }
        guard extents != lastExtents else {
            if unexplained, now - unexplainedExtentAt > 1 { unexplainedExtentAt = now; refreshSoon() }
            return
        }
        let changed = Set(extents.keys).symmetricDifference(lastExtents.keys)
            .union(extents.keys.filter { lastExtents[$0] != nil && lastExtents[$0] != extents[$0] })
        lastExtents = extents
        inputLock.withLock {
            targeting.contentExtents = extents
            for w in changed { topmostCache[w] = nil }
        }
        if !changed.isEmpty {
            Log.info("workspace: capture extent changed windows=\(changed.sorted()) now=\(extents.mapValues { "\(Int($0.width))x\(Int($0.height))" })")
            refreshSoon()
            retuneCaptures()
            sendState(force: true)
        }
    }

    // MARK: Auto-Pan in window and Full Desktop panes

    /// Under `inputLock`. `list` with each followed pane's latest view in place of the one asked
    /// for, while it is the same pane and the receiver still asks for the view it moved from
    /// (compared with what was asked, never with an earlier followed view); every other camera
    /// is dropped.
    private func applyingPaneCameras(_ list: [WorkspaceTileAssignment]) -> [WorkspaceTileAssignment] {
        var out = list
        var kept: [String: PaneCamera] = [:]
        for i in out.indices {
            let a = out[i]
            guard let c = paneCameras[a.tileID], c.generation == a.assignmentGeneration,
                  c.rotation == a.rotation, c.fit == a.fit, a.askedZoom == c.requested else {
                if a.requestedZoom != nil { out[i].zoom = a.askedZoom; out[i].requestedZoom = nil }
                continue
            }
            kept[a.tileID] = c
            out[i].requestedZoom = c.requested
            out[i].zoom = c.applied
        }
        paneCameras = kept
        return out
    }

    /// Under `inputLock`. The pointer moved these panes' views (`WorkspaceInputTargeting.follow`).
    private func notePaneFollow(_ followed: [String: (asked: WorkspacePaneZoom, now: WorkspacePaneZoom)]) {
        for (tile, move) in followed {
            guard let a = targeting.assignment(tile) else { continue }
            if var c = paneCameras[tile], c.generation == a.assignmentGeneration, c.rotation == a.rotation, c.fit == a.fit {
                c.applied = move.now
                paneCameras[tile] = c
            } else {
                paneCameras[tile] = PaneCamera(generation: a.assignmentGeneration, requested: move.asked,
                                               rotation: a.rotation, fit: a.fit, applied: move.now)
            }
        }
    }

    /// `queue`. The pointer moved a pane's view: the next frame draws it, and the receiver hears
    /// of it (coalesced) so its next gesture starts from the picture it sees. The capture is of
    /// the whole window at the same scale, so it needs no change.
    private func paneCamerasMoved() {
        let cameras = inputLock.withLock { () -> [String: PaneCamera] in
            paneCameraPending = false
            return paneCameras
        }
        var changed = false
        for i in assignments.indices {
            let a = assignments[i]
            guard let c = cameras[a.tileID], c.generation == a.assignmentGeneration, a.askedZoom == c.requested,
                  a.zoom != c.applied else { continue }
            assignments[i].requestedZoom = c.requested
            assignments[i].zoom = c.applied
            changed = true
        }
        guard changed else { return }
        // The next frame draws it; the receiver is told after that frame (`composeTick`).
        dirty = true
    }

    /// A sheet capture that shows its whole window: stop it, its window's capture has the sheet.
    private func dropSheetInTree(tile: String, sheet: UInt32) {
        guard let capture = sheetCaptures[tile], capture.windowID == sheet else { return }
        if sheetInTree.insert(sheet).inserted {
            Log.info("workspace: sheet \(sheet) is drawn by its window's capture; no separate sheet capture")
        }
        sheetCaptures[tile] = nil
        Self.releaseBudget(1)
        dirty = true
        Task { await capture.stop() }
    }

    static func isLiveStatus(_ status: SCFrameStatus?) -> Bool {
        switch status {
        case .complete?, .idle?, .started?, nil: return true
        default: return false
        }
    }

    private func refreshSoon() {
        queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refresh(sendCatalog: true) }
        queue.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.refresh(sendCatalog: true) }
    }

    // MARK: InputTargetMapper (network queue, under the injector's lock)

    /// Under the input lock. Absolute scrolls use the tile under the pointer. The relative
    /// Overview cursor can sit off-canvas and still scroll on the focused Mac desktop.
    private var overviewScrollAssignment: WorkspaceTileAssignment? {
        if pointerDriven, let a = targeting.assignment(targeting.relativeTile), a.isOverview { return a }
        if let a = targeting.scrollTile, a.isOverview { return a }
        return nil
    }

    func mapRelativePointer(phase: InputMapPhase, dx: Double, dy: Double, followsView: Bool) -> CGPoint? {
        inputLock.withLock { targeting.followsRelativeInput = followsView }
        return mapPointer(phase: phase, x: nil, y: nil, dx: dx, dy: dy)
    }

    func mapPointer(phase: InputMapPhase, x: Double?, y: Double?, dx: Double, dy: Double) -> CGPoint? {
        inputLock.lock()
        defer { inputLock.unlock() }
        let p = WorkspacePoint(x: x ?? 0, y: y ?? 0)
        if phase == .hover || phase == .drag { pointerDriven = x == nil }
        if phase == .scroll, pointerDriven, let a = overviewScrollAssignment, let layout = overviewLayout(a) {
            let g = overviewCursorPoint(layout)
            return CGPoint(x: g.x, y: g.y)
        }
        if x == nil, phase != .scroll, let a = targeting.assignment(targeting.relativeTile), a.isOverview {
            if phase == .hover || phase == .drag {
                // The Overview pane moves the real cursor across every display.
                return moveOverviewCursor(a, dx: dx, dy: dy)
            }
            guard let layout = overviewLayout(a), targeting.resolveOverviewButton(phase, tile: a.tileID) else { return nil }
            let g = overviewCursorPoint(layout)
            return CGPoint(x: g.x, y: g.y)
        }
        let target: WorkspaceInputTargeting.Target?
        switch phase {
        case .down: target = x == nil ? targeting.resolveAtPointer(.down) : targeting.resolve(.down, at: p)
        case .drag, .hover: target = x == nil ? targeting.resolveRelative(dx: dx, dy: dy) : targeting.resolve(.move, at: p)
        case .up: target = x == nil ? targeting.resolveAtPointer(.up) : targeting.resolve(.up, at: p)
        case .scroll: target = targeting.resolveAtPointer(.scroll)
        }
        let followed = targeting.takeFollowedTiles()
        if !followed.isEmpty {
            notePaneFollow(followed)
            if !paneCameraPending {
                paneCameraPending = true
                queue.async { [weak self] in self?.paneCamerasMoved() }
            }
        }
        guard var target else { return nil }
        if target.windowID == WorkspaceSource.overviewKey, let a = targeting.assignment(target.tileID), let layout = overviewLayout(a) {
            var point = WorkspacePoint(x: target.point.x, y: target.point.y)
            if phase == .drag || phase == .up {
                guard let g = layout.clampToDisplays(point) else { return nil }
                point = g
            }
            guard layout.containsDisplayPoint(point) else {
                if phase == .down { targeting.cancelBinding() }
                return nil
            }
            overviewCursor = (point, ProcessInfo.processInfo.systemUptime)
            return CGPoint(x: point.x, y: point.y)
        }
        if phase == .up { return target.point }   // a release always goes through
        if WorkspaceSource.isDisplayKey(target.windowID) {
            // A desktop tile: input lands wherever it is on that display, as in Mirror. Nothing
            // is raised or activated first, and there is no window to be covered.
            return target.point
        }
        if phase == .down || phase == .scroll {
            // The window may have moved since the last refresh: map against its
            // current frame, and only while it is on screen.
            guard let fresh = Self.currentFrame(target.windowID) else {
                if phase == .down { targeting.cancelBinding() }
                return nil
            }
            if fresh != targeting.windowFrames[target.windowID] {
                targeting.windowFrames[target.windowID] = fresh
                // Re-map at the same pointer (a bound press stays bound to its tile).
                let again = x == nil ? targeting.resolveAtPointer(.scroll) : targeting.resolve(.scroll, at: p)
                guard let again else { if phase == .down { targeting.cancelBinding() }; return nil }
                target.point = again.point
            }
        }
        if phase == .down, !target.activates,
           (NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid
            || !isTopmost(target.windowID, at: target.point, cached: false)) {
            // The active tile's window was covered on the Mac since (someone
            // clicked another app there): a press in its tile brings it back,
            // as a press on another tile does.
            target.activates = true
        }
        if target.activates {
            Self.raise(pid: target.pid, frame: targeting.windowFrames[target.windowID] ?? .zero)
            deferredRaise.clear()
            keyboardCheckedAt = 0
            queue.async { [weak self] in self?.retuneCaptures(); self?.sendState(force: true) }
            // Bounded wait for the window to come to the front, so the press
            // that activated it is delivered once, to it.
            let deadline = ProcessInfo.processInfo.systemUptime + 0.25
            while ProcessInfo.processInfo.systemUptime < deadline,
                  (NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid
                   || !isTopmost(target.windowID, at: target.point, cached: false)) {
                usleep(10_000)
            }
        }
        guard phase != .down || NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              isTopmost(target.windowID, at: target.point, cached: phase == .hover || phase == .drag) else {
            // Something covers the window here (another app, a panel): send
            // nothing rather than click into the wrong window.
            if phase == .down { targeting.cancelBinding() }
            return nil
        }
        return target.point
    }

    /// The window's current on-screen frame, or nil when it isn't on screen.
    static func currentFrame(_ windowID: UInt32) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              (info[kCGWindowIsOnscreen as String] as? Bool) == true,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
        return bounds
    }

    func scrollVector(dx: Double, dy: Double) -> CGVector {
        inputLock.withLock { () -> CGVector in
            // The Overview scrolls as a trackpad does: as far at every zoom.
            if overviewScrollAssignment != nil {
                let s = OverviewPaneLayout.scrollPixelsPerPoint
                return CGVector(dx: dx / s, dy: dy / s)
            }
            return targeting.sourceVector(dx: dx, dy: dy)
        }
    }

    func locate(x: Double, y: Double) -> CGPoint? {
        inputLock.withLock {
            let p = WorkspacePoint(x: x, y: y)
            guard let g = targeting.globalPoint(at: p) else { return nil }
            if let a = targeting.tile(at: p), a.isOverview, let layout = overviewLayout(a),
               !layout.containsDisplayPoint(WorkspacePoint(x: g.x, y: g.y)) { return nil }
            return g
        }
    }

    func cancelBinding() {
        inputLock.withLock { targeting.cancelBinding() }
    }

    func keyboardTargetReady() -> Bool {
        inputLock.lock()
        defer { inputLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let active = inputLock.withLock { targeting.keyboardTarget }
        if now - keyboardCheckedAt > 0.2 {
            keyboardCheckedAt = now
            func evaluate() -> WorkspaceKeyboardGate.Decision {
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                var focusedID: UInt32?
                var isChild = false
                if let active, frontPID == active.pid, let info = Self.focusedWindow(pid: active.pid) {
                    // The active window's own sheet (an Open or Save panel) has the focus: typing
                    // goes to it, as part of the window (QA 9000037: Escape and Return were lost).
                    let sheetFrames = (ownSheetFrames[active.windowID] ?? []) + Array((liveSheets[active.windowID] ?? [:]).values)
                    isChild = info.isChild || WorkspaceKeyboardGate.focusIsOwnSheet(
                        focusedFrame: info.frame, sheetFrames: sheetFrames, matches: Self.framesMatch)
                    focusedID = WorkspaceKeyboardGate.focusedTileWindow(
                        active: active.windowID, focusedFrame: info.frame, isChild: info.isChild,
                        frames: targeting.windowFrames, matches: Self.framesMatch)
                }
                return WorkspaceKeyboardGate.decide(active: active, frontmostPID: frontPID, focusedWindowID: focusedID,
                                                    focusedWindowIsChild: isChild)
            }
            var decision = evaluate()
            if let active, deferredRaise.takeForKey(active: active.tileID, decision: decision) {
                // Chosen by arranging the receiver's view: this authorized key brings the window
                // forward, and waits (bounded) until it really is, so it is typed once, into it.
                Self.raise(pid: active.pid, frame: targeting.windowFrames[active.windowID] ?? .zero)
                let deadline = ProcessInfo.processInfo.systemUptime + 0.25
                while decision != .deliver, ProcessInfo.processInfo.systemUptime < deadline {
                    usleep(10_000)
                    decision = evaluate()
                }
                keyboardCheckedAt = ProcessInfo.processInfo.systemUptime
                queue.async { [weak self] in self?.retuneCaptures(); self?.sendState(force: true) }
            }
            if decision != keyboardDecision {
                keyboardDecision = decision
                queue.async { [weak self] in self?.sendState(force: true) }
            }
        }
        return keyboardDecision == .deliver
    }

    func cursorCanvasPoint(forGlobal g: CGPoint) -> WorkspacePoint? {
        inputLock.withLock { targeting.canvasPoint(forGlobal: g) }
    }

    /// The cursor the receiver draws: in Trackpad mode, while this receiver may move the
    /// pointer, the workspace pointer (in the focused pane, always shown there); otherwise
    /// the Mac's own cursor while it is over a pane. A receiver that can't move the pointer
    /// (View Only, no grant, paused, lock screen) never sees the workspace pointer as the
    /// cursor: nothing moves it, so it would sit at its resume spot (the pane's centre at
    /// first) while the real Mac cursor is elsewhere.
    ///
    /// With the Overview pane focused, it is always the Mac's own cursor, in that pane: its captures
    /// leave the cursor out (`showsCursor` false, as every pane's), so the receiver draws it there once.
    func cursorPlacement(forGlobal g: CGPoint, receiverMayMovePointer: Bool) -> (x: Double, y: Double, kx: Double, ky: Double, rotation: Int)? {
        inputLock.withLock { () -> (x: Double, y: Double, kx: Double, ky: Double, rotation: Int)? in
            if let id = targeting.relativeTile, let a = targeting.assignment(id), a.isOverview,
               let layout = overviewLayout(a) {
                guard layout.containsDisplayPoint(WorkspacePoint(x: g.x, y: g.y)) else { return nil }
                return targeting.cursorPlacement(forGlobal: g, in: id)
            }
            // A Trackpad pane moves the real Mac cursor itself (not the workspace pointer): while
            // it's in use the marks follow that cursor, and the workspace pointer is kept there so
            // they stay put once it goes idle.
            if Self.desktopTrackpadActive(lastInput: desktopTrackpadAt, now: ProcessInfo.processInfo.systemUptime) {
                guard let p = targeting.cursorPlacement(forGlobal: g) else { return nil }
                targeting.placePointer(at: WorkspacePoint(x: p.x, y: p.y))
                return p
            }
            return Self.reportsWorkspacePointer(pointerDriven: pointerDriven, receiverMayMovePointer: receiverMayMovePointer)
                ? targeting.pointerPlacement() : targeting.cursorPlacement(forGlobal: g)
        }
    }

    /// Where the real Mac cursor is relative to the active pane while it is over none, for the
    /// receiver's off-pane locator. Nil while the report is the workspace pointer (the receiver
    /// moves that one itself).
    func offPaneCursor(forGlobal g: CGPoint, receiverMayMovePointer: Bool) -> (x: Double, y: Double, pane: WorkspaceRect)? {
        inputLock.withLock {
            Self.reportsWorkspacePointer(pointerDriven: pointerDriven, receiverMayMovePointer: receiverMayMovePointer)
                ? nil : targeting.offPaneCursor(forGlobal: g)
        }
    }

    /// When a Trackpad pane last moved the real Mac cursor (system uptime), under `inputLock`.
    private var desktopTrackpadAt: TimeInterval = -.infinity
    /// How long after a Trackpad pane's last motion the cursor report follows the real cursor.
    static let desktopTrackpadHold: TimeInterval = 0.5

    /// A Trackpad pane just moved the real Mac cursor (relative motion with `desktopTrackpad`).
    func noteDesktopTrackpadInput() {
        inputLock.withLock { desktopTrackpadAt = ProcessInfo.processInfo.systemUptime }
    }

    /// Whether a Trackpad pane is in use now: its last motion at `lastInput` is within
    /// `desktopTrackpadHold` of `now`. Pure, for tests.
    static func desktopTrackpadActive(lastInput: TimeInterval, now: TimeInterval, hold: TimeInterval = desktopTrackpadHold) -> Bool {
        lastInput.isFinite && now >= lastInput && now - lastInput <= hold
    }

    /// Whether the cursor report is the workspace pointer (a receiver resume position)
    /// rather than the Mac's real cursor. Pure, for tests.
    static func reportsWorkspacePointer(pointerDriven: Bool, receiverMayMovePointer: Bool) -> Bool {
        pointerDriven && receiverMayMovePointer
    }

    /// The receiver's input mode from its hello: Trackpad shows the pane cursor from the start.
    func setPointerDriven(_ value: Bool) {
        inputLock.withLock { pointerDriven = value }
    }

    /// The focused text caret (global points) in normalized canvas
    /// coordinates, when it is in the window being typed into.
    func caretCanvasRect(forGlobal g: CGRect) -> CGRect? {
        inputLock.withLock { targeting.canvasCaretRect(forGlobal: g) }
    }

    private func activateBounded(_ a: WorkspaceTileAssignment) {
        guard a.isWindow, let frame = inputLock.withLock({ targeting.windowFrames[a.windowID] }) else { return }
        Self.raise(pid: a.pid, frame: frame)
    }

    /// Is `windowID` the frontmost window at `point`? Windows above it that
    /// contain the point (other apps, panels, menus, the Dock strip) mean no.
    /// See `WorkspaceInputCover` for the display-wide surfaces the window server decides.
    private func isTopmost(_ windowID: UInt32, at point: CGPoint, cached: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if cached, let c = topmostCache[windowID], now - c.at < 0.1, c.rect.contains(point) { return c.ok }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], windowID) as? [[String: Any]] else { return false }
        let above = info.compactMap(WorkspaceInputCover.window(from:))
        let displays = Self.activeDisplayBounds()
        var asked: UInt32??
        let targetFrame = Self.currentFrame(windowID)
        var ownSheets = (sheetCovers[windowID] ?? []).union(Array((liveSheets[windowID] ?? [:]).keys))
        // A sheet already on screen that the latest listing doesn't have yet: the live listing
        // above the target finds it by shape and the app must confirm it (always, titled or not).
        if let targetFrame, let pid = targeting.assignments.first(where: { $0.windowID == windowID })?.pid {
            for c in WindowSheetMatcher.liveCandidates(targetPID: pid, targetFrame: targetFrame, aboveFrontToBack: above)
            where !ownSheets.contains(c.id) && c.bounds.contains(point)
                && SheetConfirmation.confirms(pid: pid, sheet: c.id, sheetFrame: c.bounds, window: windowID, windowFrame: targetFrame) {
                ownSheets.insert(c.id)
                liveSheets[windowID, default: [:]][c.id] = c.bounds
                if loggedCovers.insert("live-sheet#\(c.id)").inserted {
                    Log.info("workspace: sheet \(c.id) of \(windowID) confirmed from the live window list (not in the latest listing)")
                }
            }
        }
        var panelServiceAsked = false
        let verdict = WorkspaceInputCover.verdict(
            target: windowID, targetFrame: targetFrame, at: point, above: above,
            ownSheets: ownSheets, displays: displays,
            isFilePanelService: { panelServiceAsked = true; return Self.isFilePanelService($0) },
            hitTest: { let hit = Self.windowServerHit(at: point); asked = .some(hit); return hit })
        if asked != nil, let surface = above.first(where: { $0.bounds.contains(point)
                                                            && WorkspaceInputCover.isDisplayWideSurface($0, at: point, displays: displays) }) {
            noteDisplayWideSurface(surface)
        }
        if panelServiceAsked || ({ if case .covered = verdict { return true }; return false })() {
            noteCover(target: windowID, targetFrame: targetFrame, ownSheets: ownSheets, above: above, at: point, verdict: verdict)
        }
        // Cached only as "covered here" or "fine near here"; outside the target (or off
        // screen) is never cached, so it is re-checked every time.
        switch verdict {
        case .clear:
            topmostCache[windowID] = (now, CGRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80), true)
        case .covered(_, let rect):
            topmostCache[windowID] = (now, rect, false)
        case .outside:
            topmostCache[windowID] = nil
        }
        return verdict == .clear
    }

    /// A process instance: its pid and start time, so a reused pid is a different instance.
    private struct ProcessInstance: Hashable { var pid: Int32; var sec: UInt64; var usec: UInt64 }
    private static let panelServiceLock = NSLock()
    nonisolated(unsafe) private static var panelServiceVerdicts: [ProcessInstance: Bool] = [:]

    /// Whether `pid` is the system Open/Save panel service: its executable is AppKit's copy on the
    /// sealed system volume and its signature meets Apple's requirement for that identifier.
    /// Remembered per process instance (pid and start time), and only when the instance is
    /// unchanged after the check, so a pid reused meanwhile is never trusted.
    static func isFilePanelService(_ pid: Int32) -> Bool {
        guard pid > 0, let instance = processInstance(pid) else { return false }
        if let known = panelServiceLock.withLock({ panelServiceVerdicts[instance] }) { return known }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        let yes = WorkspaceInputCover.isFilePanelServicePath(path) && hasFilePanelServiceSignature(pid)
        guard processInstance(pid) == instance else { return false }
        panelServiceLock.withLock {
            if panelServiceVerdicts.count > 64 { panelServiceVerdicts.removeAll() }
            panelServiceVerdicts[instance] = yes
        }
        if yes { Log.info("workspace: pid \(pid) verified as the system Open/Save panel service") }
        return yes
    }

    private static func processInstance(_ pid: Int32) -> ProcessInstance? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_pid == UInt32(pid) else { return nil }
        return ProcessInstance(pid: pid, sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    private static func hasFilePanelServiceSignature(_ pid: Int32) -> Bool {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(WorkspaceInputCover.filePanelServiceRequirement as CFString, [], &requirement)
                == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// Why a press was refused over a tiled window, or let into a panel-service window: logged
    /// once per target and verdict, with window numbers, owners, layers and frames only (no titles
    /// or contents), so a QA log shows the real window structure. Bounded.
    private func noteCover(target: UInt32, targetFrame: CGRect?, ownSheets: Set<UInt32>,
                           above: [WorkspaceInputCover.Window], at point: CGPoint, verdict: WorkspaceInputCover.Verdict) {
        let key = "\(target)#\(verdict)"
        guard !loggedCovers.contains(key) else { return }
        if loggedCovers.count > 64 { loggedCovers.removeAll() }
        loggedCovers.insert(key)
        func r(_ f: CGRect?) -> String { f.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "nil" }
        let near = above.suffix(6).map { "\($0.id)/\($0.owner)/pid\($0.pid)/L\($0.layer)/\(r($0.bounds))" }
        let age = ProcessInfo.processInfo.systemUptime - coversListing.at
        let listing = String(format: "listing age=%.1fs targetListed=%@", age, coversListing.listed.contains(target) ? "yes" : "no")
        Log.info("workspace: input check target=\(target) frame=\(r(targetFrame)) sheets=\(ownSheets.sorted()) \(listing) "
                 + "point=\(Int(point.x)),\(Int(point.y)) verdict=\(verdict) nearest-above(back last)=\(near)")
    }

    /// Each display-wide surface the window server decided for, logged once per owner and layer
    /// (nothing else), so a QA log shows when that path is in use.
    private func noteDisplayWideSurface(_ w: WorkspaceInputCover.Window) {
        let key = "\(w.owner)#\(w.layer)"
        guard !loggedSurfaces.contains(key) else { return }
        loggedSurfaces.insert(key)
        Log.info("workspace: display-wide surface owner=\(w.owner) layer=\(w.layer) over windows; input under it follows the window server's hit-test")
    }

    static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// The window a mouse-down at `point` (global, top-left origin) would hit, from the window
    /// server (`+[NSWindow windowNumberAtPoint:belowWindowWithWindowNumber:]`, which knows each
    /// window's real input shape: the Dock's display-wide window takes clicks only on the Dock).
    /// Asked on the main thread, as AppKit expects, and bounded: nil, so "covered", when the main
    /// thread doesn't answer in time or nothing is hit.
    static func windowServerHit(at point: CGPoint, timeout: TimeInterval = 0.05) -> UInt32? {
        let cocoa = WorkspaceInputCover.cocoaPoint(fromGlobal: point, primaryHeight: CGDisplayBounds(CGMainDisplayID()).height)
        guard let n = MainThreadQuery.run(timeout: timeout, { NSWindow.windowNumber(at: cocoa, belowWindowWithWindowNumber: 0) }),
              n > 0, n <= Int(UInt32.max) else { return nil }
        return UInt32(n)
    }

    // MARK: Accessibility helpers

    static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private static func axFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        // swiftlint:disable force_cast
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        // swiftlint:enable force_cast
        return CGRect(origin: pos, size: size)
    }

    private static func axWindow(pid: Int32, frame: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { axFrame($0).map { framesMatch($0, frame) } ?? false }
    }

    /// Bring one specific window to the front (AXRaise + activate its app).
    /// Bounded by the AX messaging timeout; an unresponsive app just fails.
    @discardableResult
    static func raise(pid: Int32, frame: CGRect) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let window = axWindow(pid: pid, frame: frame)
        if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
        return window != nil
    }

    /// Resolve the original window again after the consent round trip, before touching AX.
    static func restoreOffscreen(_ target: WindowCatalogEntry, stillAllowed: () -> Bool) {
        guard stillAllowed(), !MissionControlMonitor.isOpenNow(), AXIsProcessTrusted(),
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], target.windowID) as? [[String: Any]])?
                .first(where: { ($0[kCGWindowNumber as String] as? UInt32) == target.windowID }),
              (info[kCGWindowOwnerPID as String] as? Int32) == target.pid,
              (info[kCGWindowIsOnscreen as String] as? Bool) != true,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              framesMatch(frame, target.frame) else { return }

        let axApp = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        let matches = windows.filter { window in
            guard let candidate = axFrame(window), framesMatch(candidate, frame) else { return false }
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
            return target.title.isEmpty || (title as? String) == target.title
        }
        guard matches.count == 1, let window = matches.first,
              let app = NSRunningApplication(processIdentifier: target.pid),
              app.bundleIdentifier == target.bundleID else { return }
        var minimized: CFTypeRef?
        let canUnminimize = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success
            && minimized as? Bool == true
        guard (canUnminimize || app.isHidden), stillAllowed() else { return }
        if canUnminimize,
           AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) != .success { return }
        if app.isHidden { app.unhide() }
        guard stillAllowed() else { return }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        app.activate()
    }

    /// Only an unambiguous match: one AX window with this frame (and title).
    /// Unhides the app (without activating it) and un-minimizes the one matching window.
    static func restoreQuietly(pid: Int32, frame: CGRect, title: String) {
        if let app = NSRunningApplication(processIdentifier: pid), app.isHidden {
            app.unhide()
            Log.info("workspace: unhid app pid=\(pid) for a tile")
        }
        guard AXIsProcessTrusted() else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        let minimized = windows.filter { w in
            var m: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &m) == .success, (m as? Bool) == true else { return false }
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return title.isEmpty || (t as? String) == title
        }
        // Prefer the exact frame; a single minimized candidate is unambiguous.
        let byFrame = minimized.filter { w in axFrame(w).map { framesMatch($0, frame) } ?? false }
        guard let window = byFrame.count == 1 ? byFrame.first : (minimized.count == 1 ? minimized.first : nil) else {
            Log.info("workspace: restore skipped, \(minimized.count) minimized candidates")
            return
        }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        Log.info("workspace: restored a minimized window pid=\(pid) for a tile")
    }

    static func pressClose(pid: Int32, frame: CGRect, title: String) {
        WindowCloser.close(pid: pid, frame: frame, title: title) { _ in }
    }

    /// Minimizes the one window with this frame and title (Minimize on Mac). Never activates its app.
    static func minimize(pid: Int32, frame: CGRect, title: String) {
        guard AXIsProcessTrusted() else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        let matches = windows.filter { w in
            guard let f = axFrame(w), framesMatch(f, frame) else { return false }
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return title.isEmpty || (t as? String) == title
        }
        guard matches.count == 1, let window = matches.first else {
            Log.info("workspace: minimize refused, \(matches.count) matching windows")
            return
        }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    /// Sheets of `windowID` on screen now that the app confirms through Accessibility, from the
    /// live list of windows above it (`WindowSheetMatcher.liveCandidates`, `SheetConfirmation`).
    private static func liveSheets(windowID: UInt32, pid: Int32, frame: CGRect) -> [UInt32: CGRect] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], windowID) as? [[String: Any]] else { return [:] }
        let above = info.compactMap(WorkspaceInputCover.window(from:))
        var found: [UInt32: CGRect] = [:]
        for c in WindowSheetMatcher.liveCandidates(targetPID: pid, targetFrame: frame, aboveFrontToBack: above)
        where SheetConfirmation.confirms(pid: pid, sheet: c.id, sheetFrame: c.bounds, window: windowID, windowFrame: frame) {
            found[c.id] = c.bounds
        }
        if !found.isEmpty { Log.info("workspace: sheets \(found.keys.sorted()) of \(windowID) found live for its capture") }
        return found
    }

    private static func focusedWindow(pid: Int32) -> (frame: CGRect, isChild: Bool)? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value else { return nil }
        // swiftlint:disable:next force_cast
        let window = value as! AXUIElement
        guard let frame = axFrame(window) else { return nil }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
        let s = subrole as? String ?? ""
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role)
        let child = s == (kAXDialogSubrole as String) || s == (kAXSystemDialogSubrole as String) || s == (kAXFloatingWindowSubrole as String)
            || (role as? String) == (kAXSheetRole as String)
        return (frame, child)
    }

    // MARK: Budget

    private static func reserveBudget() -> Bool {
        budgetLock.withLock {
            guard globalCaptures < globalCaptureLimit else { return false }
            globalCaptures += 1
            return true
        }
    }

    private static func releaseBudget(_ n: Int) {
        budgetLock.withLock { globalCaptures = max(globalCaptures - n, 0) }
    }
}

private struct MenuItemsBox: @unchecked Sendable { let value: [[String: Any]] }

/// Runs a short AppKit query on the main thread, as AppKit expects, for code on another queue
/// that must not wait long: nil when the main thread doesn't run it within `timeout` (it still
/// runs later and its answer is dropped). Called on the main thread, it just runs it.
enum MainThreadQuery {
    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?
        func set(_ v: T) { lock.withLock { value = v } }
        func get() -> T? { lock.withLock { value } }
    }

    static func run<T: Sendable>(timeout: TimeInterval, _ body: @escaping @MainActor @Sendable () -> T) -> T? {
        if Thread.isMainThread { return MainActor.assumeIsolated { body() } }
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            box.set(MainActor.assumeIsolated { body() })
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return box.get()
    }
}

/// Window mode's audio (A1–A3): ScreenCaptureKit captures sound per app, not per window, so
/// a pane's window brings its whole app's sound (every Chrome window shares Chrome's).
enum WindowAudioSources: Equatable, Sendable {
    /// A pane shows a whole desktop: all of the Mac's sound, as in Mirror.
    case everything
    /// Only these apps (empty: no pane shows a window, so silence).
    case apps(Set<Int32>)

    static func of(_ assignments: [WorkspaceTileAssignment]) -> WindowAudioSources {
        if assignments.contains(where: { $0.displayID != nil || $0.isOverview }) { return .everything }
        return .apps(Set(assignments.map(\.pid).filter { $0 > 0 }))
    }
}
