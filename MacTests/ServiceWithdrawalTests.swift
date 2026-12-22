import XCTest

/// What the real `MacSender` does when its receiver's Bonjour service is withdrawn before the
/// session ever connected. The sender is never started, so nothing here touches the network.
final class ServiceWithdrawalTests: XCTestCase {

    private var keychain: TemporaryTestKeychain?
    private var tls: TLSSessionConfig?

    @MainActor private final class Reports { var count = 0 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let keychain = try TemporaryTestKeychain(prefix: "meowdisplay-service-withdrawal-tests")
        self.keychain = keychain
        let identity = try keychain.makeIdentity()
        tls = TLSSessionConfig(identity: SendableSecIdentity(value: identity.identity),
                               pinnedPeerSPKI: identity.spki, peerID: "service-withdrawal-test-phone")
    }

    override func tearDown() {
        keychain?.delete()
        keychain = nil
        super.tearDown()
    }

    /// How often `sender` reported its device gone after `withdrawals` withdrawals.
    private func disconnects(startedAutomatically: Bool, awaitingWake: Bool = false,
                             stoppedFirst: Bool = false, withdrawals: Int = 1) async throws -> Int {
        let sender = MacSender(transport: .tcp(.hostPort(host: "127.0.0.1", port: 9), tls: try XCTUnwrap(tls)),
                               name: "Test Phone", mode: .mirror, awaitingWake: awaitingWake)
        defer { sender.stop() }
        sender.startedAutomatically = startedAutomatically
        let reports = await Reports()
        let sink = sender.statusSink
        await MainActor.run { sink.onDisconnected = { reports.count += 1 } }
        if stoppedFirst { sender.stop() }
        for _ in 0..<withdrawals { sender.peerServiceWithdrawn() }
        try await sender.settleForTesting()
        // The report hops to the main actor after the sender's queue.
        await MainActor.run {}
        try await Task.sleep(for: .milliseconds(50))
        return await reports.count
    }

    func testAnAutomaticAttemptEndsOnceWhenItsServiceIsWithdrawn() async throws {
        let count = try await disconnects(startedAutomatically: true, withdrawals: 3)
        XCTAssertEqual(count, 1)
    }

    func testAnExplicitConnectKeepsItsAttempt() async throws {
        let count = try await disconnects(startedAutomatically: false)
        XCTAssertEqual(count, 0)
    }

    func testASessionWaitingForWakeKeepsWaiting() async throws {
        let count = try await disconnects(startedAutomatically: true, awaitingWake: true)
        XCTAssertEqual(count, 0)
    }

    /// Cancelled first: a late withdrawal must not report a session that already ended.
    func testACancelledAttemptReportsNothing() async throws {
        let count = try await disconnects(startedAutomatically: true, stoppedFirst: true)
        XCTAssertEqual(count, 0)
    }
}
