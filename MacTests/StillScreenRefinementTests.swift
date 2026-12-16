import CoreMedia
import XCTest

/// Settings ▸ Streaming ▸ Experimental ▸ Sharpen Still Screens: when the
/// re-encodes of a still screen's last frame happen, and where they may.
final class StillScreenRefinementTests: XCTestCase {
    /// Times are sums of doubles: compare them with a tolerance.
    private func assertWait(_ step: StillScreenRefinement.Step, until expected: TimeInterval, line: UInt = #line) {
        guard case .wait(let until) = step else { return XCTFail("expected a wait, got \(step)", line: line) }
        XCTAssertEqual(until, expected, accuracy: 1e-9, line: line)
    }

    private func assertEncode(_ step: StillScreenRefinement.Step, next expected: TimeInterval?, line: UInt = #line) {
        guard case .encode(let next) = step else { return XCTFail("expected an encode, got \(step)", line: line) }
        switch (next, expected) {
        case (nil, nil): break
        case (let next?, let expected?): XCTAssertEqual(next, expected, accuracy: 1e-9, line: line)
        default: XCTFail("expected next \(String(describing: expected)), got \(String(describing: next))", line: line)
        }
    }

    func testTheShippedScheduleWaits600MillisecondsAndRefinesTwice() {
        // The research recommendation (streamlab round 3): quiet 600 ms, 2 repeats.
        let r = StillScreenRefinement()
        XCTAssertEqual(r.quietPeriod, 0.6)
        XCTAssertEqual(r.maximumRepeats, 2)
        XCTAssertEqual(StillScreenRefinement.minimumBitrate, 8_000_000)
    }

    func testNothingHappensWithoutACapturedFrame() {
        var r = StillScreenRefinement()
        XCTAssertEqual(r.fire(at: 100), .idle)
        XCTAssertNil(r.deferred(at: 100))
    }

    func testTheFirstReEncodeWaitsUntilTheScreenIsQuiet() {
        var r = StillScreenRefinement()
        XCTAssertEqual(r.frameCaptured(at: 10), 10.6, accuracy: 1e-9)
        assertWait(r.fire(at: 10.5), until: 10.6)
        XCTAssertEqual(r.remaining, 2, "waiting spends no repeat")
    }

    func testAStillScreenGetsItsRepeatsAtTheFrameIntervalAndThenNothing() {
        var r = StillScreenRefinement()
        r.interval = 1.0 / 60
        r.frameCaptured(at: 0)
        assertEncode(r.fire(at: 0.6), next: 0.6 + 1.0 / 60)
        assertEncode(r.fire(at: 0.6 + 1.0 / 60), next: nil)
        XCTAssertEqual(r.fire(at: 5), .idle)
        XCTAssertNil(r.dueAt)
    }

    func testANewFrameEndsTheRefinementAndStartsANewQuietPeriod() {
        var r = StillScreenRefinement()
        r.frameCaptured(at: 0)
        _ = r.fire(at: 0.6)
        XCTAssertEqual(r.remaining, 1)
        r.frameCaptured(at: 0.61)
        XCTAssertEqual(r.remaining, 2)
        assertWait(r.fire(at: 0.62), until: 1.21)
    }

    func testTypingFasterThanTheQuietPeriodNeverRefines() {
        // Keystrokes every 500 ms: each new frame moves the deadline on.
        var r = StillScreenRefinement()
        var now = 0.0
        for _ in 0..<20 {
            let due = r.frameCaptured(at: now)
            now += 0.5
            assertWait(r.fire(at: now), until: due)
        }
    }

