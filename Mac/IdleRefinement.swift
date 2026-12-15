import Foundation

/// Research, off by default (`experimentIdleRefinement`): re-encodes of the last captured frame once
/// the screen stops changing.
///
/// ScreenCaptureKit delivers no frame while nothing changes, so the receiver keeps the last frame it
/// decoded. Under low-latency rate control that frame is often the softest of the sequence: the
/// keyframe after a connect, or the frame that ended a video or a pan. Encoding the same pixels
/// again lets the encoder spend bits on what is still wrong. Measured with
/// `tools/research/encoder-quality` (HEVC, 2560x1600, 18 Mbit/s, M2): text edges on a desktop shown
/// by a keyframe alone go from 32.4 to 38.6 dB PSNR after 8 re-encodes, for 170 KB; after scrolling
/// or typing the picture has already converged and each re-encode costs 1-2 KB.
///
/// Pure scheduling: the sender owns the timer and decides whether a re-encode can go out.
struct IdleRefinement: Equatable, Sendable {
    static let defaultsKey = "experimentIdleRefinement"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    /// How long the screen must stay unchanged before the first re-encode.
    var quietPeriod: TimeInterval = 0.15
    /// Re-encodes per still period.
    var maximumRepeats = 8
    /// Time between re-encodes: the encoder's frame interval, so they never outpace live frames.
    var interval: TimeInterval = 1.0 / 60

    /// Re-encodes left in this still period.
    private(set) var remaining = 0
    /// When the next re-encode is due; nil when none is.
    private(set) var dueAt: TimeInterval?

    enum Step: Equatable {
        /// Re-encode the last frame now; fire again at `next`, or not at all.
        case encode(next: TimeInterval?)
        /// Nothing yet: a newer frame moved the deadline to `until`.
        case wait(until: TimeInterval)
        /// Nothing to do until the next captured frame.
        case idle
    }

    /// A new frame was captured at `now`: any refinement under way ends, and a new one starts once
    /// the screen has been still for `quietPeriod`. Returns when to fire.
    @discardableResult
    mutating func frameCaptured(at now: TimeInterval) -> TimeInterval {
        remaining = maximumRepeats
        let due = now + quietPeriod
        dueAt = due
        return due
    }

    /// The timer fired at `now`.
    mutating func fire(at now: TimeInterval) -> Step {
        guard let due = dueAt, remaining > 0 else {
            dueAt = nil
            return .idle
        }
        if now < due { return .wait(until: due) }
        remaining -= 1
        dueAt = remaining > 0 ? now + interval : nil
        return .encode(next: dueAt)
    }

    /// The re-encode due now could not go out (the pipeline is backed up): try again an interval
    /// later without spending a repeat. Returns when to fire.
    mutating func deferred(at now: TimeInterval) -> TimeInterval? {
        guard remaining > 0 else { return nil }
        let due = now + interval
        dueAt = due
        return due
    }

    /// Stop until the next captured frame: disconnected, capture restarted, or stopped.
    mutating func reset() {
        remaining = 0
        dueAt = nil
    }
}
