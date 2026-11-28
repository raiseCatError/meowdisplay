import CoreGraphics
import Foundation

// The sender's authoritative view of a receiver's window workspace: which
// tile shows which window, and where an input event in the receiver's canvas
// lands on the Mac. Pure so every routing rule is unit tested; the live
// engine (WindowWorkspaceEngine) feeds it window frames and acts on its answers.
//
// Trust: the receiver only proposes tiles. A tile is accepted only for a
// window this Mac listed to this session with the same identity generation;
// a stale or reused id is refused, never retargeted.

/// Mac-wide switch for Window mode (default on). Off: the welcome doesn't
/// offer it and every window-catalog message is ignored.
enum WindowStreamingPolicy {
    static let defaultsKey = "allowWindowStreaming"

    static func isAllowed(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }
}

struct WorkspaceTileAssignment: Equatable, Sendable {
    var tileID: String
    /// Normalized to the canvas.
    var rect: WorkspaceRect
    var windowID: UInt32
    var windowGeneration: UInt64
    var pid: Int32
    var bundleID: String
    var follow: WorkspaceSource.Follow
    var rotation: WorkspaceRotation
    var fit: WorkspaceFit
    /// This pane's own zoom (0.7x-8x of its fit/fill size) and centre. The whole source is
    /// always captured; the zoom is applied when composing, never as a capture crop.
    var zoom = WorkspacePaneZoom.identity
    /// The zoom the receiver asked for, once Auto-Pan moved `zoom` away from it; nil while
    /// `zoom` is the requested one.
    var requestedZoom: WorkspacePaneZoom? = nil
    /// What the receiver asked for.
    var askedZoom: WorkspacePaneZoom { requestedZoom ?? zoom }
    /// The receiver's counter for this pane's view: echoed once a frame with it was composed.
    var viewEpoch = 0
    /// Bumped whenever this tile's window changes: frames, held input and
    /// focus from an older generation are discarded.
    var assignmentGeneration: UInt64
    /// A whole display in this tile (Full Desktop as a tile source). `windowID` is then its
    /// reserved key (`WorkspaceSource.displayKey`), so window-keyed maps never collide.
    var displayID: UInt32? = nil
    /// The Overview pane (`"overview": true`): every listed display in its arrangement. `windowID`
    /// is `WorkspaceSource.overviewKey`, `displayID` nil; `zoom` is the Mac's camera
    /// (`OverviewPaneLayout.paneZoom`) over the arrangement's bounds.
    var isOverview = false
    /// A Mac window (not a display, not the Overview).
    var isWindow: Bool { displayID == nil && !isOverview }
    /// A floating pane (`layer: "float"`, only from a receiver that said `ws` 2 to a Mac that
    /// offers `windowFloat`): drawn after every tiled pane, in `z` order, and hit first.
    var isFloat = false
    /// Back (0) to front among the floats.
    var z = 0
    /// A float the receiver is drawing itself under the finger (moving or resizing it,
    /// `lift: true`): left out of the picture and of input, its capture kept running, so it
    /// comes back without a restart where it is let go.
    var isLifted = false
    /// A floating pane drawn in the picture now (not lifted).
    var isDrawnFloat: Bool { isFloat && !isLifted }
    /// On the canvas now: every tiled pane, and the floats that aren't lifted.
    var isOnCanvas: Bool { !isLifted }
}

enum WorkspaceRequestValidator {
    static let maxTiles = WorkspaceLayout.maximumTiles
    static let minimumTilePixels = CGSize(width: 64, height: 48)

    struct Result: Equatable {
        var assignments: [WorkspaceTileAssignment]
        /// tile id -> reason, reported back in `workspaceState`.
        var rejected: [String: String]
    }

    static func isValidTileID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 32 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        } && id.allSatisfy(\.isASCII)
    }

    /// `tiles`: the request's `tiles` array. `hostID`: this Mac's install id;
    /// tiles naming another host belong to another connection and are skipped.
    /// `displays`: the displays this Mac listed to this session (id -> global bounds); a tile may show one.
    /// `allowFloats`: the receiver speaks floating panes (`hello.ws` >= 2) and this Mac offers
    /// them (`windowFloat`). Otherwise `layer` is ignored and every tile is a tiled pane, exactly
    /// as before (a float sent anyway overlaps and is refused as `overlap`).
    ///
    /// Tiled panes may never overlap each other. Floats may overlap anything. The result lists
    /// the tiled panes first (request order), then the floats back to front by `z`: the
    /// compositor draws in that order, and `WorkspaceInputTargeting` hits it front first.
    static func validate(tiles raw: [[String: Any]], catalog: [UInt32: WindowCatalogEntry], hostID: String,
                         canvasPixels: CGSize, previous: [String: WorkspaceTileAssignment],
                         nextGeneration: inout UInt64, displays: [UInt32: CGRect] = [:], allowFloats: Bool = false) -> Result {
        var accepted: [WorkspaceTileAssignment] = []
        var rejected: [String: String] = [:]
        var seen = Set<String>()
        for item in raw.prefix(maxTiles * 2) {
            guard let id = item["id"] as? String, isValidTileID(id) else { continue }
            guard !seen.contains(id) else { rejected[id] = "duplicate"; continue }
            seen.insert(id)
            if let host = item["host"] as? String, host != hostID { continue }
            guard accepted.count < maxTiles else { rejected[id] = "limit"; continue }
            guard let x = item["x"] as? Double, let y = item["y"] as? Double,
                  let w = item["w"] as? Double, let h = item["h"] as? Double,
                  [x, y, w, h].allSatisfy(\.isFinite), x >= -1e-6, y >= -1e-6, w > 0, h > 0,
                  x + w <= 1 + 1e-6, y + h <= 1 + 1e-6 else { rejected[id] = "geometry"; continue }
            let rect = WorkspaceRect(x: max(x, 0), y: max(y, 0), width: min(w, 1 - max(x, 0)), height: min(h, 1 - max(y, 0)))
            guard rect.width * canvasPixels.width >= minimumTilePixels.width,
                  rect.height * canvasPixels.height >= minimumTilePixels.height else { rejected[id] = "tooSmall"; continue }
            let isFloat = allowFloats && (item["layer"] as? String) == "float"
            let z = isFloat ? min(max(item["z"] as? Int ?? 0, 0), maxTiles * 2) : 0
            let lifted = isFloat && (item["lift"] as? Bool) == true
            if !isFloat, accepted.contains(where: { !$0.isFloat && ($0.rect.intersection(rect)?.area ?? 0) > 1e-6 }) {
                rejected[id] = "overlap"
                continue
            }
            let rotation = WorkspaceRotation(degrees: item["rotation"] as? Int ?? 0)
            let fit = (item["fit"] as? String).flatMap(WorkspaceFit.init(rawValue:)) ?? .fit
            // Older receivers send `crop` (a capture crop); it is ignored: the pane shows the whole source.
            let zoom = WorkspacePaneZoom(wire: item["zoom"]) ?? .identity
            let epoch = min(max(item["view"] as? Int ?? 0, 0), Int(Int32.max))
            if (item["overview"] as? Bool) == true {
                // Every listed display, once in the layout. Fit and the viewport follow the pane request.
                guard !displays.isEmpty else { rejected[id] = "unavailable"; continue }
                let key = WorkspaceSource.overviewKey
                guard !accepted.contains(where: { $0.isOverview }) else { rejected[id] = "duplicateWindow"; continue }
                let generation: UInt64
                if let old = previous[id], old.isOverview {
                    generation = old.assignmentGeneration
                } else {
                    generation = nextGeneration
                    nextGeneration += 1
                }
                accepted.append(WorkspaceTileAssignment(
                    tileID: id, rect: rect, windowID: key, windowGeneration: 0, pid: 0, bundleID: "", follow: .window,
                    rotation: .none, fit: fit, zoom: zoom,
                    viewEpoch: epoch, assignmentGeneration: generation, isOverview: true, isFloat: isFloat, z: z, isLifted: lifted))
                continue
            }
            if let raw = item["display"] {
                // A whole display: only one this Mac listed, at most once in the layout.
                guard let displayID = (raw as? Int).flatMap({ UInt32(exactly: $0) }), displays[displayID] != nil else {
                    rejected[id] = "unavailable"; continue
                }
                let key = WorkspaceSource.displayKey(displayID)
                guard !accepted.contains(where: { $0.windowID == key }) else { rejected[id] = "duplicateWindow"; continue }
                var generation: UInt64
                if let old = previous[id], old.windowID == key, old.displayID == displayID {
                    generation = old.assignmentGeneration
                } else {
                    generation = nextGeneration
                    nextGeneration += 1
                }
                accepted.append(WorkspaceTileAssignment(
                    tileID: id, rect: rect, windowID: key, windowGeneration: 0, pid: 0, bundleID: "", follow: .window,
                    rotation: rotation, fit: fit, zoom: zoom, viewEpoch: epoch, assignmentGeneration: generation,
                    displayID: displayID, isFloat: isFloat, z: z, isLifted: lifted))
                continue
            }
            guard let windowNumber = (item["window"] as? Int).flatMap({ UInt32(exactly: $0) }),
                  !WorkspaceSource.isDisplayKey(windowNumber),
                  let entry = catalog[windowNumber] else { rejected[id] = "unavailable"; continue }
            // The generation is required: without it a reused id can't be told apart.
            guard let gen = (item["gen"] as? Int).flatMap({ UInt64(exactly: $0) }), gen == entry.generation else {
                rejected[id] = "unavailable"
                continue
            }
            // One window, one tile: a second tile asking for it stays empty.
            guard !accepted.contains(where: { $0.windowID == entry.windowID }) else { rejected[id] = "duplicateWindow"; continue }
            let follow = (item["follow"] as? String).flatMap(WorkspaceSource.Follow.init(rawValue:)) ?? .window
            var generation: UInt64
            if let old = previous[id], old.windowID == entry.windowID, old.windowGeneration == entry.generation {
                generation = old.assignmentGeneration
            } else {
                generation = nextGeneration
                nextGeneration += 1
            }
            accepted.append(WorkspaceTileAssignment(
                tileID: id, rect: rect, windowID: entry.windowID, windowGeneration: entry.generation, pid: entry.pid,
                bundleID: entry.bundleID, follow: follow, rotation: rotation, fit: fit,
                zoom: zoom, viewEpoch: epoch, assignmentGeneration: generation, isFloat: isFloat, z: z, isLifted: lifted))
        }
        return Result(assignments: paintOrder(accepted), rejected: rejected)
    }

    /// Tiled panes first (as requested), then floats back to front (`z`, ties in request order).
    static func paintOrder(_ list: [WorkspaceTileAssignment]) -> [WorkspaceTileAssignment] {
        guard list.contains(where: \.isFloat) else { return list }
        let floats = list.enumerated().filter { $0.element.isFloat }.sorted { ($0.element.z, $0.offset) < ($1.element.z, $1.offset) }.map(\.element)
        return list.filter { !$0.isFloat } + floats
    }
}