    func testABackedUpPipelineDelaysARepeatWithoutSpendingIt() {
        var r = StillScreenRefinement()
        r.interval = 1.0 / 60
        r.frameCaptured(at: 0)
        XCTAssertEqual(r.deferred(at: 0.6) ?? -1, 0.6 + 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(r.remaining, 2)
        assertEncode(r.fire(at: 0.6 + 1.0 / 60), next: 0.6 + 2.0 / 60)
    }

    func testResetStopsUntilTheNextFrame() {
        var r = StillScreenRefinement()
        r.frameCaptured(at: 0)
        r.reset()
        XCTAssertEqual(r.fire(at: 1), .idle)
        r.frameCaptured(at: 2)
        let interval = r.interval
        assertEncode(r.fire(at: 2.6), next: 2.6 + interval)
    }

    func testItRunsOnlyWhenOnForDisplayCaptureOnAHardwareEncoderAt8MbitsAndNotWhileSavingData() {
        func available(enabled: Bool = true, windowMode: Bool = false, hardwareEncoder: Bool = true,
                       savingData: Bool = false, targetBitrate: Int = 18_000_000) -> Bool {
            StillScreenRefinement.isAvailable(enabled: enabled, windowMode: windowMode, hardwareEncoder: hardwareEncoder,
                                              savingData: savingData, targetBitrate: targetBitrate)
        }
        XCTAssertTrue(available())
        XCTAssertTrue(available(targetBitrate: 8_000_000), "exactly 8 Mbit/s")
        XCTAssertFalse(available(enabled: false), "off")
        XCTAssertFalse(available(windowMode: true), "Window view")
        XCTAssertFalse(available(hardwareEncoder: false), "software encoder")
        XCTAssertFalse(available(savingData: true), "saving data")
        XCTAssertFalse(available(targetBitrate: 7_999_999), "below 8 Mbit/s")
        XCTAssertFalse(available(targetBitrate: 4_000_000), "a 4 Mbit/s link")
    }

    func testDiagnosticsCountItAsARepeatOfTheLastCapture() {
        XCTAssertEqual(DiagnosticsSubmitOrigin.stillRefinement.counter, .submitStillRefinement)
        XCTAssertEqual(MacSender.diagnosticsSourcePTS(origin: .stillRefinement, windowMode: false,
                                                      lastCapturePTS: 5, livePTS: 7), 5)
        XCTAssertNil(MacSender.diagnosticsSourcePTS(origin: .stillRefinement, windowMode: true,
                                                    lastCapturePTS: 5, livePTS: 7))
    }

    // MARK: - Encoder timestamps

    private func ms(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 1_000) }

    func testWithoutARefinementTimestampsPassThrough() {
        var floor = StillRefinementTimestampFloor()
        XCTAssertEqual(floor.encoderTimestamp(for: ms(100), refinement: false), ms(100))
        XCTAssertEqual(floor.encoderTimestamp(for: ms(90), refinement: false), ms(90),
                       "off: nothing is changed, whatever arrives")
        XCTAssertNil(floor.floor)
    }

    func testALiveFrameCapturedBeforeARefinementGoesOutAfterIt() {
        var floor = StillRefinementTimestampFloor()
        XCTAssertEqual(floor.encoderTimestamp(for: ms(1_000), refinement: true), ms(1_000))
        // Captured at 995 ms, delivered after the 1 000 ms re-encode; another at 998 ms.
        XCTAssertEqual(floor.encoderTimestamp(for: ms(995), refinement: false), ms(1_001))
        XCTAssertEqual(floor.encoderTimestamp(for: ms(998), refinement: false), ms(1_002))
        // Capture order takes over again from the first newer frame.
        XCTAssertEqual(floor.encoderTimestamp(for: ms(1_010), refinement: false), ms(1_010))
        XCTAssertNil(floor.floor)
        XCTAssertEqual(floor.encoderTimestamp(for: ms(1_005), refinement: false), ms(1_005))
    }

    func testALiveFrameAfterARefinementKeepsItsCaptureTime() {
        var floor = StillRefinementTimestampFloor()
        _ = floor.encoderTimestamp(for: ms(1_000), refinement: true)
        _ = floor.encoderTimestamp(for: ms(1_017), refinement: true)
        XCTAssertEqual(floor.encoderTimestamp(for: ms(1_600), refinement: false), ms(1_600))
    }
}
