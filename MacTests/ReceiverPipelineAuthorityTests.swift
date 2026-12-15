import XCTest
import Network
import os

/// Coordinator-level coverage for what `ReceiverPipelineActor` does with
/// this device's own Connect requests and with revocation, driven through
/// the real actor with fake host effects (`PipelineTestHost`):
///
/// * a Remote Access knock says `.manual` only while the user's own request
///   drives the recovery run — never for automatic recovery after a lost
///   connection, and never again once that request was answered or
///   withdrawn;
/// * withdrawing a request (Wake & Connect's Cancel) ends the run it
///   started, and never touches a live session;
/// * Forget/Block cancel parked candidate connections, and a candidate whose
///   pin disappeared while it waited is never adopted.
@MainActor
final class ReceiverPipelineAuthorityTests: XCTestCase {

    // MARK: - Knock intent (F4)

    func testAutomaticRecoveryAfterALostConnectionKnocksAutomatic() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        await establishSession(pipeline, host: host, peerID: "mac-A")

        await pipeline.setConnected(false)   // transport lost; nobody tapped anything

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .reconnecting)
        XCTAssertEqual(host.knocks.first, PipelineTestKnock(peerID: "mac-A", intent: .automatic))
        XCTAssertTrue(host.knocks.allSatisfy { $0.intent == .automatic }, "\(host.knocks)")
        await stopRecovery(pipeline)
    }

    func testExplicitConnectRequestKnocksManual() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")

        await pipeline.requestManualReconnectTransition(requestID: request.id)

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .reconnecting)
        XCTAssertEqual(host.knocks.first, PipelineTestKnock(peerID: "mac-A", intent: .manual))
        await stopRecovery(pipeline)
    }

    // MARK: - Local first (LocalFirstKnockPolicy)

    /// At home on the same Wi-Fi or in AWDL range: the Remote knock waits for
    /// the local head start, then still goes out as the fallback, keeping the
    /// user's `.manual` intent.
    func testMacVisibleLocallyDelaysTheRemoteKnockThenFallsBack() async {
        let host = PipelineTestHost()
        host.macVisible.withLock { $0 = true }
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")

        await pipeline.requestManualReconnectTransition(requestID: request.id)

        XCTAssertEqual(host.knocks, [], "the local route must get its head start before Remote is asked")
        let knocked = await eventually(timeout: LocalFirstKnockPolicy.localHeadStart + 3) { !host.knocks.isEmpty }
        XCTAssertTrue(knocked, "Remote is still the fallback once the head start is over")
        XCTAssertEqual(host.knocks.first, PipelineTestKnock(peerID: "mac-A", intent: .manual))
        await stopRecovery(pipeline)
    }

    /// The local route won within the head start: Remote is never asked to dial.
    func testLocalSessionWithinTheHeadStartCancelsTheRemoteKnock() async {
        let host = PipelineTestHost()
        host.macVisible.withLock { $0 = true }
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: request.id)

        await establishSession(pipeline, host: host, peerID: "mac-A")
        try? await Task.sleep(nanoseconds: UInt64((LocalFirstKnockPolicy.localHeadStart + 1) * 1_000_000_000))

        XCTAssertEqual(host.knocks, [], "a session that came up locally must not be followed by a Remote knock")
        await stopRecovery(pipeline)
    }

    /// The Mac answered the request (a session came up). Recovery after that
    /// session is lost is automatic — even though the request record and a
    /// stale `manualConnectPeerID` are still around here, which is exactly
    /// how `.manual` could otherwise leak into it.
    func testRecoveryAfterTheRequestWasAnsweredKnocksAutomatic() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: request.id)
        XCTAssertEqual(host.knocks.first?.intent, .manual)

        await establishSession(pipeline, host: host, peerID: "mac-A")
        host.clearKnocks()
        await pipeline.setConnected(false)

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .reconnecting)
        XCTAssertEqual(host.knocks.first?.peerID, "mac-A")
        XCTAssertFalse(host.knocks.isEmpty)
        XCTAssertTrue(host.knocks.allSatisfy { $0.intent == .automatic },
                      "automatic recovery must never be upgraded to manual intent: \(host.knocks)")
        await stopRecovery(pipeline)
    }

    func testRecoveryAfterTheRequestWasCancelledKnocksAutomatic() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: request.id)

        host.withdrawRequest()
        await pipeline.endManualRun(requestID: request.id)
        host.clearKnocks()

        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)

        XCTAssertFalse(host.knocks.isEmpty)
        XCTAssertTrue(host.knocks.allSatisfy { $0.intent == .automatic }, "\(host.knocks)")
        await stopRecovery(pipeline)
    }

    /// Joining a run automatic recovery already started makes its next
    /// knocks manual (the user did ask), and withdrawing hands the run back
    /// to automatic recovery without ending it.
    func testRequestJoiningAnAutomaticRunIsManualOnlyUntilWithdrawn() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)
        XCTAssertEqual(host.knocks.first?.intent, .automatic)

        let request = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: request.id)
        let joined = await eventually { host.knocks.contains { $0.intent == .manual } }
        XCTAssertTrue(joined, "the joined run's next knock should carry the user's request: \(host.knocks)")

        host.withdrawRequest()
        await pipeline.endManualRun(requestID: request.id)
        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .reconnecting, "automatic recovery the request only joined keeps running")
        host.clearKnocks()
        let knockedAgain = await eventually { !host.knocks.isEmpty }
        XCTAssertTrue(knockedAgain)
        XCTAssertTrue(host.knocks.allSatisfy { $0.intent == .automatic }, "\(host.knocks)")
        await stopRecovery(pipeline)
    }

    // MARK: - Withdrawal (F6)

    func testWithdrawnRequestEndsTheRunItStarted() async throws {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: request.id)

        host.withdrawRequest()
        await pipeline.endManualRun(requestID: request.id)

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .disconnected)
        host.clearKnocks()
        // The run's next attempt was due after 0.5 s; nothing may knock now.
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(host.knocks, [])
    }

    /// A newer explicit request (Wake & Connect switched to another Mac)
    /// takes over the manual run the earlier one started, so its Cancel still
    /// ends that run instead of leaving it to knock on as automatic recovery.
    func testLaterRequestTakesOverTheManualRunItJoined() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let first = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: first.id)
        let second = host.recordRequest(peerID: "mac-B")
        await pipeline.requestManualReconnectTransition(requestID: second.id)

        host.withdrawRequest()
        await pipeline.endManualRun(requestID: second.id)

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .disconnected)
    }

    /// Cancel landing before the request's own `Task` reached the actor.
    func testRequestWithdrawnBeforeItReachesThePipelineStartsNothing() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let request = host.recordRequest(peerID: "mac-A")
        host.withdrawRequest()

        await pipeline.requestManualReconnectTransition(requestID: request.id)

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .disconnected)
        XCTAssertEqual(host.knocks, [])
    }

    func testWithdrawingNeverTearsDownALiveSession() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        await establishSession(pipeline, host: host, peerID: "mac-B")
        let request = host.recordRequest(peerID: "mac-A")
        await pipeline.requestManualReconnectTransition(requestID: request.id)

        host.withdrawRequest()
        await pipeline.endManualRun(requestID: request.id)

        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .connected)
        XCTAssertEqual(host.knocks, [])
    }

    // A late error or EOF from a connection a newer one replaced must not mark the new session
    // lost (it cleared the send target: no pings, no input until the Mac's watchdog redialed).
    func testTheEndOfAReplacedConnectionLeavesTheCurrentSessionAlone() async {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        await establishSession(pipeline, host: host, peerID: "mac-A")
        let current = await pipeline.currentGeneration

        await pipeline.connectionEnded(generation: current - 1)
        var phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .connected, "a replaced connection's end is ignored")

        await pipeline.connectionEnded(generation: current)
        phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .reconnecting, "the current connection's end is a loss")
        await stopRecovery(pipeline)
    }

    // MARK: - Parked candidates (F5)

    // MARK: - Extended Remote recovery (F8)

    /// After the quick attempts give up (about 23.5 s), a Mac with a saved Remote address is
    /// still knocked on the backoff schedule, and a session coming back ends that at once.
    func testRecoveryKeepsKnockingOverRemoteAfterTheQuickAttemptsUntilReconnected() async throws {
        let host = PipelineTestHost()
        host.remoteEligible.withLock { $0 = true }
        let pipeline = host.makePipeline(reconnectDelayScale: 0.05)
        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)
        let extended = await eventually(timeout: 20) { await pipeline.remoteRecoveryActive }
        XCTAssertTrue(extended, "the extended recovery starts when the quick attempts give up")
        let knocked = await eventually(timeout: 20) { !host.recoveryKnocks.isEmpty }
        XCTAssertTrue(knocked, "and knocks on its schedule")
        XCTAssertEqual(host.recoveryKnocks.first, "mac-A")
        await establishSession(pipeline, host: host, peerID: "mac-A")
        let stopped = await pipeline.remoteRecoveryActive
        XCTAssertFalse(stopped, "a session coming back ends it")
        await stopRecovery(pipeline)
    }

    func testTurningOffAutoReconnectStopsExtendedRecoveryAfterQuickAttemptsFail() async {
        let host = PipelineTestHost()
        host.remoteEligible.withLock { $0 = true }
        let pipeline = host.makePipeline(reconnectDelayScale: 0.01)
        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)
        let started = await eventually(timeout: 5) { await pipeline.remoteRecoveryActive }
        XCTAssertTrue(started)
        host.context.update { $0.autoReconnectPreferenceEnabled = false }
        await pipeline.cancelAutomaticRecoveryIfNeeded()
        let active = await pipeline.remoteRecoveryActive
        XCTAssertFalse(active)
        await stopRecovery(pipeline)
    }

    func testDormantRecoveryReleasesItsMonitorWithoutANetworkChange() async {
        let host = PipelineTestHost()
        host.remoteEligible.withLock { $0 = true }
        let config = RemoteRecoveryPolicy.Config(backoffWindowMs: 0, networkWindowMs: 500)
        let pipeline = host.makePipeline(reconnectDelayScale: 0.01, remoteRecoveryConfig: config)
        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)
        let started = await eventually(timeout: 5) { await pipeline.remoteRecoveryActive }
        XCTAssertTrue(started)
        let stopped = await eventually(timeout: 3) { await !pipeline.remoteRecoveryActive }
        XCTAssertTrue(stopped)
        XCTAssertTrue(host.recoveryKnocks.isEmpty)
        await stopRecovery(pipeline)
    }

    func testNoExtendedRecoveryWithoutASavedRemoteAddress() async throws {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline(reconnectDelayScale: 0.05)
        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)
        let exhausted = await eventually(timeout: 20) { await pipeline.currentPhase != .reconnecting }
        XCTAssertTrue(exhausted)
        let active = await pipeline.remoteRecoveryActive
        XCTAssertFalse(active)
        XCTAssertTrue(host.recoveryKnocks.isEmpty)
        await stopRecovery(pipeline)
    }

    // MARK: - Unauthenticated newcomers (L1)

    /// A TLS client against a listener that accepts the socket and never answers: its
    /// handshake never completes, like a stranger without a pinned identity.
    private func strangerRig() async throws -> (NWListener, () -> NWConnection) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { $0.start(queue: .global()) }   // silent
        let listening = OSAllocatedUnfairLock(initialState: false)
        listener.stateUpdateHandler = { if case .ready = $0 { listening.withLock { $0 = true } } }
        listener.start(queue: .global())
        let ready = await eventually { listening.withLock { $0 } }
        XCTAssertTrue(ready, "the loopback listener never became ready")
        let port = try XCTUnwrap(listener.port)
        return (listener, { NWConnection(host: "127.0.0.1", port: port, using: NWParameters(tls: NWProtocolTLS.Options())) })
    }

    func testAStrangerArrivingWhileIdleNeitherBecomesTheSessionNorEndsRecovery() async throws {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        await establishSession(pipeline, host: host, peerID: "mac-A")
        await pipeline.setConnected(false)
        let before = await pipeline.currentPhase
        XCTAssertEqual(before, .reconnecting)
        let (listener, stranger) = try await strangerRig()
        let newcomer = stranger()

        await pipeline.handleIncomingConnection(newcomer)
        try await Task.sleep(nanoseconds: 300_000_000)

        let current = await pipeline.connection
        XCTAssertFalse(current === newcomer, "only a completed pinned handshake makes a session")
        let phase = await pipeline.currentPhase
        XCTAssertEqual(phase, .reconnecting, "recovery carries on")
        newcomer.cancel()
        listener.cancel()
        await stopRecovery(pipeline)
    }

    func testWaitingNewcomersAreBounded() async throws {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let (listener, stranger) = try await strangerRig()
        let newcomers = (0..<(ReceiverPipelineActor.maxPendingConnections + 2)).map { _ in stranger() }
        for newcomer in newcomers { await pipeline.handleIncomingConnection(newcomer) }

        let oldestDropped = await eventually {
            newcomers[0].state == .cancelled && newcomers[1].state == .cancelled
        }
        XCTAssertTrue(oldestDropped, "the oldest waiting connections are closed")
        XCTAssertNotEqual(newcomers.last?.state, .cancelled, "the newest still waits")
        newcomers.forEach { $0.cancel() }
        listener.cancel()
        await stopRecovery(pipeline)
    }

    func testForgetCancelsAParkedCandidate() async throws {
        let rig = try await makeParkedCandidateRig()
        rig.host.unpin(peerID: "mac-A")   // Forget removes the pin first

        await rig.pipeline.revokePeer("mac-A", trustRemoved: true)

        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled, "a parked candidate of a forgotten Mac must be cancelled")
        let current = await rig.pipeline.connection
        XCTAssertFalse(current === rig.candidate)
        await close(rig)
    }

    /// Forgetting another Mac (Home's row menu, Settings → Paired Macs, or
    /// the old-entries cleanup) must not end the session with this one.
    func testForgetOfAnotherMacKeepsTheCurrentSession() async throws {
        let rig = try await makeParkedCandidateRig()
        rig.host.unpin(peerID: "mac-A")   // Forget removes the pin first

        await rig.pipeline.revokePeer("mac-A", trustRemoved: true)

        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled, "the forgotten Mac's parked candidate is still cancelled")
        let current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.incumbent, "Forget of mac-A must not end mac-B's session")
        let phase = await rig.pipeline.currentPhase
        XCTAssertEqual(phase, .connected)
        XCTAssertNotEqual(rig.incumbent.state, .cancelled)
        await close(rig)
    }

    /// Forgetting the Mac of the current session still ends it, although its
    /// connection no longer resolves to a pinned peer once the pin is gone.
    func testForgetOfTheCurrentMacEndsTheSession() async throws {
        let rig = try await makeParkedCandidateRig()
        rig.host.unpin(peerID: "mac-B")

        await rig.pipeline.revokePeer("mac-B", trustRemoved: true)

        let ended = await eventually { await rig.pipeline.connection == nil }
        XCTAssertTrue(ended, "Forget of the current Mac must end its session")
        let phase = await rig.pipeline.currentPhase
        XCTAssertNotEqual(phase, .connected)
        await close(rig)
    }

    func testRevocationEndsOnlyTheRevokedOrUnresolvableConnection() {
        func ends(_ hasConnection: Bool, _ owner: String?, trustRemoved: Bool) -> Bool {
            ReceiverPipelineActor.revocationEndsCurrentConnection(hasConnection: hasConnection, owner: owner,
                                                                  revokedPeerID: "A", trustRemoved: trustRemoved)
        }
        // Forget: the forgotten Mac's own connection no longer resolves to a pin.
        XCTAssertTrue(ends(true, nil, trustRemoved: true))
        XCTAssertTrue(ends(true, "A", trustRemoved: true))
        XCTAssertFalse(ends(true, "B", trustRemoved: true), "another pinned Mac's session carries on")
        // Forget with no live connection (connecting or recovering) stops it, as before.
        XCTAssertTrue(ends(false, nil, trustRemoved: true))
        // Block keeps the pin: only that Mac's connection ends.
        XCTAssertTrue(ends(true, "A", trustRemoved: false))
        XCTAssertFalse(ends(true, "B", trustRemoved: false))
        XCTAssertFalse(ends(true, nil, trustRemoved: false))
        XCTAssertFalse(ends(false, nil, trustRemoved: false))
    }

    func testBlockCancelsThatMacsParkedCandidateAndKeepsAnotherMacsSession() async throws {
        let rig = try await makeParkedCandidateRig()

        await rig.pipeline.revokePeer("mac-A", trustRemoved: false)

        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled)
        let current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.incumbent, "Block of mac-A must not end mac-B's session")
        let phase = await rig.pipeline.currentPhase
        XCTAssertEqual(phase, .connected)
        await close(rig)
    }

    /// The candidate proves itself only after its pin disappeared: it must
    /// be refused at adoption, even without an explicit revocation.
    func testCandidateUnpinnedWhileParkedIsNeverAdopted() async throws {
        let rig = try await makeParkedCandidateRig()
        rig.host.unpin(peerID: "mac-A")

        rig.candidateMacSide.send(content: Self.controlFrame, completion: .contentProcessed { _ in })

        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled)
        let current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.incumbent)
        await close(rig)
    }

    /// Positive control for the test above: a still-pinned candidate that
    /// proves itself does replace the session.
    func testPinnedCandidateThatProvesItselfIsAdopted() async throws {
        let rig = try await makeParkedCandidateRig()

        rig.candidateMacSide.send(content: Self.controlFrame, completion: .contentProcessed { _ in })

        let adopted = await eventually { await rig.pipeline.connection === rig.candidate }
        XCTAssertTrue(adopted)
        await close(rig)
    }

    // MARK: - Another Mac waits while the session is admitted (F2)

    private static func frame(_ json: String) -> Data {
        let body = Data(json.utf8)
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        return frame
    }

    private static let welcomeAndInvite = frame(#"{"type":"welcome","pv":22,"min":1}"#)
        + frame(#"{"type":"sessionInvite","id":"b1","initiator":"sender","intent":"manual","mode":"extend","awaitingSender":false}"#)

    /// A rig whose live session is admitted and whose other Mac has said its welcome and invitation.
    private func makeWaitingMacRig() async throws -> ParkedCandidateRig {
        let rig = try await makeParkedCandidateRig()
        rig.host.admitSession()
        rig.candidateMacSide.send(content: Self.welcomeAndInvite, completion: .contentProcessed { _ in })
        let judged = await eventually { rig.host.judged == ["mac-A"] }
        XCTAssertTrue(judged, "the waiting Mac's invitation must reach the host")
        return rig
    }

    func testAnotherMacWaitsWhileTheSessionIsAdmittedAndReplacesItOnlyWhenAccepted() async throws {
        let rig = try await makeWaitingMacRig()
        try await Task.sleep(nanoseconds: 300_000_000)
        var current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.incumbent, "the admitted session stays while the other Mac waits")
        XCTAssertNotEqual(rig.candidate.state, .cancelled)

        await rig.pipeline.resolveHeldNewcomer(rig.candidate, accept: true)
        let adopted = await eventually { await rig.pipeline.connection === rig.candidate }
        XCTAssertTrue(adopted)
        current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.candidate)
        await close(rig)
    }

    func testADeclinedWaitingMacIsClosedAndTheSessionCarriesOn() async throws {
        let rig = try await makeWaitingMacRig()
        await rig.pipeline.resolveHeldNewcomer(rig.candidate, accept: false)
        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled)
        let current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.incumbent)
        let phase = await rig.pipeline.currentPhase
        XCTAssertEqual(phase, .connected)
        await close(rig)
    }

    func testBlockingTheWaitingMacClosesOnlyIt() async throws {
        let rig = try await makeWaitingMacRig()
        await rig.pipeline.revokePeer("mac-A", trustRemoved: false)
        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(rig.host.dropped, 1, "its prompt goes too")
        let current = await rig.pipeline.connection
        XCTAssertTrue(current === rig.incumbent)
        await close(rig)
    }

    func testWhenTheSessionIsLostTheWaitingMacIsJudgedAsANewConnection() async throws {
        let rig = try await makeWaitingMacRig()
        await rig.pipeline.disconnectCurrentConnection(reason: .transportLost)
        let adopted = await eventually { await rig.pipeline.connection === rig.candidate }
        XCTAssertTrue(adopted, "the waiting Mac replays its invitation as the session")
        await close(rig)
    }

    func testEndingTheSessionHereClosesTheWaitingMacToo() async throws {
        let rig = try await makeWaitingMacRig()
        await rig.pipeline.disconnectCurrentConnection(reason: .explicitDisconnect)
        let cancelled = await eventually { rig.candidate.state == .cancelled }
        XCTAssertTrue(cancelled)
        await close(rig)
    }

    func testTheSameMacReconnectingIsNeverHeld() async throws {
        let rig = try await makeParkedCandidateRig(candidatePeer: "mac-B")
        rig.host.admitSession()
        rig.candidateMacSide.send(content: Self.welcomeAndInvite, completion: .contentProcessed { _ in })
        let adopted = await eventually { await rig.pipeline.connection === rig.candidate }
        XCTAssertTrue(adopted)
        XCTAssertTrue(rig.host.judged.isEmpty)
        await close(rig)
    }

    func testControlFrameScanSkipsVideoAndATrailingPartialFrame() {
        var bytes = Self.frame(#"{"type":"welcome","pv":22}"#)
        var videoLength = UInt32(6).bigEndian
        bytes.append(Data(bytes: &videoLength, count: 4))
        bytes.append(contentsOf: [0, 0, 0, 1, 0x65, 0x88])
        bytes.append(Self.frame(#"{"type":"sessionInvite","id":"x"}"#))
        bytes.append(Self.frame(#"{"type":"ping"}"#).prefix(7))
        XCTAssertEqual(ControlFrameScan.messages(in: bytes).compactMap(ControlFrameScan.type(of:)), ["welcome", "sessionInvite"])
        XCTAssertTrue(ControlFrameScan.messages(in: Data([0, 0])).isEmpty)
    }

    // MARK: - Helpers

    /// A live session with `peerID`, as after its connection became ready.
    private func establishSession(_ pipeline: ReceiverPipelineActor, host: PipelineTestHost,
                                  peerID: String) async {
        host.context.update { $0.authenticatedPeerIDHint = peerID }
        await pipeline.setConnected(true)
    }

    private func stopRecovery(_ pipeline: ReceiverPipelineActor) async {
        await pipeline.teardownForStop()
        await pipeline.disconnectCurrentConnection(reason: .explicitDisconnect)
    }

    private func close(_ rig: ParkedCandidateRig) async {
        await stopRecovery(rig.pipeline)
        rig.incumbent.cancel()
        rig.candidate.cancel()
        rig.candidateMacSide.cancel()
        rig.listener.cancel()
    }

    private func eventually(timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    /// One length-prefixed control message, as a Mac's reply to hello.
    private static let controlFrame: Data = {
        let body = Data(#"{"type":"welcome","pv":21}"#.utf8)
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        return frame
    }()

    /// mac-B's live session (the incumbent) plus mac-A's newcomer parked
    /// behind it, ready and waiting to prove itself — over loopback TCP,
    /// with the listener's side of each connection standing in for the Mac.
    private func makeParkedCandidateRig(candidatePeer: String = "mac-A") async throws -> ParkedCandidateRig {
        let host = PipelineTestHost()
        let pipeline = host.makePipeline()
        let accepted = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = host.queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            accepted.withLock { $0.append(connection) }
        }
        let listening = OSAllocatedUnfairLock(initialState: false)
        listener.stateUpdateHandler = { state in
            if case .ready = state { listening.withLock { $0 = true } }
        }
        listener.start(queue: queue)
        let ready = await eventually { listening.withLock { $0 } }
        XCTAssertTrue(ready, "the loopback listener never became ready")
        let port = try XCTUnwrap(listener.port)

        let incumbent = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        host.pin(incumbent, as: "mac-B")
        await pipeline.handleIncomingConnection(incumbent)
        let connected = await eventually { await pipeline.currentPhase == .connected }
        XCTAssertTrue(connected, "the incumbent never became the live session")

        let candidate = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        host.pin(candidate, as: candidatePeer)
        await pipeline.handleIncomingConnection(candidate)
        let parked = await eventually {
            candidate.state == .ready && accepted.withLock { $0.count } == 2
        }
        XCTAssertTrue(parked, "the candidate never became ready")
        let current = await pipeline.connection
        XCTAssertTrue(current === incumbent, "a newcomer must be parked while the incumbent is live")
        let candidateMacSide = try XCTUnwrap(accepted.withLock { $0.count == 2 ? $0[1] : nil })
        return ParkedCandidateRig(host: host, pipeline: pipeline, listener: listener, incumbent: incumbent,
                                  candidate: candidate, candidateMacSide: candidateMacSide)
    }
}

// MARK: - Fake host

private struct PipelineTestKnock: Equatable, Sendable {
    let peerID: String
    let intent: SessionInvitationIntent
}

/// Records knocks and plays `TrustStore`: a connection's pinned peer is
/// whatever the test mapped it to, until `unpin` (what Forget does). Every
/// effect runs synchronously inside the actor call that triggers it, so
/// awaiting that call is enough to observe it.
private final class PipelineTestHost: Sendable {
    let queue = DispatchQueue(label: "receiver.pipeline.authority.tests")
    let context = ReconnectContext()
    private let recordedKnocks = OSAllocatedUnfairLock<[PipelineTestKnock]>(initialState: [])
    private let recordedRecoveryKnocks = OSAllocatedUnfairLock<[String]>(initialState: [])
    /// Whether the extended Remote recovery may knock (a saved address and a pin).
    let remoteEligible = OSAllocatedUnfairLock(initialState: false)
    /// Whether the local network shows the Mac (`HostControlEffects.macVisibleLocally`).
    let macVisible = OSAllocatedUnfairLock(initialState: false)
    var recoveryKnocks: [String] { recordedRecoveryKnocks.withLock { $0 } }
    private let pins = OSAllocatedUnfairLock<[ObjectIdentifier: String]>(initialState: [:])
    private let admittedState = OSAllocatedUnfairLock(initialState: false)
    private let judgedState = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let droppedState = OSAllocatedUnfairLock(initialState: 0)

    /// The live session counts as admitted from now on (F2 holds another Mac).
    func admitSession() { admittedState.withLock { $0 = true } }
    /// Peers whose waiting connection's invitation reached the host.
    var judged: [String] { judgedState.withLock { $0 } }
    var dropped: Int { droppedState.withLock { $0 } }

    var knocks: [PipelineTestKnock] { recordedKnocks.withLock { $0 } }

    func clearKnocks() { recordedKnocks.withLock { $0.removeAll() } }

    func pin(_ connection: NWConnection, as peerID: String) {
        let key = ObjectIdentifier(connection)
        pins.withLock { $0[key] = peerID }
    }

    func unpin(peerID: String) {
        pins.withLock { entries in entries = entries.filter { $0.value != peerID } }
    }

    func pinnedPeer(of connection: NWConnection) -> String? {
        let key = ObjectIdentifier(connection)
        return pins.withLock { $0[key] }
    }

    /// What `StreamReceiver.requestConnect`/`connectPrimary` record before
    /// handing the request to the actor.
    func recordRequest(peerID: String?) -> ManualConnectRequest {
        let request = ManualConnectRequest(peerID: peerID)
        context.update {
            $0.manualConnectPeerID = peerID
            $0.manualConnectRequest = request
        }
        return request
    }

    /// What `StreamReceiver.cancelConnectRequest` withdraws synchronously.
    func withdrawRequest() {
        context.update {
            $0.manualConnectPeerID = nil
            $0.manualConnectRequest = nil
        }
    }

    /// `reconnectDelayScale` below 1 shortens the quick reconnect attempts, for tests that only
    /// need them to run out; their number and order are unchanged.
    func makePipeline(reconnectDelayScale: Double = 1,
                      remoteRecoveryConfig: RemoteRecoveryPolicy.Config = .init()) -> ReceiverPipelineActor {
        let context = self.context
        let uiEffects = ReceiverPipelineActor.UIEffects(
            publishSessionSnapshot: { _ in },
            setStatus: { _ in },
            setStatusConnected: {},
            // As in the app: a lost connection has no authenticated peer.
            applyConnectedUIMirror: { connected in
                if !connected { context.update { $0.authenticatedPeerIDHint = nil } }
            })
        let hostEffects = ReceiverPipelineActor.HostControlEffects(
            clearTransport: {},
            ensureTLSListening: {},
            requestRemoteConnect: { [self] peerID, intent in
                let knock = PipelineTestKnock(peerID: peerID, intent: intent)
                recordedKnocks.withLock { $0.append(knock) }
            },
            remoteRecoveryEligible: { [self] _ in remoteEligible.withLock { $0 } },
            remoteRecoveryKnock: { [self] peerID, completion in
                recordedRecoveryKnocks.withLock { $0.append(peerID) }
                completion(.timedOut)
            },
            macVisibleLocally: { [self] _ in macVisible.withLock { $0 } },
            resolvePinnedPeerID: { [self] connection in pinnedPeer(of: connection) },
            getReceiveLiveness: { (generation: 0, lastDataReceived: Date()) },
            advertisesAddresses: { false },
            beginAdoption: { _, _ in },
            onConnectionReady: { [self] connection in
                let peerID = pinnedPeer(of: connection)
                context.update { $0.authenticatedPeerIDHint = peerID }
            },
            sendHello: { _ in },
            onPathUpdate: { _, _ in },
            sendPing: {},
            checkAddressChangeAndSendHello: { _ in },
            sessionAdmitted: { [admittedState] _ in admittedState.withLock { $0 } },
            judgeNewcomer: { [judgedState] _, peerID, payload in
                if ControlFrameScan.type(of: payload) == WireMessage.sessionInvite { judgedState.withLock { $0.append(peerID) } }
            },
            newcomerDropped: { [droppedState] _ in droppedState.withLock { $0 += 1 } })
        let framePipeline = ReceiverFramePipeline(outputEffects: .init(
            controlMessage: { _ in },
            audioPayload: { _ in },
            codecConfigurationChanged: { _, _ in },
            presentationFrame: { _, _, _ in },
            connectionFailed: { _, _ in },
            connectionClosedByPeer: { _ in }))
        return ReceiverPipelineActor(
            queue: queue, sendTargetBox: StreamReceiver.SendTargetBox(), reconnectContext: context,
            uiEffects: uiEffects, hostEffects: hostEffects, framePipeline: framePipeline,
            reconnectDelayScale: reconnectDelayScale, remoteRecoveryConfig: remoteRecoveryConfig)
    }
}

private struct ParkedCandidateRig {
    let host: PipelineTestHost
    let pipeline: ReceiverPipelineActor
    let listener: NWListener
    let incumbent: NWConnection
    let candidate: NWConnection
    let candidateMacSide: NWConnection
}
