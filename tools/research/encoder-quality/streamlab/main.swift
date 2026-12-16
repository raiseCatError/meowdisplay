// streamlab: device-free experiments on the sender's encode admission, with real VideoToolbox
// encodes of the encoder bench's desktop scenes (../EncoderQualityBench.swift, compiled with
// -D LIBRARY) and the production encoder settings.
//
// Each stream emulates MacSender on its own serial queue:
// - a captured frame is encoded only while fewer than CAP encodes are in flight (Latency 1,
//   Balanced 2, Smoothness 3: StreamingPriorityPolicy); otherwise the newest frame is held and offered
//   again at max(last admission + interval, now) + interval, as `FrameAdmission.encoderBusy` does;
// - with --link-kbps, a send counts as pending until a serialized link has carried it; at 3 pending
//   sends a captured frame is dropped and the newest pixels are replayed when the link frees
//   (`replayLastFrameAfterDrop`). Without it, delivery is the encoder's output.
// - with --refine 1, Mac/IdleRefinement.swift from research/idle-refinement runs as MacSender runs it:
//   armed on every capture, deferred while the pipeline is backed up.
//
//   streamlab contention --stream WxH@FPS:SCENE:BITRATE ... [--cap N] [--seconds S]
//       every stream alone, then all together
// --queue-depth N: like SCStreamConfiguration.queueDepth (MacSender: 8): a capture is skipped while N
//   delivered frames still wait on the sender's queue. 0 (default): unbounded.
// --quiet MS, --repeats N: IdleRefinement's quiet period and repeat count (default 150, 8).
// --policy LIST (comma-separated experiments, default none): liveslot, guard, completion, refinethread, linkidle,
//   stale; see SenderLab.
// --link-kbps K (contention too: each stream its own link), --link-loss PCT, --loss-stall-ms MS: see linkLoss.
//
//   streamlab refine --pattern type:GAP_MS | burst:MOTION_MS:STILL_MS [--refine 0|1] [--cap N]
//       [--size WxH] [--bitrate B] [--link-kbps K] [--seconds S] [--quality 0|1]
//
// Common: --code FILE --doc FILE (scene text), --label NAME. Prints one RESULT line per stream.

import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
import os

func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
func pct(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
}
func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

// MARK: - Arguments

var policies: Set<String> = []
var refineQuietMs: Double?, refineRepeats: Int?
let traceOn = ProcessInfo.processInfo.environment["STREAMLAB_TRACE"] == "1"
var queueDepth = 0
/// --link-loss PCT: each send is lost with this probability, and TCP's retransmission stalls the whole link
/// (head-of-line) for --loss-stall-ms (default 200, the minimum retransmission timeout). Seeded per stream.
var linkLoss = 0.0, lossStallMs = 200.0
var mode = "", streamSpecs: [String] = [], cap = 2, seconds = 10.0, pattern = "type:180", refineOn = false
var size = (2560, 1600), bitrate = 18_000_000, linkKbps = 0.0, label = "run", codeFile = "", docFile = "", wantQuality = false
do {
    let a = CommandLine.arguments
    mode = a.count > 1 ? a[1] : ""
    var i = 2
    func next() -> String { i += 1; return a[i] }
    while i < a.count {
        switch a[i] {
        case "--stream": streamSpecs.append(next())
        case "--cap": cap = Int(next())!
        case "--queue-depth": queueDepth = Int(next())!
        case "--link-loss": linkLoss = Double(next())!
        case "--loss-stall-ms": lossStallMs = Double(next())!
        case "--seconds": seconds = Double(next())!
        case "--pattern": pattern = next()
        case "--refine": refineOn = next() == "1"
        case "--size": let p = next().split(separator: "x"); size = (Int(p[0])!, Int(p[1])!)
        case "--bitrate": bitrate = Int(next())!
        case "--link-kbps": linkKbps = Double(next())!
        case "--label": label = next()
        case "--code": codeFile = next()
        case "--doc": docFile = next()
        case "--quiet": refineQuietMs = Double(next())!
        case "--repeats": refineRepeats = Int(next())!
        case "--policy": policies = Set(next().split(separator: ",").map(String.init))
        case "--quality": wantQuality = next() == "1"
        default: fatalError("unknown option \(a[i])")
        }
        i += 1
    }
}
let codeText = (try? String(contentsOfFile: codeFile, encoding: .utf8)) ?? "let x = 1"
let docText = (try? String(contentsOfFile: docFile, encoding: .utf8)) ?? "# Doc"