/// Window mode's hook in `InputInjector`: canvas point -> global Mac point,
/// or nil for "send nothing". Called with the injector's lock held.
enum InputMapPhase: Sendable { case down, drag, hover, up, scroll }

protocol InputTargetMapper: AnyObject, Sendable {
    /// `x`/`y` nil: at the workspace pointer, moved by `dx`/`dy` canvas pixels.
    func mapPointer(phase: InputMapPhase, x: Double?, y: Double?, dx: Double, dy: Double) -> CGPoint?
    /// Relative motion at the workspace pointer. `followsView`: a pane's view may follow it
    /// (Auto-Pan) — Trackpad mode's pointer only, never a Direct Touch precision move.
    func mapRelativePointer(phase: InputMapPhase, dx: Double, dy: Double, followsView: Bool) -> CGPoint?
    /// A scroll delta in canvas pixels -> Mac points for the tile under the
    /// pointer (scale and rotation applied).
    func scrollVector(dx: Double, dy: Double) -> CGVector
    func keyboardTargetReady() -> Bool
    /// Where canvas point `x`/`y` (normalized) lands on the Mac, without
    /// changing hover, focus or bindings. Nil outside every tile.
    func locate(x: Double, y: Double) -> CGPoint?
    /// Held input was cancelled (revoke, View Only, pause, lock, disconnect): end any drag
    /// binding, whose release will never arrive, so the next press goes where it lands.
    func cancelBinding()
}

extension InputTargetMapper {
    func mapRelativePointer(phase: InputMapPhase, dx: Double, dy: Double, followsView: Bool) -> CGPoint? {
        mapPointer(phase: phase, x: nil, y: nil, dx: dx, dy: dy)
    }
}

