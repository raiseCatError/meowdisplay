import XCTest

/// Keep Remote Connections Ready's schedule: an RFC 6298 estimate of the
/// path's retransmission timeout from video receipts, a message at 0.8 of it
/// while nothing else is written for as long as the connection lasts, and
/// nothing on a local path.
final class RemoteKeepWarmTests: XCTestCase {
    private func estimator(_ samples: [TimeInterval]) -> RemoteKeepWarm {
        var keepWarm = RemoteKeepWarm()
        for sample in samples { keepWarm.noteRoundTrip(sample) }
        return keepWarm
    }

    func testShippedParameters() {
        XCTAssertEqual(RemoteKeepWarm.timeoutFraction, 0.8)
        XCTAssertEqual(RemoteKeepWarm.minimumTimeout, 0.2)
        XCTAssertEqual(RemoteKeepWarm.intervalRange, 0.1...1.0)
        XCTAssertEqual(RemoteKeepWarm.minimumSmoothedRoundTrip, 0.02)
    }

    func testTheEstimateFollowsRFC6298() throws {
        var keepWarm = estimator([0.3])
        XCTAssertEqual(try XCTUnwrap(keepWarm.smoothedRoundTrip), 0.3, accuracy: 1e-9)
        XCTAssertEqual(keepWarm.roundTripVariation, 0.15, accuracy: 1e-9)

        keepWarm.noteRoundTrip(0.5)
        XCTAssertEqual(keepWarm.roundTripVariation, 0.75 * 0.15 + 0.25 * 0.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(keepWarm.smoothedRoundTrip), 0.875 * 0.3 + 0.125 * 0.5, accuracy: 1e-9)
    }

    func testNonsenseSamplesAreIgnored() {
        let keepWarm = estimator([-1, .nan, .infinity])
        XCTAssertNil(keepWarm.smoothedRoundTrip)
        XCTAssertNil(keepWarm.interval)
    }

    func testNothingIsSentBeforeARoundTripIsKnown() {
        var keepWarm = RemoteKeepWarm()
        XCTAssertNil(keepWarm.interval)
        XCTAssertEqual(keepWarm.step(now: 100, lastWrite: 0), .stop)
    }

    func testALocalPathGetsNothing() {
        var keepWarm = estimator([0.004, 0.006, 0.005])
        XCTAssertNil(keepWarm.interval, "under 20 ms smoothed: a LAN or a direct path")
        XCTAssertEqual(keepWarm.step(now: 100, lastWrite: 0), .stop)
    }

    func testTheIntervalIsEightTenthsOfTheTimeout() throws {
        // A first 300 ms sample: timeout 0.3 + 4 x 0.15 = 0.9 s.
        XCTAssertEqual(try XCTUnwrap(estimator([0.3]).interval), 0.72, accuracy: 1e-9)
        // A steady 25 ms path: the timeout's 200 ms floor decides.
        let steady = estimator(Array(repeating: 0.025, count: 40))
        XCTAssertEqual(try XCTUnwrap(steady.interval), 0.16, accuracy: 1e-6)
    }

    func testTheIntervalNeverPassesOneSecond() throws {
        XCTAssertEqual(try XCTUnwrap(estimator([2.0, 2.5]).interval), 1.0)
    }

    func testAWriteWithinTheIntervalPostponesTheMessage() throws {
        var keepWarm = estimator([0.3])
        let interval = try XCTUnwrap(keepWarm.interval)
        XCTAssertEqual(keepWarm.step(now: 10.5, lastWrite: 10.2), .wait(until: 10.2 + interval))
        XCTAssertNil(keepWarm.lastSentAt)
    }

    func testAQuietConnectionGetsAMessageEveryInterval() throws {
        var keepWarm = estimator([0.3])
        let interval = try XCTUnwrap(keepWarm.interval)
        XCTAssertEqual(keepWarm.step(now: 11, lastWrite: 10), .send(next: 11 + interval))
        XCTAssertEqual(keepWarm.lastSentAt, 11)
        // Its own message counts as a write for the spacing, not for idleness.
        XCTAssertEqual(keepWarm.step(now: 11.1, lastWrite: 10), .wait(until: 11 + interval))
        guard case .send(let next) = keepWarm.step(now: 11 + interval, lastWrite: 10) else {
            return XCTFail("one interval after the last message: the next one")
        }
        XCTAssertEqual(next, 11 + 2 * interval, accuracy: 1e-9)
    }

    func testTheNextMessageIsDueOneIntervalAfterTheLastWrite() throws {
        var keepWarm = estimator([0.3])
        let interval = try XCTUnwrap(keepWarm.interval)
        // Armed by a receipt a round trip after the frame: still timed from the frame.
        XCTAssertEqual(try XCTUnwrap(keepWarm.nextDue(lastWrite: 10)), 10 + interval, accuracy: 1e-9)
        _ = keepWarm.step(now: 11, lastWrite: 10)
        XCTAssertEqual(try XCTUnwrap(keepWarm.nextDue(lastWrite: 10)), 11 + interval, accuracy: 1e-9,
                       "its own message counts for the spacing")
        XCTAssertNil(RemoteKeepWarm().nextDue(lastWrite: 10), "no round trip: nothing due")
    }

    func testAShorterRoundTripBringsTheNextMessageForward() throws {
        var keepWarm = estimator([0.9])
        let before = try XCTUnwrap(keepWarm.nextDue(lastWrite: 10))
        for _ in 0..<20 { keepWarm.noteRoundTrip(0.1) }
        XCTAssertLessThan(try XCTUnwrap(keepWarm.nextDue(lastWrite: 10)), before)
    }

    func testItGoesOnWhileTheConnectionLasts() {
        // Stopping after 30 s left the first frame after 45 s idle twice as
        // slow as no keep-warm: there is no time limit.
        var keepWarm = estimator([0.3])
        guard case .send = keepWarm.step(now: 10_000, lastWrite: 10) else {
            return XCTFail("hours idle: still sending")
        }
    }

    func testANewConnectionLearnsItsPathAgain() {
        var keepWarm = estimator([0.3])
        _ = keepWarm.step(now: 11, lastWrite: 10)
        keepWarm.reset()
        XCTAssertNil(keepWarm.smoothedRoundTrip)
        XCTAssertEqual(keepWarm.roundTripVariation, 0)
        XCTAssertNil(keepWarm.lastSentAt)
        XCTAssertNil(keepWarm.interval)
    }
}
