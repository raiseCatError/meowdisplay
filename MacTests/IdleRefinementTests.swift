import XCTest

/// Research (`experimentIdleRefinement`, off by default): the schedule of re-encodes on a still screen.
final class IdleRefinementTests: XCTestCase {
    private func refinement() -> IdleRefinement {
        var r = IdleRefinement()
        r.quietPeriod = 0.15
        r.maximumRepeats = 8
        r.interval = 1.0 / 60
        return r
    }

    /// Times are sums of doubles: compare them with a tolerance.
    private func assertWait(_ step: IdleRefinement.Step, until expected: TimeInterval, line: UInt = #line) {
        guard case .wait(let until) = step else { return XCTFail("expected a wait, got \(step)", line: line) }
        XCTAssertEqual(until, expected, accuracy: 1e-9, line: line)
    }

    private func assertEncode(_ step: IdleRefinement.Step, next expected: TimeInterval, line: UInt = #line) {
        guard case .encode(let next?) = step else { return XCTFail("expected an encode with a next, got \(step)", line: line) }
        XCTAssertEqual(next, expected, accuracy: 1e-9, line: line)
    }

    func testItIsOffUnlessTheExperimentIsTurnedOn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "IdleRefinementTests-\(UUID().uuidString)"))
        XCTAssertFalse(IdleRefinement.isEnabled(defaults: defaults))
        defaults.set(true, forKey: IdleRefinement.defaultsKey)
        XCTAssertTrue(IdleRefinement.isEnabled(defaults: defaults))
    }

    func testNothingHappensWithoutACapturedFrame() {
        var r = refinement()
        XCTAssertEqual(r.fire(at: 100), .idle)
        XCTAssertNil(r.deferred(at: 100))
    }

    func testTheFirstReEncodeWaitsUntilTheScreenIsQuiet() {
        var r = refinement()
        XCTAssertEqual(r.frameCaptured(at: 10), 10.15, accuracy: 1e-9)
        assertWait(r.fire(at: 10.1), until: 10.15)
        XCTAssertEqual(r.remaining, 8, "waiting spends no repeat")
    }

    func testAStillScreenGetsItsRepeatsAtTheFrameIntervalAndThenNothing() {
        var r = refinement()
        r.frameCaptured(at: 0)
        var now = 0.15, encodes = 0
        while case .encode(let next) = r.fire(at: now) {
            encodes += 1
            guard let next else { break }
            XCTAssertEqual(next - now, 1.0 / 60, accuracy: 1e-9)
            now = next
        }
        XCTAssertEqual(encodes, 8)
        XCTAssertEqual(r.fire(at: now + 1), .idle)
        XCTAssertNil(r.dueAt)
    }

    func testANewFrameEndsTheRefinementAndStartsANewQuietPeriod() {
        var r = refinement()
        r.frameCaptured(at: 0)
        _ = r.fire(at: 0.15)
        _ = r.fire(at: 0.17)
        XCTAssertEqual(r.remaining, 6)
        r.frameCaptured(at: 0.18)
        XCTAssertEqual(r.remaining, 8)
        assertWait(r.fire(at: 0.2), until: 0.33)
    }

    func testABackedUpPipelineDelaysARepeatWithoutSpendingIt() {
        var r = refinement()
        r.frameCaptured(at: 0)
        XCTAssertEqual(r.deferred(at: 0.15) ?? -1, 0.15 + 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(r.remaining, 8)
        assertEncode(r.fire(at: 0.15 + 1.0 / 60), next: 0.15 + 2.0 / 60)
    }

    func testResetStopsUntilTheNextFrame() {
        var r = refinement()
        r.frameCaptured(at: 0)
        r.reset()
        XCTAssertEqual(r.fire(at: 1), .idle)
        r.frameCaptured(at: 2)
        assertEncode(r.fire(at: 2.15), next: 2.15 + 1.0 / 60)
    }

    func testDiagnosticsCountItAsAReplayOfTheLastCapture() {
        XCTAssertEqual(DiagnosticsSubmitOrigin.idleRefine.counter, .submitIdleRefine)
        XCTAssertEqual(MacSender.diagnosticsSourcePTS(origin: .idleRefine, windowMode: false, lastCapturePTS: 5, livePTS: 7), 5)
        XCTAssertNil(MacSender.diagnosticsSourcePTS(origin: .idleRefine, windowMode: true, lastCapturePTS: 5, livePTS: 7))
    }
}