/// Where one input event goes. Hover, active tile and the Mac's own focus are
/// separate: moving over a tile never changes keyboard focus; a press on a
/// tile makes it active (the engine activates its window first); a drag stays
/// bound to the tile it started in until release.
struct WorkspaceInputTargeting: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case down, move, up, scroll }

    struct Target: Equatable, Sendable {
        var tileID: String
        var windowID: UInt32
        var pid: Int32
        var assignmentGeneration: UInt64
        /// Global Mac point (points, top-left origin).
        var point: CGPoint
        /// The press lands on a tile that isn't the active one: activate first.
        var activates: Bool
    }

    var assignments: [WorkspaceTileAssignment] = []
    /// Canvas size in pixels (the encoded stream).
    var canvas: CGSize = .zero
    /// Live window frames in global points, by window id.
    var windowFrames: [UInt32: CGRect] = [:]
    /// What each window's capture shows, when it is more than the window: its rectangle relative
    /// to the window's top-left, in points (`WindowCaptureExtent`). A window with a sheet hanging
    /// past its edge is captured with the sheet, so the picture is larger than the window; the
    /// pane draws that picture and maps input through this same rectangle, never the window's.
    var contentExtents: [UInt32: CGRect] = [:]

    /// The global rectangle a window's pane shows: its capture's extent, or the window itself.
    func drawnFrame(_ id: UInt32) -> CGRect? {
        guard let frame = windowFrames[id] else { return nil }
        guard let e = contentExtents[id] else { return frame }
        return e.offsetBy(dx: frame.minX, dy: frame.minY)
    }
    private(set) var activeTile: String?
    private(set) var hoveredTile: String?
    private(set) var boundTile: String?
    /// The workspace pointer, normalized to the canvas (for relative motion).
    private(set) var pointer = WorkspacePoint(x: 0.5, y: 0.5)
    /// Trackpad mode keeps one cursor per pane and tab: where it was last, on that window's
    /// own content (normalized to the window), so it is there again when the pane gets focus,
    /// even after a zoom, pan or turn. Keyed by `cursorKey`.
    private(set) var paneCursors: [String: WorkspacePoint] = [:]
    /// The pane and tab the pointer is in now.
    private(set) var pointerKey: String?
    static let paneCursorLimit = 64

    static let displayEdgeInset = 1e-3

    func transform(for a: WorkspaceTileAssignment) -> TileContentTransform? {
        guard let frame = drawnFrame(a.windowID), frame.width > 0, frame.height > 0 else { return nil }
        let tile = a.rect.scaled(to: WorkspaceSize(width: canvas.width, height: canvas.height))
        return TileContentTransform(tile: tile, source: WorkspaceSize(width: frame.width, height: frame.height),
                                    rotation: a.rotation, fit: a.fit, zoom: a.zoom)
    }

    /// The pane under `p`: the frontmost float that contains it, else the tiled pane (which
    /// never overlap). A pane a float covers can't be reached through the float.
    func tile(at p: WorkspacePoint) -> WorkspaceTileAssignment? {
        if let float = assignments.last(where: { $0.isDrawnFloat && $0.rect.contains(p) }) { return float }
        return assignments.first { !$0.isFloat && $0.rect.contains(p) }
    }

    /// Front to back: floats (frontmost first), then the tiled panes.
    private var frontToBack: [WorkspaceTileAssignment] {
        assignments.filter(\.isDrawnFloat).reversed() + assignments.filter { !$0.isFloat }
    }

    private func global(_ a: WorkspaceTileAssignment, _ p: WorkspacePoint, clamped: Bool) -> CGPoint? {
        guard let t = transform(for: a), let frame = drawnFrame(a.windowID) else { return nil }
        let q = WorkspacePoint(x: p.x * canvas.width, y: p.y * canvas.height)
        guard var s = clamped ? t.clampedSourcePoint(fromCanvas: q) : t.sourcePoint(fromCanvas: q) else { return nil }
        if WorkspaceSource.isDisplayKey(a.windowID) {
            // A display's far edge is the next display's first column: stay on this one (a
            // turned pane can put either edge under the pointer).
            s = WorkspacePoint(x: min(s.x, max(frame.width - Self.displayEdgeInset, 0)),
                               y: min(s.y, max(frame.height - Self.displayEdgeInset, 0)))
        }
        return CGPoint(x: frame.minX + s.x, y: frame.minY + s.y)
    }

    private func target(_ a: WorkspaceTileAssignment, _ point: CGPoint, activates: Bool) -> Target {
        Target(tileID: a.tileID, windowID: a.windowID, pid: a.pid, assignmentGeneration: a.assignmentGeneration,
               point: point, activates: activates)
    }

    /// Resolve an absolute event at canvas point `p` (normalized). Nil means
    /// "send nothing to the Mac": letterbox, gaps, an inactive tile's hover,
    /// or a tile without a live window.
    mutating func resolve(_ phase: Phase, at p: WorkspacePoint) -> Target? {
        pointer = WorkspacePoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
        if let a = assignment(boundTile) ?? tile(at: pointer) { remember(a) }
        return resolveAtCurrentPointer(phase)
    }

    private mutating func resolveAtCurrentPointer(_ phase: Phase) -> Target? {
        switch phase {
        case .down:
            guard boundTile == nil else {
                // A second press while bound (multi-button): same tile.
                guard let a = assignment(boundTile), let point = global(a, pointer, clamped: true) else { return nil }
                return target(a, point, activates: false)
            }
            guard let a = tile(at: pointer), let point = global(a, pointer, clamped: false) else { return nil }
            let activates = activeTile != a.tileID
            activeTile = a.tileID
            hoveredTile = a.tileID
            boundTile = a.tileID
            return target(a, point, activates: activates)
        case .move:
            if let a = assignment(boundTile) {
                // Bound drag: stays in its window even across tile edges.
                guard let point = global(a, pointer, clamped: true) else { return nil }
                return target(a, point, activates: false)
            }
            let a = tile(at: pointer)
            hoveredTile = a?.tileID
            // Hover reaches the Mac only over the active tile: never move the
            // Mac's pointer over another app just to simulate hover.
            guard let a, a.tileID == activeTile, let point = global(a, pointer, clamped: false) else { return nil }
            return target(a, point, activates: false)
        case .up:
            defer { boundTile = nil }
            guard let a = assignment(boundTile), let point = global(a, pointer, clamped: true) else { return nil }
            return target(a, point, activates: false)
        case .scroll:
            // The tile under the pointer, active or not; the engine scrolls it
            // only if its window is frontmost at that point.
            if let a = assignment(boundTile), let point = global(a, pointer, clamped: true) {
                return target(a, point, activates: false)
            }
            guard let a = tile(at: pointer), let point = global(a, pointer, clamped: false) else { return nil }
            return target(a, point, activates: false)
        }
    }

    /// The Mac point under canvas point `p` (normalized), changing nothing.
    func globalPoint(at p: WorkspacePoint) -> CGPoint? {
        guard let a = tile(at: p) else { return nil }
        return global(a, p, clamped: false)
    }

    /// Relative motion (Trackpad mode, mice): moves the workspace pointer in
    /// canvas pixels, then resolves like an absolute move. With a pane in focus the
    /// pointer stays on that pane's picture (another pane gets it by being focused:
    /// its label, a touch); with none it moves freely.
    mutating func resolveRelative(dx: Double, dy: Double) -> Target? {
        guard canvas.width > 0, canvas.height > 0 else { return nil }
        var p = WorkspacePoint(x: pointer.x + dx / canvas.width, y: pointer.y + dy / canvas.height)
        if var a = assignment(boundTile) ?? assignment(activeTile) {
            if followsRelativeInput, let followed = follow(a, to: p) {
                p = followed
                a = assignment(a.tileID) ?? a
            }
            if let box = pointerBox(a) { p = Self.clamp(p, to: box) }
        }
        return resolve(.move, at: p)
    }

    // MARK: Auto-Pan (Trackpad mode, mice)

    /// What the receiver asked to follow (`WorkspaceAutoPanWire`); an older receiver: Overview only.
    var autoPan = WorkspaceAutoPanWire.legacy

    /// Panes whose view the pointer moved since the engine last looked (`takeFollowedTiles`),
    /// with the view each had before.
    private(set) var followedTiles: [String: WorkspacePaneZoom] = [:]

    /// Whether pane `a` follows the pointer near its edges. The Overview pane has its own camera.
    /// Whether the relative motion being resolved may move a pane's view: Trackpad mode's
    /// pointer, not a Direct Touch precision move (`InputTargetMapper.mapRelativePointer`).
    var followsRelativeInput = true

    func followsPointer(_ a: WorkspaceTileAssignment) -> Bool {
        guard !a.isOverview, !a.isLifted else { return false }
        return a.isFloat ? autoPan.floats : autoPan.panes
    }

    /// Relative motion to normalized canvas point `p` in pane `a`, as the Overview pane does it:
    /// the pointer moves over the pane's whole picture (not only what shows), and the view moves
    /// with it near the pane's edges (`EdgeAutoPan`). Returns where the pointer lands after the
    /// view moved, or nil when the view stays (then the pointer is kept on the picture as before).
    private mutating func follow(_ a: WorkspaceTileAssignment, to p: WorkspacePoint) -> WorkspacePoint? {
        // A picture at a free angle has empty corners inside its box: only right angles follow.
        guard followsPointer(a), a.rotation.isRightAngle, let t = transform(for: a) else { return nil }
        let content = t.contentRect
        guard content.width > 0, content.height > 0 else { return nil }
        // On the picture, a hair inside both edges: turned, either edge can be the window's far one.
        let eps = 1e-6
        let q = WorkspacePoint(x: min(max(p.x * canvas.width, content.x + eps), max(content.maxX - eps, content.x)),
                               y: min(max(p.y * canvas.height, content.y + eps), max(content.maxY - eps, content.y)))
        guard let zoom = t.following(cursor: q), let i = assignments.firstIndex(where: { $0.tileID == a.tileID }),
              let source = t.unclampedSourcePoint(fromCanvas: q) else { return nil }
        if followedTiles[a.tileID] == nil { followedTiles[a.tileID] = assignments[i].zoom }
        assignments[i].requestedZoom = assignments[i].askedZoom
        assignments[i].zoom = zoom
        guard let moved = transform(for: assignments[i]) else { return nil }
        let r = moved.canvasPoint(fromSource: source)
        return WorkspacePoint(x: r.x / canvas.width, y: r.y / canvas.height)
    }

    /// The panes whose view followed the pointer since the last call: the view each was asked
    /// for, and the one it shows now.
    mutating func takeFollowedTiles() -> [String: (asked: WorkspacePaneZoom, now: WorkspacePaneZoom)] {
        defer { followedTiles.removeAll() }
        var out: [String: (asked: WorkspacePaneZoom, now: WorkspacePaneZoom)] = [:]
        for id in followedTiles.keys { if let a = assignment(id) { out[id] = (a.askedZoom, a.zoom) } }
        return out
    }

    // MARK: Pane cursors (Trackpad mode)

    /// One cursor per pane and tab.
    static func cursorKey(_ a: WorkspaceTileAssignment) -> String { "\(a.tileID)|\(a.windowID)" }

    /// Where the pointer may go in a pane (normalized canvas): the part of the pane that shows
    /// its window.
    func pointerBox(_ a: WorkspaceTileAssignment) -> WorkspaceRect? {
        guard canvas.width > 0, canvas.height > 0 else { return nil }
        let px = transform(for: a)?.visibleRect ?? a.rect.scaled(to: WorkspaceSize(width: canvas.width, height: canvas.height))
        guard px.width > 0, px.height > 0 else { return nil }
        return WorkspaceRect(x: px.x / canvas.width, y: px.y / canvas.height, width: px.width / canvas.width, height: px.height / canvas.height)
    }

    /// `p` kept in `box`, a hair inside the far edges so it still hit-tests as inside.
    private static func clamp(_ p: WorkspacePoint, to box: WorkspaceRect) -> WorkspacePoint {
        let eps = 1e-6
        return WorkspacePoint(x: min(max(p.x, box.x), max(box.maxX - eps, box.x)), y: min(max(p.y, box.y), max(box.maxY - eps, box.y)))
    }

    /// Notes where the pointer is on `a`'s window, for when the pane gets focus again.
    private mutating func remember(_ a: WorkspaceTileAssignment) {
        guard let t = transform(for: a), t.source.width > 0, t.source.height > 0,
              let s = t.clampedSourcePoint(fromCanvas: WorkspacePoint(x: pointer.x * canvas.width, y: pointer.y * canvas.height))
        else { return }
        let key = Self.cursorKey(a)
        if paneCursors[key] == nil, paneCursors.count >= Self.paneCursorLimit, let drop = paneCursors.keys.first(where: { $0 != pointerKey }) {
            paneCursors[drop] = nil
        }
        paneCursors[key] = WorkspacePoint(x: s.x / t.source.width, y: s.y / t.source.height)
        pointerKey = key
    }

    /// Puts the pointer in `a`: where it was last on that pane's window, or the middle of
    /// what the pane shows the first time. Kept on the picture after a zoom, pan or turn.
    private mutating func placePointer(in a: WorkspaceTileAssignment) {
        guard let box = pointerBox(a) else { return }
        var p = WorkspacePoint(x: box.x + box.width / 2, y: box.y + box.height / 2)
        if let saved = paneCursors[Self.cursorKey(a)], let t = transform(for: a) {
            let q = t.canvasPoint(fromSource: WorkspacePoint(x: saved.x * t.source.width, y: saved.y * t.source.height))
            p = Self.clamp(WorkspacePoint(x: q.x / canvas.width, y: q.y / canvas.height), to: box)
        }
        pointer = p
        remember(a)
    }

    /// Trackpad mode's cursor as the receiver draws it: the workspace pointer, with the scale
    /// and turn of the pane it is in (as `cursorPlacement`). Nil outside every pane.
    func pointerPlacement() -> (x: Double, y: Double, kx: Double, ky: Double, rotation: Int)? {
        guard canvas.width > 0, canvas.height > 0,
              let a = assignment(boundTile) ?? tile(at: pointer), let t = transform(for: a) else { return nil }
        return (pointer.x, pointer.y, t.scale / canvas.width, t.scale / canvas.height, a.rotation.rawValue)
    }

    /// Puts the workspace pointer at canvas point `p` (normalized) without resolving input: the
    /// Overview pane keeps it on the real Mac cursor.
    mutating func placePointer(at p: WorkspacePoint) {
        pointer = WorkspacePoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
        if let a = assignment(boundTile) ?? tile(at: pointer) { remember(a) }
    }

    /// The pane relative motion moves in now: the one a drag is bound to, else the focused one.
    var relativeTile: String? { boundTile ?? activeTile }

    /// The pane a scroll goes to now: the bound one, else the one under the pointer.
    var scrollTile: WorkspaceTileAssignment? { assignment(boundTile) ?? tile(at: pointer) }

    /// A pane's zoom changed on the Mac (the Overview's camera following the cursor): nothing else.
    mutating func setZoom(_ zoom: WorkspacePaneZoom, tile: String) {
        guard let i = assignments.firstIndex(where: { $0.tileID == tile }) else { return }
        assignments[i].zoom = zoom
    }

    /// Re-resolve at the current pointer (pointer buttons press where the cursor is).
    mutating func resolveAtPointer(_ phase: Phase) -> Target? { resolve(phase, at: pointer) }

    /// A relative Overview click stays bound to its pane even when its real cursor is off-canvas.
    mutating func resolveOverviewButton(_ phase: InputMapPhase, tile: String) -> Bool {
        guard assignment(tile)?.isOverview == true, (boundTile ?? activeTile) == tile else { return false }
        switch phase {
        case .down:
            boundTile = tile
            return true
        case .up:
            guard boundTile == tile else { return false }
            boundTile = nil
            return true
        case .hover, .drag, .scroll:
            return false
        }
    }

    /// The keyboard target: the active tile, if it still has a live window.
    var keyboardTarget: WorkspaceTileAssignment? {
        guard let a = assignment(activeTile), windowFrames[a.windowID] != nil else { return nil }
        return a
    }

    /// A press the engine refused (covered, gone): no tile stays bound to it.
    mutating func cancelBinding() { boundTile = nil }

    mutating func setActive(_ id: String?) {
        activeTile = id.flatMap { assignment($0)?.tileID }
        if boundTile == nil, let a = assignment(activeTile), Self.cursorKey(a) != pointerKey { placePointer(in: a) }
    }

    /// New assignments (a workspace change). Returns true when held input
    /// must be released: the bound tile vanished or now shows another window.
    mutating func update(assignments new: [WorkspaceTileAssignment]) -> Bool {
        let oldBound = assignment(boundTile)
        assignments = new
        var release = false
        if let oldBound {
            let now = assignment(oldBound.tileID)
            if now?.assignmentGeneration != oldBound.assignmentGeneration {
                boundTile = nil
                release = true
            }
        }
        if assignment(activeTile) == nil { activeTile = new.count == 1 ? new.first?.tileID : nil }
        if activeTile == nil, new.count == 1 { activeTile = new.first?.tileID }
        if assignment(hoveredTile) == nil { hoveredTile = nil }
        // Forget the cursors of panes that are gone (a pane's other tabs keep theirs).
        let tiles = Set(new.map(\.tileID))
        paneCursors = paneCursors.filter { tiles.contains(String($0.key.prefix { $0 != "|" })) }
        // The focused pane's cursor stays on its picture: after a zoom, pan, turn or resize it
        // is put back on the same spot of the window; after a tab switch, where that tab had it.
        if boundTile == nil, let a = assignment(activeTile) { placePointer(in: a) }
        return release
    }

    /// The Mac's cursor in canvas coordinates (normalized), when it is over a
    /// tile's window; nil hides the remote cursor indicator.
    func canvasPoint(forGlobal g: CGPoint) -> WorkspacePoint? {
        cursorPlacement(forGlobal: g).map { WorkspacePoint(x: $0.x, y: $0.y) }
    }

    /// The cursor over a tile: where it is (normalized canvas), how big one Mac point is there
    /// (`kx`/`ky`: normalized to the canvas width and height — the pane's own scale with Fit,
    /// Fill and zoom) and the pane's rotation in degrees. The receiver sizes and turns its
    /// cursor sprite from these, so it keeps its shape in a pane of any shape.
    /// `tileID`: only in that pane.
    func cursorPlacement(forGlobal g: CGPoint, in tileID: String? = nil) -> (x: Double, y: Double, kx: Double, ky: Double, rotation: Int)? {
        guard canvas.width > 0, canvas.height > 0 else { return nil }
        for a in frontToBack where tileID == nil || a.tileID == tileID {
            guard let frame = drawnFrame(a.windowID), frame.contains(g), let t = transform(for: a) else { continue }
            let q = t.canvasPoint(fromSource: WorkspacePoint(x: g.x - frame.minX, y: g.y - frame.minY))
            guard let visible = t.visibleRect, visible.contains(q) else { continue }
            // Where a float covers this pane, the cursor isn't drawn over the float.
            let n = WorkspacePoint(x: q.x / canvas.width, y: q.y / canvas.height)
            if assignments.contains(where: \.isDrawnFloat), tile(at: n)?.tileID != a.tileID { continue }
            return (n.x, n.y, t.scale / canvas.width, t.scale / canvas.height, a.rotation.rawValue)
        }
        return nil
    }

    /// The Mac cursor while it is over no pane: where it would be in the ACTIVE pane's picture
    /// (normalized canvas, outside that pane) and the pane's visible rectangle (normalized), so
    /// the receiver can point from that pane toward it. The pane's mapping is affine, so a point
    /// past the window's edge extends naturally. Nil without an active pane with a live window,
    /// or when the point falls inside the pane's visible picture (under a float covering it:
    /// pointing into the pane would be wrong).
    func offPaneCursor(forGlobal g: CGPoint) -> (x: Double, y: Double, pane: WorkspaceRect)? {
        guard canvas.width > 0, canvas.height > 0, g.x.isFinite, g.y.isFinite,
              let a = assignment(activeTile), let frame = drawnFrame(a.windowID),
              let t = transform(for: a), let visible = t.visibleRect,
              visible.width > 0, visible.height > 0 else { return nil }
        let q = t.canvasPoint(fromSource: WorkspacePoint(x: g.x - frame.minX, y: g.y - frame.minY))
        guard q.x.isFinite, q.y.isFinite, !visible.contains(q) else { return nil }
        return (q.x / canvas.width, q.y / canvas.height,
                WorkspaceRect(x: visible.x / canvas.width, y: visible.y / canvas.height,
                              width: visible.width / canvas.width, height: visible.height / canvas.height))
    }

    /// The text caret (a global rectangle in points) in canvas coordinates,
    /// normalized to the canvas, when it is inside the window the keyboard is
    /// typing into — the active tile, or the only tile showing a window that
    /// contains it. Nil for a caret in any other window, outside the picture
    /// of its tile (cropped away) or without a live canvas: the receiver
    /// then keeps following its last touch.
    func canvasCaretRect(forGlobal g: CGRect) -> CGRect? {
        guard canvas.width > 0, canvas.height > 0, g.minX.isFinite, g.minY.isFinite, g.width.isFinite, g.height.isFinite else { return nil }
        let centre = CGPoint(x: g.midX, y: g.midY)
        let candidates = keyboardTarget.map { [$0] } ?? frontToBack
        for a in candidates {
            guard let frame = drawnFrame(a.windowID), frame.contains(centre), let t = transform(for: a) else { continue }
            let corners = [CGPoint(x: g.minX, y: g.minY), CGPoint(x: g.maxX, y: g.minY),
                           CGPoint(x: g.minX, y: g.maxY), CGPoint(x: g.maxX, y: g.maxY)].map {
                t.canvasPoint(fromSource: WorkspacePoint(x: $0.x - frame.minX, y: $0.y - frame.minY))
            }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { continue }
            guard let visible = t.visibleRect,
                  visible.contains(WorkspacePoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)) else { continue }
            // A caret a float covers isn't followed (the receiver keeps following its last touch).
            if assignments.contains(where: \.isDrawnFloat),
               tile(at: WorkspacePoint(x: (minX + maxX) / 2 / canvas.width, y: (minY + maxY) / 2 / canvas.height))?.tileID != a.tileID { continue }
            return CGRect(x: minX / canvas.width, y: minY / canvas.height,
                          width: (maxX - minX) / canvas.width, height: (maxY - minY) / canvas.height)
        }
        return nil
    }

    /// A canvas-pixel delta in the tile under the pointer, in that window's
    /// points (its scale and rotation undone).
    func sourceVector(dx: Double, dy: Double) -> CGVector {
        guard let a = assignment(boundTile) ?? tile(at: pointer), let t = transform(for: a) else {
            return CGVector(dx: dx / 2, dy: dy / 2)
        }
        let v = t.sourceVector(fromCanvas: WorkspacePoint(x: dx, y: dy))
        return CGVector(dx: v.x, dy: v.y)
    }

    func assignment(_ id: String?) -> WorkspaceTileAssignment? {
        guard let id else { return nil }
        return assignments.first { $0.tileID == id }
    }
}

