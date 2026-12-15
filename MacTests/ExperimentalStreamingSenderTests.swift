import XCTest

/// Settings ▸ Streaming ▸ Experimental at its call sites in a real
/// `MacSender` (no network, no ScreenCaptureKit): off changes nothing when a
/// frame is captured, a change reaches a running sender without a restart,
/// and turning an experiment off stops it.
final class ExperimentalStreamingSenderTests: XCTestCase {
    private var keychain: TemporaryTestKeychain?

    override func tearDown() {
        keychain?.delete()
        keychain = nil
    }

    private func sender(experimental: ExperimentalStreamingSettings = .standard) throws -> MacSender {
        let keychain = try TemporaryTestKeychain(prefix: "meowdisplay-experimental-sender-tests")
        self.keychain = keychain
        let identity = try keychain.makeIdentity()
        let tls = TLSSessionConfig(identity: SendableSecIdentity(value: identity.identity),
                                   pinnedPeerSPKI: identity.spki, peerID: "experimental-sender-test-ipad")
        // Never dialed: the endpoint only satisfies the initializer.
        return MacSender(transport: .tcp(.hostPort(host: "127.0.0.1", port: 9), tls: tls),
                         name: "Experimental Sender Test iPad", mode: .mirror, experimental: experimental)
    }

    private var refinementOn: ExperimentalStreamingSettings {
        var settings = ExperimentalStreamingSettings()
        settings.stillScreenRefinement = true
        return settings
    }

    func testWithEveryExperimentOffACapturedFrameArmsNothing() async throws {
        let sender = try sender()
        try await sender.noteCapturedFrameForTesting()
        let state = try await sender.experimentalStateForTesting()
        XCTAssertEqual(state.settings, .standard)
        XCTAssertNil(state.refinement.dueAt, "no refinement scheduled")
        XCTAssertEqual(state.refinement.remaining, 0)
        XCTAssertFalse(state.refinementTimerArmed, "no timer created")
    }

    func testASenderStartsWithTheSettingsItWasBuiltWith() async throws {
        let sender = try sender(experimental: refinementOn)
        let state = try await sender.experimentalStateForTesting()
        XCTAssertEqual(state.settings, refinementOn)
    }

    func testTurningRefinementOnReachesARunningSenderAndOffStopsIt() async throws {
        let sender = try sender()
        sender.applyExperimentalStreaming(refinementOn)
        try await sender.noteCapturedFrameForTesting()
        var state = try await sender.experimentalStateForTesting()
        XCTAssertEqual(state.settings, refinementOn)
        XCTAssertNotNil(state.refinement.dueAt, "a still period is being timed")
        XCTAssertEqual(state.refinement.remaining, StillScreenRefinement().maximumRepeats)
        XCTAssertTrue(state.refinementTimerArmed)

        sender.applyExperimentalStreaming(.standard)
        state = try await sender.experimentalStateForTesting()
        XCTAssertEqual(state.settings, .standard)
        XCTAssertNil(state.refinement.dueAt)
        XCTAssertEqual(state.refinement.remaining, 0)
        XCTAssertFalse(state.refinementTimerArmed, "turning it off cancels the timer")

        try await sender.noteCapturedFrameForTesting()
        state = try await sender.experimentalStateForTesting()
        XCTAssertNil(state.refinement.dueAt, "off again: frames arm nothing")
        XCTAssertFalse(state.refinementTimerArmed)
    }

    func testTurningRefinementOnOverAStillScreenStartsFromTheFrameShown() async throws {
        // ScreenCaptureKit sends nothing while the screen is still: the
        // frame already shown is the one to refine.
        let sender = try sender()
        try await sender.noteCapturedFrameForTesting()
        var state = try await sender.experimentalStateForTesting()
        XCTAssertFalse(state.refinementTimerArmed, "off: the frame arms nothing")

        sender.applyExperimentalStreaming(refinementOn)
        state = try await sender.experimentalStateForTesting()
        XCTAssertNotNil(state.refinement.dueAt)
        XCTAssertEqual(state.refinement.remaining, StillScreenRefinement().maximumRepeats)
        XCTAssertTrue(state.refinementTimerArmed)
    }

    func testTurningRefinementOnBeforeAnyFrameArmsNothing() async throws {
        let sender = try sender()
        sender.applyExperimentalStreaming(refinementOn)
        let state = try await sender.experimentalStateForTesting()
        XCTAssertEqual(state.settings, refinementOn)
        XCTAssertNil(state.refinement.dueAt)
        XCTAssertFalse(state.refinementTimerArmed)
    }

    func testARefinementThatCannotGoOutStopsUntilTheNextFrame() async throws {
        // No connection and no encoder session (so no hardware encoder): the
        // timer fires once the screen is quiet, re-encodes nothing and stops.
        let sender = try sender(experimental: refinementOn)
        try await sender.noteCapturedFrameForTesting()
        try await Task.sleep(nanoseconds: UInt64((StillScreenRefinement().quietPeriod + 0.2) * 1_000_000_000))
        let state = try await sender.experimentalStateForTesting()
        XCTAssertNil(state.refinement.dueAt)
        XCTAssertEqual(state.refinement.remaining, 0, "no repeat left waiting")
    }
}
