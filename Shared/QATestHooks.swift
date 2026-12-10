#if DEBUG
import Foundation

// Debug-only test hooks for device QA (`tools/device-qa`, docs/testing/device-qa.md). Each is off
// unless its launch-environment variable is set, so a normal Debug launch is unchanged, and none
// exists in Release. They impair or withhold; they never grant anything.

/// A deterministic network shaper on the integrated Tailscale node's bridge (`TailnetFDRelay`):
/// only MeowDisplay's own built-in-Tailscale connections in this process pass through it, so Xcode,
/// `devicectl` and every other app keep the real network. Set with `MEOW_QA_SHAPE`, for example
/// `rate=8000;delay=30;jitter=5;queue=6144;steps=20@20000,10@4000,30@20000;stalls=40+8`:
///
/// - `rate`: kbit/s for this device's outgoing bytes (0 or absent: unpaced).
/// - `steps`: `seconds@kbps,…` replace `rate` in turn from the first shaped byte; the last holds.
/// - `delay`, `jitter`: one-way milliseconds added in both directions (jitter is uniform 0…jitter
///   from a fixed seed and never reorders bytes).
/// - `queue`: KiB the shaper buffers before it pushes back on the app (default 6144, the depth of
///   the node's own send buffer that hid the delay in #388: a deep, invisible buffer).
/// - `stalls`: `start+duration,…` seconds in which nothing moves either way, an outage that keeps
///   the connection open.
///
/// It is a bottleneck on a reliable byte stream: it can delay, pace and stall, but it never drops
/// or reorders bytes, so "loss" can only be modelled as the stalls a loss would cause.
struct QAShapeConfig: Equatable, Sendable {
    struct Step: Equatable, Sendable { var seconds: Double; var kbps: Double }
    struct Stall: Equatable, Sendable { var start: Double; var duration: Double }

    var kbps: Double?
    var steps: [Step] = []
    var delayMs: Double = 0
    var jitterMs: Double = 0
    var queueBytes = 6144 * 1024
    var stalls: [Stall] = []

    static let environmentKey = "MEOW_QA_SHAPE"
    static let fromEnvironment: QAShapeConfig? = ProcessInfo.processInfo.environment[environmentKey].flatMap(parse)

    /// nil for anything malformed: a typo must not silently run an unshaped test.
    static func parse(_ raw: String) -> QAShapeConfig? {
        var config = QAShapeConfig()
        for part in raw.split(separator: ";") where !part.trimmingCharacters(in: .whitespaces).isEmpty {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { return nil }
            switch kv[0] {
            case "rate":
                guard let v = Double(kv[1]), v >= 0 else { return nil }
                config.kbps = v > 0 ? v : nil
            case "delay":
                guard let v = Double(kv[1]), v >= 0 else { return nil }
                config.delayMs = v
            case "jitter":
                guard let v = Double(kv[1]), v >= 0 else { return nil }
                config.jitterMs = v
            case "queue":
                guard let v = Int(kv[1]), v > 0 else { return nil }
                config.queueBytes = v * 1024
            case "steps":
                for item in kv[1].split(separator: ",") {
                    let pair = item.split(separator: "@")
                    guard pair.count == 2, let s = Double(pair[0]), let k = Double(pair[1]), s > 0, k >= 0 else { return nil }
                    config.steps.append(Step(seconds: s, kbps: k))
                }
            case "stalls":
                for item in kv[1].split(separator: ",") {
                    let pair = item.split(separator: "+")
                    guard pair.count == 2, let s = Double(pair[0]), let d = Double(pair[1]), s >= 0, d > 0 else { return nil }
                    config.stalls.append(Stall(start: s, duration: d))
                }
            default:
                return nil
            }
        }
        return config
    }

    func isStalled(at t: Double) -> Bool {
        stalls.contains { t >= $0.start && t < $0.start + $0.duration }
    }

    /// Outgoing bytes per second at `t` seconds after the first shaped byte: nil unpaced, 0 stalled.
    func outgoingBytesPerSecond(at t: Double) -> Double? {
        if isStalled(at: t) { return 0 }
        var kbps = self.kbps
        if !steps.isEmpty {
            var end = 0.0
            kbps = steps.last?.kbps
            for step in steps {
                end += step.seconds
                if t < end { kbps = step.kbps; break }
            }
        }
        guard let kbps else { return nil }
        if kbps == 0 { return steps.isEmpty ? nil : 0 }   // a 0 step is an outage; rate=0 means unpaced
        return kbps * 1000 / 8
    }
}

/// One direction of a shaped relay: the calling thread reads `source` into a bounded queue, a
/// writer thread releases it to `destination` after the delay, at the scheduled rate.
final class QAShapedPipe: @unchecked Sendable {
    private struct Chunk { var bytes: [UInt8]; var offset: Int; var release: Double }

    private static let clockLock = NSLock()
    nonisolated(unsafe) private static var origin: Double?

    /// Seconds since the first shaped byte in this process (the schedule's zero).
    static func elapsed(now: Double) -> Double {
        clockLock.lock(); defer { clockLock.unlock() }
        if origin == nil { origin = now }
        return now - (origin ?? now)
    }