/// Keyboard arbitration: macOS has ONE keyboard focus per login session, so
/// keys go only to the active tile, and only while the Mac really has that
/// window's app in front. Otherwise nothing is typed and the receiver is told.
enum WorkspaceKeyboardGate {
    enum Decision: String, Equatable, Sendable {
        case deliver
        /// No active tile (several tiles, none chosen yet).
        case noActiveTile
        /// The Mac's frontmost app isn't the active tile's app.
        case hostFocusElsewhere
        /// The app is in front but a different, unrelated window has focus.
        case otherWindowFocused
    }

    /// `focusedWindowIsChild`: the focused window is a dialog/sheet/panel of
    /// the same app (followed as part of the tile).
    /// Which tiled window the Mac's focused window is, by frame (AX has no window
    /// id). The active tile's own window is checked first, so another tile's
    /// window with the same frame never takes its place. 0: some untiled window;
    /// nil: a dialog or panel of the app (its child).
    static func focusedTileWindow(active: UInt32, focusedFrame: CGRect, isChild: Bool, frames: [UInt32: CGRect],
                                  matches: (CGRect, CGRect) -> Bool) -> UInt32? {
        if let own = frames[active], matches(own, focusedFrame) { return active }
        return frames.first { matches($0.value, focusedFrame) }?.key ?? (isChild ? nil : 0)
    }

