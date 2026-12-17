import XCTest

final class VideoDeliveryWindowTests: XCTestCase {
    private let balanced = VideoDeliveryWindow.policy(for: .auto)

    func testNeverHoldsBeforeTheFirstReceipt() {
        // An older receiver never sends receipts: the sender keeps today's behaviour.
        var window = VideoDeliveryWindow(policy: balanced)
        for frame in 0..<100 { window.noteSent(snd: Int64(frame), nowMs: Double(frame) * 16) }
        XCTAssertFalse(window.isActive(nowMs: 1_600))
        XCTAssertFalse(window.shouldHold(nowMs: 1_600))
    }

    func testHoldsWhileTheOldestFrameIsLateAndReleasesOnItsReceipt() {
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 1, nowMs: 0)
        XCTAssertEqual(window.noteReceipt(snd: 1, nowMs: 50), 50)     // base round trip 50 ms
        window.noteSent(snd: 2, nowMs: 100)
        XCTAssertFalse(window.shouldHold(nowMs: 100 + 50 + 100))      // exactly base + slack: not yet
        XCTAssertTrue(window.shouldHold(nowMs: 100 + 50 + 101))
        window.noteReceipt(snd: 2, nowMs: 260)
        XCTAssertFalse(window.shouldHold(nowMs: 261))
        XCTAssertEqual(window.holds, 1)
    }

    func testAReceiptCoversEveryEarlierFrame() {
        var window = VideoDeliveryWindow(policy: balanced)
        for stamp in 1...5 { window.noteSent(snd: Int64(stamp), nowMs: Double(stamp)) }
        window.noteReceipt(snd: 3, nowMs: 20)
        XCTAssertEqual(window.outstandingCount, 2)
        XCTAssertNil(window.noteReceipt(snd: 2, nowMs: 21), "already covered")
        XCTAssertNil(window.noteReceipt(snd: 99, nowMs: 21), "never sent on this transport")
        XCTAssertEqual(window.outstandingCount, 2)
    }

    func testDuplicateStampsAreReceiptedOneAtATime() {
        // `snd` has millisecond resolution: two frames can share one.
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 7, nowMs: 0)
        window.noteSent(snd: 7, nowMs: 1)
        window.noteReceipt(snd: 7, nowMs: 10)
        XCTAssertEqual(window.outstandingCount, 1)
        window.noteReceipt(snd: 7, nowMs: 11)
        XCTAssertEqual(window.outstandingCount, 0)
    }

    func testOutstandingCapHoldsEvenWhenFramesAreYoung() {
        let policy = VideoDeliveryWindow.policy(for: .preferLatency)
        var window = VideoDeliveryWindow(policy: policy)
        window.noteSent(snd: 0, nowMs: 0)
        window.noteReceipt(snd: 0, nowMs: 1)
        for stamp in 1...Int64(policy.maxOutstanding) { window.noteSent(snd: stamp, nowMs: 2) }
        XCTAssertTrue(window.shouldHold(nowMs: 3))
    }

    func testAProbeFrameGoesOutDuringALongHold() {
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 1, nowMs: 0)
        window.noteReceipt(snd: 1, nowMs: 10)
        window.noteSent(snd: 2, nowMs: 20)
        XCTAssertTrue(window.shouldHold(nowMs: 400))
        XCTAssertFalse(window.shouldHold(nowMs: 20 + VideoDeliveryWindow.probeIntervalMs), "probe")
        window.noteSent(snd: 3, nowMs: 520)
        XCTAssertTrue(window.shouldHold(nowMs: 600))
    }

    func testSilenceAfterReceiptsKeepsHoldingWithProbes() {
        // An outage looks like silence: handing back to the send-completion gate would refill the
        // hidden buffer. The window keeps holding, one probe every probeIntervalMs.
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 1, nowMs: 0)
        window.noteReceipt(snd: 1, nowMs: 10)
        window.noteSent(snd: 2, nowMs: 20)
        XCTAssertTrue(window.isActive(nowMs: 60_000))
        XCTAssertTrue(window.wouldHold(nowMs: 400))
        var sent = 0
        var now = 20.0
        while now < 30_000 {
            if !window.shouldHold(nowMs: now) { sent += 1; window.noteSent(snd: Int64(2 + sent), nowMs: now) }
            now += 1_000.0 / 60
        }
        // The frames before the oldest turns late (base + slack), then about two probes a second.
        XCTAssertLessThanOrEqual(sent, 70, "about two probes a second through 30 s of silence")
        XCTAssertGreaterThanOrEqual(sent, 58)
        // The link returns: the receipt for the newest probe releases the window at once.
        window.noteReceipt(snd: Int64(2 + sent), nowMs: now)
        XCTAssertEqual(window.outstandingCount, 0)
        XCTAssertFalse(window.wouldHold(nowMs: now + 1))
    }

    func testAnOlderReceiverNeverHolds() {
        var window = VideoDeliveryWindow(policy: balanced)
        for i in 0..<600 { window.noteSent(snd: Int64(i), nowMs: Double(i) * 16) }
        XCTAssertFalse(window.isActive(nowMs: 10_000))
        XCTAssertFalse(window.wouldHold(nowMs: 10_000))
    }

    func testResetForgetsTheOldTransport() {
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 1, nowMs: 0)
        window.noteReceipt(snd: 1, nowMs: 10)
        window.noteSent(snd: 2, nowMs: 20)
        window.reset()
        XCTAssertEqual(window.outstandingCount, 0)
        XCTAssertNil(window.baseRoundTripMs(at: 30))
        XCTAssertFalse(window.isActive(nowMs: 30))
    }

    func testResumingAfterIdleUsesTheNewestRoundTripNotAnExpiredMinimum() {
        var window = VideoDeliveryWindow(policy: .init(slackMs: 80, maxOutstanding: 8))
        window.noteSent(snd: 0, nowMs: 0); window.noteReceipt(snd: 0, nowMs: 40)        // 40 ms, then
        window.noteSent(snd: 1, nowMs: 2_000); window.noteReceipt(snd: 1, nowMs: 2_400) // 400 ms
        XCTAssertEqual(window.baseRoundTripMs(at: 2_400), 40)
        window.noteSent(snd: 2, nowMs: 12_100)
        // Both samples are past the span: the newest (400 ms) is the budget, not 40 ms or nothing.
        XCTAssertEqual(window.baseRoundTripMs(at: 12_100), 400)
        XCTAssertFalse(window.shouldHold(nowMs: 12_580))
        XCTAssertTrue(window.shouldHold(nowMs: 12_581))
    }

    func testBaseRoundTripIsTheRecentMinimum() {
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 1, nowMs: 0); window.noteReceipt(snd: 1, nowMs: 80)
        window.noteSent(snd: 2, nowMs: 100); window.noteReceipt(snd: 2, nowMs: 140)
        XCTAssertEqual(window.baseRoundTripMs(at: 140), 40)
        // Twelve seconds later the 40 ms sample has aged out.
        window.noteSent(snd: 3, nowMs: 12_000); window.noteReceipt(snd: 3, nowMs: 12_070)
        XCTAssertEqual(window.baseRoundTripMs(at: 12_070), 70)
    }

    /// A Wi-Fi radio sleep delays a frame's receipt by tens of milliseconds without any queue behind
    /// it: Latency rides out such a delay and still holds once a frame is really late.
    func testLatencyRidesOutARadioSleepButHoldsALateFrame() {
        var window = VideoDeliveryWindow(policy: VideoDeliveryWindow.policy(for: .preferLatency))
        window.noteSent(snd: 1, nowMs: 0)
        window.noteReceipt(snd: 1, nowMs: 7)                 // base round trip 7 ms
        window.noteSent(snd: 2, nowMs: 10)
        XCTAssertFalse(window.shouldHold(nowMs: 10 + 70), "a 70 ms radio sleep")
        window.noteSent(snd: 3, nowMs: 80)
        XCTAssertTrue(window.shouldHold(nowMs: 10 + 7 + 80 + 1), "past base + slack")
    }

    /// A receiver whose hello advertises receipts: the window holds from the first frame (base
    /// counted as zero), so nothing piles up while the first receipt is on its way.
    func testAWindowArmedByTheHelloHoldsBeforeTheFirstReceipt() {
        let latency = VideoDeliveryWindow.policy(for: .preferLatency)
        var window = VideoDeliveryWindow(policy: latency)
        window.expectReceipts()
        XCTAssertTrue(window.isActive(nowMs: 0))
        window.noteSent(snd: 1, nowMs: 0)
        XCTAssertFalse(window.shouldHold(nowMs: latency.slackMs), "young enough")
        window.noteSent(snd: 2, nowMs: latency.slackMs)
        XCTAssertTrue(window.shouldHold(nowMs: latency.slackMs + 1), "the first frame is late, no receipt yet")
        XCTAssertFalse(window.shouldHold(nowMs: latency.slackMs + VideoDeliveryWindow.probeIntervalMs), "a probe")
        window.noteReceipt(snd: 2, nowMs: 600)
        XCTAssertFalse(window.shouldHold(nowMs: 601))
        window.reset()
        XCTAssertFalse(window.isActive(nowMs: 700), "a new transport waits for its own hello")
    }

    func testTheHelloFieldAndTheEarlyRequest() throws {
        XCTAssertTrue(VideoReceiptWire.receiverSendsReceipts(hello: ["vr": 1]))
        XCTAssertTrue(VideoReceiptWire.receiverSendsReceipts(hello: ["vr": 2]))
        XCTAssertFalse(VideoReceiptWire.receiverSendsReceipts(hello: [:]), "older receivers")
        XCTAssertFalse(VideoReceiptWire.receiverSendsReceipts(hello: ["vr": 0]))
        XCTAssertFalse(VideoReceiptWire.receiverSendsReceipts(hello: ["vr": "1"]))
        for announcing in [false, true] {
            let data = Data(VideoReceiptWire.requestPing(announcingAdaptive: announcing).utf8)
            let ping = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(ping["type"] as? String, "ping")
            XCTAssertEqual(ping[VideoReceiptWire.requestKey] as? Int, VideoReceiptWire.version)
            XCTAssertEqual(AdaptiveStreamingWire.isAnnounced(inPing: ping), announcing,
                           "the early ping never withdraws the adaptive announcement")
        }
    }

    func testPrioritiesOrderTheirSlack() {
        let latency = VideoDeliveryWindow.policy(for: .preferLatency)
        let smooth = VideoDeliveryWindow.policy(for: .preferFPS)
        XCTAssertLessThan(latency.slackMs, balanced.slackMs)
        XCTAssertLessThan(balanced.slackMs, smooth.slackMs)
        XCTAssertLessThan(latency.maxOutstanding, smooth.maxOutstanding)
    }

    func testMemoryIsBounded() {
        var window = VideoDeliveryWindow(policy: balanced)
        for stamp in 0..<1_000 { window.noteSent(snd: Int64(stamp), nowMs: Double(stamp)) }
        XCTAssertEqual(window.outstandingCount, VideoDeliveryWindow.memoryLimit)
    }

    func testReceiptsForForgottenFramesStillActivateTheWindow() {
        // 120 sends/s with receipts already 3 s behind: the first receipts name frames past
        // `memoryLimit`, yet they prove the link is backed up.
        var window = VideoDeliveryWindow(policy: balanced)
        let interval = 1_000.0 / 120
        for frame in 0..<360 { window.noteSent(snd: Int64(frame), nowMs: Double(frame) * interval) }
        let now = 3_000.0
        XCTAssertNil(window.noteReceipt(snd: 0, nowMs: now), "forgotten: no round trip")
        XCTAssertTrue(window.isActive(nowMs: now))
        XCTAssertTrue(window.shouldHold(nowMs: now + 1))
        // Receipts catch up through the forgotten frames, then match remembered ones again.
        for frame in 1..<(360 - VideoDeliveryWindow.memoryLimit) { window.noteReceipt(snd: Int64(frame), nowMs: now + 2) }
        let first = Int64(360 - VideoDeliveryWindow.memoryLimit)
        XCTAssertNotNil(window.noteReceipt(snd: first, nowMs: now + 3))
        XCTAssertEqual(window.outstandingCount, VideoDeliveryWindow.memoryLimit - 1)
    }

    func testResetForgetsForgottenFrames() {
        var window = VideoDeliveryWindow(policy: balanced)
        for frame in 0..<(VideoDeliveryWindow.memoryLimit + 10) { window.noteSent(snd: Int64(frame), nowMs: 0) }
        window.reset()
        window.noteReceipt(snd: 0, nowMs: 10)
        XCTAssertFalse(window.isActive(nowMs: 10), "a stamp from the old transport")
    }

    func testReceiptWire() throws {
        let data = try JSONSerialization.data(withJSONObject: VideoReceiptWire.message(snd: 1_765_360_000_123))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, VideoReceiptWire.type)
        XCTAssertEqual(VideoReceiptWire.stamp(in: object), 1_765_360_000_123)
        XCTAssertNil(VideoReceiptWire.stamp(in: ["s": 1.5]))
        XCTAssertNil(VideoReceiptWire.stamp(in: ["s": "12"]))
        XCTAssertNil(VideoReceiptWire.stamp(in: [:]))
    }

    // MARK: - The reported failure, modelled

    /// A remote link at `rateKbps` behind a send buffer the sender can't see: send completions fire
    /// as soon as bytes reach it (as through the integrated Tailscale bridge, whose userspace TCP
    /// buffer grows to 6 MiB). 60 fps of 25 kB frames (12 Mbps) offered into 8 Mbps.
    private func simulate(window useWindow: Bool, seconds: Double = 30, rateKbps: Double = 8_000,
                          baseRoundTripMs: Double = 60, hiddenBufferBytes: Int = 6 << 20,
                          outage: Range<Double>? = nil, oldSilenceHandBackMs: Double? = nil)
        -> (lastAgeMs: Double, fps: Double, ageTwoSecondsAfterOutageMs: Double) {
        let frameBytes = 25_000
        let bytesPerMs = rateKbps / 8
        var window = VideoDeliveryWindow(policy: balanced)
        var queue: [(stamp: Int64, sentMs: Double, bytes: Int)] = []   // in the hidden buffer and on the wire
        var queuedBytes = 0
        var wireFreeAtMs = 0.0
        var arrivals: [(atMs: Double, stamp: Int64, sentMs: Double)] = []
        var receipts: [(atMs: Double, stamp: Int64)] = []
        var stamp: Int64 = 0
        var delivered = 0
        var lastAge = 0.0
        var ageAfterOutage = 0.0
        var lastReceiptMs = 0.0
        var nowMs = 0.0
        while nowMs < seconds * 1_000 {
            // An outage moves nothing; the link resumes where it stopped.
            if let outage, outage.contains(nowMs) { wireFreeAtMs = max(wireFreeAtMs, outage.upperBound) }
            // The link drains the buffer in order.
            while let head = queue.first, max(wireFreeAtMs, head.sentMs) + Double(head.bytes) / bytesPerMs <= nowMs {
                wireFreeAtMs = max(wireFreeAtMs, head.sentMs) + Double(head.bytes) / bytesPerMs
                arrivals.append((wireFreeAtMs + baseRoundTripMs / 2, head.stamp, head.sentMs))
                queuedBytes -= head.bytes
                queue.removeFirst()
            }
            while let arrival = arrivals.first, arrival.atMs <= nowMs {
                arrivals.removeFirst()
                delivered += 1
                lastAge = arrival.atMs - arrival.sentMs
                if let outage, arrival.atMs <= outage.upperBound + 2_000 { ageAfterOutage = lastAge }
                receipts.append((arrival.atMs + baseRoundTripMs / 2, arrival.stamp))
            }
            while let receipt = receipts.first, receipt.atMs <= nowMs {
                receipts.removeFirst()
                window.noteReceipt(snd: receipt.stamp, nowMs: nowMs)
                lastReceiptMs = nowMs
            }
            // A capture: the legacy gate never fires (completions are immediate) unless the hidden buffer is full.
            let legacyFull = queuedBytes + frameBytes > hiddenBufferBytes
            // The behaviour before the fix: silence handed admission back to the gate alone.
            let handedBack = oldSilenceHandBackMs.map { lastReceiptMs > 0 && nowMs - lastReceiptMs >= $0 } ?? false
            if !legacyFull, !(useWindow && !handedBack && window.shouldHold(nowMs: nowMs)) {
                stamp += 1
                queue.append((stamp, nowMs, frameBytes))
                queuedBytes += frameBytes
                window.noteSent(snd: stamp, nowMs: nowMs)
            }
            nowMs += 1_000.0 / 60
        }
        return (lastAge, Double(delivered) / seconds, ageAfterOutage)
    }

    func testHiddenBufferGrowsDelayWithoutReceipts() {
        let legacy = simulate(window: false)
        // Reproduces the report: smooth (every frame arrives in order) but seconds behind. The delay
        // grows until the hidden buffer is full (6 MiB at 8 Mbps is 6.3 s), then stays there.
        XCTAssertGreaterThan(legacy.lastAgeMs, 5_000)
        XCTAssertLessThan(simulate(window: false, seconds: 10).lastAgeMs, legacy.lastAgeMs - 2_000)
    }

    func testReceiptsKeepTheDelayBoundedAndTheLinkBusy() {
        let fixed = simulate(window: true)
        let limit = 60 + balanced.slackMs + 3 * 25_000 / (8_000.0 / 8)
        XCTAssertLessThan(fixed.lastAgeMs, limit)
        XCTAssertGreaterThan(fixed.fps, 30, "8 Mbps of 25 kB frames is 40 fps at most")
    }

    func testAnOutageDoesNotRefillTheHiddenBuffer() {
        // 8 s with nothing moving, then the link returns. Two seconds later the picture must be
        // current again: only probes were queued during the outage, not seconds of video.
        let outage = 10_000.0..<18_000.0
        let fixed = simulate(window: true, outage: outage)
        XCTAssertLessThan(fixed.ageTwoSecondsAfterOutageMs, 60 + balanced.slackMs + 3 * 25_000 / (8_000.0 / 8))
        XCTAssertLessThan(fixed.lastAgeMs, 60 + balanced.slackMs + 3 * 25_000 / (8_000.0 / 8))
        // Before: after 5 s of silence the send-completion gate alone admitted frames again.
        let before = simulate(window: true, outage: outage, oldSilenceHandBackMs: 5_000)
        XCTAssertGreaterThan(before.ageTwoSecondsAfterOutageMs, 2_000, "the old hand-back replays seconds of stale video")
    }

    func testNoHoldsWhenTheLinkKeepsUp() {
        let fast = simulate(window: true, rateKbps: 100_000)
        XCTAssertEqual(fast.fps, 60, accuracy: 1)
        XCTAssertLessThan(fast.lastAgeMs, 70)
    }

    func testOverdueStaysTrueWhenAProbeIsDue() {
        // Sharpen Still Screens checks `isOverdue`: it must not spend the probe a live frame needs.
        var window = VideoDeliveryWindow(policy: balanced)
        window.noteSent(snd: 1, nowMs: 0)
        window.noteReceipt(snd: 1, nowMs: 10)
        window.noteSent(snd: 2, nowMs: 20)
        XCTAssertFalse(window.isOverdue(nowMs: 100), "within the base round trip plus slack")
        XCTAssertTrue(window.isOverdue(nowMs: 300))
        XCTAssertTrue(window.wouldHold(nowMs: 300))
        XCTAssertFalse(window.wouldHold(nowMs: 600), "a probe is due for a live frame")
        XCTAssertTrue(window.isOverdue(nowMs: 600), "still overdue for an optional frame")
        window.noteReceipt(snd: 2, nowMs: 610)
        XCTAssertFalse(window.isOverdue(nowMs: 611))
    }

    func testAnOlderReceiverIsNeverOverdue() {
        var window = VideoDeliveryWindow(policy: balanced)
        for i in 0..<600 { window.noteSent(snd: Int64(i), nowMs: Double(i) * 16) }
        XCTAssertFalse(window.isOverdue(nowMs: 10_000))
    }
}
