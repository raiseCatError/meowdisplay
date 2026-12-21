import Network
import XCTest

/// Mac/LocalNetworkAccess.swift: telling macOS Local Network privacy apart from an absent device.
final class LocalNetworkAccessTests: XCTestCase {
    func testAProbePathSaysWhetherMacOSBlocksLocalConnections() {
        XCTAssertEqual(LocalNetworkAccess.classify(status: .satisfied, reason: .notAvailable), .allowed)
        XCTAssertEqual(LocalNetworkAccess.classify(status: .unsatisfied, reason: .localNetworkDenied), .denied)
        XCTAssertEqual(LocalNetworkAccess.classify(status: .unsatisfied, reason: .notAvailable), .unknown,
                       "no network is not a privacy block")
    }

    func testTheProbeTargetIsOnTheSubnetButNeverThisMac() {
        func ip(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 { a << 24 | b << 16 | c << 8 | d }
        let mask24 = ip(255, 255, 255, 0)
        XCTAssertEqual(LocalNetworkAccess.probeAddress(address: ip(192, 168, 0, 201), netmask: mask24), ip(192, 168, 0, 1))
        XCTAssertEqual(LocalNetworkAccess.probeAddress(address: ip(192, 168, 0, 1), netmask: mask24), ip(192, 168, 0, 2))
        XCTAssertNil(LocalNetworkAccess.probeAddress(address: ip(10, 0, 0, 5), netmask: ip(255, 255, 255, 254)))
        XCTAssertNil(LocalNetworkAccess.probeAddress(address: ip(10, 0, 0, 5), netmask: 0))
    }

    /// Devices read the Mac's `lnd` hint so a paired iPhone explains the wait instead of spinning.
    func testDevicesSeeTheMacsLocalNetworkHint() {
        let id = UUID().uuidString
        let blocked = NearbyMacDirectory.groups(from: [.init(serviceName: "Mac", txt: ["id": id, "lnd": "1"])])
        XCTAssertEqual(blocked.first?.sessions.first?.localNetworkBlocked, true)
        let fine = NearbyMacDirectory.groups(from: [.init(serviceName: "Mac", txt: ["id": id])])
        XCTAssertEqual(fine.first?.sessions.first?.localNetworkBlocked, false)
    }

    // MARK: - What Settings shows (#446)

    private typealias Evidence = LocalNetworkAccess.Evidence
    private let refused = DiscoveryBrowserStateSummary(
        phase: .waiting, failure: .init(kind: .dns, code: DiscoveryBrowserStateSummary.policyDeniedCode))

    /// Unknown stays unknown: never shown as allowed or as blocked.
    func testSettingsShowsTheAccessThatWasMeasured() {
        XCTAssertEqual(Evidence().state, .unknown)
        for state in [LocalNetworkAccess.State.allowed, .denied] {
            var evidence = Evidence()
            evidence.measured(state)
            XCTAssertEqual(evidence.state, state)
            evidence.measured(.unknown)
            XCTAssertEqual(evidence.state, state, "a check that learned nothing changes nothing")
        }
    }

    /// Bonjour can say `ready` while every outgoing connection is blocked.
    func testAReadyBrowserIsNoEvidenceOfAccess() {
        let ready = DiscoveryBrowserStateSummary(phase: .ready)
        var evidence = Evidence(access: .denied)
        evidence.browserChanged(policyDenied: ready.isPolicyDenied)
        XCTAssertEqual(evidence.state, .denied)
        var unmeasured = Evidence()
        unmeasured.browserChanged(policyDenied: ready.isPolicyDenied)
        XCTAssertEqual(unmeasured.state, .unknown)
    }

    func testABrowserMacOSRefusesIsADenial() {
        for access in [LocalNetworkAccess.State.unknown, .allowed, .denied] {
            var evidence = Evidence(access: access)
            evidence.browserChanged(policyDenied: refused.isPolicyDenied)
            XCTAssertEqual(evidence.state, .denied)
        }
        let offline = DiscoveryBrowserStateSummary(phase: .waiting, failure: .init(kind: .posix, code: 50))
        var evidence = Evidence()
        evidence.browserChanged(policyDenied: offline.isPolicyDenied)
        XCTAssertEqual(evidence.state, .unknown, "no network is not a denial")
    }

    /// Access is turned on in System Settings, but the refused browser never reports again (#263).
    func testNewlyMeasuredAccessOutranksAnOldBrowserRefusal() {
        var evidence = Evidence(access: .denied)
        evidence.browserChanged(policyDenied: true)
        evidence.measured(.unknown)
        XCTAssertEqual(evidence.state, .denied)
        evidence.measured(.allowed)
        XCTAssertEqual(evidence.state, .allowed)
        // Turned off again: whichever notices first is enough.
        evidence.browserChanged(policyDenied: true)
        XCTAssertEqual(evidence.state, .denied)
    }

    /// The browser works again before the next check: what was measured still decides.
    func testARecoveredBrowserLeavesTheMeasuredDenial() {
        var evidence = Evidence()
        evidence.measured(.denied)
        evidence.browserChanged(policyDenied: true)
        evidence.browserChanged(policyDenied: false)
        XCTAssertEqual(evidence.state, .denied)
    }

    /// Access changed in System Settings while MeowDisplay runs: each new answer is told, both
    /// ways, and a probe that learned nothing changes nothing.
    @MainActor
    func testAChangedAnswerIsToldWithoutARestart() async {
        let before = LocalNetworkAccess.onChange
        defer { LocalNetworkAccess.onChange = before }
        LocalNetworkAccess.record(.allowed)
        await Self.drainMainQueue()
        nonisolated(unsafe) var told: [LocalNetworkAccess.State] = []
        LocalNetworkAccess.onChange = { told.append($0) }
        for answer in [LocalNetworkAccess.State.denied, .denied, .unknown, .allowed, .unknown] {
            LocalNetworkAccess.record(answer)
        }
        await Self.drainMainQueue()
        XCTAssertEqual(told, [.denied, .allowed])
        XCTAssertEqual(LocalNetworkAccess.state, .allowed)
    }

    private static func drainMainQueue() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
}