// MARK: - Frames

/// Renders frames 0..<count of a scene, converted to the sender's 420v.
func renderFrames(_ desk: Desktop, scene: String, count: Int) -> [CVPixelBuffer] {
    let srcPool = makePool(desk.w, desk.h, kCVPixelFormatType_32BGRA)
    let inPool = makePool(desk.w, desk.h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    let xfer = transferSession()
    return (0 ..< count).map { t in
        let src = buffer(srcPool)
        withContext(src) { desk.render(scene, t, into: $0) }
        let out = buffer(inPool)
        VTPixelTransferSessionTransferImage(xfer, from: src, to: out)
        return out
    }
}

// MARK: - One sender

final class SenderLab: @unchecked Sendable {
    struct Out {
        var origin: String, index: Int, captured: Double, submitted: Double, encoded: Double
        var delivered = Double.nan, bytes = 0, dropped = false, afterStill = false
        var sample: CMSampleBuffer?
    }

    let name: String, q: DispatchQueue, enc: VTCompressionSession, cap: Int, interval: Double, linkBps: Double
    let keepSamples: Bool
    /// In flight at the encoder: decremented in the encoder's callback under a lock, as
    /// MacSenderPipelineState does, never by a hop back onto `q`.
    let inFlight = OSAllocatedUnfairLock(initialState: 0)
    var pendingEncodes: Int { inFlight.withLock { $0 } }
    var pendingSends = 0, linkFreeAt = 0.0, lastAdmit = -1.0, lastCapture = -1.0
    var lossStalls = 0, lossState: UInt64 = 0x9E3779B97F4A7C15
    /// Refine encodes in flight (a subset of `inFlight`), for the policies below.
    let refineInFlight = OSAllocatedUnfairLock(initialState: 0)
    /// Live captures that found a refine encode still in flight.
    var collisions = 0
    /// How long each captured frame waited for the sender's queue (ms).
    var queueDelays: [Double] = []
    /// Exponential mean of live encode times, for the headroom guard.
    var liveEncodeMean = 0.0
    var held: (pb: CVPixelBuffer, index: Int, captured: Double)?
    var heldTimer: DispatchSourceTimer?
    var last: (pb: CVPixelBuffer, index: Int, captured: Double)?
    var netDropped: (index: Int, captured: Double)?
    var refinement: IdleRefinement?
    var refineTimer: DispatchSourceTimer?
    /// `refinethread`: refine encodes are submitted from this queue, so a blocking encode call never
    /// holds the capture queue (the encoder session itself is still shared).
    let rq = DispatchQueue(label: "sender.refine")
    var outs: [Out] = []
    var captures = 0, holds = 0, netDrops = 0, refineDeferrals = 0
    /// Captures the driver skipped because `--queue-depth` frames were still waiting (SCK would drop them).
    let skipped = OSAllocatedUnfairLock(initialState: 0)
    var stillCapture = false
    var firstKey = true

    init(name: String, w: Int, h: Int, fps: Int, bitrate: Int, cap: Int, linkKbps: Double, refine: Bool, keepSamples: Bool) {
        self.name = name
        q = DispatchQueue(label: "sender.\(name)")
        var o = Options([""])
        o.width = w; o.height = h; o.fps = fps; o.bitrate = bitrate; o.label = name
        enc = makeEncoder(o, w, h)
        self.cap = cap
        interval = 1.0 / Double(fps)
        linkBps = linkKbps * 1000
        self.keepSamples = keepSamples
        if refine {
            var r = IdleRefinement()
            if let q = refineQuietMs { r.quietPeriod = q / 1000 }
            if let n = refineRepeats { r.maximumRepeats = n }
            r.interval = interval
            refinement = r
        }
    }

    private func pipelineBackedUp() -> Bool { pendingEncodes >= cap || (linkBps > 0 && pendingSends >= 3) }

    /// Whether a live frame must wait for the encoder. `liveslot`: refine encodes never take a live
    /// frame's place: live work alone is held to the cap, with one extra slot for a refine in flight.
    private func liveBlocked() -> Bool {
        guard policies.contains("liveslot") else { return pendingEncodes >= cap }
        let refining = refineInFlight.withLock { $0 }
        return pendingEncodes - refining >= cap || pendingEncodes >= cap + 1
    }

    /// Whether a refine may start now. `liveslot`: only on an idle encoder. `guard`: only with
    /// headroom: live encodes average under half a frame interval and the link holds nothing.
    private func refineBlocked(now: Double) -> Bool {
        if pipelineBackedUp() { return true }
        if policies.contains("liveslot") && pendingEncodes > 0 { return true }
        // `linkidle`: never queue a refine behind bytes still on the link (MacSender knows its pending sends).
        if policies.contains("linkidle") && (pendingSends > 0 || (linkBps > 0 && linkFreeAt > now)) { return true }
        if policies.contains("guard") {
            if liveEncodeMean > interval / 2 { return true }
            if linkBps > 0 && linkFreeAt > now { return true }
        }
        return false
    }

    /// `q` only: ScreenCaptureKit delivered a changed frame.
    ///
    /// `at` is when the frame was captured: the sender's queue may take it later, when an encode call
    /// that blocks the queue returns. Latency is measured from `at`.
    func capture(_ pb: CVPixelBuffer, index: Int, at: Double) {
        let now = at
        captures += 1
        queueDelays.append((uptime() - at) * 1000)
        let afterStill = lastCapture >= 0 && now - lastCapture >= 0.15
        lastCapture = now
        last = (pb, index, now)
        stillCapture = afterStill
        if refineInFlight.withLock({ $0 }) > 0 { collisions += 1 }
        if traceOn {
            let r = outs.last(where: { $0.origin == "refine" })
            log(String(format: "capture %.1f ms after previous; last refine submitted %.1f ms ago, encoded in %.1f ms; in flight %d",
                       (now - (outs.last(where: { $0.origin == "live" })?.captured ?? now)) * 1000,
                       r.map { (now - $0.submitted) * 1000 } ?? -1, r.map { ($0.encoded - $0.submitted) * 1000 } ?? -1, pendingEncodes))
        }
        if linkBps > 0 && pendingSends >= 3 {
            netDrops += 1
            netDropped = (index, now)
        } else if liveBlocked() {
            holds += 1
            let first = held == nil
            held = (pb, index, now)
            if first || heldTimer == nil { scheduleRetry(now: now) }
        } else if policies.contains("stale") && uptime() - at > 2 * interval {
            // `stale`: an encode that blocks the queue has left this frame waiting for more than two
            // frame intervals, so newer frames are probably queued behind it. Hold it (a newer frame
            // replaces it) and offer the held frame again as soon as the queue has drained, so the
            // last frame before the screen goes still is never lost.
            holds += 1
            held = (pb, index, now)
            if heldTimer == nil { scheduleRetryAt(uptime()) }
        } else {
            cancelHeld()
            submit(pb, origin: "live", index: index, captured: now, afterStill: afterStill)
        }
        if refinement != nil { arm(now: uptime()) }   // MacSender arms when its queue takes the frame
    }

    private func scheduleRetry(now: Double) {
        let at = max(lastAdmit + interval, now) + interval
        heldTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + max(at - now, 0), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.retryHeld() }
        t.resume()
        heldTimer = t
    }

    private func scheduleRetryAt(_ at: Double) {
        heldTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + max(at - uptime(), 0), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.retryHeld() }
        t.resume()
        heldTimer = t
    }

    private func cancelHeld() {
        held = nil
        heldTimer?.cancel()
        heldTimer = nil
    }

    private func retryHeld() {
        heldTimer = nil
        guard let h = held else { return }
        if liveBlocked() {
            scheduleRetry(now: uptime())
            return
        }
        held = nil
        submit(h.pb, origin: "live", index: h.index, captured: h.captured, afterStill: stillCapture)
    }

    private func arm(now: Double) {
        guard var r = refinement else { return }
        schedule(refineAt: r.frameCaptured(at: now))
        refinement = r
    }

    private func schedule(refineAt at: Double) {
        let now = uptime()
        if refineTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: q)
            t.setEventHandler { [weak self] in self?.refineFired() }
            t.resume()
            refineTimer = t
        }
        refineTimer!.schedule(deadline: .now() + max(at - now, 0), leeway: .milliseconds(2))
    }

    private func refineFired() {
        guard var r = refinement, let last else { return }
        let now = uptime()
        if traceOn { log(String(format: "refine timer %.1f ms after capture, in flight %d", (now - last.captured) * 1000, pendingEncodes)) }
        defer { refinement = r }
        if refineBlocked(now: now) {
            refineDeferrals += 1
            if let due = r.deferred(at: now) { schedule(refineAt: due) }
            return
        }
        switch r.fire(at: now) {
        case .idle: return
        case .wait(let until): schedule(refineAt: until)
        case .encode(let next):
            if policies.contains("refinethread") {
                let pb = last.pb, index = last.index
                rq.async { [self] in submit(pb, origin: "refine", index: index, captured: now, afterStill: false) }
            } else {
                submit(last.pb, origin: "refine", index: last.index, captured: now, afterStill: false)
            }
            if let next { schedule(refineAt: next) }
        }
    }

    private func submit(_ pb: CVPixelBuffer, origin: String, index: Int, captured: Double, afterStill: Bool) {
        inFlight.withLock { $0 += 1 }
        let isRefine = origin == "refine"
        if isRefine { refineInFlight.withLock { $0 += 1 } }
        let sub = uptime()
        // MacSender's refinement and drop replay call encode() directly: only live admissions move
        // the rate limiter that times a held frame's retry.
        if !isRefine { lastAdmit = sub }
        // Only live frames touch `firstKey`: a refine may be submitted from `rq`, and never comes first.
        let props: CFDictionary? = !isRefine && firstKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        if !isRefine { firstKey = false }
        let pts = CMTime(seconds: sub, preferredTimescale: 1_000_000)
        defer { if traceOn { log(String(format: "%@ EncodeFrame call returned after %.1f ms", origin, (uptime() - sub) * 1000)) } }
        VTCompressionSessionEncodeFrame(enc, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: props, infoFlagsOut: nil) { [self] status, flags, sample in
            let done = uptime()
            inFlight.withLock { $0 -= 1 }
            if isRefine { refineInFlight.withLock { $0 -= 1 } }
            q.async { [self] in
                if !isRefine {
                    let e = done - sub
                    liveEncodeMean = liveEncodeMean == 0 ? e : liveEncodeMean * 0.8 + e * 0.2
                }
                // `completion`: a held frame is offered again as soon as the encoder has room, not on
                // the hold timer (still no sooner than the rate limit allows).
                if policies.contains("completion"), held != nil, !liveBlocked() {
                    let due = lastAdmit + interval * 0.95
                    if uptime() >= due { retryHeld() } else { scheduleRetryAt(due) }
                }
                var o = Out(origin: origin, index: index, captured: captured, submitted: sub, encoded: done)
                o.afterStill = afterStill
                guard status == noErr, let sample, !flags.contains(.frameDropped) else {
                    o.dropped = true
                    outs.append(o)
                    return
                }
                o.bytes = CMSampleBufferGetTotalSampleSize(sample)
                if keepSamples { o.sample = sample }
                let slot = outs.count
                outs.append(o)
                guard linkBps > 0 else { outs[slot].delivered = done; return }
                pendingSends += 1
                var start = max(linkFreeAt, done)
                if linkLoss > 0 {
                    // SplitMix64, seeded from the stream's name: the same losses on every run.
                    if lossState == 0x9E3779B97F4A7C15 { lossState &+= name.utf8.reduce(0) { $0 &* 31 &+ UInt64($1) } }
                    lossState &+= 0x9E3779B97F4A7C15
                    var z = lossState
                    z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; z ^= z >> 31
                    if Double(z >> 11) / Double(1 << 53) < linkLoss / 100 { start += lossStallMs / 1000; lossStalls += 1 }
                }
                let finish = start + Double(o.bytes) * 8 / linkBps
                linkFreeAt = finish
                q.asyncAfter(deadline: .now() + max(finish - uptime(), 0)) { [self] in
                    pendingSends -= 1
                    outs[slot].delivered = finish
                    // The drop replay: the newest pixels go out once the send queue has room.
                    if let d = netDropped, pendingSends < 3, pendingEncodes < cap, let l = last {
                        netDropped = nil
                        submit(l.pb, origin: "live", index: l.index, captured: d.captured, afterStill: false)
                    }
                }
            }
        }
    }

    func finish() {
        q.sync {
            refineTimer?.cancel(); heldTimer?.cancel()
            refinement?.reset()
        }
        VTCompressionSessionCompleteFrames(enc, untilPresentationTimeStamp: .invalid)
        Thread.sleep(forTimeInterval: 0.5)   // let pending link completions land
        q.sync {}
    }

    func summary(seconds: Double) -> String {
        q.sync {
            let live = outs.filter { $0.origin == "live" && !$0.dropped }
            let deliveredAt = live.map(\.delivered).filter { !$0.isNaN }.sorted()
            let maxGap = zip(deliveredAt.dropFirst(), deliveredAt).map { ($0 - $1) * 1000 }.max() ?? .nan
            let refine = outs.filter { $0.origin == "refine" && !$0.dropped }
            let total = live.map { ($0.delivered - $0.captured) * 1000 }.filter { !$0.isNaN }
            let wait = live.map { ($0.submitted - $0.captured) * 1000 }
            let encMs = outs.filter { !$0.dropped }.map { ($0.encoded - $0.submitted) * 1000 }
            let still = live.filter(\.afterStill).map { ($0.delivered - $0.captured) * 1000 }.filter { !$0.isNaN }
            let encDrops = outs.filter(\.dropped).count
            let liveKB = Double(live.reduce(0) { $0 + $1.bytes }) / 1024, refKB = Double(refine.reduce(0) { $0 + $1.bytes }) / 1024
            return String(format: "%@ captured=%d skipped=%d live=%d (%.1f fps) held=%d netDrops=%d encDrops=%d refine=%d (%.0f KB, deferred %d) collisions=%d liveKB=%.0f | "
                          + "capture->delivered p50 %.1f p95 %.1f max %.1f ms; admission wait p95 %.1f max %.1f; encode p50 %.1f p95 %.1f; "
                          + "first frame after stillness (n=%d) p50 %.1f p95 %.1f max %.1f ms; queue wait p95 %.1f max %.1f; "
                          + "longest gap between delivered frames %.0f ms; loss stalls %d",
                          name, captures, skipped.withLock { $0 }, live.count, Double(live.count) / seconds, holds, netDrops, encDrops, refine.count, refKB,
                          refineDeferrals, collisions, liveKB, pct(total, 0.5), pct(total, 0.95), total.max() ?? .nan, pct(wait, 0.95),
                          wait.max() ?? .nan, pct(encMs, 0.5), pct(encMs, 0.95), still.count, pct(still, 0.5), pct(still, 0.95),
                          still.max() ?? .nan, pct(queueDelays, 0.95), queueDelays.max() ?? .nan, maxGap, lossStalls)
        }
    }
}