    /// The Mac's focused window is one of the active window's own sheets (an Open or Save panel
    /// attached to it): it counts as the window's child, so typing (Escape, Return, a file name)
    /// goes to it. Chrome's Open sheet isn't reported with a dialog subrole (QA 9000037).
    static func focusIsOwnSheet(focusedFrame: CGRect, sheetFrames: [CGRect], matches: (CGRect, CGRect) -> Bool) -> Bool {
        sheetFrames.contains { matches($0, focusedFrame) }
    }

    static func decide(active: WorkspaceTileAssignment?, frontmostPID: Int32?, focusedWindowID: UInt32?,
                       focusedWindowIsChild: Bool) -> Decision {
        guard let active else { return .noActiveTile }
        // A desktop tile types wherever the Mac's focus is, as Mirror does.
        if active.displayID != nil || active.isOverview { return .deliver }
        guard frontmostPID == active.pid else { return .hostFocusElsewhere }
        guard let focusedWindowID else { return .deliver }   // app in front, no window info (AX unavailable): its own window or nothing
        if focusedWindowID == active.windowID || focusedWindowIsChild || active.follow == .app { return .deliver }
        return .otherWindowFocused
    }
}

/// When a new window listing must resize or re-rate running captures (#138).
/// Capture size follows the tile's source frame: a window that enters or
/// leaves full screen, is resized, or moves to a display with another scale
/// needs a new size, or the pane stays soft (or oversized) until some other
/// layout change. A tile going off screen or coming back changes its budget.
/// `WorkspaceWindowCapture.update` skips a stream whose size and rate are
/// unchanged, so a false positive costs nothing but a check.
enum WorkspaceCaptureRetune {
    static func needed(oldFrames: [UInt32: CGRect], newFrames: [UInt32: CGRect],
                       oldStates: [String: String], newStates: [String: String]) -> Bool {
        let frameChanged = newFrames.contains { window, frame in
            oldFrames[window].map { $0 != frame } ?? false
        }
        let availabilityChanged = newStates.contains { tile, state in
            oldStates[tile].map { ($0 == "offscreen") != (state == "offscreen") } ?? false
        }
        return frameChanged || availabilityChanged
    }
}

