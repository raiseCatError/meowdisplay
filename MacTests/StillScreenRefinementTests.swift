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

    func testTheShippedScheduleWaits300MillisecondsAndRefinesTwice() {
        // The research recommendation (streamlab round 2): quiet300, 2 repeats.
        let r = StillScreenRefinement()
        XCTAssertEqual(r.quietPeriod, 0.3)
        XCTAssertEqual(r.maximumRepeats, 2)
    }

    func testNothingHappensWithoutACapturedFrame() {
        var r = StillScreenRefinement()
        XCTAssertEqual(r.fire(at: 100), .idle)
        XCTAssertNil(r.deferred(at: 100))
    }

    func testTheFirstReEncodeWaitsUntilTheScreenIsQuiet() {
        var r = StillScreenRefinement()
        XCTAssertEqual(r.frameCaptured(at: 10), 10.3, accuracy: 1e-9)
        assertWait(r.fire(at: 10.2), until: 10.3)
        XCTAssertEqual(r.remaining, 2, "waiting spends no repeat")
    }

    func testAStillScreenGetsItsRepeatsAtTheFrameIntervalAndThenNothing() {
        var r = StillScreenRefinement()
        r.interval = 1.0 / 60
        r.frameCaptured(at: 0)
        assertEncode(r.fire(at: 0.3), next: 0.3 + 1.0 / 60)
        assertEncode(r.fire(at: 0.3 + 1.0 / 60), next: nil)
        XCTAssertEqual(r.fire(at: 5), .idle)
        XCTAssertNil(r.dueAt)
    }

    func testANewFrameEndsTheRefinementAndStartsANewQuietPeriod() {
        var r = StillScreenRefinement()
        r.frameCaptured(at: 0)
        _ = r.fire(at: 0.3)
        XCTAssertEqual(r.remaining, 1)
        r.frameCaptured(at: 0.31)
        XCTAssertEqual(r.remaining, 2)
        assertWait(r.fire(at: 0.32), until: 0.61)
    }

    func testTypingFasterThanTheQuietPeriodNeverRefines() {
        // Keystrokes every 250 ms: each new frame moves the deadline on.
        var r = StillScreenRefinement()
        var now = 0.0
        for _ in 0..<20 {
            let due = r.frameCaptured(at: now)
            now += 0.25
            assertWait(r.fire(at: now), until: due)
        }
    }

    func testABackedUpPipelineDelaysARepeatWithoutSpendingIt() {
        var r = StillScreenRefinement()
        r.interval = 1.0 / 60
        r.frameCaptured(at: 0)
        XCTAssertEqual(r.deferred(at: 0.3) ?? -1, 0.3 + 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(r.remaining, 2)
        assertEncode(r.fire(at: 0.3 + 1.0 / 60), next: 0.3 + 2.0 / 60)
    }

    func testResetStopsUntilTheNextFrame() {
        var r = StillScreenRefinement()
        r.frameCaptured(at: 0)
        r.reset()
        XCTAssertEqual(r.fire(at: 1), .idle)
        r.frameCaptured(at: 2)
        let interval = r.interval
        assertEncode(r.fire(at: 2.3), next: 2.3 + interval)
    }

    func testItRunsOnlyWhenOnForDisplayCaptureOnAHardwareEncoderAndNotWhileSavingData() {
        XCTAssertTrue(StillScreenRefinement.isAvailable(enabled: true, windowMode: false, hardwareEncoder: true,
                                                        savingData: false))
        XCTAssertFalse(StillScreenRefinement.isAvailable(enabled: false, windowMode: false, hardwareEncoder: true,
                                                         savingData: false), "off")
        XCTAssertFalse(StillScreenRefinement.isAvailable(enabled: true, windowMode: true, hardwareEncoder: true,
                                                         savingData: false), "Window view")
        XCTAssertFalse(StillScreenRefinement.isAvailable(enabled: true, windowMode: false, hardwareEncoder: false,
                                                         savingData: false), "software encoder")
        XCTAssertFalse(StillScreenRefinement.isAvailable(enabled: true, windowMode: false, hardwareEncoder: true,
                                                         savingData: true), "saving data")
    }

    func testDiagnosticsCountItAsARepeatOfTheLastCapture() {
        XCTAssertEqual(DiagnosticsSubmitOrigin.stillRefinement.counter, .submitStillRefinement)
        XCTAssertEqual(MacSender.diagnosticsSourcePTS(origin: .stillRefinement, windowMode: false,
                                                      lastCapturePTS: 5, livePTS: 7), 5)
        XCTAssertNil(MacSender.diagnosticsSourcePTS(origin: .stillRefinement, windowMode: true,
                                                    lastCapturePTS: 5, livePTS: 7))
    }
}