/// Feeds frames to a sender at its capture times, on a timer queue.
/// Captures are delivered from one thread that waits for each absolute deadline (mach_wait_until),
/// so the system cannot coalesce them into bursts as it may with many pending asyncAfter timers.
func drive(_ s: SenderLab, frames: [CVPixelBuffer], times: [Double], indexes: [Int], start: Double) {
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    // Frames delivered to the sender's queue and not yet taken (ScreenCaptureKit's surfaces in use).
    let waiting = OSAllocatedUnfairLock(initialState: 0)
    let t = Thread {
        for (k, at) in times.enumerated() {
            let ns = (start + at) * 1e9
            mach_wait_until(UInt64(ns) * UInt64(tb.denom) / UInt64(tb.numer))
            let pb = frames[k % frames.count]
            let at = start + times[k]
            if queueDepth > 0 {
                let full = waiting.withLock { n -> Bool in
                    if n >= queueDepth { return true }
                    n += 1
                    return false
                }
                if full { s.skipped.withLock { $0 += 1 }; continue }
            }
            s.q.async {
                if queueDepth > 0 { waiting.withLock { $0 -= 1 } }
                s.capture(pb, index: indexes[k], at: at)
            }
        }
    }
    t.qualityOfService = .userInteractive
    t.start()
}

