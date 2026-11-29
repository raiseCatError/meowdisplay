import CoreGraphics
import Foundation

// MARK: - Setting

/// The views that can pan on their own to keep the Mac cursor in sight (Auto-Pan).
enum AutoPanSurface: String, Codable, CaseIterable, Sendable {
    /// Mirror's picture, zoomed in on this device.
    case mirror
    /// Extend's picture, zoomed in on this device.
    case extend
    /// Window mode panes showing a window or a whole display (Full Desktop), zoomed or filled.
    case panes
    /// Window mode's Display Overview pane.
    case overview
    /// Floating windows in Window mode, zoomed or filled.
    case floats
}

/// Auto-Pan: On (every view), Off (none) or Custom (the chosen views). Manual panning and
/// zooming never depend on it. Saved with the receiver's control preferences; an unknown
/// mode or view written by a newer build decodes as On / is dropped.
struct AutoPanPreference: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case on, off, custom
    }

    var mode: Mode = .on
    /// Used only while `mode` is Custom. Every view to begin with, so choosing Custom changes
    /// nothing until a view is turned off.
    var custom: Set<AutoPanSurface> = Set(AutoPanSurface.allCases)

    static let standard = AutoPanPreference()

    init(mode: Mode = .on, custom: Set<AutoPanSurface> = Set(AutoPanSurface.allCases)) {
        self.mode = mode
        self.custom = custom
    }

    func allows(_ surface: AutoPanSurface) -> Bool {
        switch mode {
        case .on: return true
        case .off: return false
        case .custom: return custom.contains(surface)
        }
    }

    private enum CodingKeys: String, CodingKey { case mode, custom }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(String.self, forKey: .mode)).flatMap { $0.flatMap(Mode.init(rawValue:)) } ?? .on
        if let raw = try? c.decodeIfPresent([String].self, forKey: .custom) {
            custom = Set(raw.compactMap(AutoPanSurface.init(rawValue:)))
        } else {
            custom = Set(AutoPanSurface.allCases)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode.rawValue, forKey: .mode)
        // Sorted, so an unchanged preference always encodes to the same bytes.
        try c.encode(custom.map(\.rawValue).sorted(), forKey: .custom)
    }
}

/// What the receiver asks the Mac to follow in Window mode (`autoPan` in the workspace
/// request). A request without it (older receivers) keeps the Mac's earlier behaviour: the
/// Overview pane follows and nothing else does.
struct WorkspaceAutoPanWire: Equatable, Sendable {
    static let key = "autoPan"

    var panes: Bool
    var overview: Bool
    var floats: Bool

    static let legacy = WorkspaceAutoPanWire(panes: false, overview: true, floats: false)

    init(panes: Bool, overview: Bool, floats: Bool) {
        self.panes = panes
        self.overview = overview
        self.floats = floats
    }

    init(_ preference: AutoPanPreference) {
        self.init(panes: preference.allows(.panes), overview: preference.allows(.overview),
                  floats: preference.allows(.floats))
    }

    /// Absent or malformed: `legacy`. A missing key inside a present object reads as off.
    init(wire: Any?) {
        guard let o = wire as? [String: Any] else { self = .legacy; return }
        self.init(panes: o["panes"] as? Bool ?? false, overview: o["overview"] as? Bool ?? false,
                  floats: o["floats"] as? Bool ?? false)
    }

    var wire: [String: Any] { ["panes": panes, "overview": overview, "floats": floats] }

    /// On a `pointer` `moveRelative`: the move is Trackpad mode's pointer, so a Window-mode pane's
    /// view may follow it. Over ordinary panes those moves carry no `trackpadPoints` (that flag
    /// changes their units), and Direct Touch's precision move never carries this key.
    static let pointerKey = "autoPan"

    /// Whether a relative pointer move may move a pane's view (Auto-Pan): Trackpad points (the
    /// Desktop Trackpad tab, or video off) or a move marked as Trackpad mode's pointer. Which
    /// views may follow is still the request's `autoPan` (an older receiver: none but Overview).
    static func followsView(_ message: [String: Any], trackpadPoints: Bool) -> Bool {
        trackpadPoints || message[pointerKey] as? Bool == true
    }
}

// MARK: - Following

/// Edge auto-pan: when the Mac cursor comes near the edge of what a view shows and there is
/// more picture past that edge, the picture moves so the cursor stays a comfortable distance
/// inside. First built for the Overview pane (`OverviewPaneLayout.following`); every other
/// zoomable view uses the same rule, so it feels the same everywhere:
///
/// - The band is `marginShare` of the view's shorter side.
/// - It never uncovers empty space past the picture's edges, and a picture smaller than the
///   view on an axis only ever moves toward the centre on that axis.
/// - A view panned past the picture's edge by hand stays where it is, unless following the
///   cursor brings it back toward the picture.
enum EdgeAutoPan {
    static let marginShare = 0.12