/// Per-tile capture budget: the active tile at the stream rate, the rest
/// reduced as more tiles share one encoder; paused windows cost nothing.
enum WorkspaceCaptureBudget {
    /// A tiled pane that floats hide at least this much is captured at `coveredFPS` only.
    static let coveredShare = 0.9
    static let coveredFPS = 2
    /// A visible floating pane never drops below this (it is usually what someone watches).
    static let floatFloorFPS = 15

    /// `covered`: the share of a tiled pane hidden by floats. `isFloat`: a floating pane.
    static func fps(isActive: Bool, tileCount: Int, streamFPS: Int, available: Bool,
                    covered: Double = 0, isFloat: Bool = false) -> Int {
        guard available else { return 0 }
        if isActive || tileCount == 1 { return streamFPS }
        if !isFloat, covered >= coveredShare { return min(streamFPS, coveredFPS) }
        let shared: Int
        switch tileCount {
        case ...3: shared = min(streamFPS, 30)
        case 4...6: shared = min(streamFPS, 15)
        default: shared = min(streamFPS, 10)
        }
        return isFloat ? max(shared, min(streamFPS, floatFloorFPS)) : shared
    }

    /// How much of each tiled pane the floats hide (floats: 0). A lifted float hides nothing:
    /// the panes under it are on screen while the receiver moves it.
    static func coverage(_ assignments: [WorkspaceTileAssignment]) -> [String: Double] {
        let floats = assignments.filter(\.isDrawnFloat).map(\.rect)
        guard !floats.isEmpty else { return [:] }
        var out: [String: Double] = [:]
        for a in assignments where !a.isFloat { out[a.tileID] = WorkspaceOcclusion.coveredFraction(of: a.rect, by: floats) }
        return out
    }

    /// Capture size for a tile: its share of the canvas (rotated to the
    /// window's orientation), never above the window's own pixels, even.
    static func captureSize(tilePixels: CGSize, window: CGSize, backingScale: Double, rotation: WorkspaceRotation,
                            fit: WorkspaceFit = .fit) -> CGSize {
        let tile = rotation.isQuarterTurn ? CGSize(width: tilePixels.height, height: tilePixels.width) : tilePixels
        guard window.width > 0, window.height > 0 else { return CGSize(width: 2, height: 2) }
        // The window's aspect at the size it is drawn in the tile (fill draws
        // it larger and crops), never above its own pixels.
        let sx = tile.width / window.width, sy = tile.height / window.height
        let resolved = WorkspaceFit.resolved(fit, tile: WorkspaceSize(width: tile.width, height: tile.height),
                                             source: WorkspaceSize(width: window.width, height: window.height))
        let s = min(resolved == .fit ? min(sx, sy) : max(sx, sy), backingScale)
        let w = max(Int((window.width * s).rounded()) & ~1, 2), h = max(Int((window.height * s).rounded()) & ~1, 2)
        return CGSize(width: w, height: h)
    }
}

/// One pane's capture health: is it live, still starting, paused by macOS, or stuck?
/// Pure, so the rules are tested; the engine acts on the verdict.
///
/// Measured on macOS 27 with Stage Manager on: a window in the side strip delivers one frame
/// with status `.suspended` and nothing more, while ScreenCaptureKit still lists it on screen
/// (its frame is the strip thumbnail's). Before this, such a pane said "Waiting…" forever.
enum TileCaptureWatch {
    enum Verdict: Equatable { case waiting, live, paused, stalled }

    /// No complete frame this long after starting (and not paused): the stream is stuck.
    static let firstFrameTimeout: TimeInterval = 4
    /// Paused although the catalog says the window is on the stage: restart after this long. A
    /// stream rebuilt after the window left the strip went live within a second (capture lab
    /// 2026-10-30), so a short wait brings a returning window back quickly.
    static let pausedOnStageTimeout: TimeInterval = 2
    /// Restarts back off; after the last one the pane says it failed and offers Retry.
    static let backoff: [TimeInterval] = [1, 2, 4, 8, 16]

    static func verdict(now: TimeInterval, startedAt: TimeInterval, firstCompleteAt: TimeInterval?,
                        suspendedSince: TimeInterval?, sourceLooksAvailable: Bool, missionControlOpen: Bool = false) -> Verdict {
        // Mission Control pauses every window capture (2026-10-31 log: panes "paused by macOS",
        // then restarted as if stuck). While it is open nothing is stuck: wait for it to close.
        if missionControlOpen {
            if firstCompleteAt != nil, suspendedSince == nil { return .live }
            return .paused
        }
        if let since = suspendedSince {
            // macOS paused it (Stage Manager's strip, a hidden Space). A pause the catalog can't
            // explain (the window is on the stage again) gets a fresh stream.
            return sourceLooksAvailable && now - since >= pausedOnStageTimeout ? .stalled : .paused
        }
        // Frames came: the stream works, even if the content is static now (no new frames).
        if firstCompleteAt != nil { return .live }
        return now - startedAt >= firstFrameTimeout ? .stalled : .waiting
    }

    enum UnexplainedPause: Equatable { case restart, stayPaused }

    /// macOS keeps a window paused although the catalog lists it on the stage. One fresh stream per
    /// change in what the catalog says about the window; with nothing new, the pane stays Paused.
    /// Before (2026-10-30 21:3x, after Home and back): each fresh stream sent one frame ("live
    /// again", which also cleared the restart count), then paused again; restarted every 2–3 s.
    static func unexplainedPause(signature: String, restartedFor: String?) -> UnexplainedPause {
        signature == restartedFor ? .stayPaused : .restart
    }

    /// What the catalog says about a window that could make a paused capture resume.
    static func windowSignature(frame: CGRect, availability: String, inStageStrip: Bool, isActive: Bool) -> String {
        "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height)) \(availability) strip=\(inStageStrip) active=\(isActive)"
    }

    /// Delay before restart number `attempt` (1-based), or nil when it's time to give up.
    static func retryDelay(attempt: Int) -> TimeInterval? {
        attempt >= 1 && attempt <= backoff.count ? backoff[attempt - 1] : nil
    }
}

