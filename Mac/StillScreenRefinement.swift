import Foundation

/// Settings ▸ Streaming ▸ Experimental ▸ Sharpen Still Screens, off by
/// default: re-encodes of the last captured frame once the screen stops
/// changing.
///
/// ScreenCaptureKit delivers no frame while nothing changes, so the receiver
/// keeps the last frame it decoded. Under low-latency rate control that frame
/// is often the softest of the sequence: the keyframe after a connect, or the
/// frame that ended a video or a pan. Encoding the same pixels again lets the
/// encoder spend bits on what is still wrong.
///
/// Measured with `tools/research/encoder-quality` (streamlab: HEVC,
/// 2560x1600, 18 Mbit/s, M2) at the settings below: still text after fast
/// typing goes from 33.4 to 41.2 dB edge PSNR for about 120 KB per still
/// period; once the picture has converged a re-encode costs 3-7 KB. A
/// re-encode holds the sender queue for one encode (about 12 ms at 2560x1600),
/// so a new frame that arrives during one waits that long. The 300 ms wait
/// and 2 repeats keep that rare: the first frame after stillness stayed at its
/// p95 baseline in every pattern tried, except keystrokes about 400 ms apart
/// at Balanced priority (+4.7 ms p95). A backed-up pipeline defers re-encodes.
///
/// Pure scheduling: the sender owns the timer and decides whether a
/// re-encode can go out (`isAvailable`, plus its own transport gates).
struct StillScreenRefinement: Equatable, Sendable {
    /// How long the screen must stay unchanged before the first re-encode.
    var quietPeriod: TimeInterval = 0.3
    /// Re-encodes per still period.
    var maximumRepeats = 2
    /// Time between re-encodes: the encoder's frame interval, so they never
    /// outpace live frames.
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

    /// Whether refinement may run on this stream at all. Display capture
    /// only (Window view composes its own frames), on a hardware encoder
    /// (a software encoder would spend far more CPU per re-encode), and
    /// never while the stream saves data: re-encodes add bytes.
    static func isAvailable(enabled: Bool, windowMode: Bool, hardwareEncoder: Bool,
                            savingData: Bool) -> Bool {
        enabled && !windowMode && hardwareEncoder && !savingData
    }

    /// A new frame was captured at `now`: any refinement under way ends, and
    /// a new one starts once the screen has been still for `quietPeriod`.
    /// Returns when to fire.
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

    /// The re-encode due now could not go out (the pipeline is backed up):
    /// try again an interval later without spending a repeat. Returns when
    /// to fire.
    mutating func deferred(at now: TimeInterval) -> TimeInterval? {
        guard remaining > 0 else { return nil }
        let due = now + interval
        dueAt = due
        return due
    }

    /// Stop until the next captured frame: turned off, disconnected, capture
    /// restarted, or stopped.
    mutating func reset() {
        remaining = 0
        dueAt = nil
    }
}
