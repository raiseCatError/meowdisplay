import XCTest

/// Settings ▸ Streaming ▸ Experimental at its call sites in a real
/// `MacSender` (no network, no ScreenCaptureKit): off changes nothing when a
/// frame is captured, a change reaches a running sender without a restart,
/// and turning an experiment off stops it.
final class ExperimentalStreamingSenderTests: XCTestCase {
    private var keychains: [TemporaryTestKeychain] = []

    override func tearDown() {
        keychains.forEach { $0.delete() }
        keychains = []
    }

    private func sender(experimental: ExperimentalStreamingSettings = .standard) throws -> MacSender {
        let keychain = try TemporaryTestKeychain(prefix: "meowdisplay-experimental-sender-tests")
        keychains.append(keychain)
        let identity = try keychain.makeIdentity()
        let tls = TLSSessionConfig(identity: SendableSecIdentity(value: identity.identity),
                                   pinnedPeerSPKI: identity.spki, peerID: "experimental-sender-test-ipad")
        // Never dialed: the endpoint only satisfies the initializer.
        return MacSender(transport: .tcp(.hostPort(host: "127.0.0.1", port: 9), tls: tls),
                         name: "Experimental Sender Test iPad", mode: .mirror, experimental: experimental)
    }

    private var keepWarmOn: ExperimentalStreamingSettings {
        var settings = ExperimentalStreamingSettings()
        settings.remoteKeepWarm = true
        return settings
    }

    /// A DERP-relayed path: 300 ms round trips.
    private let slowPath: [TimeInterval] = [0.3, 0.31, 0.29]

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

    // MARK: - Keep Remote Connections Ready

    func testWithKeepWarmOffAFrameOverTheTailnetArmsNothing() async throws {
        let sender = try sender()
        try await sender.noteRouteForTesting(throughTailnetNode: true, roundTrips: slowPath)
        try await sender.noteMediaWrittenForTesting(kind: "video")
        let state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "off: no timer")
        XCTAssertNil(state.keepWarm.lastSentAt)
    }

    func testKeepWarmArmsAfterAFrameOnlyThroughTheTailnetNodeOnASlowPath() async throws {
        let lan = try sender(experimental: keepWarmOn)
        try await lan.noteRouteForTesting(throughTailnetNode: false, roundTrips: slowPath)
        try await lan.noteMediaWrittenForTesting(kind: "video")
        var state = try await lan.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "never on the local network or USB")

        let fastTailnet = try sender(experimental: keepWarmOn)
        try await fastTailnet.noteRouteForTesting(throughTailnetNode: true, roundTrips: [0.004, 0.005])
        try await fastTailnet.noteMediaWrittenForTesting(kind: "video")
        state = try await fastTailnet.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "a direct tailnet path under 20 ms gains nothing")

        let unknown = try sender(experimental: keepWarmOn)
        try await unknown.noteRouteForTesting(throughTailnetNode: true, roundTrips: [])
        try await unknown.noteMediaWrittenForTesting(kind: "video")
        state = try await unknown.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "no receipt round trip yet (receiver before 2.3)")

        let relayed = try sender(experimental: keepWarmOn)
        try await relayed.noteMediaWrittenForTesting(kind: "video")
        try await relayed.noteRouteForTesting(throughTailnetNode: true, roundTrips: slowPath)
        state = try await relayed.keepWarmStateForTesting()
        XCTAssertTrue(state.timerArmed)
    }

    func testKeepWarmStartsWhenTheFirstReceiptArrivesAfterTheFrame() async throws {
        // A connection to a still screen: its one frame goes out before any
        // round trip is known, then the receipt shows a slow path.
        let sender = try sender(experimental: keepWarmOn)
        try await sender.noteRouteForTesting(throughTailnetNode: true, roundTrips: [])
        try await sender.noteMediaWrittenForTesting(kind: "video")
        var state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "no round trip yet")

        try await sender.noteRouteForTesting(throughTailnetNode: true, roundTrips: [0.3])
        state = try await sender.keepWarmStateForTesting()
        XCTAssertTrue(state.timerArmed, "armed by the receipt, without another frame")
    }

    func testOnlyAVideoFrameRestartsAParkedKeepWarm() async throws {
        let sender = try sender(experimental: keepWarmOn)
        try await sender.noteMediaWrittenForTesting(kind: "video")
        try await sender.noteRouteForTesting(throughTailnetNode: true, roundTrips: slowPath)
        var state = try await sender.keepWarmStateForTesting()
        XCTAssertTrue(state.timerArmed)
        // Never dialed: the timer finds no ready connection and parks.
        try await sender.fireKeepWarmForTesting { _ in }
        state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed)

        try await sender.noteMediaWrittenForTesting(kind: "audio")
        state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "sound alone does not restart it")
        try await sender.noteMediaWrittenForTesting(kind: "video")
        state = try await sender.keepWarmStateForTesting()
        XCTAssertTrue(state.timerArmed, "the next video frame does")
    }

    func testTurningKeepWarmOnAndOffReachesARunningSender() async throws {
        let sender = try sender()
        try await sender.noteRouteForTesting(throughTailnetNode: true, roundTrips: slowPath)
        try await sender.noteMediaWrittenForTesting(kind: "video")
        var state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "off: the frame arms nothing")

        sender.applyExperimentalStreaming(keepWarmOn)
        state = try await sender.keepWarmStateForTesting()
        XCTAssertTrue(state.timerArmed, "on over a still screen: starts without waiting for a frame")

        sender.applyExperimentalStreaming(.standard)
        state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "off parks the timer")
        try await sender.noteMediaWrittenForTesting(kind: "video")
        state = try await sender.keepWarmStateForTesting()
        XCTAssertFalse(state.timerArmed, "off again: frames arm nothing")
    }

    func testKeepWarmSendsNothingWithoutAReadyAdmittedConnection() async throws {
        let sender = try sender(experimental: keepWarmOn)
        try await sender.noteMediaWrittenForTesting(kind: "video")
        try await sender.noteRouteForTesting(throughTailnetNode: true, roundTrips: slowPath)
        let sent = SentControlMessages()
        try await sender.fireKeepWarmForTesting { sent.append($0) }
        let state = try await sender.keepWarmStateForTesting()
        XCTAssertEqual(sent.messages, [], "never dialed: nothing written")
        XCTAssertFalse(state.timerArmed, "parks until the next frame")
        XCTAssertNil(state.keepWarm.lastSentAt)
    }

    func testTheKeepWarmMessageCarriesNothingAReceiverReads() throws {
        // Shipped receivers (iOS and Mac 2.0-2.2.1, Android 2.0) drop a pong
        // without `t` and `mt` before reading anything else (PROTOCOL.md 6.2).
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(MacSender.keepWarmMessage.utf8)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "pong")
        XCTAssertEqual(object.count, 1, "no `t`, no `mt`: no clock sample, no latency report")
    }
}

private final class SentControlMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func append(_ message: String) { lock.withLock { stored.append(message) } }
    var messages: [String] { lock.withLock { stored } }
}