    /// The band for a view `width` × `height`.
    static func margin(width: Double, height: Double) -> Double {
        marginShare * min(width, height)
    }

    /// How far to move the picture along one axis (positive: toward larger coordinates) so a
    /// cursor at `position` sits inside `visibleLo...visibleHi` by `margin`, with the picture
    /// spanning `contentLo...contentHi`. All in the same units.
    static func contentShift(position: Double, visibleLo: Double, visibleHi: Double, margin: Double,
                             contentLo: Double, contentHi: Double) -> Double {
        guard position.isFinite, visibleLo.isFinite, visibleHi.isFinite, contentLo.isFinite, contentHi.isFinite,
              visibleHi > visibleLo, contentHi > contentLo else { return 0 }
        let band = min(max(margin.isFinite ? margin : 0, 0), (visibleHi - visibleLo) / 2)
        let wanted = min(max(position, visibleLo + band), visibleHi - band) - position
        guard wanted != 0 else { return 0 }
        var lo: Double, hi: Double
        if contentHi - contentLo >= visibleHi - visibleLo {
            // Keep both edges of the view on the picture.
            lo = visibleHi - contentHi
            hi = visibleLo - contentLo
        } else {
            // Smaller than the view: centred at most.
            lo = (visibleLo + visibleHi) / 2 - (contentLo + contentHi) / 2
            hi = lo
        }
        // Standing still is always allowed (a hand-panned view stays put).
        lo = min(lo, 0)
        hi = max(hi, 0)
        return min(max(wanted, lo), hi)
    }

    /// Both axes. Nil when nothing moves: the cursor is comfortably inside, the picture fits the
    /// view with the cursor on screen, or nothing is past the edge it is near.
    static func shift(cursor: CGPoint, visible: CGRect, content: CGRect) -> CGVector? {
        guard !visible.isNull, !content.isNull, visible.width > 0, visible.height > 0,
              content.width > 0, content.height > 0 else { return nil }
        let tolerance: CGFloat = 0.5
        if content.width <= visible.width + tolerance, content.height <= visible.height + tolerance,
           visible.contains(cursor) { return nil }
        let m = margin(width: Double(visible.width), height: Double(visible.height))
        let dx = contentShift(position: Double(cursor.x), visibleLo: Double(visible.minX), visibleHi: Double(visible.maxX),
                              margin: m, contentLo: Double(content.minX), contentHi: Double(content.maxX))
        let dy = contentShift(position: Double(cursor.y), visibleLo: Double(visible.minY), visibleHi: Double(visible.maxY),
                              margin: m, contentLo: Double(content.minY), contentHi: Double(content.maxY))
        guard abs(dx) > 1e-9 || abs(dy) > 1e-9 else { return nil }
        return CGVector(dx: dx, dy: dy)
    }

    /// The axis-aligned box of `rect` turned by `radians` about its centre.
    static func boundingBox(of rect: CGRect, radians: CGFloat) -> CGRect {
        guard radians.isFinite, abs(radians) > 1e-9 else { return rect }
        let c = abs(cos(radians)), s = abs(sin(radians))
        let w = rect.width * c + rect.height * s, h = rect.width * s + rect.height * c
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }
}

extension TileContentTransform {
    /// The pane's zoom after following a cursor at canvas point `cursor` (which may lie past the
    /// pane's edge, on the picture), or nil when the view stays. In the turned picture's own box,
    /// the space `WorkspacePaneZoom`'s centre is in.
    func following(cursor: WorkspacePoint) -> WorkspacePaneZoom? {
        let box = rotatedSourceSize, s = scale
        guard s > 0, box.width > 0, box.height > 0, tile.width > 0, tile.height > 0 else { return nil }
        let c = contentRect
        let visible = CGRect(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
        let content = CGRect(x: c.x, y: c.y, width: c.width, height: c.height)
        guard let move = EdgeAutoPan.shift(cursor: CGPoint(x: cursor.x, y: cursor.y), visible: visible, content: content)
        else { return nil }
        let z = effectiveZoom
        let next = WorkspacePaneZoom(scale: zoom.scale,
                                     centerX: z.centerX - Double(move.dx) / c.width,
                                     centerY: z.centerY - Double(move.dy) / c.height)
        return next == z ? nil : next
    }
}
