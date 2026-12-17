import Foundation

/// The sprite's pixels, size and click point can change independently. Retain one
/// representation so a stationary cursor doesn't need a fresh hash on each poll.
struct CursorSpriteCache: Sendable {
    struct Key: Equatable, Sendable {
        let tiff: Data
        let displaySize: CGSize
        let imageSize: CGSize
        let hotSpot: CGPoint
    }

    private(set) var last: Key?
    private(set) var generation: UInt64 = 0

    mutating func reset() {
        generation &+= 1
        last = nil
    }

    /// A lock, reconnect or capture rebuild during encoding invalidates that poll.
    @discardableResult
    mutating func record(_ key: Key, generation: UInt64) -> Bool {
        guard self.generation == generation else { return false }
        last = key
        return true
    }
}

/// A cursor position exactly as the `cursor` message carries it (PROTOCOL.md 6.2): normalized,
/// to four decimals. Two positions that print the same are the same on the wire.
///
/// The sender reports a move whenever this value changes. A coarser movement threshold would
/// hold slow, precise moves back until they added up, so the receiver's pointer would step
/// instead of glide, lag behind the Mac cursor, and could rest short of where the Mac cursor
/// actually stopped.
struct CursorWirePosition: Equatable {
    static let scale = 10_000.0

    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = (x * Self.scale).rounded() / Self.scale
        self.y = (y * Self.scale).rounded() / Self.scale
    }

    /// The `x` and `y` fields of the `cursor` message.
    var fields: String { String(format: "\"x\":%.4f,\"y\":%.4f", x, y) }
}

/// Mirror/Extend: hidden `cursor` reports while the Mac cursor is on another display carry
/// where it is, normalized to the receiver's display (so outside 0...1), with
/// `"why":"display"`. A receiver can point at it (off-screen locator); older receivers ignore
/// both because they never draw a hidden report's position (PROTOCOL.md 6.2). They are capped
/// at `minimumInterval` apart so a cursor moving on another display doesn't send at the 120 Hz
/// poll rate, and are sent only when the position the wire can carry changed. The first report
/// after the cursor leaves is always sent: it is what hides the receiver's cursor.
struct OffDisplayCursorReports {
    static let minimumInterval: Double = 1.0 / 30

    private var last: (wire: CursorWirePosition, at: Double)?

    /// Whether to send `wire` at time `now` (seconds). `leaving`: the cursor was shown before.
    mutating func shouldSend(_ wire: CursorWirePosition, at now: Double, leaving: Bool) -> Bool {
        if !leaving, let last {
            guard wire != last.wire, now - last.at >= Self.minimumInterval else { return false }
        }
        last = (wire, now)
        return true
    }

    /// The cursor is on the receiver's display again (or reporting was reset).
    mutating func reset() { last = nil }

    /// The fields after `"v":0` in such a report. `resume`: where the receiver's input takes
    /// over on its display (`DisplayReentryPoint`), normalized to it, as `rx`,`ry`: the
    /// receiver can mark the spot. Omitted when the sender has no input path to say.
    static func fields(_ wire: CursorWirePosition, resume: CursorWirePosition? = nil) -> String {
        var fields = wire.fields + ",\"why\":\"display\""
        if let resume { fields += String(format: ",\"rx\":%.4f,\"ry\":%.4f", resume.x, resume.y) }
        return fields
    }

    /// Window mode: the fields after `"v":0` while the cursor is over no pane. `wire` is in
    /// canvas coordinates (outside `pane`), `pane` the active pane's visible rectangle,
    /// normalized to the canvas.
    static func paneFields(_ wire: CursorWirePosition, pane: WorkspaceRect) -> String {
        wire.fields + String(format: ",\"why\":\"pane\",\"px\":%.4f,\"py\":%.4f,\"pw\":%.4f,\"ph\":%.4f",
                             pane.x, pane.y, pane.width, pane.height)
    }
}
