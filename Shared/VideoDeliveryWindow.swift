import Foundation

/// End-to-end video backpressure from receiver receipts.
///
/// The sender's `pendingSends` counts video frames whose `NWConnection.send` completion has not
/// fired. That completion fires once the bytes reach a local buffer: the kernel socket, or, through
/// the integrated Tailscale node, the 127.0.0.1 bridge in front of a userspace TCP stack whose send
/// buffer grows to 6 MiB on macOS. On a slow remote link, seconds of video can sit in those buffers
/// while `pendingSends` reads 0, and the picture falls seconds behind input that travels the other
/// way.
///
/// A receiver that supports it echoes each frame's `snd` stamp once the whole frame has arrived
/// (`VideoReceiptWire`). This window then holds new captures (before encode, like a net drop: the
/// reference chain stays intact) while the oldest unreceipted frame has been in flight longer than
/// the path's base round trip plus a slack chosen by Streaming Priority. Ages use the sender's own
/// monotonic clock; no clock offset between the devices is involved.
///
/// Without receipts (an older receiver) the window never holds, and the sender behaves as before.
/// Once receipts have flowed on a transport, silence never hands back to the send-completion gate:
/// an outage looks exactly like silence, and that gate would refill the hidden buffer with seconds
/// of video to replay when the link returns. A probe frame every `probeIntervalMs` lets receipts
/// resume (and the window release) as soon as the link does.
struct VideoDeliveryWindow: Sendable {
    struct Policy: Equatable, Sendable {
        /// How long a frame may take beyond the base round trip before new captures wait.
        var slackMs: Double
        /// Unreceipted frames at most, whatever their age.
        var maxOutstanding: Int
    }

    static func policy(for priority: StreamingPriority) -> Policy {
        switch priority {
        // 80, not 40: a Wi-Fi radio sleep (30-110 ms) held a fifth to a third of Latency's frames at
        // 40 for no lower age, and starved a constrained link (tools/net-lab, 2026-12-11).
        case .preferLatency: return Policy(slackMs: 80, maxOutstanding: 8)
        case .auto: return Policy(slackMs: 100, maxOutstanding: 16)
        case .preferFPS: return Policy(slackMs: 200, maxOutstanding: 30)
        }
    }

    /// While holding, one frame still goes out this often, so receipts resume after a stall.
    static let probeIntervalMs: Double = 500
    /// The base round trip is the lowest receipt delay seen over this span.
    static let baseSpanMs: Double = 10_000
    /// Frames remembered at most. Older ones are forgotten, but counted: a receipt for one still
    /// proves receipts flow, so a link already seconds behind does not keep the window off.
    static let memoryLimit = 256

    private struct Sent {
        var snd: Int64
        var sentAtMs: Double
    }

    let policy: Policy
    private var outstanding: [Sent] = []
    /// Frames forgotten past `memoryLimit` whose receipts are still due. They precede every frame
    /// in `outstanding` on the one ordered stream, so their receipts arrive first.
    private var forgotten = 0
    /// A receipt arrived on this transport: the receiver supports them, and the window is in charge.
    private var receiptsEstablished = false
    private var lastSendAtMs: Double?
    /// One minimum per second of receipts, newest last, covering `baseSpanMs`.
    private var minima: [(secondMs: Double, rttMs: Double)] = []
    private(set) var holds = 0

    init(policy: Policy) {
        self.policy = policy
    }

    /// The receiver said in its hello that it sends receipts (`VideoReceiptWire.helloKey`): the
    /// window is in charge from the first frame, so nothing piles up in a hidden buffer while the
    /// first receipt is on its way. Until then the base round trip counts as zero.
    mutating func expectReceipts() {
        receiptsEstablished = true
    }

    /// Receipts have flowed on this transport: the window is in charge until it is reset.
    func isActive(nowMs: Double) -> Bool { receiptsEstablished }

    /// The lowest receipt delay over the last `baseSpanMs`, or nil before the first receipt.
    var baseRoundTripMs: Double? { minima.lazy.map(\.rttMs).min() }

    /// The budget at capture time. Samples older than `baseSpanMs` no longer count, so a low
    /// minimum from before an idle spell (or another path) can't make the first captures look
    /// late. With none fresh, the newest sample stands in: a zero budget would stall the
    /// resumed picture for a whole round trip on a slow remote path.
    func baseRoundTripMs(at nowMs: Double) -> Double? {
        minima.lazy.filter { nowMs - $0.secondMs <= Self.baseSpanMs }.map(\.rttMs).min() ?? minima.last?.rttMs
    }