/// How many pixels a pane's capture needs: the whole source at the scale the pane draws it,
/// never above the source's own pixels, in a few fixed steps so zooming reconfigures rarely.
enum WorkspaceCaptureSizing {
    /// Shares of the source's own pixels a capture may use.
    static let steps: [Double] = [1.0 / 8, 1.0 / 6, 1.0 / 4, 1.0 / 3, 1.0 / 2, 2.0 / 3, 1]
    static let maxSide = 4096.0
    static let maxPixels = 12_000_000.0

    /// One active display, as `backingScale(source:displays:)` reads it.
    struct DisplayScale: Equatable {
        /// Global points (`CGDisplayBounds`).
        var bounds: CGRect
        /// The display mode's width in points and in pixels (`CGDisplayMode.width` / `.pixelWidth`).
        var modeWidth: Int
        var modePixelWidth: Int
    }

    /// Pixels per point of the display holding most of `source` (global points).
    ///
    /// From the display mode: `CGDisplayPixelsWide` reports the mode's width in points on a
    /// HiDPI display, so dividing it by the bounds gave 1 on every Retina Mac and each window
    /// was captured at half its pixels per side, then scaled up to fill the pane (issue #138).
    ///
    /// A source on no display (parked offscreen) takes the highest scale among the active
    /// displays, the most it could have on any of them: a Mac with only 1x displays never
    /// captures at 2x (4x the pixels, nothing gained). 2 only when no display reports a mode.
    static func backingScale(source: CGRect, displays: [DisplayScale]) -> Double {
        func overlap(_ d: DisplayScale) -> CGFloat {
            let i = d.bounds.intersection(source)
            return i.isNull ? 0 : i.width * i.height
        }
        func scale(_ d: DisplayScale) -> Double? {
            guard d.modeWidth > 0, d.modePixelWidth > 0 else { return nil }
            return max(Double(d.modePixelWidth) / Double(d.modeWidth), 1)
        }
        if let display = displays.max(by: { overlap($0) < overlap($1) }), overlap(display) > 0 {
            return scale(display) ?? 2
        }
        return displays.compactMap(scale).max() ?? 2
    }

    /// `source`: the source in points. `drawScale`: canvas pixels per source point (zoom included).
    /// `backingScale`: the source's pixels per point.
    static func size(source: CGSize, drawScale: Double, backingScale: Double) -> CGSize {
        guard source.width > 0, source.height > 0, drawScale > 0 else { return CGSize(width: 2, height: 2) }
        let native = max(backingScale, 1)
        let wanted = min(drawScale / native, 1)
        let share = steps.first { $0 >= wanted - 1e-9 } ?? 1
        var perPoint = native * share
        // Bounded: a huge window never asks for more than this.
        perPoint = min(perPoint, maxSide / source.width, maxSide / source.height,
                       (maxPixels / (source.width * source.height)).squareRoot())
        func even(_ v: Double) -> Double { max(2, (v / 2).rounded() * 2) }
        return CGSize(width: even(source.width * perPoint), height: even(source.height * perPoint))
    }
}

/// An Overview pane's captures: one per display, each at the pixels it covers in the pane now
/// (`WorkspaceCaptureSizing`, so zooming in gets sharper up to the display's own pixels). A display
/// wholly outside the pane is kept at its zoom-1 size and `hiddenFPS`, ready when the view reaches it.
enum OverviewPaneCapturePlan {
    struct Request: Equatable {
        var size: CGSize
        var fps: Int
    }

    static let hiddenFPS = 1

    /// `backingScales`: each display's pixels per point (2 when unknown). `fps`: the pane's budget.
    static func requests(_ layout: OverviewPaneLayout, backingScales: [UInt32: Double], fps: Int) -> [UInt32: Request] {
        var out: [UInt32: Request] = [:]
        for d in layout.displays {
            let visible = layout.visibleRect(for: d) != nil
            let size = WorkspaceCaptureSizing.size(source: CGSize(width: d.bounds.width, height: d.bounds.height),
                                                   drawScale: visible ? layout.scale : layout.fitScale,
                                                   backingScale: backingScales[d.id] ?? 2)
            out[d.id] = Request(size: size, fps: visible ? max(fps, 1) : min(max(fps, 1), hiddenFPS))
        }
        return out
    }
}

// MARK: - Capture extent

/// What a single-window capture shows, relative to its window. Measured on macOS 27 (QA 9000026,
/// probe 2026-11-09): `SCContentFilter(desktopIndependentWindow:)` captures the window *with its
/// child windows*. A sheet that hangs past the window's bottom makes the content the union
/// (a 1000x332 window with an 880x448 sheet: content 1000x480), and a capture of the sheet window
/// alone returns the whole parent-and-sheet tree, not the sheet. Drawing that content into the
/// window's (or the sheet's) frame squashed and shifted the picture while input used the real
/// geometry: taps missed Cancel, and taps beside the drawn chooser landed in it.
enum WindowCaptureExtent {
    /// Points of slack between a capture's content size and a frame (rounding, a sheet animating).
    static let tolerance: CGFloat = 2

    /// The capture's rectangle relative to `window`'s top-left, or nil when it is the window
    /// itself (or can't be explained: then the window, as before). `content`: the capture's
    /// content size in points (`contentRect` / `contentScale`); `children`: global frames of the
    /// window's own sheets.
    static func extent(window: CGRect, children: [CGRect], content: CGSize?) -> CGRect? {
        guard let c = content, c.width > 0, c.height > 0, window.width > 0, window.height > 0,
              !matches(c, window.size) else { return nil }
        let tree = children.reduce(window) { $0.union($1) }
        guard tree != window, matches(c, tree.size) else { return nil }
        return tree.offsetBy(dx: -window.minX, dy: -window.minY)
    }

    /// A sheet's own capture shows only the sheet (older systems): it may be drawn over its window.
    /// When it shows the whole tree (macOS 27), the window's capture already has the sheet in place.
    static func isSheetOnly(sheet: CGSize, content: CGSize?) -> Bool {
        guard let c = content else { return false }
        return matches(c, sheet)
    }