// MARK: - Modes

switch mode {
case "contention":
    struct Spec { var w: Int, h: Int, fps: Int, scene: String, bitrate: Int }
    let specs = streamSpecs.map { spec -> Spec in
        let p = spec.split(separator: ":"), dims = p[0].split(separator: "@"), wh = dims[0].split(separator: "x")
        return Spec(w: Int(wh[0])!, h: Int(wh[1])!, fps: Int(dims[1])!, scene: String(p[1]), bitrate: Int(p[2])!)
    }
    let frameSets = specs.map { renderFrames(Desktop(w: $0.w, h: $0.h, code: codeText, doc: docText), scene: $0.scene, count: 16) }
    func runSet(_ which: [Int], tag: String) {
        let senders = which.map { k -> SenderLab in
            let sp = specs[k]
            return SenderLab(name: "\(tag)#\(k) \(sp.w)x\(sp.h)@\(sp.fps) \(sp.scene)", w: sp.w, h: sp.h, fps: sp.fps,
                             bitrate: sp.bitrate, cap: cap, linkKbps: linkKbps, refine: false, keepSamples: false)
        }
        let start = uptime() + 0.3
        for (j, k) in which.enumerated() {
            let n = Int(seconds * Double(specs[k].fps))
            let times = (0 ..< n).map { Double($0) / Double(specs[k].fps) }
            drive(senders[j], frames: frameSets[k], times: times, indexes: Array(0 ..< n), start: start)
        }
        Thread.sleep(forTimeInterval: seconds + 0.6)
        for s in senders { s.finish(); print("RESULT \(label) cap=\(cap) \(s.summary(seconds: seconds))") }
    }
    for k in specs.indices { runSet([k], tag: "alone") }
    if specs.count > 1 { runSet(Array(specs.indices), tag: "together") }

case "refine":
    let desk = Desktop(w: size.0, h: size.1, code: codeText, doc: docText)
    let p = pattern.split(separator: ":").map(String.init)
    var times: [Double] = [], scene = "type"
    if p[0] == "type" {
        // A keystroke every GAP ms, with a little deterministic variation (±20 %), after a 1 s settle.
        let gap = Double(p[1])! / 1000
        var rng = SplitMix(s: 7), t = 1.0
        while t < seconds { times.append(t); t += gap * (0.8 + 0.4 * rng.unit()) }
    } else {
        // Scrolling at 60 fps for MOTION ms, then still for STILL ms, repeated.
        scene = "scroll"
        let motion = Double(p[1])! / 1000, still = Double(p[2])! / 1000
        var t = 1.0
        while t < seconds {
            var m = 0.0
            while m < motion { times.append(t + m); m += 1.0 / 60 }
            t += motion + still
        }
    }
    let frames = renderFrames(desk, scene: scene, count: times.count + 1)
    // Frame 0 is shown first (the connect keyframe); the pattern's frames follow.
    let s = SenderLab(name: "\(pattern) refine=\(refineOn ? 1 : 0)", w: size.0, h: size.1, fps: 60, bitrate: bitrate, cap: cap,
                      linkKbps: linkKbps, refine: refineOn, keepSamples: wantQuality)
    let start = uptime() + 0.2
    drive(s, frames: frames, times: [0] + times, indexes: Array(0 ... times.count), start: start)
    Thread.sleep(forTimeInterval: seconds + 1.5)
    s.finish()
    print("RESULT \(label) cap=\(cap) \(size.0)x\(size.1) \(bitrate / 1_000_000)M link=\(Int(linkKbps))kbps \(s.summary(seconds: seconds))")
    if wantQuality {
        // Decode everything in output order; score each live frame against its source.
        let all = s.q.sync { s.outs.filter { !$0.dropped && $0.sample != nil } }
        var dec: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: CMSampleBufferGetFormatDescription(all[0].sample!)!,
                                     decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &dec)
        let refPool = makePool(size.0, size.1, kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange), xfer = transferSession()
        let ref = buffer(refPool), shown = buffer(refPool)
        var edge: [Double] = [], edgeAfterStill: [Double] = []
        for o in all {
            var decoded: CVPixelBuffer?
            VTDecompressionSessionDecodeFrame(dec!, sampleBuffer: o.sample!, flags: [], infoFlagsOut: nil) { st, _, img, _, _ in
                if st == noErr { decoded = img }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(dec!)
            guard o.origin == "live", let decoded else { continue }
            VTPixelTransferSessionTransferImage(xfer, from: frames[o.index], to: ref)
            VTPixelTransferSessionTransferImage(xfer, from: decoded, to: shown)
            let q = measure(ref: ref, out: shown).edgePsnrY
            edge.append(q)
            if o.afterStill { edgeAfterStill.append(q) }
        }
        // The picture left on screen at the end: the last decode of the last frame (refined or not).
        print(String(format: "QUALITY %@ cap=%d %dM refine=%d live edge-Y mean %.2f dB (after stillness %.2f, n=%d)", label, cap,
                     bitrate / 1_000_000, refineOn ? 1 : 0, edge.reduce(0, +) / Double(max(edge.count, 1)),
                     edgeAfterStill.reduce(0, +) / Double(max(edgeAfterStill.count, 1)), edgeAfterStill.count))
    }

default:
    fatalError("mode: contention | refine")
}
