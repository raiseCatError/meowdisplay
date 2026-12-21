import XCTest

final class ReconnectPolicyTests: XCTestCase {
    func testAutomaticRetryAllowedWhenPreferenceOn() {
        XCTAssertTrue(ReconnectPolicy.automaticRetryAllowed(
            autoReconnectEnabled: true, everConnected: true))
    }

    func testAutomaticRetrySuppressedAfterOrdinaryLossWhenPreferenceOff() {
        XCTAssertFalse(ReconnectPolicy.automaticRetryAllowed(
            autoReconnectEnabled: false, everConnected: true))
    }

    /// A session that has never connected yet keeps redialing regardless of
    /// the preference — its first connection was already gated at creation
    /// (an explicit user action, or SenderController.autoConnect()'s own
    /// AutoConnectPolicy check), and this is what lets Wake & Connect redial
    /// a Mac that is still waking up even with the preference off.
    func testInitialDialKeepsRetryingRegardlessOfPreference() {
        XCTAssertTrue(ReconnectPolicy.automaticRetryAllowed(
            autoReconnectEnabled: false, everConnected: false))
        XCTAssertTrue(ReconnectPolicy.automaticRetryAllowed(
            autoReconnectEnabled: true, everConnected: false))
    }

    /// Inside its disconnect grace a session that was connected redials every second.
    func testAConnectedSessionRedialsEverySecond() {
        for attempt in 1...20 {
            XCTAssertEqual(ReconnectPolicy.retryDelay(attempt: attempt, everConnected: true), 1)
        }
    }

    /// A session that never connected backs off to every 10 seconds instead of
    /// dialing every second forever.
    func testANeverConnectedSessionBacksOff() {
        let delays = (1...8).map { ReconnectPolicy.retryDelay(attempt: $0, everConnected: false) }
        XCTAssertEqual(delays, [1, 2, 4, 8, 10, 10, 10, 10])
        XCTAssertEqual(ReconnectPolicy.retryDelay(attempt: 10_000, everConnected: false), ReconnectPolicy.maxRetryDelay)
        XCTAssertEqual(ReconnectPolicy.retryDelay(attempt: 0, everConnected: false), 1)
    }

    // MARK: - Service withdrawal

    private func ends(connected: Bool = false, everConnected: Bool = false,
                      startedAutomatically: Bool = true, awaitingWake: Bool = false) -> Bool {
        ReconnectPolicy.endsWhenServiceWithdrawn(connected: connected, everConnected: everConnected,
                                                 startedAutomatically: startedAutomatically, awaitingWake: awaitingWake)
    }

    /// The device left before an automatic attempt ever reached it: nothing is left to dial.
    func testWithdrawalEndsAnAutomaticAttemptThatNeverConnected() {
        XCTAssertTrue(ends())
    }

    func testWithdrawalLeavesAnExplicitConnectToItsOwnLimit() {
        XCTAssertFalse(ends(startedAutomatically: false))
    }

    func testWithdrawalLeavesASessionWaitingForWake() {
        XCTAssertFalse(ends(awaitingWake: true))
        XCTAssertFalse(ends(startedAutomatically: false, awaitingWake: true))
    }

    /// A live connection outranks a flapping mDNS cache, however the session started.
    func testWithdrawalNeverEndsALiveConnection() {
        for everConnected in [true, false] {
            for automatic in [true, false] {
                XCTAssertFalse(ends(connected: true, everConnected: everConnected, startedAutomatically: automatic))
            }
        }
    }

    /// Unchanged: a session that was connected ends when service and connection are both gone.
    func testWithdrawalEndsASessionThatLostItsConnection() {
        for automatic in [true, false] {
            for wake in [true, false] {
                XCTAssertTrue(ends(everConnected: true, startedAutomatically: automatic, awaitingWake: wake))
            }
        }
    }

    // MARK: - Which service is the session's

    /// Two installs under the default name: the other one must not pass for the one that left.
    func testAnotherDeviceWithTheSameNameIsNotTheSessionsService() {
        XCTAssertFalse(SessionServiceMatch.matches(advertisedID: "install-b", advertisedName: "iPhone",
                                                   peerID: "install-a", sessionNames: ["iPhone"]))
    }

    func testTheSameInstallMatchesUnderANewName() {
        XCTAssertTrue(SessionServiceMatch.matches(advertisedID: "install-a", advertisedName: "Renamed",
                                                  peerID: "install-a", sessionNames: ["iPhone"]))
    }

    func testTheNameDecidesOnlyWhenAnIDIsMissing() {
        XCTAssertTrue(SessionServiceMatch.matches(advertisedID: nil, advertisedName: "iPhone",
                                                  peerID: "install-a", sessionNames: ["iPhone"]))
        XCTAssertTrue(SessionServiceMatch.matches(advertisedID: "install-a", advertisedName: "iPhone",
                                                  peerID: nil, sessionNames: ["iPhone"]))
        XCTAssertFalse(SessionServiceMatch.matches(advertisedID: nil, advertisedName: "iPad",
                                                   peerID: "install-a", sessionNames: ["iPhone"]))
        XCTAssertFalse(SessionServiceMatch.matches(advertisedID: nil, advertisedName: nil,
                                                   peerID: nil, sessionNames: ["iPhone"]))
    }

    /// A Connect replaces an attempt under the same name only when both devices are known.
    func testOnlyTwoKnownDifferentIDsAreAnotherDevice() {
        XCTAssertTrue(SessionServiceMatch.isAnotherDevice("install-a", "install-b"))
        XCTAssertFalse(SessionServiceMatch.isAnotherDevice("install-a", "install-a"))
        XCTAssertFalse(SessionServiceMatch.isAnotherDevice(nil, "install-b"))
        XCTAssertFalse(SessionServiceMatch.isAnotherDevice("install-a", nil))
        XCTAssertFalse(SessionServiceMatch.isAnotherDevice(nil, nil))
    }

    /// An unrelated Bonjour change must not end a Remote Access session that is reconnecting.
    func testOnlyAWiFiRouteDependsOnTheService() {
        XCTAssertTrue(SessionServiceMatch.dependsOnService(onUSB: false, wifiServiceName: "iPhone"))
        XCTAssertFalse(SessionServiceMatch.dependsOnService(onUSB: false, wifiServiceName: nil), "Remote Access")
        XCTAssertFalse(SessionServiceMatch.dependsOnService(onUSB: true, wifiServiceName: "iPhone"), "moved to USB")
        XCTAssertFalse(SessionServiceMatch.dependsOnService(onUSB: true, wifiServiceName: nil))
    }
}
