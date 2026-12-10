import XCTest

final class MacSenderPipelineStateTests: XCTestCase {

    // MARK: - In-flight encode accounting / admission

    func testAdmitsUntilMaxPendingEncodesThenDrops() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2)
        XCTAssertFalse(state.isBackedUp())
        state.incrementPendingEncodes()
        XCTAssertFalse(state.isBackedUp())
        state.incrementPendingEncodes()
        XCTAssertTrue(state.isBackedUp())
        state.decrementPendingEncodes()
        XCTAssertFalse(state.isBackedUp())
    }

    func testDecrementPendingEncodesNeverGoesNegative() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2)
        state.decrementPendingEncodes()
        state.decrementPendingEncodes()
        state.incrementPendingEncodes()
        XCTAssertFalse(state.isBackedUp())
    }

    func testResetPendingEncodesClearsBackpressure() {
        let state = MacSenderPipelineState(maxPendingEncodes: 1)
        state.incrementPendingEncodes()
        XCTAssertTrue(state.isBackedUp())
        state.resetPendingEncodes()
        XCTAssertFalse(state.isBackedUp())
    }

    func testPendingSendsAtCapacityBacksUpPipeline() {
        let state = MacSenderPipelineState(maxPendingEncodes: 10, maxPendingSends: 1)
        XCTAssertFalse(state.isBackedUp())
        state.incrementPendingSends()
        XCTAssertTrue(state.isBackedUp())
    }

    // MARK: - shouldDropFrame-equivalent admission + drop counters

    func testAdmitFrameDropsAndCountsOnlyWhenAtCapacity() {
        let state = MacSenderPipelineState(maxPendingEncodes: 1)
        XCTAssertFalse(state.admitFrame(reason: "pending_encode"))
        XCTAssertEqual(state.dropsEncTotal, 0)

        state.incrementPendingEncodes()
        XCTAssertTrue(state.admitFrame(reason: "pending_encode"))
        XCTAssertEqual(state.dropsEncTotal, 1)
        XCTAssertEqual(state.dropsEncThisWindow, 1)
        XCTAssertEqual(state.drainPingWindowDrops().enc, 1)
        // Draining resets the ping-window counter but not the this-window one.
        XCTAssertEqual(state.drainPingWindowDrops().enc, 0)
        XCTAssertEqual(state.dropsEncThisWindow, 1)
    }

    func testAdmitFrameNetDropIsIndependentOfEncoderCounters() {
        let state = MacSenderPipelineState(maxPendingEncodes: 10, maxPendingSends: 1)
        state.incrementPendingSends()
        XCTAssertTrue(state.admitFrame(reason: "pending_sends"))
        XCTAssertEqual(state.dropsNetTotal, 1)
        XCTAssertEqual(state.dropsEncTotal, 0)
    }

    func testDrainThisWindowDropsResetsBothCounters() {
        let state = MacSenderPipelineState(maxPendingEncodes: 1, maxPendingSends: 1)
        state.incrementPendingEncodes()
        state.incrementPendingSends()
        _ = state.admitFrame(reason: "pending_encode")
        _ = state.admitFrame(reason: "pending_sends")
        let drained = state.drainThisWindowDrops()
        XCTAssertEqual(drained.enc, 1)
        XCTAssertEqual(drained.net, 1)
        XCTAssertEqual(state.dropsEncThisWindow, 0)
        XCTAssertEqual(state.dropsNetThisWindow, 0)
        // Lifetime totals are untouched by the window drain.
        XCTAssertEqual(state.dropsEncTotal, 1)
        XCTAssertEqual(state.dropsNetTotal, 1)
    }

    // MARK: - Generation / reset semantics

    func testBeginAudioGenerationBumpsMonotonically() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2)
        XCTAssertEqual(state.audioGenerationNow, 0)
        XCTAssertEqual(state.beginAudioGeneration(), 1)
        XCTAssertEqual(state.beginAudioGeneration(), 2)
        XCTAssertEqual(state.audioGenerationNow, 2)
    }

    func testBumpCaptureGenerationIsMonotonic() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2)
        XCTAssertEqual(state.captureGenerationNow, 0)
        state.bumpCaptureGeneration()
        state.bumpCaptureGeneration()
        XCTAssertEqual(state.captureGenerationNow, 2)
    }

    func testWakeCaptureAwaitingGenerationsRoundTripIndependently() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2)
        XCTAssertNil(state.wakeCaptureAwaitingFirstFrameGeneration)
        XCTAssertNil(state.wakeCaptureAwaitingEncodedFrameGeneration)
        state.wakeCaptureAwaitingFirstFrameGeneration = 7
        state.wakeCaptureAwaitingEncodedFrameGeneration = 9
        XCTAssertEqual(state.wakeCaptureAwaitingFirstFrameGeneration, 7)
        XCTAssertEqual(state.wakeCaptureAwaitingEncodedFrameGeneration, 9)
        state.wakeCaptureAwaitingFirstFrameGeneration = nil
        XCTAssertNil(state.wakeCaptureAwaitingFirstFrameGeneration)
        XCTAssertEqual(state.wakeCaptureAwaitingEncodedFrameGeneration, 9)
    }

    // MARK: - Encoder failure streak / recovery bookkeeping

    func testEncodeFailureStreakTriggersRecoveryOnceAtLimit() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2, encodeFailureStreakLimit: 3)
        var recovered = false
        for _ in 0..<2 {
            let (_, shouldAttempt) = state.recordEncodeOutputFailure(-1, at: 0, generation: 1)
            XCTAssertFalse(shouldAttempt)
        }
        let (_, thirdAttempt) = state.recordEncodeOutputFailure(-1, at: 0, generation: 1)
        recovered = thirdAttempt
        XCTAssertTrue(recovered)
        // Same generation must not re-trigger recovery a second time.
        let (_, fourthAttempt) = state.recordEncodeOutputFailure(-1, at: 0, generation: 1)
        XCTAssertFalse(fourthAttempt)
    }

    func testEncodeFailureStreakResetsOnNewGeneration() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2, encodeFailureStreakLimit: 2)
        _ = state.recordEncodeOutputFailure(-1, at: 0, generation: 1)
        let (_, secondGenAttempt) = state.recordEncodeOutputFailure(-1, at: 0, generation: 2)
        // A stale streak from generation 1 must not carry into generation 2.
        XCTAssertFalse(secondGenAttempt)
    }

    func testSuccessfulGenerationSuppressesRecoveryEvenAtStreakLimit() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2, encodeFailureStreakLimit: 1)
        state.recordEncodeSuccess(generation: 1)
        let (_, shouldAttempt) = state.recordEncodeOutputFailure(-1, at: 0, generation: 1)
        XCTAssertFalse(shouldAttempt)
    }

    func testRearmGivesAReplacementEncoderItsOwnStreakAndRecovery() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2, encodeFailureStreakLimit: 2)
        _ = state.recordEncodeOutputFailure(-1, at: 0, generation: 1)
        XCTAssertTrue(state.recordEncodeOutputFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
        state.rearmEncodeFailureRecovery(generation: 1)
        // The streak restarts: one failure is not yet a streak.
        XCTAssertFalse(state.recordEncodeOutputFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
        XCTAssertTrue(state.recordEncodeOutputFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
        XCTAssertFalse(state.recordEncodeOutputFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
    }

    func testRearmForAnotherGenerationLeavesTheCurrentStreakAlone() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2, encodeFailureStreakLimit: 2)
        _ = state.recordEncodeOutputFailure(-1, at: 0, generation: 2)
        state.rearmEncodeFailureRecovery(generation: 1)
        XCTAssertTrue(state.recordEncodeOutputFailure(-1, at: 0, generation: 2).shouldAttemptRecovery)
    }

    // MARK: - Encoder submit-failure bookkeeping

    func testRecordEncodeSubmitFailureDecrementsPendingEncodes() {
        let state = MacSenderPipelineState(maxPendingEncodes: 5)
        state.incrementPendingEncodes()
        state.incrementPendingEncodes()
        _ = state.recordEncodeSubmitFailure(-1, at: 0)
        // One accounted encode remains in flight.
        state.incrementPendingEncodes()
        state.incrementPendingEncodes()
        state.incrementPendingEncodes()
        state.incrementPendingEncodes()
        XCTAssertTrue(state.isBackedUp())
    }

    func testSubmitFailuresCountTowardTheGenerationsStreak() {
        let state = MacSenderPipelineState(maxPendingEncodes: 5, encodeFailureStreakLimit: 3)
        XCTAssertFalse(state.recordEncodeSubmitFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
        XCTAssertFalse(state.recordEncodeOutputFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
        XCTAssertTrue(state.recordEncodeSubmitFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
        XCTAssertFalse(state.recordEncodeSubmitFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
    }

    func testSubmitFailureWithoutAGenerationNeverTriggersRecovery() {
        let state = MacSenderPipelineState(maxPendingEncodes: 5, encodeFailureStreakLimit: 1)
        XCTAssertFalse(state.recordEncodeSubmitFailure(-1, at: 0).shouldAttemptRecovery)
    }

    func testSubmitFailuresAfterASuccessfulFrameNeverTriggerRecovery() {
        let state = MacSenderPipelineState(maxPendingEncodes: 5, encodeFailureStreakLimit: 1)
        state.recordEncodeSuccess(generation: 1)
        XCTAssertFalse(state.recordEncodeSubmitFailure(-1, at: 0, generation: 1).shouldAttemptRecovery)
    }

    // MARK: - Receiver receipts (VideoDeliveryWindow)

    private final class Clock: @unchecked Sendable {
        var ms = 0.0
    }

    func testReceiptWindowHoldsAsANetDropAndReleases() {
        let clock = Clock()
        let state = MacSenderPipelineState(maxPendingEncodes: 2, deliveryPolicy: VideoDeliveryWindow.policy(for: .preferLatency),
                                           nowMs: { clock.ms })
        let (_, epoch) = state.beginMediaSend(channel: .video, videoStamp: 1)
        state.completeMediaSend(channel: .video, epoch: epoch)
        clock.ms = 30
        XCTAssertEqual(state.noteVideoReceipt(stamp: 1), 30)
        let (_, epoch2) = state.beginMediaSend(channel: .video, videoStamp: 2)
        state.completeMediaSend(channel: .video, epoch: epoch2)
        // The local send completed (pendingSends 0), but frame 2 is now late on the link:
        // in flight 120 ms against a 30 ms base round trip and Latency's 80 ms slack.
        clock.ms = 150
        XCTAssertTrue(state.isBackedUp())
        XCTAssertTrue(state.admitFrame(reason: "pending_sends"))
        XCTAssertEqual(state.dropsNetTotal, 1)
        XCTAssertFalse(state.admitFrame(reason: "pending_encode"), "the encoder isn't the bottleneck")
        state.noteVideoReceipt(stamp: 2)
        XCTAssertFalse(state.isBackedUp())
        XCTAssertFalse(state.admitFrame(reason: "pending_sends"))
    }

    func testAnArmedWindowHoldsBeforeTheFirstReceiptAndResetsWithTheTransport() {
        let clock = Clock()
        let state = MacSenderPipelineState(maxPendingEncodes: 2, nowMs: { clock.ms })
        state.expectVideoReceipts()
        let (_, epoch) = state.beginMediaSend(channel: .video, videoStamp: 1)
        state.completeMediaSend(channel: .video, epoch: epoch)
        clock.ms = 150   // past Balanced's 100 ms slack, no receipt yet
        XCTAssertTrue(state.isBackedUp(), "armed by the hello: holds before the first receipt")
        state.resetPendingSendsForNewTransport()
        XCTAssertFalse(state.deliverySnapshot.active, "a new transport waits for its own hello")
    }

    func testReceiptWindowIgnoresAudioAndResetsWithTheTransport() {
        let clock = Clock()
        let state = MacSenderPipelineState(maxPendingEncodes: 2, nowMs: { clock.ms })
        _ = state.beginMediaSend(channel: .video, videoStamp: 1)
        state.noteVideoReceipt(stamp: 1)
        _ = state.beginMediaSend(channel: .audio, videoStamp: 2)   // never tracked
        XCTAssertEqual(state.deliverySnapshot.outstanding, 0)
        _ = state.beginMediaSend(channel: .video, videoStamp: 3)
        clock.ms = 400   // late, and before the 500 ms probe
        XCTAssertTrue(state.isBackedUp())
        state.resetPendingSendsForNewTransport()
        XCTAssertFalse(state.isBackedUp())
        XCTAssertFalse(state.deliverySnapshot.active)
    }

    func testMigrationResetsTheReceiptWindowButKeepsSendCounters() {
        // The transport controller's own migration (Wi-Fi to cable) keeps the send counters.
        let clock = Clock()
        let state = MacSenderPipelineState(maxPendingEncodes: 2, nowMs: { clock.ms })
        _ = state.beginMediaSend(channel: .video, videoStamp: 1)
        state.noteVideoReceipt(stamp: 1)
        _ = state.beginMediaSend(channel: .video, videoStamp: 2)
        clock.ms = 400
        XCTAssertTrue(state.isBackedUp())
        let epoch = state.sendEpochNow
        state.resetDeliveryWindow()
        XCTAssertFalse(state.isBackedUp())
        XCTAssertEqual(state.sendEpochNow, epoch)
    }
}