    static func matches(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

// MARK: - Covered windows

/// Whether input at a point may go to a tiled window: nothing else may be over it there, so a
/// press, hover or scroll never lands in a window the receiver isn't showing. Pure; the engine
/// feeds it what macOS lists above the target and, only when needed, the window server's own
/// mouse-down hit-test.
///
/// Any window over the point covers it: another app, a menu, a panel, a sheet that isn't the
/// target's own, Stage Manager's strip. The one exception is a *display-wide surface*: a window
/// above the normal layer whose bounds are exactly a whole display. On macOS 27 the Dock is one
/// (measured: a single 1920×1080 window at layer 20, holding the Dock strip, over every app
/// window). Its bounds say nothing about where it takes clicks, so for it the window server
/// decides: the point is clear only when a mouse-down there would hit the target itself (or
/// its own sheet). Where such a surface takes the click (the Dock strip, Mission Control, a
/// screen-capture overlay), or the answer is missing, the target stays covered.
enum WorkspaceInputCover {
    /// A window macOS lists above the target (`.optionOnScreenAboveWindow`), front to back.
    struct Window: Equatable, Sendable {
        var id: UInt32
        var owner: String
        var layer: Int
        /// Global, top-left origin.
        var bounds: CGRect
        var alpha: Double
        /// The owning process (`kCGWindowOwnerPID`), -1 when unknown (never a file-panel companion).
        var pid: Int32 = -1
    }

    enum Verdict: Equatable {
        /// Nothing else is over the target here: input may go to it.
        case clear
        /// Something is over the target here (`by`, when known); the answer holds within `cache`.
        case covered(by: UInt32?, cache: CGRect)
        /// The point isn't on the target on screen (outside it, on another Space, minimized).
        case outside
    }

    /// How far a window's bounds may be from a display's and still span it, in points.
    static let displayTolerance: CGFloat = 0.5

    /// - Parameters:
    ///   - targetFrame: the target's current on-screen frame, nil when it isn't on screen.
    ///   - ownSheets: the target's own sheets, which are part of it.
    ///   - displays: the active displays' bounds (global, top-left origin).
    ///   - hitTest: the window a mouse-down at `point` would hit, nil when unknown. Asked only
    ///     when every window over the point is a display-wide surface.
    ///   - isFilePanelService: whether a process is the system Open/Save panel service
    ///     (see `filePanelCompanions`). Defaults to never.
    static func verdict(target: UInt32, targetFrame: CGRect?, at point: CGPoint, above: [Window],
                        ownSheets: Set<UInt32>, displays: [CGRect],
                        isFilePanelService: (Int32) -> Bool = { _ in false },
                        hitTest: () -> UInt32?) -> Verdict {
        let partOfTarget = ownSheets.union(filePanelCompanions(
            target: target, targetFrame: targetFrame, above: above, ownSheets: ownSheets,
            isFilePanelService: isFilePanelService))
        let covering = above.filter {
            !partOfTarget.contains($0.id) && $0.alpha > 0.01 && $0.owner != "Window Server" && $0.bounds.contains(point)
        }
        if let cover = covering.first(where: { !isDisplayWideSurface($0, at: point, displays: displays) }) {
            return .covered(by: cover.id, cache: cover.bounds)
        }
        // On the target: its own frame, or one of its own sheets (or Open/Save panel companions)
        // listed over it, which may hang past the window's edge.
        let onPart = above.contains { partOfTarget.contains($0.id) && $0.alpha > 0.01 && $0.bounds.contains(point) }
        guard targetFrame?.contains(point) == true || (targetFrame != nil && onPart) else { return .outside }
        let around = CGRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80)
        guard !covering.isEmpty else { return .clear }
        // Only display-wide surfaces are over the point: the window server knows where they
        // take clicks. Cached small, as it changes across the surface (the Dock strip).
        guard let hit = hitTest(), hit == target || partOfTarget.contains(hit) else {
            return .covered(by: covering.first?.id, cache: around)
        }
        return .clear
    }

    /// How far a panel-service window's frame may be from its panel's, in points.
    static let companionTolerance: CGFloat = 1

    /// Windows of the system Open/Save panel service that are part of the target.
    ///
    /// An Open/Save panel (`NSOpenPanel`/`NSSavePanel`, a browser's upload chooser) is two windows
    /// (RESEARCH_TEMPORARY_DIALOGS.md): the app's own panel window, and directly over it at the
    /// same frame a window of `com.apple.appkit.xpc.openAndSavePanelService`, which draws the file
    /// browser and takes its presses. The app's panel window is either the target itself (the
    /// panel shown in a pane or float) or one of the target's own sheets (an untitled panel sheet
    /// drawn in its window's pane, as Chrome's upload chooser is). Without this every press in the
    /// panel was refused as covered (QA 9000025: the chooser showed, nothing in it could be clicked).
    ///
    /// A service window is part of the target only when all of these hold; anything else over the
    /// target (other apps, another app's panel, menus, system prompts) still covers it:
    /// - in window-server order it is *directly* above the target or one of the target's own
    ///   sheets, nothing in between (`above` is front to back),
    /// - its frame is that window's frame (within `companionTolerance`),
    /// - it is a visible, normal-layer window with a number,
    /// - its process is the system panel service (`isFilePanelService`: the sealed executable and
    ///   Apple's signature, never a name).
    static func filePanelCompanions(target: UInt32, targetFrame: CGRect?, above: [Window], ownSheets: Set<UInt32>,
                                    isFilePanelService: (Int32) -> Bool) -> Set<UInt32> {
        var result: Set<UInt32> = []
        for (i, w) in above.enumerated() where w.id != 0 && w.pid > 0 && w.layer == 0 && w.alpha > 0.01 {
            // The window right under `w`: the next one listed, or the target under them all.
            let under: (id: UInt32, frame: CGRect?) = i + 1 < above.count ? (above[i + 1].id, above[i + 1].bounds)
                                                                          : (target, targetFrame)
            guard under.id == target || ownSheets.contains(under.id), let frame = under.frame,
                  sameFrame(w.bounds, frame), isFilePanelService(w.pid) else { continue }
            result.insert(w.id)
        }
        return result
    }

    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        let t = companionTolerance
        return abs(a.minX - b.minX) <= t && abs(a.minY - b.minY) <= t
            && abs(a.width - b.width) <= t && abs(a.height - b.height) <= t
    }

    /// The panel service's executable on the sealed system volume (macOS 27: `Versions/C`).
    static let filePanelServiceExecutablePrefix = "/System/Library/Frameworks/AppKit.framework/Versions/"
    static let filePanelServiceExecutableSuffix =
        "/XPCServices/com.apple.appkit.xpc.openAndSavePanelService.xpc/Contents/MacOS/com.apple.appkit.xpc.openAndSavePanelService"
    /// The code requirement its signature must meet: Apple's own, for that identifier.
    static let filePanelServiceRequirement = "anchor apple and identifier \"com.apple.appkit.xpc.openAndSavePanelService\""

    /// Whether an executable path is the system Open/Save panel service: exactly AppKit's copy
    /// under /System/Library (one version component, no `..`). Not anything else under /System:
    /// `/System/Volumes/Data` is the writable data volume.
    static func isFilePanelServicePath(_ path: String) -> Bool {
        guard path.hasPrefix(filePanelServiceExecutablePrefix), path.hasSuffix(filePanelServiceExecutableSuffix),
              path.count > filePanelServiceExecutablePrefix.count + filePanelServiceExecutableSuffix.count else { return false }
        let version = path.dropFirst(filePanelServiceExecutablePrefix.count).dropLast(filePanelServiceExecutableSuffix.count)
        return !version.contains("/") && version != "." && version != ".."
    }

    /// One `CGWindowListCopyWindowInfo` entry. Nil only without bounds (nothing to place it by).
    /// A missing value takes the reading that keeps the window a cover: no number (never the
    /// target or its sheet), layer 0 (never a display-wide surface), an unknown owner, opaque.
    static func window(from info: [String: Any]) -> Window? {
        guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
        return Window(id: (info[kCGWindowNumber as String] as? UInt32) ?? 0,
                      owner: info[kCGWindowOwnerName as String] as? String ?? "",
                      layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
                      alpha: (info[kCGWindowAlpha as String] as? Double) ?? 1,
                      pid: (info[kCGWindowOwnerPID as String] as? Int32) ?? -1)
    }

    /// `point` (global, top-left origin) in Cocoa's global coordinates, which the window
    /// server's hit-test takes: the same x, and y measured up from the primary display's bottom
    /// edge, on every display (one above the primary has y past its height, one below it a
    /// negative y).
    static func cocoaPoint(fromGlobal point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Above the normal window layer, and exactly the bounds of the display holding `point`.
    static func isDisplayWideSurface(_ w: Window, at point: CGPoint, displays: [CGRect]) -> Bool {
        guard w.layer > 0 else { return false }
        let t = displayTolerance
        return displays.contains { d in
            d.contains(point) && abs(w.bounds.minX - d.minX) <= t && abs(w.bounds.minY - d.minY) <= t
                && abs(w.bounds.width - d.width) <= t && abs(w.bounds.height - d.height) <= t
        }
    }
}