    private let config: QAShapeConfig
    private let outgoing: Bool
    private let condition = NSCondition()
    private var queue: [Chunk] = []
    private var queued = 0
    private var lastRelease = 0.0
    private var readerDone = false
    private var stopped = false
    private var seed: UInt64

    init(config: QAShapeConfig, outgoing: Bool) {
        self.config = config
        self.outgoing = outgoing
        self.seed = outgoing ? 0x9E37_79B9_7F4A_7C15 : 0xD1B5_4A32_D192_ED03
    }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func jitter() -> Double {
        guard config.jitterMs > 0 else { return 0 }
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 11) / Double(1 << 53) * config.jitterMs / 1000
    }

    /// Returns when both ends are done (end of stream, or a write failed).
    func run(source: Int32, destination: Int32) {
        let finished = DispatchSemaphore(value: 0)
        let writer = Thread { [self] in
            write(to: destination)
            finished.signal()
        }
        writer.name = "QAShapedPipe.write"
        writer.start()
        read(from: source)
        finished.wait()
    }

    private func read(from source: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(source, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            condition.lock()
            guard count > 0, !stopped else {
                readerDone = true
                condition.broadcast()
                condition.unlock()
                return
            }
            while queued >= config.queueBytes, !stopped { condition.wait(until: Date().addingTimeInterval(0.05)) }
            if stopped { readerDone = true; condition.unlock(); return }
            let release = max(Self.now() + config.delayMs / 1000 + jitter(), lastRelease)
            lastRelease = release
            queue.append(Chunk(bytes: Array(buffer[0..<count]), offset: 0, release: release))
            queued += count
            condition.broadcast()
            condition.unlock()
        }
    }

    private func write(to destination: Int32) {
        var tokens = 0.0
        var refilled = Self.now()
        var lastReport = refilled
        var sentSinceReport = 0
        while true {
            condition.lock()
            while queue.isEmpty, !readerDone, !stopped { condition.wait(until: Date().addingTimeInterval(0.05)) }
            guard var head = queue.first, !stopped else { condition.unlock(); return }
            condition.unlock()

            let now = Self.now()
            let t = Self.elapsed(now: now)
            if now - lastReport >= 1 {
                Log.info("qaShaper: \(outgoing ? "out" : "in") t=\(Int(t))s queuedKB=\(queuedSnapshot() / 1024)"
                    + " sentKBps=\(Int(Double(sentSinceReport) / 1024 / (now - lastReport)))")
                lastReport = now
                sentSinceReport = 0
            }
            if head.release > now { Thread.sleep(forTimeInterval: min(head.release - now, 0.005)); continue }
            if config.isStalled(at: t) { tokens = 0; refilled = now; Thread.sleep(forTimeInterval: 0.005); continue }

            var allowance = head.bytes.count - head.offset
            if outgoing, let rate = config.outgoingBytesPerSecond(at: t) {
                tokens = min(tokens + rate * (now - refilled), max(rate * 0.02, 1500))
                refilled = now
                guard tokens >= 1 else { Thread.sleep(forTimeInterval: 0.002); continue }
                allowance = min(allowance, Int(tokens))
            }
            let written = head.bytes.withUnsafeBytes { Darwin.write(destination, $0.baseAddress! + head.offset, allowance) }
            if written < 0, errno == EINTR { continue }
            guard written > 0 else {
                condition.lock(); stopped = true; condition.broadcast(); condition.unlock()
                return
            }
            tokens -= Double(written)
            sentSinceReport += written
            head.offset += written
            condition.lock()
            if head.offset >= head.bytes.count {
                queue.removeFirst()
            } else {
                queue[0] = head
            }
            queued -= written
            condition.broadcast()
            condition.unlock()
        }
    }

    private func queuedSnapshot() -> Int {
        condition.lock(); defer { condition.unlock() }
        return queued
    }
}

/// Withholds the receiver's video receipts (PROTOCOL.md 8.3) for a while, so the sender's
/// no-receipt fallback can be tested on real hardware: `MEOW_QA_RECEIPT_GAP=start+duration` in
/// seconds after the first receipt this process would send. Video itself keeps flowing.
enum QAReceiptGap {
    static let environmentKey = "MEOW_QA_RECEIPT_GAP"
    static let window: (start: Double, duration: Double)? = ProcessInfo.processInfo.environment[environmentKey].flatMap(parse)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var first: Double?
    nonisolated(unsafe) private static var announced = 0

    static func parse(_ raw: String) -> (start: Double, duration: Double)? {
        let pair = raw.split(separator: "+")
        guard pair.count == 2, let s = Double(pair[0]), let d = Double(pair[1]), s >= 0, d > 0 else { return nil }
        return (s, d)
    }

    /// True while receipts are withheld.
    static func withholds(now: Double = Double(DispatchTime.now().uptimeNanoseconds) / 1e9) -> Bool {
        guard let window else { return false }
        lock.lock(); defer { lock.unlock() }
        if first == nil { first = now }
        let t = now - (first ?? now)
        let inside = t >= window.start && t < window.start + window.duration
        if inside, announced == 0 { announced = 1; Log.info("qaReceiptGap: withholding receipts for \(window.duration)s") }
        if !inside, t >= window.start + window.duration, announced == 1 { announced = 2; Log.info("qaReceiptGap: receipts resume") }
        return inside
    }
}
#endif