    var outstandingCount: Int { outstanding.count }

    /// Age of the oldest unreceipted frame.
    func oldestAgeMs(nowMs: Double) -> Double? {
        outstanding.first.map { nowMs - $0.sentAtMs }
    }

    mutating func noteSent(snd: Int64, nowMs: Double) {
        outstanding.append(Sent(snd: snd, sentAtMs: nowMs))
        if outstanding.count > Self.memoryLimit {
            let excess = outstanding.count - Self.memoryLimit
            outstanding.removeFirst(excess)
            forgotten += excess
        }
        lastSendAtMs = nowMs
    }

    /// The receiver has the whole frame stamped `snd`, and every frame sent before it (one ordered
    /// stream). Returns that frame's round trip, or nil for a stamp this window does not hold.
    /// A receipt for a forgotten frame has no round trip but still activates the window: the
    /// oldest remembered frame, older than the base round trip, then holds new captures.
    @discardableResult
    mutating func noteReceipt(snd: Int64, nowMs: Double) -> Double? {
        guard let index = outstanding.firstIndex(where: { $0.snd == snd }) else {
            if forgotten > 0 {
                forgotten -= 1
                receiptsEstablished = true
            }
            return nil
        }
        forgotten = 0
        let rtt = max(0, nowMs - outstanding[index].sentAtMs)
        outstanding.removeFirst(index + 1)
        receiptsEstablished = true
        let second = (nowMs / 1_000).rounded(.down) * 1_000
        if let last = minima.last, last.secondMs == second {
            minima[minima.count - 1].rttMs = min(last.rttMs, rtt)
        } else {
            minima.append((second, rtt))
        }
        minima.removeAll { nowMs - $0.secondMs > Self.baseSpanMs }
        return rtt
    }

    /// Whether a new capture should wait. Counts the hold when it says yes.
    mutating func shouldHold(nowMs: Double) -> Bool {
        guard wouldHold(nowMs: nowMs) else { return false }
        holds += 1
        return true
    }

    func wouldHold(nowMs: Double) -> Bool {
        guard isOverdue(nowMs: nowMs) else { return false }
        // A probe: receipts must be able to resume (and the window to release) after a stall.
        if let lastSendAtMs, nowMs - lastSendAtMs >= Self.probeIntervalMs { return false }
        return true
    }

    /// Delivery is behind: too many frames unreceipted, or the oldest later than the base round
    /// trip plus the slack. Unlike `wouldHold`, a probe being due does not clear it: an optional
    /// frame (Sharpen Still Screens) must not spend the probe a live frame would need.
    func isOverdue(nowMs: Double) -> Bool {
        guard isActive(nowMs: nowMs), let oldest = outstanding.first else { return false }
        return outstanding.count >= policy.maxOutstanding
            || nowMs - oldest.sentAtMs > (baseRoundTripMs(at: nowMs) ?? 0) + policy.slackMs
    }

    /// A new transport: nothing sent on the old one will be receipted.
    mutating func reset() {
        outstanding.removeAll()
        forgotten = 0
        receiptsEstablished = false
        lastSendAtMs = nil
        minima.removeAll()
    }
}

/// The receipt message and the Mac's request for it. Additive: a receiver sends receipts only once
/// a Mac's `ping` carries `vr`, and a Mac that never asks never sees one.
enum VideoReceiptWire {
    static let type = "vr"
    /// The frame's `snd` stamp, echoed as received.
    static let stampKey = "s"
    /// Carried on the Mac's `ping`: this Mac wants receipts (version).
    static let requestKey = "vr"
    /// Carried in a receiver's `hello`: it sends receipts once asked (version). A Mac that sees it
    /// asks at once and lets the window hold from the first frame; one that doesn't waits for the
    /// first receipt, as with older receivers.
    static let helloKey = "vr"
    static let version = 1

    /// Whether a receiver's hello says it sends receipts.
    static func receiverSendsReceipts(hello: [String: Any]) -> Bool {
        (hello[helloKey] as? Int ?? 0) >= version
    }

    static func message(snd: Int64) -> [String: Any] {
        [ "type": type, stampKey: snd ]
    }

    /// The stamp from a receipt, when it is one this build understands.
    static func stamp(in object: [String: Any]) -> Int64? {
        if let value = object[stampKey] as? Int64 { return value }
        if let number = object[stampKey] as? NSNumber, !CFNumberIsFloatType(number) { return number.int64Value }
        return nil
    }
}
