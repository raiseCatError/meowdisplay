import Foundation

/// Settings ▸ Streaming ▸ Experimental ▸ Keep Remote Connections Ready, off
/// by default: while nothing is being sent over a Built-In Tailscale
/// connection, a tiny message often enough that the next change arrives at
/// full speed.
///
/// The integrated Tailscale node runs its own TCP stack (gVisor). Like any
/// TCP that follows RFC 5681, it shrinks the send window back to its start
/// after the connection has sent nothing for longer than the retransmission
/// timeout. A still screen sends nothing, so on a slow path the first frame
/// after a pause crawls out through a small window again: after 12 s idle on a
/// 300 ms DERP relay path it arrived 1.6 s late (R-026). Sending something
/// before the timeout runs out keeps the window open. Measured with the
/// research harness (`perf-research/idleexp`, gVisor, shaped link), first
/// frame after 12 s idle: 1.6 s to 0.42 s on a DERP path (srtt 630 ms, 2 of 3
/// runs; 0.97 s in one), 0.59 s to 0.22 s at srtt 240 ms. On a LAN it gains
/// nothing, so below 20 ms smoothed round trip nothing is sent.
///
/// The interval follows the path: 0.8 x the retransmission timeout, estimated
/// as RFC 6298 does (srtt + 4 x rttvar, at least 200 ms) from the receiver's
/// video receipts, and kept between 100 ms and 1 s. A fixed 1 s does not help
/// a 300 ms path (its timeout is shorter); a fixed 100 ms costs about three
/// times as many wake-ups there.
///
/// Pure scheduling: the sender owns the timer, the route check and the send.
struct RemoteKeepWarm: Equatable, Sendable {
    /// The share of the retransmission timeout to wait between messages.
    static let timeoutFraction = 0.8
    /// RFC 6298's lower bound on the retransmission timeout, as the node uses.
    static let minimumTimeout: TimeInterval = 0.2
    /// The shortest and longest wait between messages.
    static let intervalRange: ClosedRange<TimeInterval> = 0.1...1.0
    /// Below this smoothed round trip the path is local: nothing is sent.
    static let minimumSmoothedRoundTrip: TimeInterval = 0.02

    /// RFC 6298 smoothed round trip; nil before the first sample.
    private(set) var smoothedRoundTrip: TimeInterval?
    private(set) var roundTripVariation: TimeInterval = 0
    /// When the last keep-warm message went out.
    private(set) var lastSentAt: TimeInterval?

    enum Step: Equatable {
        /// Send one message now, and look again at `next`.
        case send(next: TimeInterval)
        /// Something was written recently: look again at `until`.
        case wait(until: TimeInterval)
        /// No round trip that needs it: nothing to do until one is learned.
        /// There is no time limit: a keep-warm that stops before the screen
        /// changes leaves the next frame slower than none at all.
        case stop
    }

    /// One receipt round trip (seconds), RFC 6298 section 2.
    mutating func noteRoundTrip(_ sample: TimeInterval) {
        guard sample.isFinite, sample >= 0 else { return }
        guard let smoothed = smoothedRoundTrip else {
            smoothedRoundTrip = sample
            roundTripVariation = sample / 2
            return
        }
        roundTripVariation = 0.75 * roundTripVariation + 0.25 * abs(smoothed - sample)
        smoothedRoundTrip = 0.875 * smoothed + 0.125 * sample
    }

    /// The wait between messages, or nil when nothing should be sent: no
    /// round trip known yet, or a local path.
    var interval: TimeInterval? {
        guard let smoothed = smoothedRoundTrip, smoothed >= Self.minimumSmoothedRoundTrip else { return nil }
        let timeout = max(smoothed + 4 * roundTripVariation, Self.minimumTimeout)
        return min(max(Self.timeoutFraction * timeout, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
    }

    /// When the next message is due: one interval after the connection's
    /// last write, its own messages included. `lastWrite` is the last write
    /// other than a keep-warm message (a frame, sound, a ping, the cursor).
    /// nil when nothing should be sent.
    func nextDue(lastWrite: TimeInterval) -> TimeInterval? {
        guard let interval else { return nil }
        return max(lastWrite, lastSentAt ?? lastWrite) + interval
    }

    /// The timer fired at `now`; `lastWrite` as for `nextDue`.
    mutating func step(now: TimeInterval, lastWrite: TimeInterval) -> Step {
        guard let interval, let due = nextDue(lastWrite: lastWrite) else { return .stop }
        guard now >= due else { return .wait(until: due) }
        lastSentAt = now
        return .send(next: now + interval)
    }

    /// A new connection: its path, and so its round trip, may differ.
    mutating func reset() {
        smoothedRoundTrip = nil
        roundTripVariation = 0
        lastSentAt = nil
    }
}
