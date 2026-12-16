import CoreMedia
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
/// Measured with `tools/research/encoder-quality` (streamlab rounds 2 and 3:
/// HEVC, 2560x1600 and 1920x1200, M2) at the settings below: about +3 dB
/// text-edge PSNR on still text after typing (within 0.2 dB of refining 8
/// times after 150 ms), for at most 2 re-encodes per still period (up to about
/// 60 KB at 2560x1600). A re-encode holds the sender queue for one encode
/// (about 12 ms at 2560x1600) and cannot be preempted, so a new frame that
/// arrives during one waits that long. The 600 ms wait keeps that rare: across
/// 32 cases the first frame after stillness stayed within 2 ms of its p95
/// without refinement (one case +4 ms); 150 ms with 8 repeats added 7-8 ms.
/// Below 8 Mbit/s the extra bytes delayed the next burst on a 4 Mbit/s link
/// (p95 24.6 to 42-46 ms), so refinement does not run there.
///
/// Pure scheduling: the sender owns the timer and decides whether a
/// re-encode can go out (`isAvailable`, plus its own transport gates).
struct StillScreenRefinement: Equatable, Sendable {
    /// How long the screen must stay unchanged before the first re-encode.
    var quietPeriod: TimeInterval = 0.6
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

    /// The lowest encoder target bitrate refinement runs at: below it the
    /// extra bytes delay the next change on the slow links that set it.
    static let minimumBitrate = 8_000_000

    /// Whether refinement may run on this stream now. Display capture only
    /// (Window view composes its own frames), on a hardware encoder (a
    /// software encoder would spend far more CPU per re-encode), and never
    /// while the stream saves data or targets less than `minimumBitrate`:
    /// re-encodes add bytes.
    static func isAvailable(enabled: Bool, windowMode: Bool, hardwareEncoder: Bool,
                            savingData: Bool, targetBitrate: Int) -> Bool {
        enabled && !windowMode && hardwareEncoder && !savingData && targetBitrate >= minimumBitrate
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

/// Keeps encoder timestamps increasing around Sharpen Still Screens'
/// re-encodes, as `VTCompressionSessionEncodeFrame` requires.
///
/// A re-encode is stamped with the host clock (the gap since the last frame
/// gives it its bit budget). A live frame captured just before the re-encode
/// went out, but delivered after it, carries an older capture time. That
/// frame, and any other in the same position, goes to the encoder 1 ms after
/// the newest stamp instead. Diagnostics keep the capture time. Until a
/// re-encode goes out this changes nothing.
struct StillRefinementTimestampFloor: Equatable, Sendable {
    static let step = CMTime(value: 1, timescale: 1_000)

    /// The newest timestamp given to the encoder since the last re-encode,
    /// while a live frame could still arrive with an older one.
    private(set) var floor: CMTime?

    /// The timestamp to give the encoder for a frame stamped `pts`.
    mutating func encoderTimestamp(for pts: CMTime, refinement: Bool) -> CMTime {
        if refinement {
            floor = pts
            return pts
        }
        guard let floor else { return pts }
        guard CMTimeCompare(pts, floor) <= 0 else {
            // Newer than every re-encode: capture order takes over again.
            self.floor = nil
            return pts
        }
        let moved = CMTimeAdd(floor, Self.step)
        self.floor = moved
        return moved
    }
}
