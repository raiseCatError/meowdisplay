import Foundation

/// Auto-hide's countdown as a value. `ReceiverControlStore` drives it with the real clock;
/// host tests drive it with a simulated one.
///
/// The contract:
/// - Activity (a touch anywhere on the receiver surface, a menu or keypad opening) shows the
///   controls at once and stops the countdown. One activity is always enough: there is no state
///   in which a touch is needed to "arm" the controls before another one reveals them.
/// - The countdown starts when the activity ends, and only while nothing holds the controls up.
/// - The controls go idle `delay` seconds after the last activity ended, if nothing happened in
///   between and nothing holds them up by then.
///
/// Whether idle controls actually fade is `ControlAutoHidePolicy.mayHide`'s decision.
struct ControlAutoHideCountdown: Equatable {
    static let delay: TimeInterval = 9

    /// The controls went idle and nothing has happened since.
    private(set) var idle = false
    /// When the controls go idle, while a countdown runs.
    private(set) var deadline: TimeInterval?

    /// Activity began: the controls show at once and the countdown stops.
    /// Returns whether this revealed idle controls.
    @discardableResult
    mutating func activityBegan() -> Bool {
        let revealed = idle
        idle = false
        deadline = nil
        return revealed
    }

    /// Activity ended at `now`: the countdown starts over if it may run, and stops if not.
    mutating func activityEnded(at now: TimeInterval, mayCountDown: Bool) {
        deadline = mayCountDown ? now + Self.delay : nil
    }

    /// Time reached `now`. Once the deadline has passed the countdown ends, and the controls go
    /// idle if nothing holds them up. Returns whether they went idle.
    @discardableResult
    mutating func advance(to now: TimeInterval, mayCountDown: Bool) -> Bool {
        guard let deadline, now >= deadline else { return false }
        self.deadline = nil
        guard mayCountDown, !idle else { return false }
        idle = true
        return true
    }
}
